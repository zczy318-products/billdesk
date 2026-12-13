"""Per-entity access: a limited member only sees and acts on invoices of the entities granted to them."""
import asyncio
import io
import sqlite3
import unittest
from unittest.mock import patch

from fastapi.testclient import TestClient
from openpyxl import load_workbook

import app as service
from aliyun_portal import record_id
from pairing import Invitations, token_hash
import test_classification_api as base
import workspace_auth
from test_classification_api import A, B, OTHER, einvoice
from test_odoo_vendor_bills import blank_odoo_env, restore_env

MEMBER_PASSWORD = "member-password-ok"
NOT_FOUND = "未找到单据"

# Every per-document route. Adding a /api/docs/{id}/... route without listing it here fails the inventory test.
PER_DOC_ROUTES = {
    ("GET", "/api/docs/{row_id}/links"): ("get", "/api/docs/{id}/links", None),
    ("POST", "/api/docs/{row_id}/links"): ("post", "/api/docs/{id}/links", "links"),
    ("GET", "/api/docs/{row_id}/detail"): ("get", "/api/docs/{id}/detail", None),
    ("GET", "/api/docs/{row_id}/attachments"): ("get", "/api/docs/{id}/attachments", None),
    ("GET", "/api/docs/{row_id}/attachments/{attachment_id}"): ("get", "/api/docs/{id}/attachments/{aid}", None),
    ("GET", "/api/docs/{row_id}/original"): ("get", "/api/docs/{id}/original", None),
    ("GET", "/api/docs/{row_id}/page/{page_number}"): ("get", "/api/docs/{id}/page/1", None),
    ("GET", "/api/docs/{row_id}/transcript"): ("get", "/api/docs/{id}/transcript", None),
    ("POST", "/api/docs/{row_id}/issues"): ("post", "/api/docs/{id}/issues", "issues"),
    ("POST", "/api/docs/{row_id}/review"): ("post", "/api/docs/{id}/review", "review"),
    ("POST", "/api/docs/{row_id}/suggest"): ("post", "/api/docs/{id}/suggest", None),
    ("POST", "/api/docs/{row_id}/ai-vision"): ("post", "/api/docs/{id}/ai-vision", "vision"),
    ("POST", "/api/docs/{row_id}/ai-fill"): ("post", "/api/docs/{id}/ai-fill", "ai"),
}


class FakePortal:
    """Stands in for the agent-browser portal so the listing route can run offline."""

    def __init__(self, rows):
        self.lock = asyncio.Lock()
        self.progress = None
        self.data = {"rows": rows, "page": 1, "pages": 1, "next": False, "total": len(rows)}

    async def read(self):
        return "records", None, self.data

    async def close(self):
        return None


