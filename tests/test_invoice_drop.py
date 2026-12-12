import csv
import io
import os
import tempfile
import unittest
import zipfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch

from fastapi.testclient import TestClient
from openpyxl import load_workbook

import app as service
import invoice_drop as drop
from test_invoice_layout import make_invoice
from test_workspace_login import initialize_admin


def package(pdf, amount):
    name = "original.pdf"
    rows = io.StringIO()
    writer = csv.writer(rows)
    writer.writerow(drop.COLUMNS)
    writer.writerow(("2026年8月", "2026-09-03", "示例技术工作室", "106.00", amount, name))
    packed = io.BytesIO()
    with zipfile.ZipFile(packed, "w") as archive:
        archive.writestr(name, pdf)
        archive.writestr("附件/收款说明函.pdf", b"%PDF-attachment")
        archive.writestr(drop.MANIFEST, rows.getvalue().encode("utf-8-sig"))
    return packed.getvalue()


class InvoiceDropTest(unittest.TestCase):
    def test_checked_import_original_allocations_retry_and_approved_export(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(service, "DATA", Path(tmp)), \
                patch.object(service, "workers", ThreadPoolExecutor(max_workers=1)), \
                TestClient(service.app, base_url="http://127.0.0.1") as web:
            initialize_admin(web, Path(tmp))
            pdf = make_invoice("￥6.00")
            archive = package(pdf, "31.75")
            self.assertTrue(drop.publish(tmp, "batch.zip", archive))
            self.assertFalse(drop.publish(tmp, "batch.zip", archive))
            with self.assertRaises(ValueError):
                drop.publish(tmp, "batch.zip", package(pdf, "16.00"))
            drop.publish(tmp, "original.pdf", pdf)
            folder = drop.directory(tmp)
            (folder / "unfinished.crdownload").write_bytes(pdf[:20])
            (folder / "other.pdf").symlink_to(folder.parent / "ledger.sqlite3")
            drop.publish(tmp, "invalid.zip", package(pdf, "107.00"))
            preview = web.get("/api/intake").json()
            if os.name != "nt":
                with patch("app.subprocess.run") as opener:
                    self.assertTrue(web.post("/api/intake/open").json()["ok"])
                    self.assertEqual(opener.call_args.args[0][-1], str(folder))
            self.assertEqual(len(preview["warnings"]), 1)
            self.assertEqual(len(preview["rows"]), 1)
            row = preview["rows"][0]
            self.assertEqual((row["status"], row["amount"], row["periods"]), ("pending", "106.00", {"2026-08": "31.75"}))
            self.assertEqual(web.get("/api/docs").json(), [])
            selected = {"selected": [row["id"]]}
            self.assertEqual(web.post("/api/intake/import", json={"selected": ["missing"]}).json()[0]["result"], "error")
            first = web.post("/api/intake/import", json=selected).json()[0]
            self.assertEqual(first["result"], "imported")
            self.assertEqual(web.post("/api/intake/import", json=selected).json()[0]["result"], "duplicate")
            self.assertEqual(web.get("/api/intake").json()["rows"][0]["status"], "imported")
            doc = web.get(f"/api/docs/{first['doc']}/detail").json()
            self.assertEqual((doc["status"], doc["fields"]["total"], doc["periods"]), ("review", "106.00", {"2026-08": "31.75"}))
            self.assertEqual(web.get(f"/api/docs/{first['doc']}/original").content, pdf)
            self.assertEqual(web.get("/api/export").status_code, 409)
            approved = web.post(f"/api/docs/{first['doc']}/review", json={"fields": doc["fields"], "revision": doc["revision"], "approve": True})
            self.assertEqual(approved.status_code, 200, approved.text)
            book = load_workbook(io.BytesIO(web.get("/api/export").content))
            self.assertEqual(book.worksheets[0]["F2"].value, 106)
            self.assertEqual(book["消费账期"]["D2"].value, 31.75)
            self.assertEqual(drop.download_original(archive, row["number"]), pdf)

    def test_publishing_from_portal_only_stages_a_verified_original(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(service, "DATA", Path(tmp)):
            pdf = make_invoice("￥6.00")
            row = {"number": "20000000000000000001", "amount": "106.00", "date": "2026-09-03"}
            key = service.record_id(row)
            self.assertEqual(service.stage_portal_pdf(key, row, pdf)["result"], "staged")
            self.assertEqual(service.stage_portal_pdf(key, row, pdf)["result"], "already_staged")
            with self.assertRaises(ValueError):
                service.stage_portal_pdf(key, {**row, "amount": "31.75"}, pdf)
            records, warnings = drop.scan(tmp)
            self.assertFalse(warnings)
            self.assertEqual(list(records.values())[0]["periods"], {})

    def test_official_months_require_verified_bill_lines_and_round_trip(self):
        lines = [
            {"bill": "202608", "consumed": "2026-08-01~2026-09-01", "amount": "¥ 31.75"},
            {"bill": "", "consumed": "2026-09-02 16:00:00", "amount": "¥ 74.25"},
        ]
        periods = drop.official_periods(lines, "106.00")
        self.assertEqual(periods, {"2026-08": "31.75", "2026-09": "74.25"})
        self.assertEqual(drop.official_periods(lines[:1], "106.00"), {})
        self.assertEqual(drop.official_periods([{**lines[0], "bill": ""}], "31.75"), {})
        pdf = make_invoice("￥6.00")
        record = {**drop.invoice(pdf), "periods": periods}
        with tempfile.TemporaryDirectory() as tmp, patch.object(service, "DATA", Path(tmp)):
            key = service.record_id(record)
            self.assertEqual(service.stage_portal_pdf(key, record, pdf)["result"], "staged")
            self.assertEqual(service.stage_portal_pdf(key, record, pdf)["result"], "already_staged")
            rows, warnings = drop.scan(tmp)
            self.assertFalse(warnings)
            self.assertEqual(list(rows.values())[0]["periods"], periods)
