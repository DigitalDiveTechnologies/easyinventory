"""Opt-in SmarterASP MCP worker. No hosting account discovery, purchasing or deletion."""
import asyncio
import hashlib
import json
import logging
import re
import secrets
import sys
from pathlib import Path
from provision import require, run, schema_hash

ENDPOINT="https://mcp.site4now.net/mcp"
CAPACITY="database_get_capacity"
CREATE="database_create"
SETTINGS="database_get_connection_settings"
USERS="database_list_users"
USER="database_create_user"
REQUIRED={
    CAPACITY:set(),
    CREATE:{"plan","engine","catalog","quota","primary","create_key"},
    SETTINGS:{"database_id"},
    USERS:{"database_id"},
    USER:{"database_id","login","runtime","user_key"}
}

def fingerprint(schema):
    return hashlib.sha256(json.dumps(schema,sort_keys=True,separators=(",",":")).encode()).hexdigest()

def field(value,path):
    require(isinstance(path,list) and path)
    for item in path:
        value=value[item]
    return value

def arguments(spec,values,tool):
    consumed=[]
    def bind(item):
        if isinstance(item,dict):
            return {k:bind(v) for k,v in item.items()}
        if isinstance(item,list):
            return [bind(v) for v in item]
        if isinstance(item,str) and item.startswith("$"):
            name=item[1:]
            consumed.append(name)
            return values[name]
        return item
    args=bind(spec["inputs"])
    require(REQUIRED[tool]<=set(consumed))
    if tool==CREATE:
        require(consumed.count("primary")==2)
    # Credentials may never be inserted in other calls.
    require(not (set(consumed) & ({"primary","runtime"} - REQUIRED[tool])))
    return args

class Contract:
    """The manifest pins reviewed tools/list schemas, input templates and structured result paths."""
    def __init__(self,manifest,schemas,call):
        self.manifest=manifest
        self.schemas=schemas
        self.call=call
        require(set(manifest)==set(REQUIRED))
        for name in REQUIRED:
            require(manifest[name]["schema"]==fingerprint(schemas[name]))
            require(manifest[name]["success"] and manifest[name]["outputs"])
            def safe(value):
                if isinstance(value,dict):
                    for key,item in value.items():
                        require(not re.search("confirm|acknowledg|approval|purchase|billing",key,re.I))
                        safe(item)
                elif isinstance(value,list):
                    for item in value:
                        safe(item)
            safe(manifest[name]["inputs"])
            # Reject external schema resolution. Only local JSON pointers are supported.
            for ref in re.findall(r'"\$ref"\s*:\s*"([^"]*)"',json.dumps(schemas[name])):
                require(ref.startswith("#/"))
    def execute(self,tool,values):
        import jsonschema
        spec=self.manifest[tool]
        args=arguments(spec,values,tool)
        jsonschema.validate(args,self.schemas[tool]["inputSchema"])
        raw=self.call(tool,args)
        require(isinstance(raw,dict))
        if self.schemas[tool].get("outputSchema"):
            jsonschema.validate(raw,self.schemas[tool]["outputSchema"])
        for check in spec["success"]:
            actual=field(raw,check["path"])
            require(type(actual)==type(check["equals"]) and actual==check["equals"])
        return {name:field(raw,path) for name,path in spec["outputs"].items()}

def odbc(value):
    return "{"+str(value).replace("}","}}")+"}"

