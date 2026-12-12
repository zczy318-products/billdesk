import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from fastapi.testclient import TestClient

import app
from test_pre_erp import Immediate, text_pdf
from test_workspace_login import initialize_admin


class InternationalInboxTest(unittest.TestCase):
    def setUp(self):
        data = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.object(app, "DATA", data))
        self.enterContext(patch.object(app, "workers", Immediate()))
        self.web = self.enterContext(TestClient(app.app, base_url="http://127.0.0.1"))
        initialize_admin(self.web, data)

    def upload(self, name, data):
        result = self.web.post("/api/import", files={"file": (name, data, "application/octet-stream")})
        result.raise_for_status()
        return result.json()["id"]

    def detail(self, doc):
        result = self.web.get(f"/api/docs/{doc}/detail")
        result.raise_for_status()
        return result.json()

    def approve(self, doc, **edits):
        r = self.detail(doc)
        return self.web.post(f"/api/docs/{doc}/review", json={
            "fields": {**r["fields"], "category": "技术服务", **edits},
            "revision": r["revision"], "approve": True,
        })

    def test_local_expense_preserves_fields_without_assuming_currency(self):
        lines = ["供应商：示例科技公司", "账单编号：INV-9168", "账单日期：2026-11-02", "含税总额：418.00"]
        for currency in ("", "CAD"):
            doc = self.upload("expense.pdf", text_pdf(lines + (["币种：" + currency] if currency else [])))
            fields = self.detail(doc)["fields"]
            self.assertEqual((fields["number"], fields["supplier"], fields["total"], fields["currency"]),
                             ("INV-9168", "示例科技公司", "418.00", currency))
        doc = self.upload("quote.pdf", text_pdf(["报价单", "增值税"] + lines))
        self.assertEqual(self.detail(doc)["fields"]["document_type"], "quote")

    def test_editing_party_or_tags_never_confirms_an_unresolved_owner(self):
        def register(name, tax):
            response = self.web.post("/api/clients", json={"name": name, "tax_id": tax})
            response.raise_for_status()
            return str(response.json()["id"])

        a = register("客户甲", "91310000123456789A")
        b = register("客户乙", "91310000987654321B")
        source = ["电子发票（普通发票）", "开票日期：2026年12月09日", "发票号码：26330000123456789011",
                  "购买方名称：客户甲", "购买方纳税人识别号：91310000123456789A",
                  "销售方名称：示例软件公司", "项目名称：云服务器", "价税合计（小写）：￥106.00"]
        pdf = text_pdf(source)
        doc = self.upload("example.pdf", pdf)
        r = self.detail(doc)
        self.assertEqual(r["fields"]["client_id"], a)
        duplicate = self.web.post("/api/import", files={"file": ("example.pdf", pdf)},
                                  data={"client_hint": b})
        self.assertEqual(duplicate.status_code, 409)
        self.assertIn("客户甲", duplicate.text)

        def save(row, edits, approve=False, **extras):
            return self.web.post(f"/api/docs/{doc}/review", json={"revision": row["revision"],
                "fields": {**row["fields"], **edits}, "approve": approve, **extras})

        corrected = {"buyer": "客户乙", "buyer_tax_id": "91310000987654321B"}
        self.assertEqual(save(r, corrected, approve=True).status_code, 422)
        save(r, corrected).raise_for_status()
        conflict = self.detail(doc)
        self.assertEqual(conflict["classification"]["status"], "conflict")
        save(conflict, {"tags": "待检查,项目甲"}).raise_for_status()
        tagged = self.detail(doc)
        self.assertEqual(tagged["classification"]["status"], "conflict")
        self.assertEqual(save(tagged, {}, approve=True).status_code, 422)
        preview = {"fields": {**tagged["fields"], "client_id": b}}
        path = f"/api/docs/{doc}/issues"
        self.assertTrue(self.web.post(path, json=preview).json()["issues"])
        self.assertEqual(self.web.post(path, json={**preview, "confirm_client": True}).json()["issues"], [])
        save(tagged, {"client_id": b}, approve=True, confirm_client=True).raise_for_status()
        final = self.detail(doc)
        self.assertEqual((final["fields"]["client_id"], final["fields"]["direction"]), (b, "purchase"))

    def test_cross_format_originals_and_conflict(self):
        xml = """<EInvoice><Header><EIid>26331000000000000001</EIid></Header>
          <EInvoiceData><SellerInformation><SellerName>示例科技公司</SellerName></SellerInformation>
          <BasicInformation><TotalTax-includedAmount>106.00</TotalTax-includedAmount>
          <TotalTaxAm>6.00</TotalTaxAm></BasicInformation></EInvoiceData>
          <TaxSupervisionInfo><InvoiceNumber>26331000000000000001</InvoiceNumber>
          <IssueTime>2026-11-01</IssueTime></TaxSupervisionInfo></EInvoice>""".encode()
        doc = self.upload("document.xml", xml)
        lines = ["电子发票（普通发票）", "发票号码：26331000000000000001", "开票日期：2026年11月1日",
                 "销售方名称：示例科技公司", "合计税额：6.00"]
        pdf = text_pdf(lines + ["价税合计（小写）：￥106.00"])
        self.upload("original.pdf", pdf)
        self.upload("original-again.pdf", pdf)
        self.assertEqual(len(self.web.get("/api/docs").json()), 1)
        detail = self.detail(doc)
        self.assertIn("TotalTax-includedAmount", detail["raw"])
        self.assertEqual(len(detail["attachments"]), 1)
        attachment = detail["attachments"][0]["id"]
        self.assertEqual(self.web.get(f"/api/docs/{doc}/attachments/{attachment}").content, pdf)
        self.upload("conflicting.pdf", text_pdf(lines + ["价税合计（小写）：￥999.00"]))
        self.assertTrue(self.detail(doc)["mismatch"])
        self.assertEqual(self.approve(doc).status_code, 422)

    def test_unknown_currency_cannot_post_and_estimate_cannot_change_type(self):
        common = ["From: Willow Ltd", "Invoice number: W-400", "Invoice date: 2026-10-04"]
        invoice = self.upload("cloud.pdf", text_pdf(["Invoice", *common, "Invoice total: $99.00", "Balance due: $0.00"]))
        self.assertEqual(self.detail(invoice)["fields"]["currency"], "")
        self.assertEqual(self.detail(invoice)["fields"]["total"], "99.00")
        self.assertEqual(self.approve(invoice).status_code, 422)
        self.assertEqual(self.approve(invoice, currency="CAD").status_code, 200)
        quote = self.upload("estimate.pdf", text_pdf(["Estimate", *common, "Total: EUR 50.00"]))
        self.assertEqual(self.detail(quote)["fields"]["document_type"], "quote")
        self.assertEqual(self.approve(quote, document_type="invoice", number="NEW-NUM").status_code, 422)
