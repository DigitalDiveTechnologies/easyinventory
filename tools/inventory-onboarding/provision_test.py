"""Only imported by the isolated Windows QA runner. No SmarterASP imports or network."""
import concurrent.futures
import os
import secrets
import pyodbc
from provision import run, claim, require

SERVER=r"(localdb)\InventoryQATemp"
CONTROL="InventoryControlQA"

def connect(db=CONTROL,autocommit=True):
    require(os.environ.get("QA_HOST")=="github-hosted" and os.environ.get("GITHUB_ACTIONS")=="true")
    driver=next(d for d in reversed(pyodbc.drivers()) if d.startswith("ODBC Driver ") and d.endswith(" for SQL Server"))
    return pyodbc.connect("DRIVER={"+driver+"};SERVER="+SERVER+";DATABASE="+db+
                          ";Trusted_Connection=yes;Encrypt=no",autocommit=autocommit)

class Local:
    server=SERVER
    profile={"type":1,"right":1}
    extra=[]
    def __init__(self,fault=""):
        self.fault=fault
        if fault=="missingreport":
            self.extra=["DROP PROCEDURE dbo.spPOReport"]
        if fault=="drift":
            self.extra=["ALTER TABLE dbo.Product ALTER COLUMN Name varchar(99) NULL"]
        self.calls=0
    def preflight(self,key,catalog):
        require(self.fault!="capacity")
    def create(self,key,catalog):
        require(catalog=="inv"+key[:20] and catalog.isalnum())
        self.calls+=1
        self.catalog=catalog
        connect("master").execute("CREATE DATABASE ["+catalog+"]")
        require(self.fault!="lost")
    def open_admin(self):
        return connect(self.catalog,False)
    def restrict(self,db,key):
        require(self.fault!="partial")
        return None,None
    def open_app(self):
        return connect(self.catalog if self.fault!="wrong" else CONTROL)
    def verify_rights(self,db):
        require(self.server==SERVER)

