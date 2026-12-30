"""Operator worker. No HTTP listener, no web credentials, no automatic retry of writes."""
import hashlib
import json
import re
import sys
from pathlib import Path
import pyodbc

ROOT = Path(__file__).resolve().parent
pyodbc.pooling = False

def require(ok):
    if not ok:
        raise ValueError("Provisioning check failed")

def schema():
    return [ (ROOT / name).read_text(encoding="utf-8-sig").replace("\r\n","\n")
             for name in ("FreshInventory.sql","Enrollment.sql") ]

def model_text():
    return (ROOT/"FreshModel.json").read_text(encoding="utf-8-sig").replace("\r\n","\n")

def schema_hash():
    return hashlib.sha256("\n".join(schema()+[model_text()]).encode()).hexdigest()

def report_contracts(db,check_source):
    reports=json.loads(model_text())["reports"]
    require(set(reports)=={"spSOReport","spPOReport"})
    for proc,columns in reports.items():
        if check_source:
            definition=db.execute("SELECT OBJECT_DEFINITION(OBJECT_ID(?,'P'))","dbo."+proc).fetchval()
            require(definition and ("EXEC(N'"+definition.replace("'","''")+"');") in schema()[0])
        cur=db.execute("EXEC dbo."+proc+" ?", "00000000-0000-0000-0000-000000000000")
        try:
            require([field[0] for field in cur.description]==columns and not cur.fetchall())
            require(not cur.nextset())
        finally:
            cur.close()

def check_model(db):
    # Compare actual SQL metadata with the independently exported EDMX contract.
    model=json.loads(model_text())
    require(len(model["tables"])==12 and len(model["relations"])==12)
    found={t:{"fields":{},"pk":[]} for t in model["tables"]}
    for table,name,kind,size,precision,scale,identity,nullable in db.execute("""
        SELECT t.name,c.name,TYPE_NAME(c.user_type_id),c.max_length,c.precision,c.scale,c.is_identity,c.is_nullable
        FROM sys.tables t JOIN sys.columns c ON c.object_id=t.object_id WHERE SCHEMA_NAME(t.schema_id)='dbo'"""):
        if table not in found:
            continue
        if kind in ("varchar","char","nvarchar","nchar"):
            size=size//2 if kind.startswith("n") else size
            kind+=f"({size})"
        elif kind in ("numeric","decimal"):
            kind+=f"({precision},{scale})"
        found[table]["fields"][name]=kind+(" identity" if identity else "")+(" null" if nullable else " not null")
    for table,name in db.execute("""
        SELECT t.name,c.name FROM sys.tables t JOIN sys.indexes i ON i.object_id=t.object_id
        JOIN sys.index_columns k ON k.object_id=t.object_id AND k.index_id=i.index_id
        JOIN sys.columns c ON c.object_id=t.object_id AND c.column_id=k.column_id
        WHERE SCHEMA_NAME(t.schema_id)='dbo' AND i.is_primary_key=1 AND i.is_disabled=0 ORDER BY k.key_ordinal"""):
        if table in found:
            found[table]["pk"].append(name)
    require(found==model["tables"])
    relations=[list(r) for r in db.execute("""
        SELECT OBJECT_NAME(c.parent_object_id),COL_NAME(c.parent_object_id,c.parent_column_id),
        OBJECT_NAME(c.referenced_object_id),COL_NAME(c.referenced_object_id,c.referenced_column_id)
        FROM sys.foreign_key_columns c JOIN sys.foreign_keys f ON f.object_id=c.constraint_object_id
        WHERE f.is_disabled=0 AND f.is_not_trusted=0 AND OBJECT_SCHEMA_NAME(c.parent_object_id)='dbo'
        AND OBJECT_SCHEMA_NAME(c.referenced_object_id)='dbo'""")]
    require(sorted(relations)==sorted(model["relations"]))
    report_contracts(db,True)
    require(db.execute("SELECT COUNT(*) FROM sys.triggers WHERE parent_class=1 AND is_ms_shipped=0").fetchval()==0)
    require(db.execute("SELECT COUNT(*) FROM sys.indexes WHERE object_id=OBJECT_ID('dbo.InventoryInvite') AND name='OnePending' AND is_unique=1 AND has_filter=1 AND is_disabled=0").fetchval()==1)
    require(db.execute("SELECT COUNT(*) FROM sys.views WHERE object_id=OBJECT_ID('dbo.InventoryDispatchState')").fetchval()==1)
    require(db.execute("SELECT COUNT(*) FROM sys.check_constraints WHERE is_disabled=1 OR is_not_trusted=1").fetchval()==0)

