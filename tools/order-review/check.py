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
    from urllib.parse import urlencode
    def rejected(label, overrides=None, product=False):
        before = snapshot()
        if not overrides and not product:
            assert submit.is_disabled(),label
            assert page.locator('#order-message').is_visible(),label
        selector = '#CreateProduct' if product else '#selectedProducts'
        url, fields = page.locator(selector).evaluate("""el => {
            const form = el.closest('form');
            return [form.action,Array.from(new FormData(form).entries())];
        }""")
        payload = urlencode([(key,(overrides or {}).get(key,value)) for key,value in fields])
        result = page.request.post(url,data=payload,headers={'Content-Type':'application/x-www-form-urlencoded'},max_redirects=0)
        assert snapshot() == before, 'Unexpected SQL change: '+label
        if product:
            assert result.status == 200 and 'field-validation-error' in result.text(), (label,result.status)
        else:
            assert result.status == 400, (label,result.status,result.status_text)
        print('PASS rejected',label,result.status_text)
    def post(sale, stock, balance, paid, returned=False):
        assert submit.is_enabled(),page.locator('#order-message').text_content()
        table = 'SO' if sale else 'PO'
        party = 'Customer' if sale else 'Supplier'
        kind = 'SaleReturn' if sale else 'PurchaseReturn'
        with page.expect_navigation(timeout=30000) as nav:
            submit.click()
        assert nav.value.ok and page.locator('.print-controls').count(),(nav.value.status,page.title())
        assert query('SELECT Stock FROM Product WHERE Id=1') == [(stock,)]
        assert query('SELECT Balance FROM '+party+' WHERE Id=1') == [(balance,)]
        actual=query('SELECT TOP 1 Balance,BillPaid,'+kind+' FROM '+table+' ORDER BY '+table+'Serial DESC')
        assert actual == [(balance,paid,returned)],actual
        if sale:
            assert query('SELECT TOP 1 PaymentAmount FROM Payment ORDER BY Id DESC') == [(paid,)]
        print('PASS saved',table,returned,'stock',stock,'balance',balance,'paid',paid)

    # Optional real IIS + disposable SQL regression block for tools/order-review/check.py,
    # inside the with sync_playwright() body, after helper definitions and before existing mutations.
    # The test seeds only one temporary barcode in the isolated QA SQL database and never submits an order.
    old_barcode = query("SELECT BarCode FROM dbo.Product WHERE Id=1")[0][0]
    barcode = "QA-POS-000001"
    try:
        db.cursor().execute("UPDATE dbo.Product SET BarCode=? WHERE Id=1", barcode)
        before_pos = snapshot()
        visit('/SOSR/Create?IsReturn=false')
        assert page.locator('#posQuickAdd').is_visible()
        choose('#customer','River')
        def scan_pos(value):
            page.fill('#posSearch',value)
            page.press('#posSearch','Enter')
        scan_pos(barcode)
        assert page.input_value('#idn0') == '1'
        assert page.input_value('#isPack0') == 'false'
        assert amount('quantity0') == 1 and amount('total') == 15
        fill('paid',10)
        page.fill('#posSearch','DEMO')
        page.select_option('#posResults','1')
        page.click('#posAddProduct')
        assert page.locator('#selectedProducts tbody tr').count() == 1
        assert amount('quantity0') == 2 and amount('total') == 30 and amount('paid') == 10
        for i in range(4):
            scan_pos(barcode)
        assert amount('quantity0') == 5 and 'only 0 additional' in page.locator('#posNotice').inner_text()
        assert amount('paid') == 10
        scan_pos('QA-UNKNOWN')
        assert amount('quantity0') == 5
        assert 'No exact barcode' in page.locator('#posNotice').inner_text()
        page.click('#posReview')
        assert page.locator('#paid').evaluate("el => el === document.activeElement")
        assert snapshot() == before_pos, 'POS preview must not mutate SQL'
        visit('/SOSR/Create?IsReturn=true')
        assert page.locator('#posQuickAdd').count() == 0
        print('PASS POS exact barcode, search-and-click, quantity merge, oversell rejection, paid preservation, review and no implicit submit')
    finally:
        db.cursor().execute("UPDATE dbo.Product SET BarCode=? WHERE Id=1", old_barcode)


    for sale in (True,False):
        order(sale,qty=2 if sale else 3)
        fill('discount',5)
        fill('paid',10)
        page.click('#delete0')
        assert all(amount(i)==0 for i in ('discount','subtotal','total','paid','balance'))
        rejected('empty '+str(sale))
        shot('empty-sale' if sale else 'empty-purchase')

    order(True)
    fill('discount',20)
    assert amount('total')>=0
    rejected('excess discount')
    shot('discount')
    fill('discount',0)
    fill('quantity0',6)
    rejected('single oversell')
    fill('quantity0',3)
    fill('paid',10)
    line(1,3)
    assert amount('paid')==10
    rejected('duplicate oversell')
    shot('combined-stock')
    fill('quantity1',2)
    assert submit.is_enabled() and amount('paid')==10
    fill('paid',76)
    rejected('payment over total')
    fill('paid',10)
    rejected('forged pack',{'SaleOrderDetail[0].PerPack':'2'})
    rejected('forged balance',{'SaleOrder.Balance':'999'})
    visit('/SOSR/Create?IsReturn=false')
    choose('#customer','River')
    choose('#name0','Pack sample')
    page.click('#addNewRow')
    choose('#name1','Pack sample')
    page.select_option('#isPack1','false')
    fill('quantity1',3)
    assert amount('total')==90
    rejected('mixed pack and pieces')
    fill('quantity1',2)
    assert submit.is_enabled() and amount('total') == 75
    order(False,qty=3)
    fill('purchasePrice0',-10)
    fill('discount',1.25)
    assert amount('total')>=0
    rejected('negative purchase price')
    shot('negative-price')

    visit('/Products/Create')
    choose('#supplier','Supplier QA')
    fill('Name','Test product')
    for field,invalid,valid in [('PurchasePrice',-1,10),('SalePrice',-1,15),('perPack',0,1)]:
        fill(field,invalid)
        assert not page.locator('#'+field).evaluate('el => el.checkValidity()')
        rejected(field,product=True)
        fill(field,valid)
    order(False,True,1)
    assert 'no documented purchase' in page.locator('#order-message').text_content().lower()
    rejected('opening stock without a documented supplier purchase')
    shot('opening-stock-return-blocked')
    order(True,qty=2)
    fill('discount',5)
    fill('paid',10)
    post(True,3,15,10)
    visit('/SOSR/Index')
    page.locator('a[href*="/SOSR/Edit/"][href*="update=True"]').first.click()
    submit = page.locator('#CreateSO')
    assert submit.is_enabled(), page.locator('#order-message').text_content()
    page.locator('#selectedProducts input[id^=quantity]').first.fill('6')
    rejected('oversell editing existing sale')
    page.locator('#selectedProducts input[id^=quantity]').first.fill('2')
    assert amount('paid') == 10 and amount('balance') == 15
    with page.expect_navigation(timeout=30000) as saved:
        submit.click()
    assert saved.value.ok,(saved.value.status,page.title())
    assert query('SELECT Stock FROM Product WHERE Id=1') == [(3,)]
    assert query('SELECT Balance FROM Customer WHERE Id=1') == [(15,)]
    assert query('SELECT SUM(PaymentAmount) FROM Payment') == [(10,)]
    print('PASS legitimate sale edit with partial payment')
    visit('/SOSR/Index')
    token = page.locator('a[href*="/SOSR/PrintSO3/"]').first.get_attribute('href').split('/')[-1]
    visit('/Payments/Create?custName=River&orderNo=1&id='+token)
    fill('PaymentAmount',5)
    with page.expect_navigation(timeout=30000) as payment:
        page.locator('input[value="Add Payment"]').click()
    assert payment.value.ok and query('SELECT Balance FROM Customer WHERE Id=1') == [(10,)]
    visit('/SOSR/Index')
    page.locator('a[href*="/SOSR/Edit/"][href*="update=True"]').first.click()
    assert amount('paid') == 15 and amount('balance') == 10, (amount('paid'),amount('balance'))
    with page.expect_navigation(timeout=30000) as saved:
        page.click('#CreateSO')
    assert saved.value.ok, saved.value.status
    assert query('SELECT Balance FROM Customer WHERE Id=1') == [(10,)]
    assert query('SELECT BillPaid,Balance FROM SO') == [(15,10)]
    assert query('SELECT SUM(PaymentAmount), COUNT(*) FROM Payment') == [(15,2)]
    print('PASS separate payment and invoice re-save reconcile without duplicate charges')
    order(False,qty=3)
    fill('discount',5)
    fill('paid',10)
    post(False,6,15,10)
    order(False,True,7)
    rejected('purchase return above stock')
    shot('return-stock')
    fill('quantity0',4)
    rejected('purchase return above supplier purchases')
    assert 'only 3 documented pieces' in page.locator('#order-message').text_content()
    fill('quantity0',3)
    assert submit.is_enabled(), 'all three documented pieces should be returnable'
    fill('quantity0',1)
    page.fill('#supplier','')
    choose('#supplier','Other')
    rejected('wrong supplier')
    order(True,True,1)
    post(True,7,0,-5,True)
    order(False,True,1)
    fill('paid',0)
    post(False,6,5,0,True)
    order(False,True,3)
    rejected('repeat over remaining')
    fill('quantity0',2)
    fill('paid',-10)
    shot('signed-refund')
    post(False,4,-5,-10,True)
    order(False,True,1)
    rejected('documented purchases exhausted despite opening stock')
    assert 'only 0 documented pieces' in page.locator('#order-message').text_content()
    order(True,True,1)
    fill('paid',-10)
    post(True,5,-5,-10,True)
    assert query('SELECT count(*) FROM SOD')==[(3,)]
    assert query('SELECT count(*) FROM POD')==[(3,)]

    visit('/StockTransections/Summary')
    def reconcile_report():
        row = page.locator('#PWS tbody tr').filter(has_text='DEMO Widget').first
        values = [int(cell.strip()) for cell in row.locator('td').all_inner_texts()[2:]]
        stock = query('SELECT Stock FROM Product WHERE Id=1')[0][0]
        assert values == [5,0,5,0,stock], values
        print('PASS stock report opening, purchased, total, sold and remaining',values)
    reconcile_report()
    page.evaluate('window.print = () => { window.requestedPrint = true }')
    page.click('#printMe')
    assert page.evaluate('window.requestedPrint')
    page.emulate_media(media='print')
    assert not page.locator('#printMe').is_visible()
    assert 'DEMO Widget' in page.locator('body').inner_text()
    reconcile_report()
    page.pdf(path='qa-screenshots/stock.pdf',format='A4')
    import re
    from pypdf import PdfReader
    content=' '.join(PdfReader('qa-screenshots/stock.pdf').pages[0].extract_text().split())
    # Chromium may place the first number directly after the product text.
    assert re.search(r'DEMO Widget\s*5 0 5 0 5\b',content),content
    print('PASS stock print request and Chromium PDF')
    page.emulate_media(media='screen')
    for days in (7, 30):
        visit('/Dashboard?days='+str(days))
        assert page.get_by_role('heading', name='Operations dashboard').is_visible()
        assert page.get_by_role('heading', name='Sales vs purchases').is_visible()
        assert page.locator(".dd-chooser [aria-current='true']").inner_text() == str(days)+' days'
        assert page.locator('svg polyline.dd-series').count() == 2
        page.get_by_text('View exact chart values', exact=True).click()
        tr=page.locator('details tbody tr')
        assert tr.count() == days
        def amount_for(key):
            return float(page.locator('.dd-metrics article').filter(has_text=key).locator('strong').inner_text().replace(',',''))
        assert amount_for('Sales in period') == sum(float(r[1].replace(',','')) for r in [row.locator('td,th').all_inner_texts() for row in tr.all()])
        assert amount_for('Purchases in period') == sum(float(r[2].replace(',','')) for r in [row.locator('td,th').all_inner_texts() for row in tr.all()])
    shot('dashboard-v2-desktop')
    page.set_viewport_size({'width':390,'height':850})
    visit('/Dashboard?days=30')
    page.get_by_text('View exact chart values', exact=True).click()
    page.locator('#inventory-theme').select_option('dark')
    assert page.locator('html').get_attribute('data-theme') == 'dark'
    assert page.locator('.dd-work').evaluate('e=>getComputedStyle(e).getPropertyValue("--dd-bg").trim()') == '#111d1c'
    page.reload(wait_until='domcontentloaded')
    assert page.locator('#inventory-theme').input_value() == 'dark'
    shot('dashboard-v2-mobile-dark')
    page.locator('#inventory-theme').select_option('light')
    assert page.locator('.dd-work').evaluate('e=>getComputedStyle(e).getPropertyValue("--dd-bg").trim()') == '#f3f6f5'
    shot('dashboard-v2-mobile')
    widths = page.locator('.dd-work').evaluate("""el => {
        const box = el.getBoundingClientRect(), list = [...el.querySelectorAll('*')];
        return {inner: innerWidth, client: el.clientWidth, scroll: el.scrollWidth,
                children: list.map(n => {const r = n.getBoundingClientRect();
                    return {tag:n.tagName, cls:n.getAttribute('class'), width:Math.round(r.width), right:Math.round(r.right),
                    outside: r.right > box.right + 1 && !n.closest('.dd-table')};
                }).filter(n=>n.outside).slice(0,12)};
    }""")
    assert widths['scroll'] <= widths['client'] + 1, widths
    print('PASS Dashboard v2 periods, chart values and 390px containment')
    # All receipts here are fixture-generated in isolated LocalDB.
    payment_id, order_id, old_paid, bill_paid, order_balance, customer_id, customer_balance = query(
        "SELECT TOP 1 p.Id,p.SOId,p.PaymentAmount,s.BillPaid,s.Balance,s.CustomerId,c.Balance "
        "FROM Payment p JOIN SO s ON s.Id=p.SOId JOIN Customer c ON c.Id=s.CustomerId "
        "WHERE p.PaymentAmount>0 ORDER BY p.Id"
    )[0]
    visit('/Payments/Details/'+str(payment_id))
    visit('/Payments/Edit/'+str(payment_id))
    fill('PaymentAmount',str(old_paid+1))
    with page.expect_navigation(timeout=30000) as edited:
        page.get_by_role('button',name='Update',exact=True).click()
    assert edited.value.ok and query('SELECT PaymentAmount FROM Payment WHERE Id='+str(payment_id)) == [(old_paid+1,)]
    assert query('SELECT Balance FROM Customer WHERE Id='+str(customer_id)) == [(customer_balance-1,)]
    # A receipt Edit may rebase the invoice to its current customer balance.
    # Compare Delete with the actual post-edit ledger, not a prior historical snapshot.
    sale_sql="SELECT BillPaid,Balance FROM SO WHERE Id='"+order_id.replace("'","''")+"'"
    edited_paid,edited_balance=query(sale_sql)[0]
    assert edited_paid == bill_paid+1
    print('PASS payment edit and customer balance',flush=True)
    visit('/Payments/Delete/'+str(payment_id))
    with page.expect_navigation(timeout=30000) as deleted:
        page.get_by_role('button',name='Delete',exact=True).click()
    assert deleted.value.ok and not query('SELECT Id FROM Payment WHERE Id='+str(payment_id))
    remaining=query('SELECT Balance FROM Customer WHERE Id='+str(customer_id))
    assert remaining == [(customer_balance+old_paid,)], ('Payment delete did not restore customer balance',remaining)
    sale_after=query(sale_sql)
    assert sale_after == [(edited_paid-old_paid-1,edited_balance+old_paid+1)], ('Payment delete did not reverse the signed receipt on the sale',sale_after)
    print('PASS payment delete and reversal',flush=True)
    browser.close()
