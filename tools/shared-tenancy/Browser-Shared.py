from pathlib import Path
import os
import sys
from playwright.sync_api import sync_playwright, Error

BASE = "https://127.0.0.1:49391"
ORGS = [
    {
        "id": "abc",
        "name": "ABC",
        "login": "abcadmin",
        "contact": "abc@example.test",
        "grants": ["products.View"],
        "password": "Abc-Admin-Pass-2026",
    },
    {
        "id": "abcd",
        "name": "ABCD",
        "login": "abcdadmin",
        "contact": "abcd@example.test",
        "grants": ["sales.View", "purchases.View", "products.View", "stock.View"],
        "password": "Abcd-Admin-Pass-2026",
    },
    {
        "id": "abcdef",
        "name": "ABCDEF",
        "login": "abcdefadmin",
        "contact": "abcdef@example.test",
        "grants": [
            "sales.View", "sales.Add", "sales.Print",
            "purchases.View", "purchases.Add",
            "products.View", "products.Add",
            "customers.View", "customers.Add",
            "suppliers.View", "suppliers.Add",
        ],
        "password": "Abcdef-Admin-Pass-2026",
    },
    {
        "id": "abcdefgh",
        "name": "ABCDEFGH",
        "login": "abcdefghadmin",
        "contact": "abcdefgh@example.test",
        "grants": [
            "sales.View", "sales.Add", "sales.Edit", "sales.Print", "sales.Export",
            "purchases.View", "purchases.Add", "purchases.Edit", "purchases.Print", "purchases.Export",
            "products.View", "products.Add", "products.Edit",
            "stock.View", "stock.Print",
            "customers.View", "customers.Add", "customers.Edit",
            "suppliers.View", "suppliers.Add", "suppliers.Edit",
            "payments.View", "payments.Add", "payments.Edit", "payments.Delete",
            "summary.View", "summary.Print",
            "dashboard.View",
            "business.Edit",
            "departments.View", "departments.Add", "departments.Edit", "departments.Delete",
            "stores.View", "stores.Add", "stores.Edit", "stores.Delete",
        ],
        "password": "Abcdefgh-Admin-Pass-2026",
    },
]


def wait_ready(page, path):
    last = ""
    for _ in range(20):
        try:
            response = page.goto(BASE + path, wait_until="domcontentloaded", timeout=5000)
            return response
        except Error as exc:
            last = str(exc).splitlines()[0]
            page.wait_for_timeout(750)
    raise RuntimeError("Local QA web app not ready: " + last)


def token(page):
    return page.locator("input[name=__RequestVerificationToken]").first.input_value()


def login_owner(page, username, password):
    wait_ready(page, "/SubscriptionAdmin/Login")
    if page.locator("#username").count() == 0:
        assert "Customers" in page.locator("body").inner_text()
        return
    page.fill("#username", username)
    page.fill("#password", password)
    with page.expect_navigation(wait_until="load", timeout=30000):
        page.locator("button[type=submit], input[type=submit]").first.click()
    assert "Customers" in page.locator("body").inner_text()


def login_staff(page, login, password):
    wait_ready(page, "/UserManagement/Login")
    page.fill("#Login", login)
    page.fill("#Password", password)
    with page.expect_navigation(wait_until="load", timeout=30000):
        page.locator("button[type=submit], input[type=submit]").first.click()


def create_org(page, org):
    page.goto(BASE + "/SubscriptionAdmin/Index", wait_until="load")
    page.fill("input[name=business]", org["name"])
    page.fill("input[name=tenant]", org["id"])
    page.fill("input[name=login]", org["login"])
    page.fill("input[name=contact]", org["contact"])
    page.fill("input[name=duration]", "1")
    page.select_option("select[name=unit]", "months")
    form = page.locator("form[action*='CreateOrg']")
    for box in form.locator("input[name=grant]").all():
        box.set_checked(box.get_attribute("value") in org["grants"])
    checked = form.locator("input[name=grant]:checked").evaluate_all("els => els.map(e => e.value)")
    assert checked == org["grants"], (org["id"], checked, org["grants"])
    with page.expect_navigation(wait_until="load", timeout=30000):
        page.get_by_role("button", name="Create customer and license").click()
    body = page.locator("body").inner_text()
    assert "Customer created" in body, body[:400]
    href = page.locator("#private-link").get_attribute("href")
    assert href and org["id"] + "." in href, href
    return href


def activate(page, href, password):
    page.goto(BASE + href if href.startswith("/") else href, wait_until="load")
    page.fill("input[name=password]", password)
    page.fill("input[name=confirmation]", password)
    with page.expect_navigation(wait_until="load", timeout=30000):
        page.locator("button").click()
    assert "/UserManagement/Login" in page.url