def claim(control):
    # Autocommit before any remote action. An abandoned attempt is never reclaimed.
    control.timeout=30
    row=control.execute("""
        DECLARE @picked table (Job uniqueidentifier,Tenant varchar(40),AdminLogin varchar(50),
            Business nvarchar(120),Attempt uniqueidentifier,Package varchar(20));
        ;WITH nextItem AS (
            SELECT TOP(1) * FROM dbo.InventoryJob WITH (UPDLOCK,ROWLOCK)
            WHERE State='Pending' ORDER BY Created,Job)
        UPDATE nextItem SET State='Provisioning',Attempt=NEWID(),Changed=SYSUTCDATETIME()
        OUTPUT inserted.Job,inserted.Tenant,inserted.AdminLogin,inserted.Business,inserted.Attempt,
            inserted.Package INTO @picked;
        SELECT * FROM @picked;""")
    while row.description is None:
        require(row.nextset())
    return row.fetchone()

def identity(db,catalog):
    row=db.execute("""SELECT DB_NAME(),CONVERT(varchar(36),service_broker_guid)
        FROM sys.databases WHERE database_id=DB_ID() AND database_id>4""").fetchone()
    require(row and row[0]==catalog and row[1] and row[1]!="00000000-0000-0000-0000-000000000000")
    return row[1]

def bootstrap(db,catalog,tenant,login,business,profile,extra):
    pin=identity(db,catalog)
    require(db.execute("SELECT COUNT(*) FROM sys.objects WHERE is_ms_shipped=0").fetchval()==0)
    for batch in schema():
        cursor=db.execute(batch)
        while cursor.nextset():
            pass
    # Check only our reviewed definitions, before any supplemental SQL.
    check_model(db)
    for batch in extra:
        cursor=db.execute(batch)
        while cursor.nextset():
            pass
    if extra:
        check_model(db)
    db.execute("INSERT dbo.MyBusinessInfo(Id,BizName) VALUES(1,?)",business)
    db.execute("""INSERT dbo.InventoryEnrollment(Slot,TenantId,AdminLogin,AdminType,AdminRight,DepartmentId)
        VALUES(1,?,?,?,?,1)""",tenant,login,profile["type"],profile["right"])
    require(db.execute("SELECT COUNT(*) FROM sys.foreign_keys WHERE is_disabled=0 AND is_not_trusted=0").fetchval()>=12)
    require(db.execute("SELECT COUNT(*) FROM dbo.Employee").fetchval()==0)
    db.commit()
    return pin

def verify(db,pin,catalog,tenant,login):
    require(identity(db,catalog)==pin)
    report_contracts(db,False)
    row=db.execute("""SELECT TenantId,AdminLogin,Revision FROM dbo.InventoryEnrollment WHERE Slot=1""").fetchone()
    require(row and tuple(row)==(tenant,login,0))
    require(db.execute("SELECT COUNT(*) FROM dbo.Employee").fetchval()==0)
    for table in ("Location","Department","MyBusinessInfo"):
        require(db.execute("SELECT COUNT(*) FROM dbo.["+table+"] WHERE Id=1").fetchval()==1)
    for table in ("Customer","Supplier","Product","SO","PO","SOD","POD","Payment","InventoryInvite","InventoryDelivery","InventoryNotice"):
        require(db.execute("SELECT COUNT(*) FROM dbo.["+table+"]").fetchval()==0)

def run(control,provider):
    require(control.autocommit)
    row=claim(control)
    if not row:
        return "Idle"
    job,tenant,login,business,attempt,package=row
    key=str(job).replace("-","").lower()
    catalog="inv"+key[:20]
    outcome="Failed"
    try:
        require(package in ("Basic","Standard","Premium"))
        require(re.fullmatch("[a-z][a-z0-9_-]{1,39}",tenant))
        require(re.fullmatch("[A-Za-z0-9][A-Za-z0-9._-]{2,49}",login))
        provider.preflight(key,catalog)
        outcome="Reconcile"  # every subsequent error may have an external side effect
        provider.create(key,catalog)
        admin=provider.open_admin()
        try:
            pin=bootstrap(admin,catalog,tenant,login,business,provider.profile,provider.extra)
            principal,wrapped=provider.restrict(admin,key)
        finally:
            admin.close()
        app=provider.open_app()
        try:
            verify(app,pin,catalog,tenant,login)
            provider.verify_rights(app)
        finally:
            app.close()
        control.execute("""UPDATE dbo.InventoryJob SET State='Ready',Changed=SYSUTCDATETIME(),
            Catalog=?,Pin=?,ServerName=?,SqlLogin=?,Wrapped=?
            WHERE Job=? AND Attempt=? AND State='Provisioning'""",
            catalog,pin,provider.server,principal,wrapped if wrapped else pyodbc.BinaryNull,job,attempt)
        require(control.execute("SELECT State FROM dbo.InventoryJob WHERE Job=? AND Attempt=?",job,attempt).fetchval()=="Ready")
        return "Ready"
    except Exception:
        control.execute("""UPDATE dbo.InventoryJob SET State=?,Changed=SYSUTCDATETIME()
            WHERE Job=? AND Attempt=? AND State='Provisioning'""",outcome,job,attempt)
        return outcome

if __name__=="__main__":
    # Deliberately no implicit provider selection or live connection on import.
    if sys.argv[1:]==["schema-hash"]:
        print(schema_hash())
    else:
        sys.exit("Use the approved worker entry point.")