def exercise(browser,page,base,out):
    db=connect()
    url=base+"/SubscriptionAdmin/Provision"
    package=page.locator('.package[data-name="Premium"]')
    package.locator('summary').click()
    for grant in ('sales.Edit','products.Edit','customers.Edit','suppliers.Edit','payments.View','payments.Add',
                  'payments.Edit','payments.Delete','stock.Print'):
        package.locator('input[value="'+grant+'"]').check()
    with page.expect_navigation():
        package.locator('button').click()
    form=page.locator("#provision form").first
    token="__RequestVerificationToken"
    body={"operation":"Queue","business":"ABC","contact":"abc@example.invalid","tenant":"abc",
          "login":"abc.fixture","duration":"1","unit":"months","plan":"Basic:1"}
    assert page.request.post(url,form=body).status>=400
    body[token]=form.locator("[name="+token+"]").input_value()
    def send(**overrides):
        return page.request.post(url,form=dict(body,**overrides),max_redirects=0)
    guest=browser.new_context(ignore_https_errors=True).new_page()
    guest.goto(base+"/SubscriptionAdmin/Login")
    bad=guest.request.post(url,form={**body,token:guest.locator("[name="+token+"]").input_value()})
    assert bad.url.endswith("/SubscriptionAdmin/Login")
    for changes in ({"tenant":"../path"},{"login":"qa-admin-01"},{"duration":"0"},{"plan":"Unknown:1"}):
        send(**changes)
    assert db.execute("SELECT COUNT(*) FROM dbo.InventoryJob").fetchval()==0
    for field in ("business","contact","tenant","login"):
        form.locator("[name="+field+"]").fill(body[field])
    plan=form.locator("[name=plan]")
    body["plan"]=plan.locator('option[value^="Premium:"]').first.get_attribute("value")
    plan.select_option(body["plan"])
    assert "products.View" in form.locator("output").inner_text()
    page.screenshot(path=str(out.with_name("create-customer.png")))
    with page.expect_navigation():
        form.locator("button").press("Enter")
    assert "Pending" in page.locator('.job[data-id=abc]').inner_text()
    send(login="different.fixture")
    send(tenant="elsewhere",login="ABC.FIXTURE")
    assert db.execute("SELECT COUNT(*) FROM dbo.InventoryJob").fetchval()==1
    assert run(db,Local("capacity"))=="Failed"
    page.reload()
    with page.expect_navigation():
        page.locator(".job button[value=Retry]").click()
    providers=[Local(),Local()]
    print("Provision fixture: concurrent claims started",flush=True)
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        results=list(pool.map(lambda p:run(connect(),p),providers))
    assert sorted(results)==["Idle","Ready"] and sum(p.calls for p in providers)==1,results
    assert run(db,Local())=="Idle"
    print("Provision fixture: verified Ready",flush=True)
    page.wait_for_selector("#private-link",timeout=30000)
    address=page.locator("#private-link").get_attribute("href")
    catalog=db.execute("SELECT Catalog FROM dbo.InventoryJob WHERE Tenant='abc'").fetchval()
    tenant=connect(catalog)
    assert tenant.execute("SELECT COUNT(*) FROM dbo.Employee").fetchval()==0
    assert tenant.execute("SELECT COUNT(*) FROM dbo.InventoryInvite WHERE State='Pending'").fetchval()==1
    secret=secrets.token_hex(16)
    with guest.expect_navigation():
        guest.evaluate("url=>{location.href=url}",address)
    for field in ("password","confirmation"):
        guest.fill("[name="+field+"]",secret)
    with guest.expect_navigation():
        guest.locator("button").click()
    assert guest.url.endswith("/UserManagement/Login")
    guest.fill("#Login","abc.fixture")
    guest.fill("#Password",secret)
    with guest.expect_navigation():
        guest.locator('button[type=submit],input[type=submit]').first.click()
    assert "Workspace" in guest.url
    assert guest.request.get(base+"/Departments/Index").status==403
    products=guest.request.get(base+"/Products/Index?customer=qa-license-01")
    assert products.status==200 and "QA Mobile" not in products.text(),products.status
    assert tenant.execute("SELECT COUNT(*) FROM dbo.Employee WHERE Id=1 AND IsActive=1").fetchval()==1
    assert tenant.execute("SELECT COUNT(*) FROM dbo.InventoryDelivery WHERE ABS(DATEDIFF(second,DATEADD(month,1,SYSUTCDATETIME()),ExpiryUtc))<100").fetchval()==1
    page.get_by_text("Return to customers").click()
    assert "Active" in page.locator("#abc").inner_text()
    page.locator("#abc").scroll_into_view_if_needed()
    page.screenshot(path=str(out.with_name("abc-ready.png")))
    print("Provision PASS: owner form, CSRF, duplicate reservations, capacity retry, concurrent claims, data-free schema, ABC setup, one month, login and isolation")
    from fresh_business import exercise_business
    exercise_business(guest,base,tenant,out)
    assert connect("InventoryLicenseQA01").execute("SELECT COUNT(*) FROM Product WHERE Name='DEMO Widget'").fetchval()==0
    for fault in ("lost","wrong","partial","drift","missingreport","crash"):
        send(tenant=fault,login=fault+".fixture")
        provider=Local(fault)
        if fault=="crash":
            assert claim(db)
        else:
            assert run(db,provider)=="Reconcile"
        assert run(db,provider)=="Idle" and provider.calls<=1
        assert db.execute("SELECT COUNT(*) FROM dbo.InventoryJob WHERE State='Ready'").fetchval()==1
    print("Provision PASS: lost response, wrong catalog, partial DDL, schema drift, missing report and abandoned claims never retried")

if __name__=="__main__":
    from provision import bootstrap,verify
    import traceback
    # Standalone preflight runs before the IIS tests. No provider or portal configuration.
    catalog="InventorySchemaSmoke"
    try:
        connect("master").execute("CREATE DATABASE InventorySchemaSmoke")
        conn=connect(catalog,False)
        pin=bootstrap(conn,catalog,"smoke","smoke.fixture","Schema fixture",Local.profile,[])
        verify(conn,pin,catalog,"smoke","smoke.fixture")
        conn.close()
        print("Fresh metadata, seed and report shape preflight PASS")
    except Exception as failure:
        frames=traceback.extract_tb(failure.__traceback__)
        print("Schema preflight stopped",type(failure).__name__,[(f.name,f.lineno) for f in frames])
        if isinstance(failure,pyodbc.Error):
            # Closed synthetic fixture only. Never print connection details.
            print("ODBC status",str(failure.args[0])[:5])
        raise SystemExit(1)
