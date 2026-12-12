import concurrent.futures
import csv
import io
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from fastapi.testclient import TestClient
from openpyxl import load_workbook
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.cidfonts import UnicodeCIDFont
from reportlab.pdfgen import canvas

import app as service
from processing import EMPTY, approval_issues, extract, suggest_category
from test_invoice_layout import make_invoice
from test_workspace_login import initialize_admin
import invoice_drop as drop


PLAIN_INVOICE = """电子发票（普通发票）
发票号码：24317000000987654321
开票日期：2026年03月18日
购买方信息
名称：青屿科技有限公司
纳税人识别号：91310000MA0BUYER01
销售方信息
名称：沪东文具商行
纳税人识别号：91310000MA0SELLER1
商品名称：打印纸
金额：100.00
税额：13.00
价税合计（大写）：壹佰壹拾叁圆整
（小写）：¥113.00
"""


def text_pdf(lines):
    buffer = io.BytesIO()
    pdf = canvas.Canvas(buffer, pagesize=(600, 800))
    pdfmetrics.registerFont(UnicodeCIDFont("STSong-Light"))
    pdf.setFont("STSong-Light", 12)
    y = 760
    for line in lines:
        pdf.drawString(48, y, line)
        y -= 22
    pdf.save()
    return buffer.getvalue()


class Immediate(concurrent.futures.ThreadPoolExecutor):
    """Run submitted work inline and still satisfy the event-loop executor contract."""

    def __init__(self):
        super().__init__(max_workers=1)

    def submit(self, fn, *args, **kwargs):
        future = concurrent.futures.Future()
        try:
            future.set_result(fn(*args, **kwargs))
        except Exception as error:
            future.set_exception(error)
        return future


class ExtractionTest(unittest.TestCase):
    def test_common_invoice_keeps_seller_and_labeled_totals(self):
        fields = extract(PLAIN_INVOICE)
        self.assertEqual(fields["supplier"], "沪东文具商行")
        self.assertNotIn("青屿科技", fields["supplier"])
        self.assertEqual(fields["number"], "24317000000987654321")
        self.assertEqual(fields["date"], "2026-03-18")
        self.assertEqual(fields["item"], "打印纸")
        self.assertEqual(fields["total"], "113.00")
        self.assertEqual(fields["tax"], "13.00")
        self.assertEqual(fields["category"], "办公采购")
        self.assertEqual(suggest_category(fields["item"]), ("办公采购", "依据「打印纸」建议为办公采购"))

    def test_seller_before_buyer_and_buyer_only_stays_blank(self):
        swapped = PLAIN_INVOICE.replace(
            "购买方信息\n名称：青屿科技有限公司\n纳税人识别号：91310000MA0BUYER01\n"
            "销售方信息\n名称：沪东文具商行\n纳税人识别号：91310000MA0SELLER1",
            "销售方信息\n名称：沪东文具商行\n纳税人识别号：91310000MA0SELLER1\n"
            "购买方信息\n名称：青屿科技有限公司\n纳税人识别号：91310000MA0BUYER01",
        )
        self.assertEqual(extract(swapped)["supplier"], "沪东文具商行")
        buyer_only = PLAIN_INVOICE.replace("销售方信息\n名称：沪东文具商行\n", "购买方信息\n名称：另一购买方\n")
        self.assertEqual(extract(buyer_only)["supplier"], "")
        self.assertEqual(extract("购买方名称：上海销售公司\n销售方名称：沪东文具商行")["supplier"], "沪东文具商行")

    def test_ambiguous_or_missing_values_stay_blank(self):
        self.assertEqual(extract(PLAIN_INVOICE + "\n发票号码：11112222333344445555")["number"], "")
        self.assertEqual(extract("价税合计（小写）：¥10.00\n价税合计（小写）：¥12.00")["total"], "")
        self.assertEqual(extract("税额：1.00\n税额：2.50\n价税合计（小写）：¥3.50")["tax"], "")
        self.assertEqual(extract("税额：1.00\n税额：2.50\n合计税额：3.50")["tax"], "3.50")
        self.assertEqual(extract("开票日期：2026年02月30日\n商品名称：运费")["date"], "")
        self.assertEqual(extract("打印日期：2026年01月01日\n开票日期：2026年03月18日")["date"], "2026-03-18")
        self.assertEqual(extract("开票日期：2026年03月18日\n开票日期：2026年04月01日")["date"], "")
        self.assertEqual(extract("日期：2026-1201")["date"], "2026-12-01")
        self.assertEqual(extract("商品名称：办公运费")["category"], "")
        self.assertIn("多个", suggest_category("办公运费")[1])
        self.assertEqual(extract("供应商：青屿办公用品有限公司\n日期：2026年12月1日\n商品名称：打印纸\n"
                                 "价税合计（大写）：壹仟元\n（小写）\n￥1,280.00\n税额：73.00")["total"], "1280.00")

    def test_pdf_text_fallback_reads_the_same_invoice(self):
        payload = text_pdf(PLAIN_INVOICE.splitlines())
        _raw, source, pages, fields = service.read_document(payload, "application/pdf", lambda _info: None)
        self.assertEqual((source, pages), ("PDF 文本", 1))
        self.assertEqual(fields["supplier"], "沪东文具商行")
        self.assertEqual(fields["total"], "113.00")
        self.assertEqual(fields["number"], "24317000000987654321")

    def test_approval_issues_list_every_reason(self):
        issues = approval_issues(dict(EMPTY), "发票号码：ABC123\n发票号码：XYZ789", duplicate=True)
        self.assertIn("缺少供应商", issues)
        self.assertIn("日期缺失或无效", issues)
        self.assertIn("请选择类别", issues)
        self.assertIn("含税金额缺失或格式无效", issues)
        self.assertIn("同一供应商已有此编号的已复核单据", issues)
        self.assertTrue(any("多个单据编号" in item for item in issues))


class PreErpServiceTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.data = Path(self.tmp.name)
        self.patches = [
            patch.object(service, "DATA", self.data),
            patch.object(service, "workers", Immediate()),
        ]
        for item in self.patches:
            item.start()
        self.web = TestClient(service.app, base_url="http://127.0.0.1")
        self.web.__enter__()
        initialize_admin(self.web, self.data)

    def tearDown(self):
        self.web.__exit__(None, None, None)
        for item in reversed(self.patches):
            item.stop()
        self.tmp.cleanup()

    def test_file_outcomes_and_retry_do_not_duplicate_successes(self):
        png = (service.ROOT / "mobile/assets/samples/freight.png").read_bytes()
        held = []

        def capture(fn, *args, **kwargs):
            held.append(args[0] if args else None)

            class Idle:
                def result(self, timeout=None):
                    return None

            return Idle()

        with patch.object(service.workers, "submit", side_effect=capture):
            first = self.web.post("/api/import", files={"file": ("freight.png", png, "image/png")})
            again = self.web.post("/api/import", files={"file": ("freight.png", png, "image/png")})
            rejected = self.web.post("/api/import", files={"file": ("notes.txt", b"not a bill", "text/plain")})
            self.assertEqual(first.status_code, 200, first.text)
            self.assertEqual(first.json()["result"], "imported")
            self.assertEqual(again.json()["result"], "duplicate")
            self.assertTrue(again.json()["duplicate"])
            self.assertEqual(rejected.status_code, 415)
            self.assertEqual(len(self.web.get("/api/docs").json()), 1)
            with service.db() as conn:
                conn.execute("UPDATE docs SET status='failed', detail='ocr failed' WHERE id=?", (first.json()["id"],))
            retried = self.web.post("/api/import", files={"file": ("freight.png", png, "image/png")})
        self.assertEqual(retried.json()["id"], first.json()["id"])
        self.assertTrue(retried.json()["retried"])
        self.assertEqual(retried.json()["result"], "imported")
        self.assertNotIn("duplicate", retried.json())
        self.assertEqual(len(self.web.get("/api/docs").json()), 1)
        self.assertEqual(held, [first.json()["id"], first.json()["id"]])

    def test_directory_batch_reports_each_file_and_retries_only_the_failure(self):
        pdf = make_invoice("￥6.00")
        drop.publish(self.data, "ready.pdf", pdf)
        row = self.web.get("/api/intake").json()["rows"][0]
        batch = self.web.post("/api/intake/import", json={"selected": [row["id"], "missing-file"]}).json()
        by_id = {item["id"]: item for item in batch}
        self.assertEqual(by_id[row["id"]]["result"], "imported")
        self.assertEqual(by_id["missing-file"]["result"], "error")
        self.assertEqual(len(self.web.get("/api/docs").json()), 1)
        repeated = self.web.post("/api/intake/import", json={"selected": [row["id"]]}).json()[0]
        self.assertEqual(repeated["result"], "duplicate")
        self.assertEqual(len(self.web.get("/api/docs").json()), 1)
        retried = self.web.post("/api/intake/import", json={"selected": ["missing-file"]}).json()[0]
        self.assertEqual(retried["result"], "error")
        self.assertEqual(len(self.web.get("/api/docs").json()), 1)
        original = self.web.get(f"/api/docs/{by_id[row['id']]['doc']}/original")
        self.assertEqual(original.status_code, 200)
        self.assertEqual(original.content, pdf)

    def test_review_blocks_and_exports_share_approved_rows(self):
        fields = dict(EMPTY, supplier="沪东运输公司", item="国内运费", total="10.50", tax="0.60",
                      date="2026-03-18", number="YD-1001", category="物流运输",
                      currency="CNY", document_type="invoice")

        def fake_read(_data, _kind, _progress):
            return "商品名称：国内运费\n供应商：沪东运输公司\n", "PDF 文本", 1, dict(fields)

        with patch("app.read_document", side_effect=fake_read):
            first = self.web.post(
                "/api/import",
                files={"file": ("waybill.pdf", b"%PDF-1.4\nfreight-a\n%%EOF", "application/pdf")},
            ).json()
            second = self.web.post(
                "/api/import",
                files={"file": ("waybill-copy.pdf", b"%PDF-1.4\nfreight-b\n%%EOF", "application/pdf")},
            ).json()
        self.assertNotEqual(first["id"], second["id"])
        detail = self.web.get(f"/api/docs/{first['id']}/detail").json()
        self.assertEqual(detail["fields"]["category"], "物流运输")
        self.assertIn("运费", detail["category_basis"])
        self.assertFalse(detail["category_manual"])
        with patch("urllib.request.OpenerDirector.open", side_effect=OSError("model down")):
            suggestion = self.web.post(f"/api/docs/{first['id']}/suggest").json()
        self.assertEqual(suggestion["manual"], False)
        self.assertEqual(suggestion["fields"]["category"], "物流运输")
        self.assertIn("运费", suggestion["basis"])
        edited = dict(detail["fields"], category="办公采购", supplier='=CMD()')
        saved = self.web.post(f"/api/docs/{first['id']}/review", json={
            "fields": edited, "revision": detail["revision"], "approve": False, "category_manual": True,
        })
        self.assertEqual(saved.status_code, 200, saved.text)
        with patch("urllib.request.OpenerDirector.open", side_effect=OSError("model down")):
            locked = self.web.post(f"/api/docs/{first['id']}/suggest").json()
        self.assertTrue(locked["manual"])
        self.assertEqual(locked["fields"], {})
        self.assertIn("人工选择", locked["basis"])
        self.assertEqual(self.web.get(f"/api/docs/{first['id']}/detail").json()["fields"]["category"], "办公采购")
        latest = self.web.get(f"/api/docs/{first['id']}/detail").json()
        blocked = self.web.post(f"/api/docs/{first['id']}/issues", json={"fields": dict(latest["fields"], total="10.5.1", supplier="")})
        self.assertEqual(blocked.status_code, 200)
        self.assertIn("缺少供应商", blocked.json()["issues"])
        self.assertIn("含税金额缺失或格式无效", blocked.json()["issues"])
        approved = self.web.post(f"/api/docs/{first['id']}/review", json={
            "fields": latest["fields"], "revision": latest["revision"], "approve": True, "category_manual": True,
        })
        self.assertEqual(approved.status_code, 200, approved.text)
        retry = self.web.post(f"/api/docs/{first['id']}/review", json={
            "fields": latest["fields"], "revision": latest["revision"], "approve": True,
        })
        self.assertEqual(retry.status_code, 409)
        other = self.web.get(f"/api/docs/{second['id']}/detail").json()
        duplicate = self.web.post(f"/api/docs/{second['id']}/issues", json={
            "fields": dict(other["fields"], supplier="=CMD()", number="YD-1001"),
        }).json()["issues"]
        self.assertIn("同一供应商已有此编号的已复核单据", duplicate)
        spaced = self.web.post(f"/api/docs/{second['id']}/issues", json={
            "fields": dict(other["fields"], supplier="= CMD()", number="yd-1001"),
        }).json()["issues"]
        self.assertIn("同一供应商已有此编号的已复核单据", spaced)
        rejected = self.web.post(f"/api/docs/{second['id']}/review", json={
            "fields": dict(other["fields"], supplier="=CMD()", number="YD-1001"),
            "revision": other["revision"], "approve": True,
        })
        self.assertEqual(rejected.status_code, 422)
        self.assertEqual(self.web.get(f"/api/docs/{second['id']}/original").status_code, 200)
        self.assertEqual(self.web.get("/api/export").status_code, 200)
        sheet = load_workbook(io.BytesIO(self.web.get("/api/export").content)).active
        self.assertEqual(sheet.max_row, 2)
        self.assertEqual(sheet["C2"].value, "'=CMD()")
        self.assertEqual(sheet["F2"].value, 10.5)
        csv_response = self.web.get("/api/export.csv")
        self.assertEqual(csv_response.status_code, 200)
        self.assertTrue(csv_response.content.startswith("\ufeff".encode()))
        text = csv_response.content.decode("utf-8-sig")
        rows = list(csv.reader(io.StringIO(text)))
        self.assertEqual(rows[0][2], "供应商")
        self.assertEqual(len(rows), 2)
        self.assertEqual(rows[1][0], "YD-1001")
        self.assertEqual(rows[1][1], "2026-03-18")
        self.assertEqual(rows[1][2], "'=CMD()")
        self.assertEqual(rows[1][3], "国内运费")
        self.assertEqual(rows[1][5], "10.50")
        self.assertEqual(rows[1][6], "0.60")
        self.assertNotIn("waybill-copy.pdf", text)
