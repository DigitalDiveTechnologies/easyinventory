"""Run only in the browser's newly activated ABC fixture. No archived data is used."""
from urllib.parse import urlencode
from playwright.sync_api import TimeoutError

def exercise_business(page,base,db,out):
    assert base=="https://127.0.0.1:49391"
    assert db.execute("SELECT TenantId FROM InventoryEnrollment").fetchval()=="abc"
    def query(sql):
        return [tuple(row) for row in db.cursor().execute(sql)]
    page.set_default_timeout(10000)
    page.on("dialog",lambda d:d.accept())
    def shot(name):
        page.screenshot(path=str(out.with_name("abc-"+name+".png")),full_page=True)
    submit=None
    def visit(route):
        result=page.goto(base+route,timeout=30000)
        assert result.ok,(route,page.title())
    def choose(field, value):
        page.wait_for_function("s=>window.jQuery && !!jQuery(s).mcautocomplete('instance')",arg=field)
        entry=page.locator(field)
        entry.click()
        entry.fill(value)
        menu=page.locator('.ui-autocomplete:visible .ui-menu-item').filter(has_text=value).first
        # jQuery UI may dismiss the menu on a delayed focus transition.
        try:
            menu.wait_for(timeout=2200)
        except TimeoutError:
            entry.press("End")
            entry.press("Backspace")
            entry.press_sequentially(value[-1])
        menu.click()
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
        nonlocal submit
        prefix='SOSR' if sale else 'POPR'
        submit=page.locator('#CreateSO' if sale else '#CreatePO')
        visit('/'+prefix+'/Create?IsReturn='+str(returned).lower())
        choose('#customer' if sale else '#supplier','River' if sale else 'Supplier QA')
        assert page.evaluate("window.products.some(p=>p[1]=='DEMO Widget')"), "Product not in order catalog"
        if sale and not returned:
            page.fill('#posSearch','ABC-QA-1')
            page.press('#posSearch','Enter')
            assert page.input_value('#idn0')=='1'
            fill('quantity0',qty)
        else:
            line(0,qty)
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
        page.evaluate('window.print=()=>{window.requestedPrint=true}')
        page.locator(".print-controls").click()
        assert page.evaluate("window.requestedPrint") and "DEMO Widget" in page.locator("body").inner_text()
        page.emulate_media(media="print")
        assert not page.locator(".print-controls").is_visible()
        assert page.pdf(format="A4").startswith(b"%PDF")
        shot(table+("-return" if returned else "-invoice"))
        page.emulate_media(media="screen")
        print('PASS saved',table,returned,'stock',stock,'balance',balance,'paid',paid)


    def write(route,values):
        visit(route)
        values["__RequestVerificationToken"]=page.locator('form input[name=__RequestVerificationToken]').last.input_value()
        response=page.request.post(base+route,data=urlencode(values),headers={"Content-Type":"application/x-www-form-urlencoded"},max_redirects=0)
        assert response.status==302,(route,response.status)
    for area,name in (("Customers","River"),("Suppliers","Supplier QA")):
        for action,address in (("Create","New"),("Edit/1","Updated")):
            write("/"+area+"/"+action,dict(Id=1,Name=name,Address=address,Balance=0))
            visit("/"+area+"/Details/1")
            assert query("SELECT Name,Address FROM "+area[:-1])==[(name,address)]
        visit("/"+area+"/Index")
    product=dict(Id=1,Name="DEMO Widget",SupplierId=1,PurchasePrice=10,SalePrice=15,
                 Stock=5,PerPack=1,Saleable="true",BarCode="ABC-QA-1",LocationId=1,ReOrder=1)
    write("/Products/Create",product.copy())
    write("/Products/Edit/1",dict(product,Remarks="Verified"))
    visit("/Products/Details/1")
    assert query("SELECT Stock,Remarks,Name,Saleable FROM Product")==[(5,"Verified","DEMO Widget",True)]
    # No Delete action exists for these master records. Direct calls must not remove them.
    for area in ("Customers","Suppliers","Products"):
        assert page.request.post(base+"/"+area+"/Delete/1").status in (403,404,405)
    print("Fresh ABC PASS: customer, supplier, product create/read/edit and unsupported deletes denied",flush=True)

    order(True,qty=2)
    fill('discount',5)
    fill('paid',10)
    post(True,3,15,10)
    visit('/SOSR/Index')
    token = page.locator('a[href*="/SOSR/PrintSO3/"]').first.get_attribute('href').split('/')[-1]
    visit('/Payments/Create?custName=River&orderNo=1&id='+token)
    fill('PaymentAmount',5)
    with page.expect_navigation(timeout=30000) as payment:
        page.locator('input[value="Add Payment"]').click()
    assert payment.value.ok and query('SELECT Balance FROM Customer WHERE Id=1') == [(10,)]

    order(False,qty=3)
    fill('discount',5)
    fill('paid',10)
    post(False,6,15,10)
    order(True,True,1)
    post(True,7,0,-5,True)
    order(False,True,1)
    fill('paid',0)
    post(False,6,5,0,True)
    order(False,True,2)
    fill('paid',-10)
    post(False,4,-5,-10,True)
    order(True,True,1)
    fill('paid',-10)
    post(True,5,-5,-10,True)
    assert query('SELECT count(*) FROM SOD')==[(3,)]
    assert query('SELECT count(*) FROM POD')==[(3,)]

    for table,price in (("SO",15),("PO",10)):
        ids=query("SELECT Id FROM "+table+" ORDER BY "+table+"Serial")
        assert len(ids)==3
        for index,(order_id,) in enumerate(ids):
            result=db.execute("EXEC dbo.sp"+table+"Report ?",order_id)
            rows=result.fetchall()
            result.close()
            assert len(rows)==1
            record=rows[0]
            assert record.Id==order_id and record.ProductName=="DEMO Widget" and record.BizName=="ABC"
            assert record.SaleType==("R" if index else "O")
            assert record.ItemTotal==price*record.Quantity
    print("Fresh ABC PASS: both recovered reports by ID, labels and totals",flush=True)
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

    shot('stock')
    page.emulate_media(media='screen')
    visit('/Dashboard?days=30')
    assert page.locator("svg polyline.dd-series").count()==2
    shot('dashboard')
    visit('/Home/Index')
    print("Fresh ABC PASS: sales, purchases, both returns, PDF invoices, stock, dashboard, summary",flush=True)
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
