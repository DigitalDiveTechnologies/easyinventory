import time, sys, pyodbc
from playwright.sync_api import sync_playwright

base = 'http://localhost:48744'
db = pyodbc.connect(r'DRIVER={ODBC Driver 17 for SQL Server};SERVER=(localdb)\InventoryQATemp;DATABASE=InventoryLicenseQA01;Trusted_Connection=yes;',autocommit=True)
def query(sql):
    return [tuple(row) for row in db.cursor().execute(sql)]
def snapshot():
    return [query('SELECT * FROM dbo.['+table+'] ORDER BY 1') for table in
            ('Product','SO','PO','SOD','POD','Payment','Supplier','Customer')]

with sync_playwright() as api:
    browser = api.chromium.launch(channel='chrome')
    page = browser.new_page(viewport=dict(width=1440,height=960))
    page.route('**/*', lambda r: r.continue_() if r.request.url.startswith(base+'/') else r.abort())
    page.set_default_timeout(7000)
    page.on('dialog', lambda d: (print('Dialog:',d.message[:130]),d.accept()))
    page.on('pageerror', lambda e: print('JS:',str(e)[:120]))
    time.sleep(3)
    page.goto(base+'/',timeout=90000)
    page.fill('#Login',sys.argv[1])
    page.fill('#Password',sys.argv[2])
    with page.expect_navigation(timeout=60000):
        page.locator('.login-submit button').press('Enter')
    assert 'Summary' in page.title(), page.title()

    def shot(name):
        page.screenshot(path='qa-screenshots/'+name+'.png',full_page=True)
    def visit(route):
        result=page.goto(base+route,timeout=30000)
        assert result.ok,(route,page.title())
    def choose(field, value):
        page.locator(field).press_sequentially(value,delay=45)
        page.locator('.ui-autocomplete:visible .ui-menu-item').first.click()
    def fill(field,value):
        page.fill('#'+field,str(value))
        page.press('#'+field,'End')
    def amount(field):
        return float(page.input_value('#'+field))
    def line(index,qty):
        if index: page.click('#addNewRow')
        choose('#name'+str(index),'DEMO')
        fill('quantity'+str(index),qty)
    def order(sale,returned=False,qty=1):
        global submit
        prefix='SOSR' if sale else 'POPR'
        submit=page.locator('#CreateSO' if sale else '#CreatePO')
        visit('/'+prefix+'/Create?IsReturn='+str(returned).lower())
        choose('#customer' if sale else '#supplier','River' if sale else 'Supplier QA')
        line(0,qty)
    def report(label):
        print(label,[page.input_value('#'+i) for i in ('discount','subtotal','total','paid')],submit.is_enabled())
        shot(label)
    before=snapshot()
    for sale in (True,False):
        order(sale,qty=2 if sale else 3)
        fill('discount',5)
        fill('paid',10)
        page.click('#delete0')
        report('empty-'+str(sale))
    order(True,qty=6)
    report('stock')
    fill('quantity0',3)
    fill('paid',10)
    line(1,3)
    report('duplicate')
    order(False,True,7)
    report('return-stock')
    order(False,qty=3)
    fill('purchasePrice0',-10)
    fill('discount',1.25)
    report('price')
    assert snapshot()==before
    order(True,qty=2)
    fill('discount',5)
    fill('paid',10)
    print('Ready',submit.is_enabled(),page.locator('#order-message').inner_text())
    with page.expect_navigation(timeout=30000) as response:
        submit.press('Enter')
    print('Posted',response.value.status,page.title())
    assert response.value.ok
    print('Sale PASS',query('SELECT Stock FROM Product'))
