from pathlib import Path
import sys
from playwright.sync_api import sync_playwright, Error
from theme_review import theme_pair, check_reload

def capture(mode, name, password, out):
    with sync_playwright() as p:
        browser=p.chromium.launch(channel="msedge", headless=True)
        context=browser.new_context(viewport={"width":1440,"height":990},ignore_https_errors=(mode in ("owner","managed")))
        page=context.new_page()
        base="https://127.0.0.1:49391" if mode in ("owner","managed") else "http://localhost:48744"
        path="/SubscriptionAdmin/Login" if mode in ("owner","managed") else "/UserManagement/Login"
        last_error=''
        for _ in range(15):
            try:
                response=page.goto(base+path,wait_until="domcontentloaded",timeout=5000)
                break
            except Error as e:
                last_error=str(e).splitlines()[0]
                page.wait_for_timeout(750)
        else:
            raise RuntimeError('Local QA web app not ready: '+ last_error)
        if mode=="deny":
            assert response.status==403
            assert "check or renew your subscription" in page.locator("body").inner_text()
            page.screenshot(path=out)
            return
        assert response.status==200, (response.status, page.title(), page.locator('body').inner_text()[:280])
        if mode in ("owner", "managed"):
            check_reload(page)
            theme_pair(page, mode+"-login-full-ui")
        if mode=="managed":
            owner_token=page.locator('input[name=__RequestVerificationToken]').first.input_value()
        user_field="username" if mode in ("owner","managed") else "Login"
        pass_field="password" if mode in ("owner","managed") else "Password"
        if mode=="managed" and page.locator("#otp").count():
            import os, time, base64, hmac
            raw=hmac.digest(base64.b64decode(os.environ["QA_FACTOR"]),int(time.time()//30).to_bytes(8,"big"),"sha1")
            start=raw[-1]&15
            code=str((int.from_bytes(raw[start:start+4],"big")&2147483647)%1000000).zfill(6)
            def failed_login(candidate):
                p=browser.new_context(ignore_https_errors=True).new_page()
                p.goto(base+path)
                response=p.request.post(base+path,form={"username":name,"password":password,"otp":candidate,
                    "__RequestVerificationToken":p.locator('input[name=__RequestVerificationToken]').first.input_value()})
                assert "Sign-in failed" in response.text()
                p.context.close()
            failed_login("invalid")
            page.fill("#otp",code)
        page.locator(f'input[name="{user_field}"]').fill(name)
        page.locator(f'input[name="{pass_field}"]').fill(password)
        with page.expect_navigation(wait_until="load",timeout=30000):
            page.locator('button[type="submit"], input[type="submit"]').first.click()
        if mode=="managed":
            import os
            if os.environ.get("QA_INVALID")=="provision":
                from provision_test import exercise
                exercise(browser,page,base,Path(out))
                return
            if os.environ.get("QA_INVALID")=="binding":
                for n in (1,2):
                    p=browser.new_context(ignore_https_errors=True).new_page()
                    p.goto(base+"/UserManagement/Login")
                    p.fill("#Login",f"qa-admin-0{n}")
                    p.fill("#Password",os.environ["QA_B"])
                    with p.expect_navigation():
                        p.locator('button[type=submit],input[type=submit]').first.click()
                    assert "Login" in p.url and p.request.get(base+"/UserManagement/Workspace").status==403
                print("Enrollment PASS: copied verifier and changed employee rights denied")
                return
            if os.environ.get("QA_INVALID")=="expired":
                assert "Expired · read-only" in page.locator("#qa-license-02").inner_text()
                p=browser.new_context(ignore_https_errors=True).new_page()
                p.goto(base+"/UserManagement/Login")
                p.fill("#Login","qa-admin-02")
                p.fill("#Password",os.environ["QA_B"])
                with p.expect_navigation():
                    p.locator('button[type=submit],input[type=submit]').first.click()
                assert "Workspace" in p.url
                assert p.request.get(base+"/POPR/Index").status==200
                assert p.request.get(base+"/POPR/Create").status==403
                assert p.request.get(base+"/SOSR/Index").status==403
                assert p.request.get(base+"/InventoryMobile/Session").status==200
                for path in ("/POPR/Create","/Customers/Create","/POPR/Index","/InventoryMobile/Session","/InventoryMobile/Stock"):
                    assert p.request.post(base+path).status in (403,404,405)
                p.screenshot(path=str(Path(out).with_name("expired-workspace.png")),full_page=True)
                print("Read-only workspace, licensed read, denied web and mobile mutations PASS")
                return
            if os.environ.get("QA_INVALID"):
                assert "License status unavailable" in page.locator("body").inner_text()
                if os.environ["QA_INVALID"] in ("existing","unprepared"):
                    token="__RequestVerificationToken"
                    rejected=page.request.post(base+"/SubscriptionAdmin/Manage",form={
                        token:owner_token,"operation":"CreateAdmin","revision":"0","customer":"qa-license-01",
                        "admin":"qa-admin-01","generation":"0","business":"QA","contact":"qa@example.invalid","grace":"7","unit":"months","amount":"1","grant":"sales.View"},max_redirects=0)
                    assert rejected.status==503,rejected.status
                print("Fail-closed directory check PASS:",os.environ["QA_INVALID"])
                return
            failed_login(code)
            print("Owner authenticator rejection and replay PASS")
            managed_test(browser,page,base,Path(out))
            return
        if mode in ("owner","managed"):
            assert page.get_by_role("heading",name="Customer subscriptions").is_visible()
            import os
            form=page.locator('form[action$="/Record"]')
            assert form.locator('input[type=file]').is_visible()
            assert "Managed onboarding" in page.locator('[role=note]').inner_text()
            assert form.locator('[name=operation] option').all_text_contents()==["Add customer","Renew customer"]
            assert form.locator('[name=months] option').all_text_contents()==["1","2","3","6","12"]
            record=base+"/SubscriptionAdmin/Record"
            fields={"operation":"add","customer":"qa-license-01","months":"1"}
            assert page.request.post(record,form=fields,max_redirects=0).status>=400
            guest=browser.new_context(ignore_https_errors=True).new_page()
            guest.goto(base+path)
            token="__RequestVerificationToken"
            denied=guest.request.post(record,form={**fields,token:guest.locator('input[name='+token+']').first.input_value()})
            assert denied.url.endswith(path)
            fields[token]=form.locator('input[name='+token+']').input_value()
            missing=page.request.post(record,form=fields)
            assert missing.status==200 and "Choose a signed file" in missing.text()
            for operation in ("add","renew"):
                form.locator('[name=operation]').select_option(operation)
                form.locator('[name=customer]').fill(fields["customer"])
                form.locator('[name=license]').set_input_files({"name":"invalid.txt","mimeType":"text/plain","buffer":b"invalid"})
                with page.expect_navigation():
                    form.locator('button').click()
                assert page.locator('[role=status]').is_visible()
                assert page.locator('.cards strong').all_inner_texts()==["0"]*4
                assert "No verified customer" in page.locator('body').inner_text()
            assert not list((Path(os.environ["QA_CONFIG"]).parent/"InventorySubscriptions").glob("*.txt"))
            print("Legacy form, authorization, CSRF and rejected Add/Renew uploads PASS")
        else:
            assert "/UserManagement/Login" not in page.url
            assert "Summary" in page.title(), (page.title(),page.locator("body").inner_text()[:220])
            assert page.locator("body").get_by_text("Summary",exact=True).count()>0
        page.screenshot(path=out,full_page=True,animations="disabled")

        if mode in ("owner","managed"):
            import base64, hashlib, json, secrets
            config=Path(os.environ["QA_CONFIG"])
            data=json.loads(config.read_text(encoding="utf-8-sig"))
            salt=secrets.token_bytes(32)
            new_password=secrets.token_hex(16)
            data.update(Username="qa.successor",Salt=base64.b64encode(salt).decode(),
                        PasswordHash=base64.b64encode(hashlib.pbkdf2_hmac(
                            "sha256",new_password.encode(),salt,600000)).decode())
            config.write_text(json.dumps(data),encoding="utf-8")
            page.goto(base+"/SubscriptionAdmin/Index")
            assert page.url.endswith("/SubscriptionAdmin/Login")
            for user,secret in [(name,password),("qa.successor",new_password)]:
                page.fill("#username",user)
                page.fill("#password",secret)
                with page.expect_navigation():
                    page.get_by_text("Sign in",exact=True).click()
                if user==name:
                    assert page.locator(".error").is_visible()
                else:
                    assert page.locator(".card.primary strong").inner_text()=="0"
            print("Legacy registry and owner handover passed")

def managed_test(browser, page, base, out):
    import os, calendar, datetime as dt
    def check(p):
        if p.locator("h1").first.inner_text() != "Managed licenses":
            raise AssertionError(p.title()[:150])
    check(page)
    theme_pair(page, "managed-owner-full-ui")
    def section(n):
        return page.locator(f"#qa-license-0{n}")
    def submit(n,operation):
        button=section(n).locator(f'button[value="{operation}"]')
        button.scroll_into_view_if_needed()
        assert button.evaluate("b=>b.form.checkValidity()"),operation
        with page.expect_navigation():
            button.press("Enter")
        check(page)
        message=page.locator('[role=status]').inner_text()
        assert "recorded" in message,message
    def template(name, changes):
        box=page.locator(f'.package[data-name="{name}"]')
        box.locator("summary").click()
        for grant,checked in changes.items():
            box.locator(f'input[value="{grant}"]').set_checked(checked)
        with page.expect_navigation():
            box.locator("button").click()
        check(page)
        assert "template saved" in page.locator('[role=status]').inner_text()
    def edit(n,changes,op="Permissions",snapshot=None):
        box=section(n)
        box.locator(".editor summary").click()
        if snapshot:
            box.locator(".picker").select_option(snapshot)
            assert box.locator("[name=snapshot]").input_value()==snapshot
        for grant,checked in changes.items():
            box.locator(f'input[value="{grant}"]').set_checked(checked)
        if op=="Issue":
            assert f"qa-admin-0{n}" in box.inner_text()
            op="CreateAdmin"
            if n==1:
                page.screenshot(path=str(out.with_name("onboarding.png")),full_page=True)
            assert box.locator('input[type=password]').count()==0
            box.locator('[name=business]').fill(f"QA Business {n}")
            box.locator('[name=contact]').fill(f"admin{n}@example.invalid")
        if n==2 and op=="CreateAdmin":
            assert "3 selected" in box.locator("output").inner_text()
            page.screenshot(path=str(out.with_name("owner-selection.png")),full_page=True)
        if op!="CreateAdmin":
            submit(n,op)
            return
        invite=box.locator('button[value=CreateAdmin]')
        invite.scroll_into_view_if_needed()
        assert invite.evaluate("b=>b.form.checkValidity()"),box.locator('input:invalid').evaluate_all("els=>els.map(el=>el.name)")
        with page.expect_navigation():
            invite.press("Enter")
        assert page.locator('#private-link').count()==1,page.title()[:100]
        address=page.locator('#private-link').get_attribute('href')
        page.get_by_text("Return to customers").click()
        assert "Pending setup" in section(n).inner_text()
        setup=browser.new_context(ignore_https_errors=True).new_page()
        # Navigate without putting a bearer fragment in Playwright call logs.
        setup.goto(base+"/SubscriptionAdmin/Login")
        with setup.expect_navigation():
            setup.evaluate("url=>{location.href=url}",address)
        assert "#" not in setup.url
        secret=os.environ["QA_A" if n==1 else "QA_B"]
        fields={"password":secret,"confirmation":secret}
        for key in ("tenant","token","__RequestVerificationToken"):
            fields[key]=setup.locator(f'input[name="{key}"]').input_value()
        def attempt(**patch):
            return setup.request.post(base+"/SubscriptionAdmin/Setup",form=dict(fields,**patch),max_redirects=0).status
        assert attempt(__RequestVerificationToken="")>=400
        assert attempt(tenant="qa-license-02" if n==1 else "qa-license-01")>=400
        assert attempt(confirmation="bad")==400
        if n==1:
            assert attempt()==503  # one-shot rollback after Employee insert
        setup.fill('[name=password]',secret)
        setup.fill('[name=confirmation]',secret)
        with setup.expect_navigation():
            setup.locator("button").click()
        assert setup.url.endswith("/UserManagement/Login"),setup.title()[:100]
        assert attempt()==400
        setup.context.close()
        page.reload()
        assert "Active" in section(n).inner_text()
    # A disposable SQL trigger expires only the first invitation.
    endpoint=base+"/SubscriptionAdmin/Manage"
    payload={"customer":"qa-license-01","revision":"0","operation":"CreateAdmin",
             "admin":"qa-admin-01","generation":"0","business":"QA","contact":"qa@example.invalid","grace":"7","unit":"months","amount":"1","grant":"sales.View"}
    assert page.request.post(endpoint,form=payload).status>=400
    payload["__RequestVerificationToken"]=page.locator('input[name=__RequestVerificationToken]').first.input_value()
    for invalid in [{"grant":"sales.All"},{"grant":"sales.Add"},{"admin":"qa-admin-02"},
                    {"grace":"31"},{"contact":"invalid"},{"amount":"-1"},{"newPassword":"invalid"},{"revision":"1"},{"operation":"Issue"}]:
        r=page.request.post(endpoint,form=dict(payload,**invalid))
        assert r.status in (400,409) or (r.status==200 and r.text().count(">Unissued</span>")==2)
    sent=page.request.post(endpoint,form=payload)
    assert sent.status==200,(sent.status,sent.text().partition("<title>")[2].partition("</title>")[0][:120])
    import re
    expired=re.search(r'#qa-license-01[.]([A-Za-z0-9_-]{44})',sent.text())
    assert expired is not None
    assert page.request.post(endpoint,form=payload).status==503
    old={"tenant":"qa-license-01","token":expired.group(1),"password":os.environ["QA_A"],
         "confirmation":os.environ["QA_A"],"__RequestVerificationToken":payload["__RequestVerificationToken"]}
    assert page.request.post(base+"/SubscriptionAdmin/Setup",form=old,max_redirects=0).status>=400
    page.reload()
    with page.expect_navigation():
        section(1).locator('button[value=Revoke]').click()
    assert page.request.post(base+"/SubscriptionAdmin/Setup",form=old,max_redirects=0).status>=400
    assert page.locator(".license .status").all_inner_texts()==["Unissued","Unissued"]
    assert page.request.post(endpoint,form=payload).status==503  # stale invitation after revocation
    edit(1,{"sales.View":True},"Issue")
    page.fill("#find","Business 1")
    assert section(1).is_visible() and not section(2).is_visible()
    page.fill("#find","")
    print("Pending duplicate, expired link, revocation, claim, replay, tenant binding and search PASS")
    duplicate=page.request.post(endpoint,form=payload)
    assert duplicate.status==200 and "Changed elsewhere" in duplicate.text()
    now=dt.datetime.now(dt.timezone.utc)
    month=now.month%12+1
    year=now.year+int(month==1)
    expected=now.replace(year=year,month=month,day=min(now.day,calendar.monthrange(year,month)[1]))
    assert abs(int(section(1).locator("time").get_attribute("data-expiry"))-expected.timestamp())<90
    print("Onboarding PASS: CSRF, reserved login, validation, transactional rollback, retry, duplicate and calendar month")
    template("Basic",{})
    template("Premium",{})
    template("Standard",{"sales.View":False,"sales.Add":False,"sales.Print":False,
                         "products.View":False,"products.Add":False,"stock.View":False,
                         "customers.View":False,"customers.Add":False,"suppliers.View":False,
                         "suppliers.Add":False,"purchases.Print":False})
    assert "Custom" in section(1).locator(".source").inner_text()
    edit(2,{"purchases.Print":True},"Issue","Standard:1")
    assert "Standard:1 · customer overrides" in section(2).locator(".source").inner_text()
    def login(n,secret):
        p=browser.new_context(ignore_https_errors=True,viewport={"width":1440,"height":990}).new_page()
        p.goto(base+"/UserManagement/Login")
        p.fill("#Login",f"qa-admin-0{n}")
        p.fill("#Password",secret)
        with p.expect_navigation():
            p.locator('button[type=submit],input[type=submit]').first.click()
        return p
    failed=login(1,os.environ["QA_B"])
    assert "Login" in failed.url
    assert failed.request.get(base+"/UserManagement/Workspace").status==403
    route_owner=page.request.get(base+"/SOSR/Index")
    assert route_owner.status==403,route_owner.status
    a,b=login(1,os.environ["QA_A"]),login(2,os.environ["QA_B"])
    def route(p,path,status=403,post=False):
        call=p.request.post if post else p.request.get
        r=call(base+path)
        assert r.status==status,(path,r.status,r.text().partition("<title>")[2][:120])
    for p,own,other in [(a,"SOSR","POPR"),(b,"POPR","SOSR")]:
        assert "Workspace" in p.url,(p.url,p.title())
        links=p.locator(".sidebar-menu a").evaluate_all("links=>links.map(a=>a.pathname)")
        assert any(x in ("/"+own,"/"+own+"/Index") for x in links),links
        assert all(x.split("/")[1]!=other for x in links),links
        p.screenshot(path=str(out.with_name(own+"-workspace.png")),full_page=True)
        route(p,f"/{other}/Index?customer=qa-license-02")
        route(p,f"/{other}/SearchData")
        route(p,f"/{other}/Create",post=True)
        route(p,"/SubscriptionAdmin/Index",200)
        assert "Owner portal sign-in" in p.request.get(base+"/SubscriptionAdmin/Index").text()
        link=p.locator(".sidebar-menu a").filter(has_text="Sales" if own=="SOSR" else "Purchases").first
        with p.expect_navigation() as nav:
            link.click()
        r=nav.value
        assert r.status==200,(r.status,p.title(),p.locator("body").inner_text()[:250])
        assert p.locator("#create"+own).count()==int(p==b)
        p.screenshot(path=str(out.with_name(own+"-managed.png")),full_page=True)
    route(a,"/SOSR/Create")
    route(a,"/SOSR/Create",post=True)
    route(a,"/SOSR/PrintSO3?id=1")
    route(a,"/SOSR/PrintSO2?id=1")
    route(b,"/POPR/PrintSO2?id=1")
    route(b,"/POPR/Create?IsReturn=false",200)
    route(b,"/POPR/Edit",post=True)
    route(b,"/POPR/PrintSO3",404)  # reaches action, missing order
    token=a.locator('input[name=__RequestVerificationToken]').first.input_value()
    employee_attempt=a.request.post(base+"/SubscriptionAdmin/Manage",form={
        "__RequestVerificationToken":token, "operation":"Block",
        "customer":"qa-license-01","revision":"1"})
    assert "Owner portal sign-in" in employee_attempt.text()
    payload["__RequestVerificationToken"]=token
    assert "Owner portal sign-in" in a.request.post(endpoint,form=payload).text()
    route(a,"/SOSR/Index",200)
    denied=a.request.post(base+"/SubscriptionAdmin/SavePackage",form={
        "__RequestVerificationToken":token, "package":"Basic","revision":"1","grant":"sales.View"})
    assert "Owner portal sign-in" in denied.text()
    before=[section(n).inner_text() for n in (1,2)]
    template("Standard",{"purchases.Edit":True})
    assert before==[section(n).inner_text() for n in (1,2)]
    route(b,"/POPR/Edit",post=True)
    stale=page.request.post(base+"/SubscriptionAdmin/Manage",form={
        "__RequestVerificationToken":page.locator('input[name=__RequestVerificationToken]').first.input_value(),
        "customer":"qa-license-02","revision":"1","operation":"Permissions",
        "grant":"sales.View","snapshot":"Standard:1"})
    assert "Template changed" in stale.text()
    route(b,"/SOSR/Index")
    original_end=section(2).locator("time").get_attribute("data-expiry")
    edit(2,{},"Permissions","Standard:2")
    assert section(2).locator("time").get_attribute("data-expiry")==original_end
    assert "Standard:2 · customer overrides" in section(2).locator(".source").inner_text()
    route(b,"/POPR/PrintSO3",404)
    route(a,"/POPR/Index")
    page.locator('.package[data-name="Standard"] summary').click()
    page.screenshot(path=str(out.with_name("package-history.png")),full_page=True)
    print("Packages PASS: editable suggestions, snapshot issue, override retained, no retroactive change, explicit reapply, employee denied")
    def expiry():
        return int(section(1).locator("time").get_attribute("data-expiry"))
    # Same route and same employee primary key in two concurrent sessions.
    # Only the second customer can create the canary.
    edit(1,{"customers.View":True})
    edit(2,{"customers.View":True,"customers.Add":True})
    def write_canary(p):
        token=p.locator('input[name=__RequestVerificationToken]').first.input_value()
        return p.request.post(base+"/Customers/Create",form={
            "__RequestVerificationToken":token,"Id":"53","Name":"QA-private-B",
            "Address":"Isolated","Balance":"0"})
    assert write_canary(a).status==403
    saved=write_canary(b)
    assert saved.status==200 and "QA-private-B" in saved.text(),saved.status
    other=a.request.get(base+"/Customers/Index?customer=qa-license-02")
    assert other.status==200 and "QA-private-B" not in other.text()
    edit(1,{"customers.View":False})
    edit(2,{"customers.Add":False,"customers.View":False})
    route(b,"/Customers/Index")
    print("Managed database PASS: permitted write visible only to tenant B, denied for tenant A")
    # Native API uses the same session and current policy, rather than a parallel identity.
    def mobile(p, path, status=200):
        r=p.request.get(base+"/InventoryMobile/"+path, max_redirects=0)
        assert r.status==status,(path,r.status)
        if status==200:
            assert "no-store" in r.headers.get("cache-control",""),path
            return r.json()
    mobile(page,"Session",403)  # owner session cannot access employee API
    mobile(a,"Sales")
    mobile(b,"Sales",403)
    mobile(a,"Products",403)
    mobile(a,"Stock",403)
    mobile(b,"Stock",403)
    aa=mobile(a,"Session")
    assert aa["authenticated"] and "sales.View" in aa["features"] and "purchases.View" not in aa["features"]
    assert aa["antiForgeryToken"]
    assert not any(k in aa for k in ("employee","password","customer","login","connectionString"))
    edit(1,{"products.View":True})
    edit(2,{"products.View":True})
    for p,n in ((a,1),(b,2)):
        rows=mobile(p,"Products?q=QA-MOBILE&customer=qa-license-02")["items"]
        assert len(rows)==1 and rows[0]["id"]==91 and rows[0]["name"]==f"QA Mobile qa-license-0{n}",rows
        assert rows[0]["stock"] is None and rows[0]["salePrice"]==4
        assert "purchasePrice" not in rows[0] and "supplierId" not in rows[0]
    mobile(a,"Products?page=0",400)
    mobile(a,"Products?q="+("x"*101),400)
    edit(1,{"purchases.View":True,"stock.View":True})
    assert mobile(a,"Stock?q=QA-MOBILE")["items"][0]["stock"]==17
    assert mobile(a,"Products?q=QA-MOBILE")["items"][0]["stock"]==17
    mobile(b,"Stock",403)
    edit(1,{"stock.View":False,"purchases.View":False,"products.View":False})
    edit(2,{"products.View":False})
    mobile(a,"Products",403)
    mobile(a,"Stock",403)
    # Existing logout endpoint and MVC anti-forgery token, no alternate authentication.
    fresh=login(1,os.environ["QA_A"])
    session=mobile(fresh,"Session")
    logout=fresh.request.post(base+"/UserManagement/Logout",
        form={"__RequestVerificationToken":session["antiForgeryToken"]},max_redirects=0)
    assert logout.status==302,logout.status
    mobile(fresh,"Session",403)
    fresh.context.close()
    print("Mobile API PASS: owner and feature denial, tenant-isolated search, restricted stock, validated pagination, same logout")
    original=expiry()
    edit(1,{"sales.Add":True})
    assert expiry()==original
    route(a,"/SOSR/Create?IsReturn=false",200)
    edit(1,{"sales.Add":False})
    route(a,"/SOSR/Create")
    submit(1,"Block")
    mobile(a,"Session",403)
    mobile(a,"Sales",403)
    blocked=section(1).inner_text()
    template("Basic",{"products.Add":True})
    assert blocked==section(1).inner_text()
    route(a,"/SOSR/Index")
    route(a,"/SOSR/SearchData")
    route(a,"/SOSR/Create",post=True)
    assert "Login" in login(1,os.environ["QA_A"]).url
    route(b,"/POPR/Index",200)
    page.screenshot(path=str(out.with_name("owner-blocked.png")),full_page=True)
    for unit in ("days","months","years"):
        before=dt.datetime.fromtimestamp(expiry(),dt.timezone.utc)
        section(1).locator("select[name=unit]").select_option(unit)
        submit(1,"Renew")
        if unit=="days":
            expected=before+dt.timedelta(days=1)
        else:
            year=before.year+int(unit=="years" or before.month==12)
            month=before.month if unit=="years" else before.month%12+1
            expected=before.replace(year=year,month=month,day=min(before.day,calendar.monthrange(year,month)[1]))
        assert expiry()==int(expected.timestamp())
        route(a,"/SOSR/Index")
    submit(1,"Unblock")
    mobile(a,"Session")
    mobile(a,"Sales")
    route(a,"/SOSR/Index",200)
    route(a,"/SOSR/Create")
    route(b,"/POPR/Index",200)
    section(1).locator("details").last.locator("summary").click()
    page.screenshot(path=str(out),full_page=True)
    print("Managed PASS: login isolation, feature navigation and routes, permission update, block, days/months/years, unblock")

if __name__=="__main__":
    import os
    capture(sys.argv[1],"qa.owner",os.environ["QA_OWNER"],sys.argv[2])