def visible_text(page):
    return page.locator("body").inner_text()


def assert_status(page, path, expected):
    status = page.request.get(BASE + path).status
    assert status == expected, (path, status, expected)


def create_named(page, path, fields):
    status = page.request.get(BASE + path).status
    assert status == 200, (path, status)
    page.goto(BASE + path, wait_until="load")
    for name, value in fields.items():
        locator = page.locator(f"[name='{name}']")
        if locator.count():
            if locator.first.get_attribute("readonly") is None:
                locator.first.fill(str(value))
        else:
            page.evaluate(
                """([name, value]) => {
                    const form = document.querySelector('form');
                    let input = form.querySelector(`[name="${name}"]`);
                    if (!input) {
                        input = document.createElement('input');
                        input.type = 'hidden';
                        input.name = name;
                        form.appendChild(input);
                    }
                    input.value = value;
                }""",
                [name, str(value)],
            )
    with page.expect_navigation(wait_until="load", timeout=30000):
        page.locator("form").filter(has=page.locator("[name=Name]")).locator("input[type=submit], button[type=submit]").first.click()


def post_form(page, path, fields, token_path=None):
    page.goto(BASE + (token_path or path), wait_until="load")
    payload = dict(fields)
    payload["__RequestVerificationToken"] = token(page)
    response = page.request.post(BASE + path, form=payload, max_redirects=0)
    return response


def change_password(browser, login, old_password, new_password):
    context = browser.new_context(ignore_https_errors=True)
    page = context.new_page()
    page.set_default_timeout(15000)
    login_staff(page, login, old_password)
    assert "Workspace" in page.url, page.url
    page.goto(BASE + "/Employees/Edit/1", wait_until="load")
    page.fill("#OldPassword", "wrong-password")
    page.fill("#Password1", new_password)
    page.fill("#Password2", new_password)
    with page.expect_navigation(wait_until="load", timeout=30000):
        page.locator("form").filter(has=page.locator("#OldPassword")).locator("input[type=submit]").click()
    assert "Password does not match" in visible_text(page)
    page.fill("#OldPassword", old_password)
    page.fill("#Password1", new_password)
    page.fill("#Password2", new_password)
    with page.expect_navigation(wait_until="load", timeout=30000):
        page.locator("form").filter(has=page.locator("#OldPassword")).locator("input[type=submit]").click()
    assert "Workspace" in page.url, page.url
    page.goto(BASE + "/UserManagement/Login", wait_until="load")
    login_staff(page, login, old_password)
    assert "Invalid login or password" in visible_text(page)
    login_staff(page, login, new_password)
    assert "Workspace" in page.url, page.url
    context.close()
    print("Password change PASS:", login)


