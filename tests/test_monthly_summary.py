"""Monthly summary workbook: entity and category totals, input VAT and month listing."""
import io
import sqlite3
import unittest

from fastapi.testclient import TestClient
from openpyxl import load_workbook

import app as service
import test_classification_api as base
from test_classification_api import A, B, OTHER, SELLER, einvoice

HOSTILE = ("=HYPERLINK(\"http://example.invalid\",\"x\")", "91310000MA0HOSTILE")
DATA_START = 4


def values(sheet, start=DATA_START):
    return [[cell.value for cell in row] for row in sheet.iter_rows(min_row=start)]


def money(value):
    return None if value is None else round(float(value), 2)


class MonthlySummaryTest(unittest.TestCase):
    setUp = base.ClassificationApiTest.setUp
    next_number = base.ClassificationApiTest.next_number
    register = base.ClassificationApiTest.register
    upload = base.ClassificationApiTest.upload
    detail = base.ClassificationApiTest.detail
    review = base.ClassificationApiTest.review

    def approve(self, buyer=A, seller=SELLER, approved="2026-11-28T10:00:00+08:00", **edits):
        number = self.next_number()
        row = self.detail(self.upload(f"{number}.xml", einvoice(number, buyer=buyer, seller=seller)))
        response = self.review(row, edits, approve=True)
        self.assertEqual(response.status_code, 200, response.text)
        conn = sqlite3.connect(self.data / "ledger.sqlite3")
        with conn:
            conn.execute("UPDATE docs SET approved=? WHERE id=?", (approved, row["id"]))
        conn.close()
        stored = self.detail(row["id"])
        self.assertEqual(stored["status"], "approved")
        return stored

    def seed(self):
        unassigned = self.approve(
            buyer=OTHER, date="2026-11-12", category="物流运输", total="10.60", tax="0.60", subtotal="10.00",
        )
        self.assertEqual(unassigned["fields"]["client_id"], "")
        self.owner_a = self.register(A)
        self.owner_b = self.register(B)
        docs = {"u1": unassigned}
        docs["a1"] = self.approve(
            date="2026-11-03", category="云服务费", invoice_kind="专用发票",
            total="106.00", tax="6.00", subtotal="100.00", approved="2027-01-02T09:00:00+08:00",
        )
        docs["a2"] = self.approve(
            date="2026-11-10", category="办公采购", invoice_kind="专用发票", total="212.00", tax="12.00", subtotal="",
        )
        docs["a3"] = self.approve(date="2026-11-15", category="云服务费")
        docs["a4"] = self.approve(
            seller=HOSTILE, date="2026-11-20", category="办公采购", invoice_kind="",
            total="53.00", tax="3.00", subtotal="50.00",
        )
        docs["a5"] = self.approve(
            buyer=OTHER, seller=A, date="2026-11-05", category="云服务费", invoice_kind="专用发票",
            total="1060.00", tax="60.00", subtotal="1000.00",
        )
        docs["a6"] = self.approve(
            date="2026-11-25", category="其他", invoice_kind="普通发票", total="100.00", tax="", subtotal="",
        )
        docs["b1"] = self.approve(
            buyer=B, date="2026-11-08", category="技术服务", invoice_kind="专用发票", currency="USD",
            total="50.00", tax="0.00", subtotal="50.00",
        )
        docs["d1"] = self.approve(approved="2026-11-30T10:00:00+08:00")
        self.assertEqual(docs["a5"]["fields"]["direction"], "sale")
        self.assertEqual(docs["a3"]["fields"]["invoice_kind"], "数电发票")
        self.assertEqual(docs["b1"]["fields"]["client_id"], str(self.owner_b["id"]))
        return docs

    def book(self, **params):
        response = self.web.get("/api/export/monthly", params=params)
        self.assertEqual(response.status_code, 200, response.text)
        return response, load_workbook(io.BytesIO(response.content))

    def summary_rows(self, book):
        return [
            [row[0], row[1], row[2], row[3], money(row[4]), money(row[5]), money(row[6]), row[7]]
            for row in values(book["月度汇总"])
        ]

    def test_entity_category_totals_unassigned_and_currencies(self):
        self.seed()
        response, book = self.book(month="2026-11")
        self.assertEqual(response.headers["content-disposition"], "attachment; filename=billdesk-monthly-2026-11.xlsx")
        self.assertEqual(book.sheetnames, ["月度汇总", "按供应商", "专票进项税", "票种待确认", "明细"])
        sheet = book["月度汇总"]
        caption = sheet["A1"].value
        for part in ("月份：2026-11", "口径：按开票日期", "筛选：无", "生成时间：", "单据：8 张"):
            self.assertIn(part, caption)
        self.assertEqual([cell.value for cell in sheet[3]], service.MONTHLY_SUMMARY_HEADERS)
        self.assertTrue(sheet["A3"].font.bold)
        self.assertEqual(sheet["A3"].fill.fgColor.rgb[-6:], "33352F")
        missing = "1 张缺少不含税金额，未计入；1 张未识别税额"
        self.assertEqual(self.summary_rows(book), [
            [A[0], "办公采购", "CNY", 2, 250.0, 15.0, 265.0, None],
            [A[0], "其他", "CNY", 1, 0.0, 0.0, 100.0, missing],
            [A[0], "云服务费", "CNY", 3, 1200.0, 72.0, 1272.0, None],
            [A[0], "小计", "CNY", 6, 1450.0, 87.0, 1637.0, missing],
            ["未归属", "物流运输", "CNY", 1, 10.0, 0.6, 10.6, None],
            ["未归属", "小计", "CNY", 1, 10.0, 0.6, 10.6, None],
            ["合计（CNY）", None, "CNY", 7, 1460.0, 87.6, 1647.6, missing],
            [B[0], "技术服务", "USD", 1, 50.0, 0.0, 50.0, None],
            [B[0], "小计", "USD", 1, 50.0, 0.0, 50.0, None],
            ["合计（USD）", None, "USD", 1, 50.0, 0.0, 50.0, None],
        ])
        self.assertIsInstance(sheet["G4"].value, (int, float))
        self.assertEqual(sheet["G4"].number_format, "#,##0.00")
        self.assertTrue(sheet["A7"].font.bold)

        suppliers = [[r[0], r[1], r[2], r[3], r[4], money(r[5]), money(r[6])] for r in values(book["按供应商"])]
        self.assertEqual(suppliers, [
            [A[0], A[0], A[1], "CNY", 1, 1060.0, 60.0],
            [A[0], SELLER[0], SELLER[1], "CNY", 4, 524.0, 24.0],
            [A[0], "'" + HOSTILE[0], HOSTILE[1], "CNY", 1, 53.0, 3.0],
            ["未归属", SELLER[0], SELLER[1], "CNY", 1, 10.6, 0.6],
            [B[0], SELLER[0], SELLER[1], "USD", 1, 50.0, 0.0],
        ])

        detail = book["明细"]
        self.assertEqual([cell.value for cell in detail[1]], service.EXPORT_HEADERS)
        self.assertEqual(detail.max_row, 9)

    def test_special_invoices_feed_input_tax_and_unspecified_kinds_wait(self):
        docs = self.seed()
        _response, book = self.book(month="2026-11")
        vat = book["专票进项税"]
        self.assertEqual([cell.value for cell in vat[3]], service.INPUT_VAT_HEADERS)
        rows = [[r[0], r[1], r[2], r[3], money(r[4]), money(r[5]), r[6]] for r in values(vat)]
        self.assertEqual([row[0] for row in rows], [
            docs["a1"]["fields"]["number"], docs["a2"]["fields"]["number"], "小计", "合计",
        ])
        self.assertEqual(rows[0][1].date().isoformat(), "2026-11-03")
        self.assertEqual(vat["B4"].number_format, "yyyy-mm-dd")
        self.assertEqual(rows[0][2:], [SELLER[0], SELLER[1], 100.0, 6.0, A[0]])
        self.assertEqual(rows[1][4:6], [200.0, 12.0])
        self.assertEqual(rows[2][4:], [300.0, 18.0, A[0]])
        self.assertEqual(rows[3][4:], [300.0, 18.0, "2 张"])
        numbers = {row[0] for row in rows}
        self.assertNotIn(docs["a5"]["fields"]["number"], numbers)
        self.assertNotIn(docs["b1"]["fields"]["number"], numbers)
        self.assertNotIn(docs["a3"]["fields"]["number"], numbers)

        pending = book["票种待确认"]
        self.assertEqual([cell.value for cell in pending[3]], service.PENDING_KIND_HEADERS)
        rows = values(pending)
        self.assertEqual([row[0] for row in rows], [
            docs["a3"]["fields"]["number"], docs["a4"]["fields"]["number"], docs["u1"]["fields"]["number"], "合计",
        ])
        self.assertEqual([row[4] for row in rows[:3]], ["数电发票", "未填写", "数电发票"])
        self.assertEqual([row[8] for row in rows[:3]], [A[0], A[0], "未归属"])
        self.assertEqual(rows[0][9], "数电发票未标明是否为专票")
        self.assertEqual(rows[1][9], "未填写票据类型")
        self.assertEqual(money(rows[3][7]), 9.6)
        self.assertEqual(rows[3][8], "3 张")
        self.assertIn("未计入可抵扣税额", pending["A2"].value)

    def test_formulas_stay_text(self):
        self.seed()
        _response, book = self.book(month="2026-11")
        hostile = "'" + HOSTILE[0]
        cells = [
            cell
            for name in ("按供应商", "票种待确认", "明细")
            for row in book[name].iter_rows()
            for cell in row
            if isinstance(cell.value, str) and HOSTILE[0] in cell.value
        ]
        self.assertEqual(len(cells), 3)
        for cell in cells:
            self.assertEqual(cell.value, hostile)
            self.assertEqual(cell.data_type, "s")

    def test_basis_switch_uses_approval_month(self):
        docs = self.seed()
        _response, book = self.book(month="2026-11", basis="approved")
        self.assertIn("口径：按复核日期", book["月度汇总"]["A1"].value)
        numbers = {row[0] for row in values(book["明细"], start=2)}
        self.assertNotIn(docs["a1"]["fields"]["number"], numbers)
        self.assertIn(docs["d1"]["fields"]["number"], numbers)
        self.assertEqual(len(numbers), 8)
        response, book = self.book(month="2027-01", basis="approved")
        self.assertEqual(response.headers["content-disposition"],
                         "attachment; filename=billdesk-monthly-2027-01-approved.xlsx")
        self.assertEqual([row[0] for row in values(book["明细"], start=2)], [docs["a1"]["fields"]["number"]])
        self.assertEqual(self.web.get("/api/export/monthly", params={"month": "2027-01"}).status_code, 409)
        _response, book = self.book(month="2026-12")
        self.assertEqual([row[0] for row in values(book["明细"], start=2)], [docs["d1"]["fields"]["number"]])

    def test_dimension_filters(self):
        self.seed()
        _response, book = self.book(month="2026-11", client_id=str(self.owner_a["id"]), direction="purchase")
        caption = book["月度汇总"]["A1"].value
        self.assertIn(f"公司={A[0]}", caption)
        self.assertIn("方向=采购", caption)
        rows = self.summary_rows(book)
        self.assertEqual({row[0] for row in rows}, {A[0], "合计（CNY）"})
        self.assertEqual(rows[-1][3:7], [5, 450.0, 27.0, 577.0])
        self.assertEqual(book["明细"].max_row, 6)

        _response, book = self.book(month="2026-11", client_id="")
        self.assertIn("公司=未归属", book["月度汇总"]["A1"].value)
        self.assertEqual({row[0] for row in self.summary_rows(book)}, {"未归属", "合计（CNY）"})

        empty = self.web.get("/api/export/monthly", params={"month": "2026-11", "client_id": "", "category": "其他"})
        self.assertEqual(empty.status_code, 409)
        self.assertIn("符合筛选条件", empty.json()["detail"])
        bad = self.web.get("/api/export/monthly", params={"month": "2026-11", "direction": "sideways"})
        self.assertEqual(bad.status_code, 422)

    def test_month_and_basis_validation(self):
        self.seed()
        for month in (None, "", "2026-13", "2026-00", "2026-1", "26-11", "2026-11-01", "2026/11", "２０２６-11", " 2026-11"):
            params = {} if month is None else {"month": month}
            response = self.web.get("/api/export/monthly", params=params)
            self.assertEqual(response.status_code, 422, month)
            self.assertIn("YYYY-MM", response.json()["detail"])
        response = self.web.get("/api/export/monthly", params={"month": "2026-11", "basis": "posted"})
        self.assertEqual(response.status_code, 422)
        self.assertIn("口径", response.json()["detail"])

    def test_empty_month_and_empty_ledger_return_409(self):
        empty = self.web.get("/api/export/monthly", params={"month": "2026-11"})
        self.assertEqual(empty.status_code, 409)
        self.assertEqual(empty.json()["detail"], "请先复核至少一份单据")
        self.assertEqual(self.web.get("/api/export/months").json(), {"invoice_date": [], "approved": []})
        self.seed()
        response = self.web.get("/api/export/monthly", params={"month": "2025-01"})
        self.assertEqual(response.status_code, 409)
        self.assertEqual(response.json()["detail"], "2025-01（按开票日期）没有已复核单据")

    def test_months_listing_newest_first_with_filters(self):
        self.seed()
        pending = self.detail(self.upload("open.xml", einvoice(self.next_number())))
        self.review(pending, {"date": "2026-08-01"}).raise_for_status()
        listed = self.web.get("/api/export/months")
        self.assertEqual(listed.status_code, 200, listed.text)
        self.assertEqual(listed.json(), {"invoice_date": ["2026-12", "2026-11"], "approved": ["2027-01", "2026-11"]})
        only_b = self.web.get("/api/export/months", params={"client_id": str(self.owner_b["id"])})
        self.assertEqual(only_b.json(), {"invoice_date": ["2026-11"], "approved": ["2026-11"]})
        self.assertEqual(self.web.get("/api/export/months", params={"client_id": "x"}).status_code, 422)

    def test_requires_member_session(self):
        stranger = TestClient(service.app, base_url="http://127.0.0.1")
        self.addCleanup(stranger.close)
        self.assertEqual(stranger.get("/api/export/monthly", params={"month": "2026-11"}).status_code, 401)
        self.assertEqual(stranger.get("/api/export/months").status_code, 401)


if __name__ == "__main__":
    unittest.main()
