import asyncio
import hashlib
import secrets
import shutil
import socket
import tempfile
import unittest
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

import uvicorn
from playwright.async_api import async_playwright, expect

import app as service
from aliyun_portal import chrome_executable, pdf_link, record_id
from agent_invoices import InvoicePortal
from serve import Server
from test_invoice_layout import make_invoice
from test_workspace_login import admin_setup_payload


NUMBER = "2000000000000000000"
INVOICE_HOST = "billing-cost.console.aliyun.com"


def invoice_table(page):
    entries = {1: [(1, "已开票", True), (2, "已开票", False), (3, "开票中", False)],
               2: [(4, "已开票", False), (5, "已开票", True)]}
    body = []
    for i, status, linked in entries[page]:
        link = f'<a href="/sample/{i}.pdf">下载 PDF</a>' if linked else ""
        number, date = NUMBER + str(i), "2026年09月03日"
        if i == 2:
            number, date, link = "", "", '<a href="/invoice/detail?id=2">详情</a>'
        body.append(f"<tr><td>{number}</td><td>{date}</td>"
                    f"<td>示例购买方</td><td>示例销售方</td><td>￥106.00</td><td>6.00</td>"
                    f"<td>{status}</td><td>{link}</td></tr>")
    heads = "".join(f"<th>{label}</th>" for label in
                    ("发票号码", "开票日期", "发票抬头", "销方名称", "开票金额", "税额", "开票状态", "操作"))
    disabled = " disabled" if page == 2 else ""
    return (f'<meta charset="utf-8"><table><thead><tr>{heads}</tr></thead><tbody>{"".join(body)}</tbody>'
            f'</table><nav aria-label="分页"><span aria-current="page">{page}</span>'
            f'<button aria-label="下一页"{disabled}>下一页</button></nav>')


class InvoiceIdentityTest(unittest.TestCase):
    def test_issued_numbers_and_safe_links(self):
        invoice = {"number": NUMBER + "1", "status": "已开票"}
        self.assertEqual(record_id(invoice), record_id(dict(invoice, amount="106.00")))
        self.assertIsNone(record_id(dict(invoice, status="开票中")))
        self.assertIsNone(record_id({"number": "12345678", "status": "已开票"}))
        self.assertNotEqual(record_id({"number": "12345678", "code": "1234567890"}),
                            record_id({"number": "12345678", "code": "1234567891"}))
        self.assertIsNone(service.keyed_records([invoice, invoice])[record_id(invoice)])
        self.assertTrue(pdf_link(f"https://{INVOICE_HOST}/download/a.pdf"))
        self.assertFalse(pdf_link(f"https://{INVOICE_HOST}.example/download.pdf"))
        self.assertFalse(pdf_link(f"https://example@{INVOICE_HOST}/download.pdf"))

    def test_original_must_match_the_official_number_amount_and_issue_date(self):
        pdf = make_invoice("￥6.00")
        row = {"number": NUMBER + "1", "date": "2026-09-03", "amount": "106.00", "status": "已开票"}
        for field, other in (("number", NUMBER + "2"), ("date", "2026-12-03"), ("amount", "99.00")):
            with self.subTest(field=field), self.assertRaises(ValueError):
                source = {**row, field:other}
                service.store_aliyun_record(record_id(source), source, "application/pdf", pdf)