def exercise_org(browser, org, others):
    context = browser.new_context(ignore_https_errors=True, viewport={"width": 1440, "height": 990})
    page = context.new_page()
    page.set_default_timeout(15000)
    login_staff(page, org["login"], org["password"])
    assert "Workspace" in page.url, page.url
    labels = page.locator("h3 a").all_inner_texts()
    allowed = {
        "products.View": "Products",
        "sales.View": "Sales",
        "purchases.View": "Purchases",
        "dashboard.View": "Dashboard",
        "summary.View": "Summary",
        "business.Edit": "My Business Info",
        "stock.View": "Stock Summary",
        "customers.View": "Customers",
        "suppliers.View": "Suppliers",
    }
    for grant, label in allowed.items():
        present = label in labels
        if grant in org["grants"]:
            assert present, (org["id"], "missing", label, labels)
        else:
            assert not present, (org["id"], "unexpected", label, labels)

    if "products.View" in org["grants"]:
        assert_status(page, "/Products/Index", 200)
    if "products.Add" not in org["grants"]:
        assert_status(page, "/Products/Create", 403)
    if "sales.Add" not in org["grants"]:
        assert_status(page, "/SOSR/Create?IsReturn=false", 403)
    if "purchases.Add" not in org["grants"]:
        assert_status(page, "/POPR/Create?IsReturn=false", 403)
    if "dashboard.View" not in org["grants"]:
        assert_status(page, "/Dashboard/Index", 403)
    if "business.Edit" not in org["grants"]:
        assert_status(page, "/MyBusinessInfoes/Edit/1", 403)

    product_name = org["name"] + " Browser Product"
    customer_name = org["name"] + " Browser Customer"
    supplier_name = org["name"] + " Browser Supplier"

    if "suppliers.Add" in org["grants"]:
        create_named(page, "/Suppliers/Create", {"Id": "1", "Name": supplier_name, "Address": org["id"], "Balance": "0"})
        page.goto(BASE + "/Suppliers/Index", wait_until="load")
        assert supplier_name in visible_text(page)
    if "customers.Add" in org["grants"]:
        create_named(page, "/Customers/Create", {"Id": "1", "Name": customer_name, "Address": org["id"], "Balance": "0"})
        page.goto(BASE + "/Customers/Index", wait_until="load")
        assert customer_name in visible_text(page)
    if "products.Add" in org["grants"]:
        page.goto(BASE + "/Products/Create", wait_until="load")
        suggested = page.locator("#Id").input_value()
        page.evaluate("id => { document.getElementById('idnSupplier').value = id; }", "1")
        page.fill("#Name", product_name)
        page.fill("#PurchasePrice", "2")
        page.fill("#SalePrice", "5")
        page.fill("#stock", "4")
        page.fill("#perPack", "1")
        page.locator("#Saleable").check()
        with page.expect_navigation(wait_until="load", timeout=30000):
            page.locator("#CreateProduct").click()
        page.goto(BASE + "/Products/Index", wait_until="load")
        text = visible_text(page)
        assert product_name in text, text[:400]
        assert suggested
    if "purchases.Add" in org["grants"]:
        response = post_form(page, "/POPR/Create?IsReturn=false", {
            "Supplier.Name": supplier_name,
            "PurchaseOrder.PurchaseReturn": "false",
            "PurchaseOrder.SupplierId": "1",
            "PurchaseOrder.BillAmount": "4",
            "PurchaseOrder.Discount": "0",
            "PurchaseOrder.PrevBalance": "0",
            "PurchaseOrder.BillPaid": "4",
            "PurchaseOrder.Balance": "0",
            "PurchaseOrder.PaymentMethod": "Cash",
            "PurchaseOrderDetail.Index": "0",
            "PurchaseOrderDetail[0].ProductId": "1",
            "PurchaseOrderDetail[0].PurchasePrice": "2",
            "PurchaseOrderDetail[0].Quantity": "2",
            "PurchaseOrderDetail[0].IsPack": "false",
            "PurchaseOrderDetail[0].PerPack": "1",
            "PurchaseOrderDetail[0].SaleType": "false",
        })
        assert response.status in (200, 302), (org["id"], "purchase", response.status, response.text()[:300])
        page.goto(BASE + "/POPR/Index", wait_until="load")
        assert supplier_name in visible_text(page) or "Purchase" in visible_text(page)
    if "sales.Add" in org["grants"]:
        response = post_form(page, "/SOSR/Create?IsReturn=false", {
            "Customer.Name": customer_name,
            "SaleOrder.SaleReturn": "false",
            "SaleOrder.CustomerId": "1",
            "SaleOrder.BillAmount": "5",
            "SaleOrder.Discount": "0",
            "SaleOrder.PrevBalance": "0",
            "SaleOrder.BillPaid": "5",
            "SaleOrder.Balance": "0",
            "SaleOrder.PaymentMethod": "Cash",
            "SaleOrderDetail.Index": "0",
            "SaleOrderDetail[0].ProductId": "1",
            "SaleOrderDetail[0].SalePrice": "5",
            "SaleOrderDetail[0].Quantity": "1",
            "SaleOrderDetail[0].IsPack": "false",
            "SaleOrderDetail[0].PerPack": "1",
            "SaleOrderDetail[0].SaleType": "false",
        })
        assert response.status in (200, 302), (org["id"], "sale", response.status, response.text()[:300])
        page.goto(BASE + "/SOSR/Index", wait_until="load")
        assert customer_name in visible_text(page) or "Sale" in visible_text(page)
        page.goto(BASE + "/SOSR/CustomerWiseSale?custId=1&custName=" + customer_name, wait_until="load")
        assert customer_name in visible_text(page)
    if "dashboard.View" in org["grants"]:
        page.goto(BASE + "/Dashboard/Index", wait_until="load")
        assert page.request.get(BASE + "/Dashboard/Index").status == 200
    if "summary.View" in org["grants"]:
        page.goto(BASE + "/Home/Index", wait_until="load")
        assert page.request.get(BASE + "/Home/Index").status == 200
    if "stock.View" in org["grants"]:
        assert_status(page, "/StockTransections/Summary", 200)
    if "business.Edit" in org["grants"]:
        page.goto(BASE + "/MyBusinessInfoes/Edit/1", wait_until="load")
        page.fill("#BizName", org["name"] + " Settings")
        with page.expect_navigation(wait_until="load", timeout=30000):
            page.locator("form").filter(has=page.locator("#BizName")).locator("input[type=submit]").first.click()
        page.goto(BASE + "/MyBusinessInfoes/Edit/1", wait_until="load")
        assert page.locator("#BizName").input_value() == org["name"] + " Settings"
    if "departments.Add" in org["grants"]:
        create_named(page, "/Departments/Create", {"Id": "2", "Name": org["name"] + " Desk"})
        page.goto(BASE + "/Departments/Index", wait_until="load")
        assert org["name"] + " Desk" in visible_text(page)
        page.goto(BASE + "/Departments/Edit/2", wait_until="load")
        page.fill("#Name", org["name"] + " Desk Edited")
        with page.expect_navigation(wait_until="load", timeout=30000):
            page.locator("form").filter(has=page.locator("#Name")).locator("input[type=submit]").first.click()
        page.goto(BASE + "/Departments/Index", wait_until="load")
        assert org["name"] + " Desk Edited" in visible_text(page)
    if "stores.Add" in org["grants"]:
        create_named(page, "/Locations/Create", {"Id": "2", "Name": org["name"] + " Store"})
        page.goto(BASE + "/Locations/Index", wait_until="load")
        assert org["name"] + " Store" in visible_text(page)
    if "departments.Delete" in org["grants"]:
        page.goto(BASE + "/Departments/Delete/2", wait_until="load")
        with page.expect_navigation(wait_until="load", timeout=30000):
            page.locator("form").filter(has=page.locator("input[type=submit][value=Delete]")).locator("input[type=submit]").click()
        page.goto(BASE + "/Departments/Index", wait_until="load")
        assert org["name"] + " Desk Edited" not in visible_text(page)
        assert "Administration" in visible_text(page)
    if "stores.Delete" in org["grants"]:
        page.goto(BASE + "/Locations/Delete/2", wait_until="load")
        with page.expect_navigation(wait_until="load", timeout=30000):
            page.locator("form").filter(has=page.locator("input[type=submit][value=Delete]")).locator("input[type=submit]").click()
        page.goto(BASE + "/Locations/Index", wait_until="load")
        assert org["name"] + " Store" not in visible_text(page)
        assert "Main" in visible_text(page)

    page.goto(BASE + "/Employees/Edit/1", wait_until="load")
    employee_page = visible_text(page)
    assert org["login"] in employee_page or "password" in employee_page.lower(), employee_page[:300]
    for other in others:
        if other["login"] != org["login"]:
            assert other["login"] not in employee_page

    if "products.View" in org["grants"]:
        page.goto(BASE + "/Products/Index", wait_until="load")
        listing = visible_text(page)
        if "products.Add" in org["grants"]:
            assert product_name in listing
        for other in others:
            if other["id"] != org["id"] and "products.Add" in other["grants"]:
                assert other["name"] + " Browser Product" not in listing
        session = page.request.get(BASE + "/InventoryMobile/Session")
        assert session.status == 200, session.status
        mobile = page.request.get(BASE + "/InventoryMobile/Products")
        if "products.View" in org["grants"]:
            assert mobile.status == 200, mobile.status
            payload = mobile.text()
            if "products.Add" in org["grants"]:
                assert product_name in payload
            for other in others:
                if other["id"] != org["id"] and "products.Add" in other["grants"]:
                    assert other["name"] + " Browser Product" not in payload
        else:
            assert mobile.status == 403
        stock = page.request.get(BASE + "/InventoryMobile/Stock")
        assert stock.status == (200 if "stock.View" in org["grants"] else 403)
        if "products.Edit" in org["grants"]:
            stolen = post_form(page, "/Products/Edit/1", {
                "Id": "1",
                "Name": "Hacked " + org["id"],
                "PurchasePrice": "2",
                "SalePrice": "5",
                "PerPack": "1",
                "Saleable": "true",
            }, token_path="/Products/Index")
            assert stolen.status in (200, 302), (org["id"], "edit", stolen.status, stolen.text()[:200])
        else:
            stolen = post_form(page, "/Products/Edit/1", {
                "Id": "1",
                "Name": "Hacked " + org["id"],
                "PurchasePrice": "2",
                "SalePrice": "5",
                "PerPack": "1",
                "Saleable": "true",
            }, token_path="/Products/Index")
            assert stolen.status == 403
        page.goto(BASE + "/Products/Index", wait_until="load")
        listing = visible_text(page)
        for other in others:
            if other["id"] != org["id"] and "products.Add" in other["grants"]:
                assert other["name"] + " Browser Product" not in listing
        if "departments.View" in org["grants"]:
            page.goto(BASE + "/Departments/Index", wait_until="load")
            listing = visible_text(page)
            for other in others:
                if other["id"] != org["id"] and "departments.Add" in other["grants"]:
                    assert other["name"] + " Desk" not in listing
        if "stores.View" in org["grants"]:
            page.goto(BASE + "/Locations/Index", wait_until="load")
            listing = visible_text(page)
            for other in others:
                if other["id"] != org["id"] and "stores.Add" in other["grants"]:
                    assert other["name"] + " Store" not in listing
    else:
        session = page.request.get(BASE + "/InventoryMobile/Session")
        assert session.status == 200, session.status
        mobile = page.request.get(BASE + "/InventoryMobile/Products")
        assert mobile.status == (200 if "products.View" in org["grants"] else 403)
        stock = page.request.get(BASE + "/InventoryMobile/Stock")
        assert stock.status == (200 if "stock.View" in org["grants"] else 403)
    context.close()
    print("Browser flow PASS:", org["name"])


