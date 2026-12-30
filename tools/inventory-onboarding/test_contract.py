"""Synthetic tool contract only. No account, bearer, network, certificate or provider call."""
from unittest.mock import Mock
from smarterasp import Contract, Provider, CAPACITY, CREATE, SETTINGS, USER, USERS, fingerprint
from provision import require
from copy import deepcopy

key="1"*32
catalog="inv"+key[:20]
settings=dict(plan="allowed",engine="synthetic",quota=50)
inputs={
    CAPACITY:["plan","engine"],
    CREATE:["plan","engine","catalog","primary","primary","quota","create_key"],
    SETTINGS:["database_id"],USERS:["database_id"],
    USER:["database_id","login","runtime","user_key"]}
responses={
    CAPACITY:dict(engine="synthetic",slots=1,remaining=50,scoped_users=True,available=True),
    CREATE:dict(created=True,engine="synthetic",catalog=catalog),
    SETTINGS:dict(host="db.invalid",port=1433,catalog=catalog,username="default"),
    USERS:dict(default="default",count=1),
    USER:dict(created=True,login="app"+key[:16],scoped=True)}
schemas={}
manifest={}
for tool,values in inputs.items():
    args={"arg"+str(i):"$"+name for i,name in enumerate(values)}
    schemas[tool]={"inputSchema":{"type":"object","properties":{k:{} for k in args},
                      "required":list(args),"additionalProperties":False},"outputSchema":None}
    responses[tool].update(plan="allowed",database_id=42)
    manifest[tool]=dict(schema=fingerprint(schemas[tool]),inputs=args,
        success=[dict(path=["ok"],equals=True)],outputs={k:["result",k] for k in responses[tool]})

def check(change=None,expect=False):
    fixture=deepcopy(responses)
    if change:
        fixture[change[0]].update(change[1])
    seen=[]
    def fake(name,data):
        seen.append(name)
        if name==CREATE:
            require(data["arg3"]==data["arg4"] and data["arg6"]==key)
        return dict(ok=True,result=fixture[name])
    p=Provider.__new__(Provider)
    p.config=settings
    p.server="db.invalid,1433"
    p.contract=Contract(manifest,schemas,fake)
    p.vault=Mock()
    p.vault.reserve.side_effect=lambda job,purpose:"fixture-"+purpose
    p.public=Mock()
    p.public.encrypt.return_value=b"fixture"
    admin=Mock()
    admin.execute.return_value.fetchval.return_value=1
    try:
        p.preflight(key,catalog)
        p.create(key,catalog)
        p.restrict(admin,key)
    except ValueError:
        require(not expect)
        if change[0]==CAPACITY:
            require(seen==[CAPACITY])
        return
    require(expect and seen==[CAPACITY,CREATE,SETTINGS,USERS,USER])

check(expect=True)
for change in [(CAPACITY,dict(plan="other")),(CAPACITY,dict(remaining=49)),
               (CAPACITY,dict(scoped_users=False)),(CREATE,dict(created=False)),
               (SETTINGS,dict(database_id=41)),(SETTINGS,dict(host="wrong.invalid")),
               (USERS,dict(count=2)),(USER,dict(scoped=False))]:
    check(change)
schemas[USER]["inputSchema"]["properties"]["confirm"]={}
try:
    Contract(manifest,schemas,None)
except ValueError:
    pass
else:
    raise AssertionError("schema drift accepted")
print("MCP contract PASS: synthetic plan, quota, principal scope, schema drift, fresh database and pinned results")