@unittest.skipUnless(chrome_executable() and shutil.which("agent-browser"), "Requires agent-browser and Chromium.")
class InvoiceSelectionTest(unittest.IsolatedAsyncioTestCase):
    async def test_select_from_remote_pages_and_import_only_checked_invoices(self):
        await self.with_workbench(self.exercise_selection)

    async def test_signin_in_new_tab_loads_invoices_once(self):
        await self.with_workbench(self.exercise_signin)

    async def test_source_directory_routes_and_actions(self):
        await self.with_workbench(self.exercise_sources)

    async def with_workbench(self, exercise):
        with tempfile.TemporaryDirectory() as tmp, patch.object(service, "DATA", Path(tmp)), \
                patch.object(service, "workers", ThreadPoolExecutor(max_workers=1)), \
                patch.object(service, "InvoicePortal", side_effect=lambda path: InvoicePortal(
                    path, session="billdesk-test-" + secrets.token_hex(5), headed=False)), \
                socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            sock.listen()
            base = f"http://127.0.0.1:{sock.getsockname()[1]}"
            server = Server(uvicorn.Config(service.app, host="127.0.0.1", log_level="critical", access_log=False))
            serving = asyncio.create_task(server.serve(sockets=[sock]))
            try:
                while not server.started:
                    if serving.done():
                        await serving
                        self.fail("The isolated test server did not start.")
                    await asyncio.sleep(.025)
                async with async_playwright() as driver:
                    browser = await driver.chromium.launch(executable_path=chrome_executable(), chromium_sandbox=True)
                    try:
                        context = await browser.new_context(base_url=base)
                        setup = await context.request.post("/api/auth/setup", data=admin_setup_payload(Path(tmp)))
                        self.assertTrue(setup.ok, f"Workspace setup failed with {setup.status}")
                        await exercise(context, driver, base)
                    finally:
                        await browser.close()
            finally:
                server.should_exit = True
                await serving
                if server.started:
                    portal = service.app.state.aliyun
                    if portal.session in (await portal.cli("session", "list"))["sessions"]:
                        await portal.cli("close")

    async def exercise_sources(self, context, driver, base):
        other_pdf = make_invoice("￥5.00")
        with service.db() as conn:
            other = service.insert_document(conn, hashlib.sha256(other_pdf).hexdigest(),
                "other-source.pdf", "application/pdf", other_pdf, "测试来源")
            conn.execute("UPDATE docs SET status='review' WHERE id=?", (other["id"],))
        page = await context.new_page()
        await page.set_viewport_size({"width": 390, "height": 844})
        requests = []
        page.on("request", lambda request: requests.append(urlsplit(request.url).path))
        await page.goto(base + "/#sources")
        await expect(page.locator("#title")).to_have_text("发票来源")
        await expect(page.get_by_role("heading", name="在线平台")).to_be_visible()
        await expect(page.get_by_role("heading", name="文件与设备")).to_be_visible()
        self.assertTrue(await page.evaluate("document.documentElement.scrollWidth <= innerWidth"))
        await page.locator("#source-intake").click()
        await expect(page).to_have_url(base + "/#sources/intake")
        await expect(page.locator("#intakePath")).to_contain_text("待导入")
        await expect(page.locator('[data-view="sources"]')).to_have_attribute("aria-current", "page")
        await page.go_back()
        await expect(page.locator("#sourceDirectory")).to_be_visible()
        await page.goto(base + "/#intake")
        await expect(page).to_have_url(base + "/#sources/intake")
        await page.locator("#sourceBack").click()
        await page.locator("#source-phone").click()
        await expect(page.locator("#pairDialog")).to_be_visible()
        await page.locator("#pairDialog .close").click()
        self.assertFalse(any(path.startswith("/api/aliyun/") for path in requests))

        async with page.expect_file_chooser() as chooser:
            await page.locator("#source-upload").click()
        await (await chooser.value).set_files({
            "name": "example-invoice.pdf", "mimeType": "application/pdf", "buffer": make_invoice("￥6.00")})
        await expect(page.locator("#title")).to_have_text("单据收件箱")
        await expect(page.locator("#rows tr")).to_have_count(2)
        await page.locator("#sourceFilter").select_option("测试来源")
        await expect(page.locator("#rows tr")).to_have_count(1)
        await expect(page.locator("#rows tr td").nth(1)).to_have_text("测试来源")
        await page.locator("#sourceFilter").select_option("网页导入")
        await expect(page.locator("#rows tr td").nth(1)).to_have_text("网页导入")
        await page.locator('[data-view="approved"]').click()
        await expect(page.locator("#rows tr")).to_have_count(0)
        await expect(page.locator("#emptyHint")).to_contain_text("切换来源")
        await page.locator('[data-view="review"]').click()
        await expect(page.locator("#rows tr")).to_have_count(1)

        await page.get_by_role("link", name="更多发票来源").click()
        await page.locator("#source-aliyun").click()
        await expect(page).to_have_url(base + "/#sources/aliyun")
        await expect(page.locator("#aliyunEmptyTitle")).to_have_text("尚未连接阿里云")
        self.assertNotIn("/api/aliyun/open", requests)
        await page.goto(base + "/#sources/unconfigured")
        await expect(page).to_have_url(base + "/#sources")
        await expect(page.locator("#sourceDirectory")).to_be_visible()

    async def exercise_signin(self, context, driver, base):
        portal = service.app.state.aliyun
        await portal.cli("open", "about:blank", launch=True)
        observer = await driver.chromium.connect_over_cdp((await portal.cli("get", "cdp-url"))["cdpUrl"])
        cloud = observer.contexts[0]
        records = "/invoice/home/record/aliyun"
        signin = "https://signin.aliyun.com/test-login"
        home = f"https://{INVOICE_HOST}/invoice/home/main"
        loads = Counter()

        async def fixture(route):
            url = route.request.url
            path = urlsplit(url).path
            if route.request.is_navigation_request():
                loads[path] += 1
            if url == signin:
                return await route.fulfill(content_type="text/html",
                    body=f'<a href="{home}" target="_blank">Finish login</a>')
            if url == home:
                return await route.fulfill(content_type="text/html", body="Billing home")
            if urlsplit(url).hostname == INVOICE_HOST and path == records:
                return await route.fulfill(content_type="text/html; charset=utf-8", body=invoice_table(2))
            await route.fulfill(status=404, body="")

        await cloud.route("**/*", fixture)
        login = next(page for page in cloud.pages if page.url == "about:blank")
        await login.goto(signin)
        workbench = await context.new_page()
        requests = Counter()
        def record(request):
            requests[urlsplit(request.url).path] += 1
        workbench.on("request", record)
        await workbench.goto(base + "/#aliyun")
        await expect(workbench.locator("#aliyunEmptyTitle")).to_have_text("尚未连接阿里云")
        await workbench.locator("#aliyunOpen").click()
        await expect(workbench.locator("#aliyunEmptyTitle")).to_have_text("等待阿里云登录")
        await expect(workbench.locator("#aliyunOpen")).to_be_enabled()
        initial_loads = loads.copy()
        initial_lists = requests["/api/aliyun/invoices"]
        focus = """() => { for (let i=0;i<4;i++) {
          window.dispatchEvent(new Event('focus'));
          document.dispatchEvent(new Event('visibilitychange'));
        } }"""
        async with workbench.expect_response("**/api/aliyun/session"):
            await workbench.evaluate(focus)
        # The interval must also remain a passive local check while the user signs in.
        async with workbench.expect_response("**/api/aliyun/session", timeout=6500):
            pass
        self.assertEqual(requests["/api/aliyun/invoices"], initial_lists)
        self.assertEqual(loads, initial_loads)

        async with cloud.expect_page() as popup:
            await login.get_by_role("link", name="Finish login").click()
        landing = await popup.value
        await landing.wait_for_url(home)
        stamp = await landing.evaluate("performance.timeOrigin")
        await workbench.evaluate(focus)
        await expect(workbench.locator("#aliyunRows tr")).to_have_count(2)
        await workbench.evaluate(focus)
        self.assertEqual(requests["/api/aliyun/invoices"] - initial_lists, 1)
        self.assertEqual(loads[records] - initial_loads[records], 1)
        self.assertEqual(loads[urlsplit(home).path], 1)
        self.assertEqual(landing.url, home)
        self.assertEqual(await landing.evaluate("performance.timeOrigin"), stamp)
        self.assertEqual(login.url, signin)

    async def exercise_selection(self, context, driver, base):
        portal = service.app.state.aliyun
        workbench = await context.new_page()
        await workbench.goto(base + "/#aliyun")
        await expect(workbench.locator("#aliyunEmptyTitle")).to_have_text("尚未连接阿里云")
        self.assertEqual(await (await workbench.request.get(base + "/api/docs")).json(), [])

        pdf = make_invoice("￥6.00")
        await portal.cli("open", "about:blank", launch=True)
        observer = await driver.chromium.connect_over_cdp((await portal.cli("get","cdp-url"))["cdpUrl"])
        source = next(page for page in observer.contexts[0].pages if page.url == "about:blank")
        visits = Counter()
        def source_navigation(frame):
            if frame == source.main_frame:
                visits[urlsplit(frame.url).path] += 1
        source.on("framenavigated", source_navigation)
        detail_reads = 0

        async def fixture(route):
            nonlocal detail_reads
            url = urlsplit(route.request.url)
            if url.hostname == INVOICE_HOST:
                if url.path == "/invoice/home/record/aliyun":
                    page = int(parse_qs(url.query).get("pageIndex", ["1"])[0])
                    return await route.fulfill(content_type="text/html; charset=utf-8", body=invoice_table(page))
                if url.path == "/invoice/detail":
                    detail_reads += 1
                    return await route.fulfill(content_type="text/html; charset=utf-8", body=
                        f'<div class="invoice-info-form-item"><span class="form-title">发票号</span>'
                        f'<span class="form-text">{NUMBER}2</span></div>'
                        '<div class="invoice-info-form-item"><span class="form-title">开票日期</span>'
                        '<span class="form-text">2026-09-03</span></div>')
                if url.path == "/sample/1.pdf":
                    return await route.fulfill(content_type="application/pdf", body=pdf)
            await route.fulfill(status=404, body="")

        await observer.contexts[0].route("**/*", fixture)
        await workbench.locator("#aliyunOpen").click()
        await expect(workbench.locator("#aliyunRows tr")).to_have_count(2)
        source_stamp = await source.evaluate("performance.timeOrigin")
        invoices = await (await workbench.request.get(base + "/api/aliyun/invoices")).json()
        self.assertEqual(len(invoices["rows"]), 2)
        self.assertEqual(invoices["rows"][1]["number"], NUMBER + "2")
        self.assertEqual(detail_reads, 1)
        self.assertTrue(invoices["rows"][0]["pdf"])
        self.assertNotIn("sample/1.pdf", str(invoices))
        september = await (await workbench.request.get(base + "/api/aliyun/invoices?month=2026-09")).json()
        self.assertEqual((september["source_pages"], september["source_count"], september["unknown_dates"]), (2,5,0))
        self.assertEqual([row["page"] for row in september["rows"]], [1,1,2,2])
        other_month = await (await workbench.request.get(base + "/api/aliyun/invoices?month=2026-12")).json()
        self.assertEqual(other_month["rows"], [])
        retry = {"id": invoices["rows"][0]["id"], "page": 1}
        all_on_page = workbench.locator("#aliyunAll")
        await all_on_page.check()
        await all_on_page.uncheck()
        await workbench.get_by_role("checkbox", name=f"选择发票 {NUMBER}1", exact=True).check()
        await workbench.locator("#aliyunStage").click()
        await expect(workbench.locator("#aliyunMessage")).to_contain_text("已导出 1 张 PDF 到收票目录", timeout=20000)
        delivery = await (await workbench.request.get(base + "/api/intake")).json()
        self.assertEqual([(r["number"], r["status"]) for r in delivery["rows"]], [(NUMBER + "1", "pending")])
        self.assertEqual(await (await workbench.request.get(base + "/api/docs")).json(), [])
        await workbench.get_by_role("checkbox", name=f"选择发票 {NUMBER}1", exact=True).check()
        await workbench.locator("#aliyunNext").click()
        selected = workbench.get_by_role("checkbox", name=f"选择发票 {NUMBER}4", exact=True)
        await selected.check()
        await expect(workbench.locator("#aliyunImport")).to_have_text("导入所选（2）")
        await workbench.locator("#aliyunImport").click()
        await expect(workbench.locator("#aliyunMessage")).to_contain_text("已导入 1 张 PDF 原件", timeout=20000)
        await expect(workbench.locator("#aliyunMessage")).to_contain_text("已保存 1 条开票记录")
        await expect(selected).to_be_disabled()

        docs = await (await workbench.request.get(base + "/api/docs")).json()
        self.assertEqual(len(docs), 2)
        stored = {d["kind"]: d for d in docs}
        original, snapshot = stored["application/pdf"], stored["image/png"]
        self.assertEqual(original["digest"], hashlib.sha256(pdf).hexdigest())
        self.assertIn(NUMBER + "1", original["name"])
        self.assertEqual(snapshot["fields"]["number"], NUMBER + "4")
        self.assertEqual(snapshot["fields"]["supplier"], "示例销售方")
        self.assertEqual(snapshot["fields"]["date"], "2026-09-03")
        self.assertEqual(snapshot["fields"]["total"], "106.00")
        self.assertEqual(snapshot["fields"]["tax"], "6.00")
        detail = await (await workbench.request.get(f"{base}/api/docs/{snapshot['id']}/detail")).json()
        self.assertEqual(detail["source"], "阿里云开票记录")
        self.assertIn("示例购买方", detail["raw"])
        image = await (await workbench.request.get(f"{base}/api/docs/{snapshot['id']}/original")).body()
        self.assertTrue(image.startswith(b"\x89PNG\r\n\x1a\n"))
        self.assertEqual(hashlib.sha256(image).hexdigest(), snapshot["digest"])

        failed = workbench.get_by_role("checkbox", name=f"选择发票 {NUMBER}5", exact=True)
        await failed.check()
        await workbench.locator("#aliyunImport").click()
        await expect(workbench.locator("#aliyunMessage")).to_contain_text("未返回 PDF 原件")
        await expect(failed).to_be_checked()
        await failed.uncheck()
        repeated = await (await workbench.request.post(base + "/api/aliyun/import",
            data={"selected": [retry, {"id": "a" * 64, "page": 2}]})).json()
        self.assertEqual([entry["result"] for entry in repeated], ["duplicate", "error"])
        self.assertEqual(len(await (await workbench.request.get(base + "/api/docs")).json()), 2)
        await workbench.locator("#aliyunPrev").click()
        await expect(workbench.get_by_role("checkbox", name=f"选择发票 {NUMBER}1", exact=True)).to_be_disabled()
        await expect(workbench.get_by_role("checkbox", name=f"选择发票 {NUMBER}2", exact=True)).not_to_be_checked()
        await workbench.get_by_role("button", name=f"查看已导入的发票 {NUMBER}1", exact=True).click()
        await expect(workbench.locator("#reviewDialog")).to_be_visible()
        await expect(workbench.locator("#f-number")).to_have_value(NUMBER + "1")
        await workbench.locator("#reviewDialog .close").click()
        self.assertEqual(visits, {"/invoice/home/record/aliyun": 1})
        self.assertEqual(await source.evaluate("performance.timeOrigin"), source_stamp)
        self.assertEqual(detail_reads, 1)
        await workbench.set_viewport_size({"width": 390, "height": 844})
        await expect(workbench.locator("#aliyunImport")).to_be_visible()
        self.assertTrue(await workbench.evaluate("document.documentElement.scrollWidth <= innerWidth"))
        await workbench.locator('[data-view="review"]').click()
        await expect(workbench.locator("#rows tr")).to_have_count(2)
        source_row = workbench.locator("#rows tr").filter(has_text=NUMBER + "4")
        await source_row.get_by_role("button", name="复核 示例销售方", exact=True).click()
        await expect(workbench.locator('[data-tab="original"]')).to_have_text("来源截图")