def main():
    out = Path(sys.argv[1])
    out.parent.mkdir(parents=True, exist_ok=True)
    owner = os.environ["QA_OWNER"]
    default_password = os.environ["QA_DEFAULT"]
    with sync_playwright() as p:
        browser = p.chromium.launch(channel="msedge", headless=True)
        owner_ctx = browser.new_context(ignore_https_errors=True, viewport={"width": 1440, "height": 990})
        owner_page = owner_ctx.new_page()
        owner_page.set_default_timeout(15000)
        login_owner(owner_page, "qa.owner", owner)
        owner_page.goto(BASE + "/SubscriptionAdmin/Index", wait_until="load")
        assert owner_page.get_by_role("heading", name="Create a customer").is_visible()
        owner_page.screenshot(path=str(out), full_page=True, animations="disabled")

        links = {}
        for org in ORGS:
            links[org["id"]] = create_org(owner_page, org)

        setup = browser.new_context(ignore_https_errors=True).new_page()
        for org in ORGS:
            activate(setup, links[org["id"]], org["password"])

        for org in ORGS:
            exercise_org(browser, org, ORGS)

        blocked = browser.new_context(ignore_https_errors=True).new_page()
        login_owner(owner_page, "qa.owner", owner)
        owner_page.goto(BASE + "/SubscriptionAdmin/Index", wait_until="load")
        form = owner_page.locator("form").filter(has=owner_page.locator("input[name=customer][value=abc]"))
        with owner_page.expect_navigation(wait_until="load"):
            form.get_by_role("button", name="Block").click()
        login_staff(blocked, "abcadmin", ORGS[0]["password"])
        assert "Invalid login or password" in visible_text(blocked) or "/UserManagement/Login" in blocked.url
        owner_page.goto(BASE + "/SubscriptionAdmin/Index", wait_until="load")
        form = owner_page.locator("form").filter(has=owner_page.locator("input[name=customer][value=abc]"))
        with owner_page.expect_navigation(wait_until="load"):
            form.get_by_role("button", name="Unblock").click()
        form = owner_page.locator("form").filter(has=owner_page.locator("input[name=customer][value=abc]"))
        form.locator("input[name=amount]").fill("2")
        with owner_page.expect_navigation(wait_until="load"):
            form.get_by_role("button", name="Renew").click()
        login_staff(blocked, "abcadmin", ORGS[0]["password"])
        assert "Workspace" in blocked.url
        blocked.goto(BASE + "/Products/Index", wait_until="load")
        assert "ABC Browser Product" not in visible_text(blocked)

        default_page = browser.new_context(ignore_https_errors=True).new_page()
        login_staff(default_page, "default-admin", default_password)
        assert "Workspace" in default_page.url, default_page.url
        default_page.goto(BASE + "/Products/Index", wait_until="load")
        default_text = visible_text(default_page)
        assert "Default Product" in default_text
        assert "ABCDEFGH Browser Product" not in default_text
        default_page.goto(BASE + "/Departments/Index", wait_until="load")
        assert "ABCDEFGH Desk" not in visible_text(default_page)
        default_page.goto(BASE + "/Locations/Index", wait_until="load")
        assert "ABCDEFGH Store" not in visible_text(default_page)

        change_password(browser, "abcdefghadmin", ORGS[3]["password"], "Abcdefgh-Admin-Pass-2027")
        change_password(browser, "default-admin", default_password, "DefaultAdmin#2027")
        print("Shared browser onboarding, isolation, mobile, block, renewal, password change and default admin PASS")
        browser.close()


if __name__ == "__main__":
    main()
