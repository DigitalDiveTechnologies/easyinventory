import re, sys, time
from playwright.sync_api import sync_playwright

base = 'http://localhost:48744'
routes = ["/Home/Index","/Dashboard/Index","/SOSR/Create?IsReturn=false","/SOSR/Create?IsReturn=true","/SOSR/Index","/POPR/Create?IsReturn=false","/POPR/Create?IsReturn=true","/POPR/Index","/Products/Create","/Products/Index","/StockTransections/Summary","/Customers/Create","/Customers/Index","/Suppliers/Create","/Suppliers/Index","/MyBusinessInfoes/Edit/1","/Employees/Edit/0","/Locations/Index","/Employees/Index","/Departments/Index","/Payments/Index","/SOSR/ProductWiseSale?productId=1","/SOSR/CustomerWiseSale?custId=1","/POPR/PerMonthPurchase?productId=1","/SOSR/PerMonthSale?productId=1"]
with sync_playwright() as api:
    browser = api.chromium.launch(channel='chrome')
    page = browser.new_page()
    page.route('**/*', lambda r: r.continue_() if r.request.url.startswith(base+'/') else r.abort())
    page.set_default_timeout(4000)
    def capture(name):
        for width in (1440,390):
            page.set_viewport_size(dict(width=width,height=900))
            page.wait_for_timeout(350)
            print(name,width,page.evaluate('document.documentElement.scrollWidth'))
            page.screenshot(path=f'qa-screenshots/{name}-{width}.png',full_page=True)
        page.set_viewport_size(dict(width=1440,height=900))
    time.sleep(3)
    response = page.goto(base+'/',timeout=90000)
    print(response.status,page.url,page.title())
    capture('login')
    page.click('.login-submit button')
    assert page.locator('[role=alert]').is_visible()
    page.fill('#Login',sys.argv[1])
    page.fill('#Password',sys.argv[2])
    page.click('.login-submit button',timeout=60000)
    print('signed in',page.url,page.title())
    errors = []
    for route in routes:
        try:
            res = page.goto(base+route,timeout=30000)
            print(route,res.status,page.title())
            assert res.ok and page.locator('body.inventory-ui').count()
            capture(re.sub(r'\W','-',route[1:]))
            if 'IsReturn' in route:
                rows = page.locator('#selectedProducts tbody tr')
                n = rows.count()
                page.click('#addNewRow')
                assert rows.count() == n+1
                page.locator('#selectedProducts button.delete').last.click()
                assert rows.count() == n
                print('Line controls passed',route)
        except Exception as e:
            errors.append(route)
            print(type(e).__name__,str(e)[:180])
    browser.close()
    if errors:
        sys.exit('Review: '+str(errors))
