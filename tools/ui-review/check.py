import re, sys, time
from playwright.sync_api import sync_playwright

from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'inventory-licensing'))
from theme_review import theme_pair, check_reload
from admin_controls import check_controls

base = 'http://localhost:48744'
routes = ["/Home/Index","/Dashboard/Index","/SOSR/Create?IsReturn=false","/SOSR/Create?IsReturn=true","/SOSR/Index","/POPR/Create?IsReturn=false","/POPR/Create?IsReturn=true","/POPR/Index","/Products/Create","/Products/Index","/StockTransections/Summary","/Customers/Create","/Customers/Index","/Suppliers/Create","/Suppliers/Index","/MyBusinessInfoes/Edit/1","/Employees/Edit/0","/Locations/Index","/Departments/Index","/SOSR/ProductWiseSale?productId=1","/SOSR/CustomerWiseSale?custId=1","/POPR/PerMonthPurchase?productId=1","/SOSR/PerMonthSale?productId=1"]
routes.extend(['/Payments/Edit/1','/Payments/Details/1','/Payments/Delete/1'])
for module in ['Products','Customers','Suppliers','Departments','Locations']:
    for action in ['Edit/1','Details/1','Delete/1','Create']:
        # Scaffold files also exist for actions that are commented out.
        if action == 'Delete/1' and module not in ('Departments','Locations'):
            continue
        if module == 'Products' and action == 'Details/1':
            continue
        url = '/' + module + '/' + action
        if url not in routes:
            routes.append(url)

with sync_playwright() as api:
    browser = api.chromium.launch(channel='chrome')
    page = browser.new_page()
    page.route('**/*', lambda r: r.continue_() if r.request.url.startswith(base+'/') else r.abort())
    page.set_default_timeout(4000)
    def capture(name):
        theme_pair(page, name)
    time.sleep(3)
    response = page.goto(base+'/',timeout=90000)
    print(response.status,page.url,page.title())
    check_reload(page)
    capture('login')
    assert page.get_by_role('main', name='Sign in').count() == 1
    assert page.get_by_label('Username', exact=True).get_attribute('id') == 'Login'
    assert page.get_by_label('Password', exact=True).get_attribute('autocomplete') == 'current-password'
    assert page.locator('.login-form input[name=__RequestVerificationToken]').count() == 1
    for width in (320, 390, 1440):
        page.set_viewport_size(dict(width=width, height=900))
        for theme in ('light', 'dark'):
            page.locator('#inventory-theme').select_option(theme)
            assert page.locator('html').get_attribute('data-theme') == theme
            assert page.locator('body').evaluate('b => b.scrollWidth <= innerWidth + 1')
            assert page.locator('.login-submit button').is_visible()
    page.set_viewport_size(dict(width=1440, height=900))
    print('Sign-in form controls and both themes fit at 320, 390 and 1440 px')
    with page.expect_navigation(wait_until='load',timeout=30000):
        page.locator('.login-submit button').press('Enter')
    print('Empty submission',page.title())
    page.locator('[role=alert]').wait_for(state='visible',timeout=10000)
    page.fill('#Login',sys.argv[1])
    page.fill('#Password',sys.argv[2])
    with page.expect_navigation(wait_until='load',timeout=60000):
        page.locator('.login-submit button').press('Enter')
    print('signed in',page.url,page.title())
    errors = []
    linked = {}
    for route in routes:
        try:
            res = page.goto(base+route,timeout=30000)
            print(route,res.status,page.title())
            assert page.locator('html').get_attribute('data-theme') == 'dark'
            if 'PrintSO3' in route:
                assert res.ok and page.locator('.print-controls').count()
                capture(linked[route])
                page.emulate_media(media='print')
                assert not page.locator('.print-controls').is_visible()
                assert not page.locator('#inventory-theme').is_visible()
                assert page.locator('body').evaluate('b=>getComputedStyle(b).backgroundColor') == 'rgb(255, 255, 255)'
                page.emulate_media(media='screen')
                continue
            if route in ['/SOSR/Index','/POPR/Index']:
                for action in ['PrintSO3','Edit']:
                    links = page.locator('a[href*="/'+action+'/"]')
                    for i, link in enumerate(links.all()):
                        url = link.get_attribute('href')
                        if url.startswith(route[:6]) and url not in routes:
                            linked[url] = route[1:5]+'-'+action+str(i)
                            routes.append(url)
                            if url.startswith('/SOSR/PrintSO3/'):
                                payment = '/Payments/Create?custName=River&orderNo=1&id='+url.split('/')[-1]
                                linked[payment] = 'Payments-Create'
                                routes.append(payment)
            assert res.ok and page.locator('body.inventory-ui').count()
            capture(linked.get(route,re.sub(r'\W','-',route[1:])))
            if route == '/MyBusinessInfoes/Edit/1':
                assert page.get_by_label('Business name', exact=True).get_attribute('id') == 'BizName'
                assert page.get_by_label('Business address', exact=True).get_attribute('id') == 'BizAddress'
                for width in (320, 390, 1440):
                    page.set_viewport_size(dict(width=width, height=900))
                    assert page.locator('#BizName').evaluate(
                        'e => e.getBoundingClientRect().left >= 0 && e.getBoundingClientRect().right <= innerWidth + 1')
                page.set_viewport_size(dict(width=1440, height=900))
                print('Business Info labels and responsive controls passed')
            if route == '/Customers/Edit/1':
                page.fill('#Name','River Books QA')
                page.click('input[type=submit][value=Update]', timeout=15000)
                page.goto(base+route)
                assert page.input_value('#Name') == 'River Books QA'
                print('Customer edit round trip passed')
            if 'IsReturn' in route:
                page.set_viewport_size(dict(width=390,height=900))
                assert page.locator('#grandTotal').evaluate('t => t.scrollWidth <= t.clientWidth + 2')
                page.set_viewport_size(dict(width=1440,height=900))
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
    for module in ['SOSR','POPR']:
        for action in ['Edit','PrintSO3']:
            if not any(url.startswith('/'+module+'/'+action+'/') for url in linked):
                errors.append(module+' missing '+action+' link')
    errors.extend(check_controls(page,base,sys.argv[1],sys.argv[2]))
    browser.close()
    if errors:
        sys.exit('Review: '+str(errors))
