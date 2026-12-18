from pathlib import Path
import sys
from playwright.sync_api import sync_playwright, Error

def capture(mode, name, password, out):
    with sync_playwright() as p:
        browser=p.chromium.launch(channel="msedge", headless=True)
        context=browser.new_context(viewport={"width":1440,"height":990},ignore_https_errors=(mode=="owner"))
        page=context.new_page()
        base="https://127.0.0.1:44391" if mode=="owner" else "http://localhost:48744"
        path="/SubscriptionAdmin/Login" if mode=="owner" else "/UserManagement/Login"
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
        user_field="username" if mode=="owner" else "Login"
        pass_field="password" if mode=="owner" else "Password"
        page.locator(f'input[name="{user_field}"]').fill(name)
        page.locator(f'input[name="{pass_field}"]').fill(password)
        with page.expect_navigation(wait_until="load",timeout=30000):
            page.locator('button[type="submit"], input[type="submit"]').first.click()
        if mode=="owner":
            assert page.get_by_role("heading",name="Customer subscriptions").is_visible()
            assert page.locator(".card.primary strong").inner_text()=="3"
            assert page.locator("tbody tr").count()==3
            for customer in ("qa-license-01","qa-license-02","qa-license-03"):
                assert page.get_by_role("row").filter(has_text=customer).get_by_text("Active",exact=True).is_visible()
        else:
            assert "/UserManagement/Login" not in page.url
            assert "Summary" in page.title()
            assert page.locator("body").get_by_text("Summary",exact=True).count()>0
        page.screenshot(path=out,full_page=True,animations="disabled")

capture(*sys.argv[1:])
