"""Workbench overview: pending counts, monthly totals, trend and intake status, all within the caller's scope."""
import hashlib
import json
import unittest
from datetime import date
from unittest.mock import patch

import app as service
import dashboard
import test_classification_api as base
import test_entity_access as access
import test_monthly_summary as monthly
from test_classification_api import A, B, OTHER, einvoice

KINDS = {"attribution", "duplicate", "amount", "missing", "kind", "failed", "other"}


class DashboardTest(unittest.TestCase):
    setUp_base = base.ClassificationApiTest.setUp
    next_number = base.ClassificationApiTest.next_number
    register = base.ClassificationApiTest.register
    upload = base.ClassificationApiTest.upload
    detail = base.ClassificationApiTest.detail
    review = base.ClassificationApiTest.review
    approve = monthly.MonthlySummaryTest.approve
    new_member = access.EntityAccessTest.new_member
    limit = access.EntityAccessTest.limit

    def setUp(self):
        self.setUp_base()
        self.enterContext(patch.object(service, "local_model_fields", lambda raw: {}))

    def seed(self):
        self.u1 = self.approve(buyer=OTHER, date="2026-11-20", category="物流运输",
                               total="10.60", tax="0.60", subtotal="10.00")
        self.owner_a = self.register(A)
        self.owner_b = self.register(B)
        self.a1 = self.approve(date="2026-11-03", category="云服务费", invoice_kind="专用发票",
                               total="106.00", tax="6.00", subtotal="100.00")
        self.a2 = self.approve(date="2026-11-10", category="办公采购", invoice_kind="普通发票",
                               total="212.00", tax="12.00", subtotal="200.00")
        self.a3 = self.approve(buyer=OTHER, seller=A, date="2026-11-12", category="云服务费",
                               invoice_kind="专用发票", total="1060.00", tax="60.00", subtotal="1000.00")
        self.b1 = self.approve(buyer=B, date="2026-11-08", category="技术服务", invoice_kind="专用发票",
                               currency="USD", total="50.00", tax="0.00", subtotal="50.00")
        self.a4 = self.approve(date="2026-10-15", category="办公采购", invoice_kind="专用发票",
                               total="53.00", tax="3.00", subtotal="50.00")
        self.b2 = self.approve(buyer=B, date="2026-10-02", category="技术服务", total="30.00", tax="", subtotal="")
        self.a5 = self.approve(date="2026-06-30", category="其他", total="20.00", tax="", subtotal="")
        self.a6 = self.approve(date="2026-05-31", category="其他", total="99.00", tax="", subtotal="")
        self.assertEqual(self.a3["fields"]["direction"], "sale")
        self.assertEqual(self.a1["fields"]["direction"], "purchase")
        self.assertEqual(self.u1["fields"]["client_id"], "")
        self.a_open = self.upload("a-open.xml", einvoice(self.next_number(), buyer=A))
        self.b_open = self.upload("b-open.xml", einvoice(self.next_number(), buyer=B))
        self.a_failed = self.upload("a-failed.xml", einvoice(self.next_number(), buyer=A))
        self.a_duplicate = self.upload("a-again.xml", einvoice(self.a1["fields"]["number"], buyer=A, item="重复开具"))
        with service.db() as c:
            c.execute("UPDATE docs SET status='failed', detail='模拟识别失败' WHERE id=?", (self.a_failed,))
            c.execute("UPDATE docs SET fields=json_set(fields,'$.total','') WHERE id=?", (self.b_open,))
            content = b"%PDF-1.4 still reading"
            service.insert_document(c, hashlib.sha256(content).hexdigest(), "reading.pdf", "application/pdf",
                                    content, "网页导入")

    def overview(self, client=None, **params):
        response = (client or self.web).get("/api/dashboard", params=params)
        self.assertEqual(response.status_code, 200, response.text)
        return response.json()

    def test_pending_counts_and_kinds_match_review_queue(self):
        self.seed()
        body = self.overview(month="2026-11")
        queue = self.web.get("/api/review-queue").json()
        self.assertEqual(set(body["todo"]["kinds"]), KINDS)
        self.assertEqual(body["todo"]["kinds"], {kind: queue["counts"][kind] for kind in KINDS})
        self.assertEqual(body["todo"]["pending"], 4)
        self.assertEqual(body["todo"]["kinds"]["failed"], 1)
        self.assertEqual(body["todo"]["kinds"]["duplicate"], 1)
        self.assertEqual(body["todo"]["kinds"]["missing"], 2)
        self.assertEqual(body["todo"]["processing"], 1)

    def test_month_totals_keep_currencies_apart_and_compare_with_previous_month(self):
        self.seed()
        month = self.overview(month="2026-11")["month"]
        self.assertEqual(month["month"], "2026-11")
        self.assertEqual(month["approved_count"], 5)
        self.assertEqual(month["totals"], [
            {"currency": "CNY", "total": "1388.60", "tax": "78.60", "count": 4},
            {"currency": "USD", "total": "50.00", "tax": "0.00", "count": 1},
        ])
        self.assertEqual(month["previous_totals"], [
            {"currency": "CNY", "total": "83.00", "tax": "3.00", "count": 2},
        ])

    def test_deductible_tax_counts_only_cny_special_purchase_invoices(self):
        self.seed()
        self.assertEqual(self.overview(month="2026-11")["month"]["deductible_tax"], "6.00")
        self.assertEqual(self.overview(month="2026-10")["month"]["deductible_tax"], "3.00")
        self.assertEqual(self.overview(month="2026-09")["month"]["deductible_tax"], "0.00")

    def test_ranked_lists_by_entity_and_category_include_unassigned(self):
        self.seed()
        month = self.overview(month="2026-11")["month"]
        self.assertEqual(month["by_entity"], [
            {"client_id": str(self.owner_a["id"]), "name": A[0], "currency": "CNY", "total": "1378.00", "count": 3},
            {"client_id": "", "name": "未归属", "currency": "CNY", "total": "10.60", "count": 1},
            {"client_id": str(self.owner_b["id"]), "name": B[0], "currency": "USD", "total": "50.00", "count": 1},
        ])
        self.assertEqual(month["by_category"], [
            {"category": "云服务费", "name": "云服务费", "currency": "CNY", "total": "1166.00", "count": 2},
            {"category": "办公采购", "name": "办公采购", "currency": "CNY", "total": "212.00", "count": 1},
            {"category": "物流运输", "name": "物流运输", "currency": "CNY", "total": "10.60", "count": 1},
            {"category": "技术服务", "name": "技术服务", "currency": "USD", "total": "50.00", "count": 1},
        ])

    def test_ranked_lists_stop_at_eight_rows(self):
        rows = [
            {"status": "approved", "origin": "网页导入", "created": "",
             "fields": {"date": "2026-11-01", "currency": "CNY", "total": str(10 + n), "client_id": str(n),
                        "client_name": f"主体{n}", "category": "" if n == 9 else f"类别{n}"}}
            for n in range(10)
        ]
        board = dashboard.Dashboard(
            docs=lambda scope: rows, review_queue=lambda scope: {"counts": {}},
            mail_status=lambda: {"configured": False}, drop_ready=lambda: True,
            money=service._money, currency=service._currency, currency_order=service._currency_order,
            entity=service._entity, entity_order=service._entity_order, invoice_month=service._invoice_month,
            deductible=service.deductible_vat,
        )
        month = board.build(None, "2026-11")["month"]
        self.assertEqual([row["name"] for row in month["by_entity"]], [f"主体{n}" for n in range(9, 1, -1)])
        self.assertEqual(month["by_category"][0], {
            "category": "", "name": "未分类", "currency": "CNY", "total": "19.00", "count": 1,
        })
        self.assertEqual(len(month["by_category"]), 8)

    def test_trend_covers_six_months_ending_at_the_chosen_month(self):
        self.seed()
        trend = self.overview(month="2026-11")["trend"]
        self.assertEqual([entry["month"] for entry in trend],
                         ["2026-06", "2026-07", "2026-08", "2026-09", "2026-10", "2026-11"])
        self.assertEqual(trend[0]["totals"], [{"currency": "CNY", "total": "20.00", "count": 1}])
        self.assertEqual(trend[1]["totals"], [])
        self.assertEqual(trend[4]["totals"], [{"currency": "CNY", "total": "83.00", "count": 2}])
        self.assertEqual(trend[5]["totals"], [
            {"currency": "CNY", "total": "1388.60", "count": 4},
            {"currency": "USD", "total": "50.00", "count": 1},
        ])
        january = self.overview(month="2027-01")["trend"]
        self.assertEqual([entry["month"] for entry in january][:2], ["2026-08", "2026-09"])

    def test_month_defaults_to_current_month_and_is_validated(self):
        body = self.overview()
        self.assertEqual(body["month"]["month"], date.today().strftime("%Y-%m"))
        self.assertEqual(body["month"]["totals"], [])
        self.assertEqual(body["month"]["by_entity"], [])
        self.assertEqual(body["todo"]["pending"], 0)
        for bad in ("2026-13", "2026-1", "2026-11-01", "abcd-ef", "", "1800-01", "2026-11 "):
            response = self.web.get("/api/dashboard", params={"month": bad})
            self.assertEqual(response.status_code, 422, bad)
        self.assertEqual(self.web.get("/api/dashboard", params={"month": "2026-11"}).status_code, 200)

    def test_requires_a_signed_in_member(self):
        self.web.post("/api/auth/logout")
        self.assertEqual(self.web.get("/api/dashboard").status_code, 401)

    def test_limited_member_sees_only_allowed_entity_numbers(self):
        self.seed()
        member, member_id = self.new_member("limited@ledger.example.test")
        self.limit(member_id, [self.owner_a["id"]])
        body = self.overview(member, month="2026-11")
        queue = member.get("/api/review-queue").json()
        self.assertEqual(body["todo"]["kinds"], {kind: queue["counts"][kind] for kind in KINDS})
        self.assertEqual(body["todo"]["pending"], 3)
        self.assertEqual(body["todo"]["kinds"]["missing"], 1)
        self.assertEqual(body["todo"]["kinds"]["duplicate"], 1)
        self.assertEqual(body["todo"]["processing"], 0)
        month = body["month"]
        self.assertEqual(month["approved_count"], 3)
        self.assertEqual(month["totals"], [{"currency": "CNY", "total": "1378.00", "tax": "78.00", "count": 3}])
        self.assertEqual(month["previous_totals"], [{"currency": "CNY", "total": "53.00", "tax": "3.00", "count": 1}])
        self.assertEqual(month["deductible_tax"], "6.00")
        self.assertEqual([row["client_id"] for row in month["by_entity"]], [str(self.owner_a["id"])])
        self.assertNotIn("技术服务", [row["category"] for row in month["by_category"]])
        text = json.dumps(body, ensure_ascii=False)
        for hidden in (B[0], "未归属", "USD"):
            self.assertNotIn(hidden, text)
        self.assertEqual(body["trend"][4]["totals"], [{"currency": "CNY", "total": "53.00", "count": 1}])

        self.limit(member_id, [self.owner_a["id"]], include_unassigned=True)
        widened = self.overview(member, month="2026-11")
        self.assertEqual(widened["todo"]["processing"], 1)
        self.assertEqual(widened["month"]["totals"][0]["total"], "1388.60")

    def test_sources_show_mail_failure_without_hidden_invoice_details(self):
        self.seed()
        sources = {entry["key"]: entry for entry in self.overview(month="2026-11")["sources"]}
        self.assertEqual(list(sources), ["mail", "drop", "aliyun"])
        self.assertEqual(sources["mail"], {"key": "mail", "name": "邮箱收票", "configured": False, "last_run": "",
                                           "ok": None, "message": "管理员还没有配置收票邮箱"})
        self.assertTrue(sources["drop"]["ok"])
        self.assertFalse(sources["aliyun"]["configured"])

        settings = self.web.put("/api/mail/settings", json={
            "host": "imap.exmail.qq.com", "port": 993, "username": "fapiao@ledger.example.test",
            "password": "mail-authorization-code", "folder": "INBOX", "enabled": True,
            "interval_minutes": 10, "lookback_days": 30,
        })
        self.assertEqual(settings.status_code, 200, settings.text)
        with service.db() as c:
            c.execute("""INSERT INTO mail_status(id,last_attempt,last_attempt_at,last_error) VALUES (1,?,?,?)
                         ON CONFLICT(id) DO UPDATE SET last_attempt=excluded.last_attempt,
                           last_attempt_at=excluded.last_attempt_at, last_error=excluded.last_error""",
                      (1.0, "2026-12-01T09:30:00+08:00", "邮箱服务器拒绝登录，请检查授权码"))
            c.execute("""INSERT INTO mail_log(created,uid,message_id,sender,subject,sent,filename,result,reason,doc)
                         VALUES (?,?,?,?,?,?,?,?,?,?)""",
                      (service.now(), 7, "", "hidden-vendor@example.test", "乙方发票", "", "b-secret.xml",
                       "imported", "", self.b_open))
            c.execute("UPDATE docs SET origin='阿里云发票', created='2026-12-02T08:00:00+08:00' WHERE id=?",
                      (self.b1["id"],))
            c.execute("UPDATE docs SET origin='收票目录', created='2026-12-03T08:00:00+08:00' WHERE id=?",
                      (self.b2["id"],))
        sources = {entry["key"]: entry for entry in self.overview(month="2026-11")["sources"]}
        self.assertEqual(sources["mail"], {
            "key": "mail", "name": "邮箱收票", "configured": True, "last_run": "2026-12-01T09:30:00+08:00",
            "ok": False, "message": "邮箱服务器拒绝登录，请检查授权码",
        })
        self.assertEqual(sources["aliyun"]["last_run"], "2026-12-02T08:00:00+08:00")
        self.assertEqual(sources["drop"]["last_run"], "2026-12-03T08:00:00+08:00")

        member, member_id = self.new_member("limited@ledger.example.test")
        self.limit(member_id, [self.owner_a["id"]])
        body = member.get("/api/dashboard", params={"month": "2026-11"})
        self.assertEqual(body.status_code, 200, body.text)
        sources = {entry["key"]: entry for entry in body.json()["sources"]}
        self.assertFalse(sources["mail"]["ok"])
        self.assertEqual(sources["aliyun"]["last_run"], "")
        self.assertEqual(sources["drop"]["last_run"], "")
        for hidden in ("hidden-vendor", "b-secret", "乙方发票", "fapiao@", "\"doc\""):
            self.assertNotIn(hidden, body.text)


if __name__ == "__main__":
    unittest.main()
