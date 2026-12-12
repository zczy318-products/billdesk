import io
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

from fastapi.testclient import TestClient

import app as service
from odoo_vendor_bills import OdooWorkError, parse_bill
from processing import EMPTY, fields_from_parser, sniff_document
from test_pre_erp import Immediate
from test_workspace_login import initialize_admin


def ofd_bytes():
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        archive.writestr("OFD.xml", "<ofd/>")
    return buffer.getvalue()


class SniffAndCurrencyTest(unittest.TestCase):
    def test_sniff_rejects_markup_and_accepts_ofd(self):
        self.assertEqual(sniff_document(b"%PDF-1.7"), "application/pdf")
        self.assertEqual(sniff_document(b"<?xml version='1.0'?><Invoice/>"), "application/xml")
        self.assertEqual(sniff_document(b"<!DOCTYPE foo [<!ENTITY xxe SYSTEM 'file:///etc/passwd'>]>"), "")
        self.assertEqual(sniff_document(ofd_bytes()), "application/ofd")
        self.assertEqual(sniff_document(b"not a bill"), "")

    def test_bare_dollar_is_not_usd(self):
        fields = fields_from_parser(
            {"currency": "USD", "supplier": "Acme", "document_type": "invoice", "total": "10.00"},
            "Total $10.00",
        )
        self.assertEqual(fields["currency"], "")
        verified = fields_from_parser(
            {"currency": "USD", "document_type": "invoice", "total": "10.00"},
            "Currency USD\nTotal 10.00",
        )
        self.assertEqual(verified["currency"], "USD")

    def test_missing_currency_key_migrates_and_blank_does_not(self):
        self.assertEqual(service.present_fields({"supplier": "旧供应商", "total": "1.00"})["currency"], "CNY")
        self.assertEqual(service.present_fields({"supplier": "新供应商", "currency": ""})["currency"], "")
        self.assertEqual(service.present_fields({"supplier": "新供应商", "currency": "$"})["currency"], "")


class IntakeServiceTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.patches = [
            patch.object(service, "DATA", Path(self.tmp.name)),
            patch.object(service, "workers", Immediate()),
        ]
        for item in self.patches:
            item.start()
        self.web = TestClient(service.app, base_url="http://127.0.0.1")
        self.web.__enter__()
        initialize_admin(self.web, Path(self.tmp.name))

    def tearDown(self):
        self.web.__exit__(None, None, None)
        for item in reversed(self.patches):
            item.stop()
        self.tmp.cleanup()

    def _invoice(self, **overrides):
        fields = dict(
            EMPTY, supplier="北窗纸业", number="INV-9001", date="2026-05-02",
            item="打印纸", category="办公采购", total="20.00", tax="1.20",
            currency="CNY", document_type="invoice",
        )
        fields.update(overrides)
        return fields

    def _upload(self, name, payload, fields):
        with patch("app.read_document", return_value=("原文", "PDF 文本", 1, fields)):
            response = self.web.post("/api/import", files={"file": (name, payload, "application/pdf")})
        self.assertEqual(response.status_code, 200, response.text)
        return response.json()

    def test_matching_original_attaches_once_and_mismatch_does_not_duplicate_money(self):
        fields = self._invoice()
        first = self._upload("invoice.pdf", b"%PDF-1.4\nfirst\n%%EOF", fields)
        second = self._upload("invoice.xml", b"<EInvoice><Header/></EInvoice>", fields)
        detail = self.web.get(f"/api/docs/{first['id']}/detail").json()
        linked = self.web.get(f"/api/docs/{second['id']}/detail").json()
        self.assertEqual(linked["status"], "linked")
        self.assertEqual(len(detail["attachments"]), 1)
        attachment_id = detail["attachments"][0]["id"]
        downloaded = self.web.get(f"/api/docs/{first['id']}/attachments/{attachment_id}")
        self.assertEqual(downloaded.status_code, 200)
        self.assertEqual(downloaded.content, b"<EInvoice><Header/></EInvoice>")
        again = self._upload("invoice.xml", b"<EInvoice><Header/></EInvoice>", fields)
        self.assertEqual(again["result"], "duplicate")
        self.assertEqual(len(self.web.get(f"/api/docs/{first['id']}/attachments").json()["attachments"]), 1)
        anonymous = TestClient(service.app, base_url="http://127.0.0.1")
        self.assertEqual(anonymous.get(f"/api/docs/{first['id']}/attachments/{attachment_id}").status_code, 401)

        clash = self._upload("clash.xml", b"<EInvoice><Header>Conflict</Header></EInvoice>", self._invoice(total="99.00"))
        flagged = self.web.get(f"/api/docs/{first['id']}/detail").json()
        other = self.web.get(f"/api/docs/{clash['id']}/detail").json()
        self.assertTrue(flagged["mismatch"])
        self.assertEqual(other["status"], "mismatch")
        self.assertEqual(len(flagged["attachments"]), 1)

    def test_blocked_type_stays_blocked_and_ofd_is_stored_only(self):
        quoted = self._upload("quote.pdf", b"%PDF-1.4\nquote\n%%EOF", self._invoice(document_type="quote"))
        detail = self.web.get(f"/api/docs/{quoted['id']}/detail").json()
        edited = dict(detail["fields"], document_type="invoice")
        blocked = self.web.post(f"/api/docs/{quoted['id']}/review", json={
            "fields": edited, "revision": detail["revision"], "approve": True,
        })
        self.assertEqual(blocked.status_code, 422, blocked.text)
        self.assertIn("不能入账", blocked.text)
        saved = self.web.get(f"/api/docs/{quoted['id']}/detail").json()
        self.assertEqual(saved["fields"]["document_type"], "quote")

        stored = self.web.post("/api/import", files={"file": ("ticket.ofd", ofd_bytes(), "application/octet-stream")})
        self.assertEqual(stored.status_code, 200, stored.text)
        ofd = self.web.get(f"/api/docs/{stored.json()['id']}/detail").json()
        self.assertEqual(ofd["fields"]["document_type"], "unsupported")
        self.assertEqual(ofd["source"], "OFD 原件")
        rejected = self.web.post(f"/api/docs/{stored.json()['id']}/review", json={
            "fields": dict(ofd["fields"], document_type="invoice", currency="CNY", supplier="甲",
                           date="2026-05-02", number="OFD-1", item="纸", category="办公采购",
                           total="1.00", tax="0.00"),
            "revision": ofd["revision"], "approve": True,
        })
        self.assertEqual(rejected.status_code, 422, rejected.text)

    def test_verified_foreign_currency_is_not_banned_and_odoo_stops_first(self):
        foreign = self._upload(
            "usd.pdf", b"%PDF-1.4\nusd\n%%EOF",
            self._invoice(currency="USD", supplier="Acme", number="USD-1"),
        )
        detail = self.web.get(f"/api/docs/{foreign['id']}/detail").json()
        self.assertNotIn("外币", "".join(detail["issues"]))
        self.assertIn("币种", "".join(self.web.post(
            f"/api/docs/{foreign['id']}/issues",
            json={"fields": dict(detail["fields"], currency="$")},
        ).json()["issues"]))
        approved = self.web.post(f"/api/docs/{foreign['id']}/review", json={
            "fields": detail["fields"], "revision": detail["revision"], "approve": True,
        })
        self.assertEqual(approved.status_code, 200, approved.text)
        with self.assertRaises(OdooWorkError) as raised:
            parse_bill(detail["fields"])
        self.assertIn("人民币", str(raised.exception))
        legacy = parse_bill({
            "supplier": "沪东文具商行", "number": "24317000000987654321", "total": "106.00",
            "tax": "6.00", "item": "技术服务费", "category": "技术服务", "date": "2026-03-18",
        })
        self.assertEqual(legacy["gross"], 10600)
        with self.assertRaises(OdooWorkError):
            parse_bill(dict(legacy and {
                "supplier": "沪东文具商行", "number": "N-2", "total": "106.00", "tax": "USD 6",
                "item": "技术服务费", "date": "2026-03-18", "currency": "CNY",
            }))


if __name__ == "__main__":
    unittest.main()