class Provider:
    def __init__(self,config,contract,vault):
        self.config=config
        self.contract=contract
        self.vault=vault
        self.profile=config["profile"]
        self.server=config["server"]
        self.extra=[]
        require(re.fullmatch(r"[A-Za-z0-9.-]+,[0-9]{1,5}",self.server))
        require(config["schema"]==schema_hash())
        require(config["compatibility"]["passed_schema"]==schema_hash() and
                re.fullmatch(r"[0-9a-f]{40}",config["compatibility"]["reviewed_commit"]) and
                re.fullmatch(r"[1-9][0-9]+",str(config["compatibility"]["isolated_run"])))
        require(config["compatibility"]["approved_sql_hashes"]==[s["sha256"] for s in config["approved_sql"]])
        require(config["approved"] is True and config["schema_approved"] is True and int(config["quota"])>0)
        require(1<=self.profile["type"]<=999 and 1<=self.profile["right"]<=9999)
        for file in config["approved_sql"]:
            data=Path(file["path"]).read_bytes()
            require(hashlib.sha256(data).hexdigest()==file["sha256"])
            self.extra.append(data.decode("utf-8-sig"))
        from cryptography.hazmat.primitives import serialization as ser
        from cryptography.hazmat.primitives.asymmetric import rsa
        pem=Path(config["wrapping_public_pem"]).read_bytes()
        require(hashlib.sha256(pem).hexdigest()==config["wrapping_sha256"])
        self.public=ser.load_pem_public_key(pem)
        require(isinstance(self.public,rsa.RSAPublicKey) and self.public.key_size>=2048)
    def request(self,tool):
        data=self.contract.execute(tool,self.values)
        require(data["plan"]==self.config["plan"])
        if tool not in (CREATE,CAPACITY):
            require(data["database_id"]==self.values["database_id"])
        return data
    def preflight(self,key,catalog):
        self.values={name:self.config[name] for name in ("plan","engine","quota")}
        self.values.update(catalog=catalog,create_key=key,user_key=hashlib.sha256((key+"/user").encode()).hexdigest()[:32],
                           login="app"+key[:16])
        cap=self.request(CAPACITY)
        require(cap["engine"]==self.values["engine"] and cap["available"] is True and
                cap["slots"]>=1 and cap["remaining"]>=self.values["quota"] and cap["scoped_users"] is True)
    def create(self,key,catalog):
        for purpose in ("primary","runtime"):
            self.values[purpose]=self.vault.reserve(key,purpose)
        created=self.request(CREATE)
        require(created["created"] is True and created["catalog"]==catalog and
                created["engine"]==self.values["engine"] and created["database_id"])
        self.values["database_id"]=created["database_id"]
        settings=self.request(SETTINGS)
        require(settings["catalog"]==catalog and str(settings["host"])+","+str(settings["port"])==self.server)
        self.primary=settings["username"]
        require(self.primary and self.primary!=self.values["login"])
        users=self.request(USERS)
        require(users["count"]==1 and users["default"]==self.primary)
    def connect(self,user,password):
        import pyodbc
        db=pyodbc.connect("DRIVER={ODBC Driver 18 for SQL Server};Encrypt=yes;TrustServerCertificate=no;SERVER="+
                          odbc(self.server)+";DATABASE="+odbc(self.values["catalog"])+";UID="+odbc(user)+
                          ";PWD="+odbc(password),timeout=15)
        require(db.execute("SELECT ORIGINAL_LOGIN()").fetchval()==user)
        return db
    def open_admin(self):
        return self.connect(self.primary,self.values["primary"])
    def open_app(self):
        return self.connect(self.values["login"],self.values["runtime"])
    def restrict(self,admin,key):
        from cryptography.hazmat.primitives.asymmetric import padding
        from cryptography.hazmat.primitives import hashes
        user=self.request(USER)
        login=self.values["login"]
        require(user["created"] is True and user["login"]==login and user["scoped"] is True)
        require(admin.execute("SELECT COUNT(*) FROM sys.database_principals WHERE name=? AND type='S'",login).fetchval()==1)
        for table in ("Customer","Location","Department","MyBusinessInfo","Payment","PO","POD","Product","SO","SOD","Supplier"):
            admin.execute("GRANT SELECT,INSERT,UPDATE,DELETE ON dbo.["+table+"] TO ["+login+"]")
        for table,rights in (
            ("Employee","SELECT,INSERT"),
            ("InventoryEnrollment","SELECT"),
            ("InventoryInvite","SELECT,INSERT"),
            ("InventoryNotice","SELECT,INSERT"),
            ("InventoryDelivery","SELECT,INSERT,UPDATE")):
            admin.execute("GRANT "+rights+" ON dbo."+table+" TO ["+login+"]")
        for table,cols in (("InventoryEnrollment","Salt,Verifier,PolicyBytes,Revision"),
                           ("InventoryInvite","State,Digest,Changed,ChangedBy"),("InventoryNotice","Status")):
            admin.execute("GRANT UPDATE ON dbo."+table+" ("+cols+") TO ["+login+"]")
        for report in ("spSOReport","spPOReport"):
            admin.execute("GRANT EXECUTE ON dbo."+report+" TO ["+login+"]")
        admin.commit()
        encrypted=self.public.encrypt((key+":"+self.values["runtime"]).encode(),padding.OAEP(
            mgf=padding.MGF1(algorithm=hashes.SHA256()),algorithm=hashes.SHA256(),label=None))
        return login,encrypted
    def verify_rights(self,db):
        require(db.execute("""SELECT CASE WHEN IS_SRVROLEMEMBER('sysadmin')=0 AND IS_MEMBER('db_owner')=0
             AND HAS_PERMS_BY_NAME(NULL,NULL,'CREATE ANY DATABASE')=0
             AND HAS_PERMS_BY_NAME(DB_NAME(),'DATABASE','CREATE TABLE')=0
             AND HAS_PERMS_BY_NAME(DB_NAME(),'DATABASE','ALTER ANY USER')=0
             AND HAS_PERMS_BY_NAME('dbo.Employee','OBJECT','INSERT')=1
             AND HAS_PERMS_BY_NAME('dbo.Employee','OBJECT','UPDATE')=0
             AND HAS_PERMS_BY_NAME('dbo.InventoryEnrollment','OBJECT','INSERT')=0
             AND HAS_PERMS_BY_NAME('dbo.InventoryEnrollment','OBJECT','UPDATE','AdminLogin','COLUMN')=0
             AND HAS_PERMS_BY_NAME('dbo.InventoryEnrollment','OBJECT','UPDATE','Revision','COLUMN')=1
             THEN 1 ELSE 0 END""").fetchval()==1)
        require(db.execute("SELECT COUNT(*) FROM sys.databases WHERE database_id>4 AND database_id<>DB_ID() AND HAS_DBACCESS(name)=1").fetchval()==0)

