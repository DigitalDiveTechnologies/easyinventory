"""Functional controls against the same disposable Admin fixture, never a live host."""
from pathlib import Path
import json
import secrets
from playwright.sync_api import expect

def check_controls(page, base, login, password):
    evidence = []
    assert base == 'http://localhost:48744'

    def visit(path):
        response = page.goto(base + path, wait_until='domcontentloaded', timeout=30000)
        assert response and response.ok, (path, response.status if response else None, page.title())

    def submit(label):
        with page.expect_navigation(timeout=20000) as nav:
            page.get_by_role('button', name=label, exact=True).first.click()
        assert nav.value and nav.value.ok, (nav.value.status if nav.value else None, page.title())

    def record(name, fn):
        try:
            fn()
            evidence.append({'test': name, 'status': 'passed'})
            print('PASS control', name, flush=True)
        except Exception as e:
            evidence.append({'test': name, 'status': 'failed', 'detail': str(e).splitlines()[0][:250]})
            print('FAIL control', name, str(e).splitlines()[0][:250], flush=True)
            page.screenshot(path='qa-screenshots/control-failed-'+str(len(evidence))+'.png',full_page=True)

    def master(module, fixed_id=None):
        name='AV-QA '+module
        visit('/'+module+'/Create')
        if fixed_id is not None:
            page.locator('#Id').fill(str(fixed_id))
        id=page.locator('#Id').input_value()
        page.locator('#Name').fill(name)
        if page.locator('#Address').count():
            page.locator('#Address').fill('Disposable address only')
        if page.locator('#Remarks').count():
            page.locator('#Remarks').fill('Disposable record only')
        submit('Create')
        visit('/'+module+'/Details/'+id)
        expect(page.get_by_text(name, exact=True).first).to_be_visible()
        visit('/'+module+'/Edit/'+id)
        page.locator('#Name').fill(name+' edited')
        submit('Update')
        visit('/'+module+'/Details/'+id)
        expect(page.get_by_text(name+' edited', exact=True).first).to_be_visible()
        if fixed_id is not None:
            visit('/'+module+'/Delete/'+id)
            expect(page.get_by_text(name+' edited',exact=True).first).to_be_visible()
            submit('Delete')
            result=page.request.get(base+'/'+module+'/Details/'+id,max_redirects=0)
            assert result.status == 404, (module, result.status)

    def product():
        visit('/Products/Create')
        id=page.locator('#Id').input_value()
        page.locator('#Name').fill('AV-QA Box')
        page.locator('#supplier').press_sequentially('Oak',delay=60)
        page.locator('.ui-autocomplete:visible .ui-menu-item').first.click()
        page.locator('#PurchasePrice').fill('12.50')
        page.locator('#SalePrice').fill('18')
        page.locator('#perPack').fill('2')
        page.locator('#Saleable').check()
        submit('Create')
        visit('/Products/Edit/'+id)
        expect(page.locator('#Name')).to_have_value('AV-QA Box')
        page.locator('#Name').fill('AV-QA Box updated')
        page.locator('#SalePrice').fill('19')
        submit('Update')
        visit('/Products/Edit/'+id)
        expect(page.locator('#Name')).to_have_value('AV-QA Box updated')
        assert float(page.locator('#SalePrice').input_value())==19

    def business():
        visit('/MyBusinessInfoes/Edit/1')
        page.locator('#BizName').fill('AV-QA Business')
        submit('Update')
        visit('/MyBusinessInfoes/Edit/1')
        expect(page.locator('#BizName')).to_have_value('AV-QA Business')

    def search(route, endpoint):
        visit(route)
        expect(page.locator('#btnSearch')).to_be_enabled()
        result = page.locator('#NewData').first
        result.evaluate("""el => {
            let probe = document.createElement('span');
            probe.id='qa-report-refresh-probe';
            el.appendChild(probe);
        }""")
        with page.expect_response(lambda r: endpoint in r.url,timeout=12000) as res:
            page.locator('#btnSearch').click()
        assert res.value.ok, (endpoint,res.value.status)
        expect(page.locator('#qa-report-refresh-probe')).to_have_count(0)
        expect(result.locator('table').first).to_be_visible()

    def menu():
        visit('/Home/Index')
        toggle=page.locator('#menuToggle')
        classes=page.locator('body').get_attribute('class')
        toggle.click()
        page.wait_for_function("(original) => document.body.className !== original",arg=classes,timeout=3000)
        toggle.click()
        page.wait_for_function("(original) => document.body.className === original",arg=classes,timeout=3000)

    record('Desktop sidebar collapse and expand',menu)
    for module,ident in [('Departments',9101),('Locations',9102),('Customers',None),('Suppliers',None)]:
        record(module+' create/edit'+('/delete' if ident else ''),lambda m=module,i=ident:master(m,i))
    record('Products create and edit',product)
    record('Business settings saves and reloads',business)
    for route,endpoint in [
        ('/SOSR/Index','/SOSR/SearchData'),('/POPR/Index','/POPR/SearchData'),
        ('/SOSR/ProductWiseSale?productId=1','/SOSR/FilterProductWiseSale'),
        ('/SOSR/CustomerWiseSale?custId=1','/SOSR/FilterCustomerWiseSale'),
        ('/StockTransections/Summary','/StockTransections/FilterIndex')
    ]:
        record('Report filter '+route,lambda a=route,b=endpoint:search(a,b))

    def account():
        visit('/Employees/Edit/0')
        page.locator('#OldPassword').fill('invalid-disposable-password')
        page.locator('#Password1').fill('Temp-'+secrets.token_hex(12))
        page.locator('#Password2').fill('Temp-'+secrets.token_hex(12))
        submit('Save')
        expect(page.locator('#OldPassword')).to_be_visible()
        with page.expect_navigation(wait_until='load',timeout=30000) as signout:
            page.get_by_role('button',name='Sign out',exact=True).first.click()
        assert signout.value.ok and '/UserManagement/Login' in page.url
        page.locator('#Login').fill(login)
        page.locator('#Password').fill(password)
        with page.expect_navigation(wait_until='load',timeout=60000):
            page.locator('.login-submit button').press('Enter')
        assert page.locator('body.inventory-ui').count()==1

    record('Reject invalid password change, sign out, and log back in',account)
    Path('qa-screenshots/admin-controls.json').write_text(json.dumps(evidence,indent=2),encoding='utf-8')
    return [row['test'] for row in evidence if row['status'] != 'passed']