class EntityAccessTest(unittest.TestCase):
    setUp_base = base.ClassificationApiTest.setUp
    next_number = base.ClassificationApiTest.next_number
    register = base.ClassificationApiTest.register

    def setUp(self):
        self.setUp_base()
        self.enterContext(patch.object(service, "local_model_fields", lambda raw: {}))
        self.bytes = {}
        self.numbers = {}
        self.u_approved = self.add("u_approved", OTHER, approve=True)
        self.client_a = self.register(A)
        self.client_b = self.register(B)
        self.a_approved = self.add("a_approved", A, approve=True)
        self.a_open = self.add("a_open", A)
        self.a_failed = self.add("a_failed", A)
        self.b_approved = self.add("b_approved", B, approve=True)
        self.b_open = self.add("b_open", B)
        self.b_failed = self.add("b_failed", B)
        self.u_open = self.add("u_open", OTHER)
        with service.db() as c:
            for doc in (self.a_failed, self.b_failed):
                c.execute("UPDATE docs SET status='failed', detail='模拟识别失败' WHERE id=?", (doc,))
            c.execute("UPDATE docs SET fields=json_set(fields,'$.date','2026-10-05') WHERE id=?", (self.b_approved,))
            c.execute("UPDATE docs SET fields=json_set(fields,'$.date','2026-09-05') WHERE id=?", (self.u_approved,))
            self.b_attachment = c.execute(
                "INSERT INTO attachments(doc,digest,name,kind,content,created) VALUES (?,?,?,?,?,?)",
                (self.b_open, "d" * 64, "附件.pdf", "application/pdf", b"%PDF-1.4", service.now()),
            ).lastrowid
            self.attachments = {
                doc: c.execute(
                    "INSERT INTO attachments(doc,digest,name,kind,content,created) VALUES (?,?,?,?,?,?)",
                    (doc, "d" * 64, "附件.pdf", "application/pdf", b"%PDF-1.4", service.now()),
                ).lastrowid
                for doc in (self.a_open, self.u_open)
            }
            self.attachments[self.b_open] = self.b_attachment
        self.a_docs = {self.a_approved, self.a_open, self.a_failed}
        self.b_docs = {self.b_approved, self.b_open, self.b_failed}
        self.u_docs = {self.u_approved, self.u_open}
        self.member, self.member_id = self.new_member("limited@ledger.example.test")
        self.limit(self.member_id, [self.client_a["id"]])

    # ---- helpers ----
    def add(self, label, buyer, approve=False):
        number = self.next_number()
        data = einvoice(number, buyer=buyer)
        response = self.web.post("/api/import", files={"file": (f"{label}.xml", data, "application/octet-stream")})
        self.assertEqual(response.status_code, 200, response.text)
        doc = response.json()["id"]
        self.bytes[doc] = data
        self.numbers[doc] = number
        if approve:
            row = self.web.get(f"/api/docs/{doc}/detail").json()
            saved = self.web.post(f"/api/docs/{doc}/review", json={
                "revision": row["revision"], "approve": True, "fields": row["fields"],
            })
            self.assertEqual(saved.status_code, 200, saved.text)
        return doc

    def new_member(self, email):
        invite = self.web.post("/api/admin/invites", json={"email": email})
        invite.raise_for_status()
        member = TestClient(service.app, base_url="http://127.0.0.1")
        self.addCleanup(member.close)
        member.post("/api/auth/invite/activate", json={
            "token": invite.json()["token"], "password": MEMBER_PASSWORD,
        }).raise_for_status()
        users = self.web.get("/api/admin/members").json()["users"]
        return member, next(user["id"] for user in users if user["email"] == email)

    def limit(self, user_id, client_ids, include_unassigned=False, mode="limited"):
        response = self.web.put(f"/api/admin/users/{user_id}/scope", json={
            "mode": mode, "client_ids": client_ids, "include_unassigned": include_unassigned,
        })
        self.assertEqual(response.status_code, 200, response.text)
        return response.json()["client_scope"]

    def scope_record(self, user_id):
        users = self.web.get("/api/admin/members").json()["users"]
        return next(user["client_scope"] for user in users if user["id"] == user_id)

    def revision(self, doc):
        return self.web.get(f"/api/docs/{doc}/detail").json()["revision"]

    def call_per_doc(self, client, spec, doc):
        method, template, body = spec
        aid = self.attachments.get(doc, self.b_attachment)
        path = template.format(id=doc, aid=aid)
        if body == "review":
            row = self.web.get(f"/api/docs/{doc}/detail").json()
            return client.post(path, json={"revision": row["revision"], "fields": row["fields"]})
        if body == "issues":
            return client.post(path, json={"fields": {}})
        if body == "links":
            return client.post(path, json={"other_id": self.a_approved, "action": "ignore",
                                           "revision": -1, "other_revision": -1})
        if body == "vision":
            return client.post(path, json={"confirm_image": False, "digest": "", "revision": -1, "target": ""})
        if body == "ai":
            return client.post(path, json={"blank": ["supplier"]})
        return getattr(client, method)(path)

    def pair_device(self, owner_user_id=None):
        self.enterContext(patch.object(service, "invitations", Invitations()))
        self.enterContext(patch.object(service.app.state, "fingerprint", "a" * 64, create=True))
        self.enterContext(patch.object(service.app.state, "device_url", "https://127.0.0.1:8877", create=True))
        device = TestClient(service.device_app)
        self.addCleanup(device.close)
        params = {} if owner_user_id is None else {"owner_user_id": owner_user_id}
        invitation = self.web.post("/api/devices/invite", params=params)
        self.assertEqual(invitation.status_code, 200, invitation.text)
        paired = device.post("/api/pair", json={"code": invitation.json()["code"], "name": "测试手机"})
        self.assertEqual(paired.status_code, 200, paired.text)
        device.headers["Authorization"] = "Bearer " + paired.json()["token"]
        return device

    def unowned_device(self):
        token = "legacy-unowned-device-token-for-scope-tests"
        with service.db() as c:
            c.execute("INSERT INTO devices(name, token, created, owner_user_id) VALUES (?,?,?,NULL)",
                      ("旧版手机", token_hash(token), service.now()))
        device = TestClient(service.device_app)
        self.addCleanup(device.close)
        device.headers["Authorization"] = "Bearer " + token
        return device

    def mobile_import(self, device, data, hint=None):
        form = {"fields": "{}", "raw": ""}
        if hint is not None:
            form["client_hint"] = str(hint)
        return device.post("/api/mobile/import", files={"file": ("phone.xml", data, "application/xml")}, data=form)

    def ids(self, client):
        response = client.get("/api/docs")
        self.assertEqual(response.status_code, 200, response.text)
        return {row["id"] for row in response.json()}

    def export_text(self, client, path, **params):
        response = client.get(path, params=params)
        self.assertEqual(response.status_code, 200, response.text)
        if path.endswith(".csv"):
            return response.content.decode("utf-8-sig")
        book = load_workbook(io.BytesIO(response.content))
        return "\n".join(str(cell) for sheet in book for row in sheet.iter_rows(values_only=True) for cell in row
                         if cell is not None)

    def assert_numbers(self, text, shown, hidden):
        for doc in shown:
            self.assertIn(self.numbers[doc], text)
        for doc in hidden:
            self.assertNotIn(self.numbers[doc], text)

    # ---- inventory ----
    def test_route_inventory_lists_every_per_document_route(self):
        found = set()
        for route in service.app.routes:
            path = getattr(route, "path", "")
            if path.startswith("/api/docs/{"):
                for method in getattr(route, "methods", set()) - {"HEAD"}:
                    found.add((method, path))
        self.assertEqual(found, set(PER_DOC_ROUTES), "add the new per-document route to PER_DOC_ROUTES and scope it")

    # ---- per-document routes ----
    def test_per_document_routes_hide_out_of_scope_invoices(self):
        for include_unassigned in (False, True):
            self.limit(self.member_id, [self.client_a["id"]], include_unassigned)
            hidden = self.b_docs | (set() if include_unassigned else self.u_docs)
            for key, spec in PER_DOC_ROUTES.items():
                for doc in sorted(hidden):
                    with self.subTest(route=key, doc=doc, include_unassigned=include_unassigned):
                        response = self.call_per_doc(self.member, spec, doc)
                        self.assertEqual(response.status_code, 404, response.text)
                        self.assertEqual(response.json()["detail"], NOT_FOUND)
                with self.subTest(route=key, doc="a_open"):
                    self.assertNotEqual(self.call_per_doc(self.member, spec, self.a_open).status_code, 404)
                if include_unassigned:
                    with self.subTest(route=key, doc="u_open"):
                        self.assertNotEqual(self.call_per_doc(self.member, spec, self.u_open).status_code, 404)
            missing = self.member.get("/api/docs/999999/detail")
            self.assertEqual((missing.status_code, missing.json()), (404, {"detail": NOT_FOUND}))

    # ---- lists and aggregates ----
    def test_lists_queue_and_discovery_hide_out_of_scope_invoices(self):
        admin_ids = self.ids(self.web)
        self.assertTrue(self.b_docs - {self.b_failed} <= admin_ids)
        self.assertEqual(self.ids(self.member), self.a_docs)
        self.assertEqual(self.member.get("/api/docs", params={"client_id": str(self.client_b["id"])}).json(), [])
        self.assertEqual(self.member.get("/api/docs", params={"client_id": ""}).json(), [])

        admin_queue = self.web.get("/api/review-queue").json()
        self.assertIn(self.b_failed, {item["id"] for item in admin_queue["items"]})
        self.assertIn(self.u_open, {item["id"] for item in admin_queue["items"]})
        queue = self.member.get("/api/review-queue").json()
        self.assertTrue({item["id"] for item in queue["items"]} <= self.a_docs)
        self.assertIn(self.a_failed, {item["id"] for item in queue["items"]})
        expected = {kind: 0 for kind in service.QUEUE_KINDS}
        for item in queue["items"]:
            for kind in item["kinds"]:
                expected[kind] += 1
        self.assertEqual(queue["counts"], expected)
        self.assertEqual(queue["counts"]["failed"], 1)
        self.assertEqual(admin_queue["counts"]["failed"], 2)

        self.assertTrue(self.web.get("/api/clients/discover").json()["candidates"])
        self.assertEqual(self.member.get("/api/clients/discover").json(), {"candidates": []})
        self.limit(self.member_id, [self.client_a["id"]], include_unassigned=True)
        self.assertEqual(self.ids(self.member), self.a_docs | self.u_docs)
        candidates = self.member.get("/api/clients/discover").json()["candidates"]
        self.assertTrue(candidates)
        self.assertTrue({doc["id"] for item in candidates for doc in item["docs"]} <= self.u_docs)
        self.assertTrue(all(item["client_id"] in (None, self.client_a["id"]) for item in candidates))
        queue = self.member.get("/api/review-queue").json()
        self.assertIn(self.u_open, {item["id"] for item in queue["items"]})
        self.assertNotIn(self.b_failed, {item["id"] for item in queue["items"]})

    def test_exports_and_months_hide_out_of_scope_invoices(self):
        approved_all = {self.a_approved, self.b_approved, self.u_approved}
        for path in ("/api/export", "/api/export.csv"):
            with self.subTest(path=path):
                self.assert_numbers(self.export_text(self.web, path), approved_all, ())
                self.assert_numbers(self.export_text(self.member, path), {self.a_approved},
                                    {self.b_approved, self.u_approved})
                self.assertNotIn(B[0], self.export_text(self.member, path))
        monthly = self.export_text(self.member, "/api/export/monthly", month="2026-12")
        self.assert_numbers(monthly, {self.a_approved}, {self.b_approved, self.u_approved})
        hidden_month = self.member.get("/api/export/monthly", params={"month": "2026-10"})
        self.assertEqual(hidden_month.status_code, 409)
        self.assertNotIn(B[0], hidden_month.text)
        self.assertEqual(self.web.get("/api/export/monthly", params={"month": "2026-10"}).status_code, 200)
        self.assertEqual(self.web.get("/api/export/months").json()["invoice_date"], ["2026-12", "2026-10", "2026-09"])
        self.assertEqual(self.member.get("/api/export/months").json()["invoice_date"], ["2026-12"])
        self.limit(self.member_id, [self.client_a["id"]], include_unassigned=True)
        self.assertEqual(self.member.get("/api/export/months").json()["invoice_date"], ["2026-12", "2026-09"])
        self.assert_numbers(self.export_text(self.member, "/api/export.csv"), {self.a_approved, self.u_approved},
                            {self.b_approved})
        self.limit(self.member_id, [])
        nothing = self.member.get("/api/export.csv")
        self.assertEqual(nothing.status_code, 409)
        self.assertEqual(self.member.get("/api/export/months").json(), {"invoice_date": [], "approved": []})

    def test_odoo_routes_answer_hidden_ids_like_missing_ones(self):
        saved = blank_odoo_env()
        self.addCleanup(restore_env, saved)
        status = self.member.get("/api/odoo/vendor-bills", params={
            "doc_id": [self.a_approved, self.b_approved, self.u_approved, 999999],
        })
        self.assertEqual(status.status_code, 200, status.text)
        results = {row["doc_id"]: row for row in status.json()["results"]}
        self.assertEqual(list(results), [self.a_approved, self.b_approved, self.u_approved, 999999])
        missing = {k: v for k, v in results[999999].items() if k != "doc_id"}
        for doc in (self.b_approved, self.u_approved):
            self.assertEqual({k: v for k, v in results[doc].items() if k != "doc_id"}, missing)
        self.assertEqual(results[self.a_approved]["state"], "none")
        admin = {row["doc_id"]: row for row in self.web.get("/api/odoo/vendor-bills", params={
            "doc_id": [self.b_approved]}).json()["results"]}
        self.assertEqual(admin[self.b_approved]["state"], "none")
        sent = self.member.post("/api/odoo/vendor-bills", json={"doc_ids": [self.b_approved, self.a_approved]})
        self.assertEqual(sent.status_code, 200, sent.text)
        outcome = {row["doc_id"]: row for row in sent.json()["results"]}
        self.assertEqual(outcome[self.b_approved]["detail"], "未找到单据。")
        self.assertNotEqual(outcome[self.a_approved]["detail"], "未找到单据。")
        with service.db() as c:
            audited = {row[0] for row in c.execute("SELECT doc_id FROM odoo_vendor_bill_audits")}
        self.assertNotIn(self.b_approved, audited)

    def test_mail_log_and_aliyun_listing_hide_out_of_scope_documents(self):
        for name in ('first', 'second'):
            self.web.post('/api/mail/accounts', json={'host': 'imap.example.test', 'username': name}).raise_for_status()
        with service.db() as c:
            for doc, name in ((self.a_open, "a.xml"), (self.b_open, "b.xml"), (self.u_open, "u.xml"), (None, "")):
                c.execute("""INSERT INTO mail_log(created,uid,message_id,sender,subject,sent,filename,result,reason,doc)
                             VALUES (?,?,?,?,?,?,?,?,?,?)""",
                          (service.now(), 1, "", "vendor@example.test", "发票 " + name, "", name,
                           "skipped" if doc is None else "imported", "", doc))
        admin_log = self.web.get("/api/mail/status").json()["log"]
        self.assertEqual({row["doc"] for row in admin_log}, {self.a_open, self.b_open, self.u_open, None})
        log = self.member.get("/api/mail/status").json()["log"]
        self.assertEqual({row["doc"] for row in log}, {self.a_open, None})
        self.assertNotIn("b.xml", str(log))
        detail = self.member.get('/api/mail/status').json()['accounts']
        self.assertEqual(len(detail), 2)
        self.assertEqual(detail[0]['log'], log)
        self.assertNotIn('b.xml', str(detail))

        rows = []
        for doc, number in ((self.a_approved, "26330000100000099001"), (self.b_approved, "26330000100000099002")):
            row = {"number": number, "status": "已开票", "seller": "阿里云", "amount": "106.00", "date": "2026-12-09"}
            rows.append(row)
            with service.db() as c:
                c.execute("INSERT INTO aliyun_imports VALUES (?,?,?)", (record_id(row), doc, "{}"))
        previous = service.app.state.aliyun
        service.app.state.aliyun = FakePortal(rows)
        self.addCleanup(setattr, service.app.state, "aliyun", previous)
        admin_rows = self.web.get("/api/aliyun/invoices").json()["rows"]
        self.assertEqual([row["imported"] for row in admin_rows], [self.a_approved, self.b_approved])
        member_rows = self.member.get("/api/aliyun/invoices").json()["rows"]
        self.assertEqual([row["imported"] for row in member_rows], [self.a_approved, None])
        picked = self.member.post("/api/aliyun/import", json={"selected": [
            {"id": record_id(rows[1]), "page": 1}, {"id": record_id(rows[0]), "page": 1},
        ]})
        self.assertEqual(picked.status_code, 200, picked.text)
        self.assertEqual(picked.json(), [
            {"id": record_id(rows[1]), "result": "duplicate", "message": "该原件已存在"},
            {"id": record_id(rows[0]), "doc": self.a_approved, "result": "duplicate"},
        ])

    def test_directory_import_does_not_touch_or_reveal_hidden_matches(self):
        row = {"number": "12345678", "member": "", "file": "drop/inv.pdf", "periods": {"2026-12": "106.00"}}
        with patch.object(service.invoice_drop, "scan", lambda _data: ({"k": row}, [])), \
                patch.object(service.invoice_drop, "original", lambda _row: b"%PDF-1.4"):
            for doc, expected in ((self.b_open, {"id": "k", "result": "duplicate", "message": "该原件已存在",
                                                 "name": "12345678"}),
                                  (self.a_open, {"id": "k", "result": "metadata", "doc": self.a_open,
                                                 "name": "12345678"})):
                with self.subTest(doc=doc), patch.object(service, "directory_match", lambda c, r, i=None, d=doc: (d, {})):
                    response = self.member.post("/api/intake/import", json={"selected": ["k"]})
                    self.assertEqual(response.status_code, 200, response.text)
                    self.assertEqual(response.json(), [expected])
        with service.db() as c:
            touched = {r[0] for r in c.execute("SELECT doc FROM invoice_periods")}
        self.assertEqual(touched, {self.a_open})

    def test_member_default_company_is_private_and_scoped(self):
        route = "/api/preferences/company"
        a, b = self.client_a["id"], self.client_b["id"]
        self.assertEqual(self.member.put(route, json={"client_id": b}).status_code, 422)
        self.member.put(route, json={"client_id": a}).raise_for_status()
        self.assertTrue(self.member.get("/api/clients").json()["clients"][0]["is_default"])
        self.assertFalse(any(item.get("is_default") for item in self.web.get("/api/clients").json()["clients"]))
        self.limit(self.member_id, [b])
        self.assertFalse(self.member.get("/api/clients").json()["clients"][0].get("is_default"))
        self.member.put(route, json={"client_id": None}).raise_for_status()

    def test_client_pickers_show_only_allowed_entities(self):
        listed = self.member.get("/api/clients").json()["clients"]
        self.assertEqual([item["id"] for item in listed], [self.client_a["id"]])
        catalog = self.member.get("/api/clients", params={"all": 1}).json()["clients"]
        self.assertEqual([item["id"] for item in catalog], [self.client_a["id"]])
        self.web.patch(f"/api/clients/{self.client_a['id']}", json={"active": False}).raise_for_status()
        self.assertEqual(self.member.get("/api/clients").json(), {"clients": []})
        catalog = self.member.get("/api/clients", params={"all": 1}).json()["clients"]
        self.assertEqual([(item["id"], item["active"]) for item in catalog], [(self.client_a["id"], False)])
        self.assertIn(self.a_approved, self.ids(self.member))
        self.assertEqual(self.member.get(f"/api/docs/{self.a_approved}/detail").status_code, 200)
        self.assertEqual(len(self.web.get("/api/clients", params={"all": 1}).json()["clients"]), 2)

    # ---- writes ----
    def test_review_cannot_move_an_invoice_out_of_scope(self):
        row = self.member.get(f"/api/docs/{self.a_open}/detail").json()
        for target in (str(self.client_b["id"]), ""):
            with self.subTest(target=target):
                moved = self.member.post(f"/api/docs/{self.a_open}/review", json={
                    "revision": row["revision"], "fields": {**row["fields"], "client_id": target},
                    "confirm_client": True,
                })
                self.assertEqual(moved.status_code, 422, moved.text)
                self.assertNotIn(B[0], moved.text)
        after = self.web.get(f"/api/docs/{self.a_open}/detail").json()
        self.assertEqual(after["revision"], row["revision"])
        self.assertEqual(after["fields"]["client_id"], str(self.client_a["id"]))
        identity = self.member.post(f"/api/docs/{self.a_open}/review", json={
            "revision": row["revision"], "fields": {**row["fields"], "buyer": B[0], "buyer_tax_id": B[1]},
        })
        self.assertEqual(identity.status_code, 422, identity.text)
        self.assertEqual(self.revision(self.a_open), row["revision"])
        saved = self.member.post(f"/api/docs/{self.a_open}/review", json={
            "revision": row["revision"], "fields": row["fields"],
        })
        self.assertEqual(saved.status_code, 200, saved.text)

    def test_assign_and_import_hints_reject_out_of_scope_entities(self):
        self.limit(self.member_id, [self.client_a["id"]], include_unassigned=True)
        to_b = self.member.post("/api/clients/assign", json={
            "client_id": self.client_b["id"], "docs": [{"id": self.u_open, "revision": self.revision(self.u_open)}],
        })
        self.assertEqual(to_b.status_code, 422, to_b.text)
        hidden = self.member.post("/api/clients/assign", json={
            "client_id": self.client_a["id"], "docs": [
                {"id": self.b_open, "revision": self.revision(self.b_open)}, {"id": 999999, "revision": 0},
            ],
        })
        self.assertEqual(hidden.status_code, 200, hidden.text)
        self.assertEqual(hidden.json()["skipped"], [
            {"id": self.b_open, "reason": NOT_FOUND}, {"id": 999999, "reason": NOT_FOUND},
        ])
        self.assertEqual(self.web.get(f"/api/docs/{self.b_open}/detail").json()["fields"]["client_id"],
                         str(self.client_b["id"]))
        hinted = self.member.post("/api/import", data={"client_hint": str(self.client_b["id"])},
                                  files={"file": ("x.xml", einvoice(self.next_number(), buyer=A), "application/xml")})
        self.assertEqual(hinted.status_code, 422, hinted.text)
        self.assertEqual(hinted.json()["detail"], "公司不存在或已停用")
        device = self.pair_device(self.member_id)
        phone = self.mobile_import(device, einvoice(self.next_number(), buyer=A), hint=self.client_b["id"])
        self.assertEqual(phone.status_code, 422, phone.text)

    def test_duplicate_upload_of_hidden_original_reveals_nothing(self):
        for hint in (None, self.client_a["id"]):
            with self.subTest(hint=hint):
                form = {} if hint is None else {"client_hint": str(hint)}
                response = self.member.post("/api/import", data=form,
                                            files={"file": ("copy.xml", self.bytes[self.b_open], "application/xml")})
                self.assertEqual(response.status_code, 200, response.text)
                body = response.json()
                self.assertEqual(body, {"name": "copy.xml", "result": "duplicate", "duplicate": True,
                                        "message": "该原件已存在"})
                self.assertNotIn(B[0], response.text)
        admin = self.web.post("/api/import", data={"client_hint": str(self.client_a["id"])},
                              files={"file": ("copy.xml", self.bytes[self.b_open], "application/xml")})
        self.assertEqual(admin.status_code, 409)
        self.assertIn(B[0], admin.json()["detail"])
        visible = self.member.post("/api/import", files={"file": ("a.xml", self.bytes[self.a_open], "application/xml")})
        self.assertEqual(visible.json()["id"], self.a_open)

    def test_own_upload_classified_out_of_scope_returns_out_of_scope(self):
        before = self.ids(self.web)
        for buyer in (B, OTHER):
            with self.subTest(buyer=buyer[0]):
                response = self.member.post("/api/import", files={
                    "file": ("mine.xml", einvoice(self.next_number(), buyer=buyer), "application/xml")})
                self.assertEqual(response.status_code, 200, response.text)
                self.assertEqual(response.json()["result"], "out_of_scope")
                self.assertNotIn("id", response.json())
        self.assertEqual(len(self.ids(self.web) - before), 2)
        self.assertEqual(self.ids(self.member), self.a_docs)
        mine = self.member.post("/api/import", files={
            "file": ("mine-a.xml", einvoice(self.next_number(), buyer=A), "application/xml")})
        self.assertEqual(mine.json()["result"], "imported")
        self.assertIn(mine.json()["id"], self.ids(self.member))

    # ---- other actors ----
    def test_all_member_and_admin_keep_full_access(self):
        everyone = self.ids(self.web)
        member, member_id = self.new_member("everyone@ledger.example.test")
        self.assertEqual(self.scope_record(member_id), {"mode": "all", "client_ids": [], "include_unassigned": False})
        self.assertEqual(self.ids(member), everyone)
        self.assertEqual(member.get(f"/api/docs/{self.b_open}/detail").status_code, 200)
        self.assertEqual(len(member.get("/api/clients").json()["clients"]), 2)
        self.assertEqual(member.get("/api/review-queue").json(), self.web.get("/api/review-queue").json())
        self.limit(member_id, [self.client_a["id"]])
        self.limit(member_id, [], mode="all")
        self.assertEqual(self.ids(member), everyone)
        self.assertTrue(self.b_docs - {self.b_failed} <= everyone and self.u_docs <= everyone)

    def test_device_owned_by_limited_member_is_restricted_the_same_way(self):
        device = self.pair_device(self.member_id)
        self.assertEqual(self.ids(device), self.a_docs)
        for path in (f"/api/docs/{self.b_open}/detail", f"/api/docs/{self.b_open}/original",
                     f"/api/docs/{self.u_open}/attachments", f"/api/docs/{self.b_open}/attachments/{self.b_attachment}"):
            with self.subTest(path=path):
                response = device.get(path)
                self.assertEqual((response.status_code, response.json()), (404, {"detail": NOT_FOUND}))
        self.assertEqual([c["id"] for c in device.get("/api/clients").json()["clients"]], [self.client_a["id"]])
        row = self.web.get(f"/api/docs/{self.b_open}/detail").json()
        review = device.post(f"/api/docs/{self.b_open}/review", json={"revision": row["revision"], "fields": row["fields"]})
        self.assertEqual(review.status_code, 404)
        out = self.mobile_import(device, einvoice(self.next_number(), buyer=B))
        self.assertEqual(out.status_code, 409, out.text)
        self.assertEqual(out.json()["detail"], service.OUT_OF_SCOPE)
        duplicate = self.mobile_import(device, self.bytes[self.b_open])
        self.assertEqual((duplicate.status_code, duplicate.json()["detail"]), (409, "该原件已存在"))
        mine = self.mobile_import(device, einvoice(self.next_number(), buyer=A))
        self.assertEqual(mine.status_code, 200, mine.text)
        self.assertEqual(mine.json()["fields"]["client_id"], str(self.client_a["id"]))

    def test_unowned_device_keeps_full_read_and_cannot_approve(self):
        device = self.unowned_device()
        self.assertEqual(self.ids(device), self.ids(self.web))
        self.assertEqual(device.get(f"/api/docs/{self.b_open}/detail").status_code, 200)
        row = self.web.get(f"/api/docs/{self.b_open}/detail").json()
        approve = device.post(f"/api/docs/{self.b_open}/review", json={
            "revision": row["revision"], "fields": row["fields"], "approve": True})
        self.assertEqual(approve.status_code, 403)

    def test_admin_owned_device_is_unrestricted(self):
        device = self.pair_device()
        self.assertEqual(self.ids(device), self.ids(self.web))

    # ---- scope administration ----
    def test_scope_change_applies_to_existing_session(self):
        member, member_id = self.new_member("switch@ledger.example.test")
        self.assertEqual(member.get(f"/api/docs/{self.b_open}/detail").status_code, 200)
        self.limit(member_id, [self.client_a["id"]])
        self.assertEqual(member.get(f"/api/docs/{self.b_open}/detail").status_code, 404)
        self.assertEqual(self.ids(member), self.a_docs)
        self.limit(member_id, [self.client_a["id"], self.client_b["id"]])
        self.assertEqual(member.get(f"/api/docs/{self.b_open}/detail").status_code, 200)

    def test_merge_and_delete_clients_keep_access_rows_consistent(self):
        c_client = self.register(("客户丙", "91310000555566667C"))
        d_client = self.register(("客户丁", "91310000555566668D"))
        other, other_id = self.new_member("both@ledger.example.test")
        self.limit(self.member_id, [c_client["id"], d_client["id"]], include_unassigned=True)
        self.limit(other_id, [self.client_a["id"], c_client["id"]])
        merged = self.web.post(f"/api/clients/{c_client['id']}/merge", json={"into": self.client_a["id"]})
        self.assertEqual(merged.status_code, 200, merged.text)
        self.assertEqual(self.scope_record(self.member_id),
                         {"mode": "limited", "client_ids": sorted([self.client_a["id"], d_client["id"]]),
                          "include_unassigned": True})
        self.assertEqual(self.scope_record(other_id)["client_ids"], [self.client_a["id"]])
        self.assertEqual(self.web.delete(f"/api/clients/{d_client['id']}").status_code, 200)
        self.assertEqual(self.scope_record(self.member_id)["client_ids"], [self.client_a["id"]])
        with service.db() as c:
            orphans = c.execute("""SELECT COUNT(*) FROM user_client_access
                                   WHERE client_id NOT IN (SELECT id FROM clients)""").fetchone()[0]
        self.assertEqual(orphans, 0)
        self.assertEqual(self.ids(other), self.a_docs)

    def test_scope_api_validation_and_permissions(self):
        users = self.web.get("/api/admin/members").json()["users"]
        admin_id = next(user["id"] for user in users if user["role"] == "admin")
        self.assertEqual(self.scope_record(admin_id)["mode"], "all")
        self.assertEqual(self.scope_record(self.member_id),
                         {"mode": "limited", "client_ids": [self.client_a["id"]], "include_unassigned": False})
        refused = self.web.put(f"/api/admin/users/{admin_id}/scope", json={
            "mode": "limited", "client_ids": [self.client_a["id"]], "include_unassigned": False})
        self.assertEqual(refused.status_code, 422)
        unknown = self.web.put(f"/api/admin/users/{self.member_id}/scope", json={
            "mode": "limited", "client_ids": [999999], "include_unassigned": False})
        self.assertEqual(unknown.status_code, 422)
        self.assertEqual(self.scope_record(self.member_id)["client_ids"], [self.client_a["id"]])
        self.assertEqual(self.web.put("/api/admin/users/999999/scope", json={"mode": "all"}).status_code, 404)
        self.assertEqual(self.web.put(f"/api/admin/users/{self.member_id}/scope", json={"mode": "some"}).status_code, 422)
        denied = self.member.put(f"/api/admin/users/{self.member_id}/scope", json={"mode": "all"})
        self.assertEqual(denied.status_code, 403)
        self.assertEqual(self.member.get("/api/admin/members").status_code, 403)
        device = self.pair_device(self.member_id)
        self.assertEqual(device.put(f"/api/admin/users/{self.member_id}/scope", json={"mode": "all"}).status_code, 404)
        self.assertEqual(self.scope_record(self.member_id)["mode"], "limited")

    def test_existing_users_table_migrates_to_full_scope(self):
        conn = sqlite3.connect(":memory:")
        conn.row_factory = sqlite3.Row
        try:
            conn.execute("""CREATE TABLE users (
                id INTEGER PRIMARY KEY, email TEXT UNIQUE NOT NULL, name TEXT NOT NULL,
                role TEXT NOT NULL CHECK (role IN ('admin', 'member')), password_hash TEXT NOT NULL,
                active INTEGER NOT NULL DEFAULT 1 CHECK (active IN (0, 1)), created_at TEXT NOT NULL,
                deactivated_at TEXT, last_login_at TEXT)""")
            conn.execute("""INSERT INTO users(email, name, role, password_hash, created_at)
                            VALUES ('old@ledger.example.test', 'old', 'member', 'x', '2026-01-01T00:00:00Z')""")
            workspace_auth.init_auth_schema(conn)
            workspace_auth.init_auth_schema(conn)
            row = conn.execute("SELECT id, client_scope, include_unassigned FROM users").fetchone()
            self.assertEqual((row["client_scope"], row["include_unassigned"]), ("all", 0))
            self.assertIsNone(workspace_auth.actor_scope(conn, {"id": row["id"]}))
        finally:
            conn.close()


if __name__ == "__main__":
    unittest.main()
