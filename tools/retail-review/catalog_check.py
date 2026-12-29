"""Catalog integration checks on the existing disposable LocalDB/IIS Express fixture.

Run after provisioning the order-review or UI-review fixture; its test login is
provided as command-line arguments. This script intentionally refuses any remote host.
"""
import sys
from urllib.parse import urlencode
from pathlib import Path
from uuid import uuid4

import pyodbc
from playwright.sync_api import sync_playwright, expect

base = "http://localhost:48744"
db = pyodbc.connect(
    r"DRIVER={ODBC Driver 17 for SQL Server};SERVER=(localdb)\InventoryQATemp;DATABASE=InventoryLicenseQA01;Trusted_Connection=yes;",
    autocommit=True,
)
assert db.cursor().execute("SELECT DB_NAME()").fetchone()[0] == "InventoryLicenseQA01"

def query(sql, *args):
    return [tuple(r) for r in db.cursor().execute(sql, *args)]

def snapshot():
    return query("SELECT * FROM dbo.Product ORDER BY Id")

def saved(pid):
    result = query("SELECT Stock,PerPack,BarCode,RackPosition,ReOrder,LocationId,Remarks,SupplierId,Name,SalePrice FROM dbo.Product WHERE Id=?", pid)
    assert len(result) == 1, result
    return result[0]

with sync_playwright() as p:
    browser = p.chromium.launch(channel="chrome")
    page = browser.new_page(viewport={"width": 1440, "height": 960})
    page.route("**/*", lambda r: r.continue_() if r.request.url.startswith(base + "/") else r.abort())
    page.set_default_timeout(10000)
    page.on("dialog", lambda d: d.dismiss())
    page.goto(base + "/UserManagement/Login", wait_until="domcontentloaded")
    page.fill("#Login", sys.argv[1])
    page.fill("#Password", sys.argv[2])
    with page.expect_navigation(timeout=60000):
        page.locator(".login-submit button").press("Enter")

    def visit(path):
        r = page.goto(base + path, wait_until="domcontentloaded")
        assert r.ok, (r.status, path)
        assert "/Login" not in page.url, page.url

    def formpost(selector, overrides=None, drops=None):
        action, fields = page.locator(selector).evaluate(
            """e => {const f=e.closest('form');return [f.action,Array.from(new FormData(f).entries())]}"""
        )
        overrides, drops = overrides or {}, set(drops or ())
        data = []
        found = set()
        for key, value in fields:
            if key in drops:
                continue
            data.append((key, overrides.get(key, value)))
            found.add(key)
        data += [(k, v) for k, v in overrides.items() if k not in found and k not in drops]
        return page.request.post(action, data=urlencode(data), headers={"Content-Type":"application/x-www-form-urlencoded"}, max_redirects=0)

    tag = uuid4().hex[:10]
    code = "000" + tag
    name = "QA_catalog_" + tag
    notes = "QA fragrance Oud EDP 50 ml " + tag
    visit("/Products/Create")
    pid = int(page.locator("#Id").input_value())
    before = snapshot()
    supplier = query("SELECT TOP 1 Id FROM dbo.Supplier ORDER BY Id")[0][0]
    loc = query("SELECT TOP 1 Id FROM dbo.Location ORDER BY Id")
    location = loc[0][0] if loc else None
    fields = {
        "Name": name, "PurchasePrice":"10.25", "SalePrice":"15.75", "PerPack":"2",
        "Stock":"2.5", "SupplierId":str(supplier), "BarCode":code, "RackPosition":"R-01",
        "ReOrder":"5", "Remarks": notes, "LocationId":str(location) if location is not None else "",
    }
    for key, val in (("Stock", "-1"), ("ReOrder","-1"), ("LocationId","2147483647"), ("BarCode","x"*101)):
        response = formpost("#CreateProduct", dict(fields, **{key:val}))
        assert response.status == 200 and "field-validation-error" in response.text(), (key, response.status)
        assert snapshot() == before, key
    print("PASS rejected negative opening stock/threshold, invalid location and excessive barcode; no database changes")

    response = formpost("#CreateProduct", fields)
    assert response.status == 302, response.status
    created = saved(pid)
    assert created[:8] == (5, 2, code, "R-01", 5, location, notes, supplier), created
    print("PASS opening packs convert once to 5 individual units; metadata preserved")
    visit("/Products/Details/" + str(pid))
    expect(page.get_by_text(code, exact=True)).to_be_visible()
    expect(page.get_by_text(notes, exact=True)).to_be_visible()
    expect(page.get_by_text("Low stock", exact=True)).to_be_visible()

    visit("/Products/Index")
    page.locator("#q").fill(code)
    page.locator("#stockStatus").select_option("low")
    with page.expect_response(lambda r: "/Products/SearchData" in r.url) as filtered:
        page.locator("#btnSearch").click()
    assert filtered.value.ok
    expect(page.locator("#catalogFilterStatus")).to_contain_text("Results updated")
    expect(page.locator("#NewData #ProductIndex tbody")).to_contain_text(name)
    expect(page.locator("#NewData #ProductIndex tbody")).to_contain_text(code)
    assert page.locator("#NewData #ProductIndex tbody tr").count() == 1
    page.locator("#stockStatus").select_option("out")
    with page.expect_response(lambda r: "/Products/SearchData" in r.url):
        page.locator("#btnSearch").click()
    expect(page.locator("#catalogFilterStatus")).to_contain_text("Results updated")
    expect(page.locator("#NewData #ProductIndex tbody")).not_to_contain_text(name)
    bad = page.request.get(base + "/Products/SearchData?suppId=not-an-id")
    assert bad.status == 400
    print("PASS catalog barcode and status filtering, server input rejection and details")

    visit("/Products/Edit/" + str(pid))
    update_button = "input[type=submit][value=Update]"
    response = formpost(update_button, {"Name":name+" edited", "PerPack":"3", "Stock":"999",
        "SupplierId":"2147483647", "totalPiece":"999"}, drops=set(("BarCode","RackPosition","ReOrder","LocationId","Remarks")))
    assert response.status == 302, response.status
    edited = saved(pid)
    assert edited[0] == 5 and edited[1] == 3 and edited[2:8] == created[2:8] and edited[8] == name+" edited", edited
    print("PASS metadata edit changes pack size but does not rewrite physical stock, supplier or omitted metadata")
    visit("/Products/Edit/" + str(pid))
    response = formpost(update_button, {"ReOrder":"0","Remarks":"Updated optional details"})
    assert response.status == 302, response.status
    updated = saved(pid)
    assert updated[0] == 5 and updated[4] == 0 and updated[6] == "Updated optional details", updated
    assert page.request.get(base+"/Products/Details/2147483647").status == 404
    print("PASS explicit threshold/notes update and missing record handling")
    Path("qa-screenshots").mkdir(exist_ok=True)
    visit("/Products/Details/" + str(pid))
    page.screenshot(path="qa-screenshots/catalog-details.png", full_page=True)
    visit("/Products/Index")
    page.locator("#q").fill(code)
    with page.expect_response(lambda r: "/Products/SearchData" in r.url):
        page.locator("#btnSearch").click()
    expect(page.locator("#catalogFilterStatus")).to_contain_text("Results updated")
    page.screenshot(path="qa-screenshots/catalog-filter.png", full_page=True)
    browser.close()
