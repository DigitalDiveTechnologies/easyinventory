"""Operator worker. No HTTP listener, no web credentials, no automatic retry of writes."""
import hashlib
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

def schema_hash():
    return hashlib.sha256("\n".join(schema()).encode()).hexdigest()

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
    for batch in extra:
        cursor=db.execute(batch)
        while cursor.nextset():
            pass
    db.execute("INSERT dbo.MyBusinessInfo(Id,BizName) VALUES(1,?)",business)
    db.execute("""INSERT dbo.InventoryEnrollment(Slot,TenantId,AdminLogin,AdminType,AdminRight,DepartmentId)
        VALUES(1,?,?,?,?,1)""",tenant,login,profile["type"],profile["right"])
    require(db.execute("SELECT COUNT(*) FROM sys.foreign_keys WHERE is_disabled=0 AND is_not_trusted=0").fetchval()>=12)
    require(db.execute("SELECT COUNT(*) FROM dbo.Employee").fetchval()==0)
    db.commit()
    return pin

def verify(db,pin,catalog,tenant,login):
    require(identity(db,catalog)==pin)
    row=db.execute("""SELECT TenantId,AdminLogin,Revision FROM dbo.InventoryEnrollment WHERE Slot=1""").fetchone()
    require(row and tuple(row)==(tenant,login,0))
    require(db.execute("SELECT COUNT(*) FROM dbo.Employee").fetchval()==0)
    for table in ("Customer","Supplier","Product","SO","PO","Payment"):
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