class Vault:
    def __init__(self):
        from keyring.backends.Windows import WinVaultKeyring
        self.backend=WinVaultKeyring()
    def get(self,item):
        value=self.backend.get_password("InventoryProvision",item)
        require(bool(value))
        return value
    def reserve(self,key,purpose):
        name=key+"/"+purpose
        require(not self.backend.get_password("InventoryProvision",name))
        self.backend.set_password("InventoryProvision",name,secrets.token_urlsafe(32)+"!aA6")
        return self.get(name)

async def main(discover):
    from mcp import ClientSession
    from mcp.client.streamable_http import streamable_http_client
    import httpx
    import pyodbc
    vault=Vault()
    async with httpx.AsyncClient(headers={"Authorization":"Bearer "+vault.get("mcp")},
            trust_env=False,follow_redirects=False,timeout=45) as client:
        async with streamable_http_client(ENDPOINT,http_client=client) as (read,write,_):
            async with ClientSession(read,write) as session:
                await session.initialize()
                schemas={}
                cursor=None
                while True:
                    page=await session.list_tools(cursor=cursor)
                    for tool in page.tools:
                        if tool.name in REQUIRED:
                            require(tool.name not in schemas)
                            schemas[tool.name]={"inputSchema":tool.inputSchema,"outputSchema":tool.outputSchema}
                    cursor=page.nextCursor
                    if not cursor:
                        break
                require(set(schemas)==set(REQUIRED))
                if discover:
                    with open("discovery.json","x",encoding="utf-8") as out:
                        json.dump({n:dict(s,sha256=fingerprint(s)) for n,s in schemas.items()},out)
                    return "Reviewed schemas required"
                settings=json.loads(Path("approved.json").read_text(encoding="utf-8"))
                loop=asyncio.get_running_loop()
                def call(name,args):
                    result=asyncio.run_coroutine_threadsafe(session.call_tool(name,args),loop).result(timeout=90)
                    require(not result.isError)
                    return result.structuredContent
                provider=Provider(settings,Contract(settings["tools"],schemas,call),vault)
                def process():
                    control=pyodbc.connect(vault.get("control"),autocommit=True,timeout=15)
                    try:
                        return run(control,provider)
                    finally:
                        control.close()
                return await asyncio.to_thread(process)

if __name__=="__main__":
    logging.disable(logging.CRITICAL)
    try:
        require(sys.argv[1:] in (["discover"],["once"]))
        state=asyncio.run(main(sys.argv[1]=="discover"))
        print(state)
        if state in ("Failed","Reconcile"):
            sys.exit(1)
    except Exception:
        sys.exit("Stopped. Review protected configuration and durable job state before retry.")
