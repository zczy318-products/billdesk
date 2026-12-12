"""Client discovery, batch attribution, catalog maintenance and the review queue."""
import sqlite3
import unittest

from fastapi.testclient import TestClient

import app as service
from test_workspace_login import ADMIN_EMAIL
import test_classification_api as base
from test_classification_api import A, B, OTHER, SELLER, einvoice


class ClientMaintenanceTest(unittest.TestCase):
    setUp = base.ClassificationApiTest.setUp
    next_number = base.ClassificationApiTest.next_number
    register = base.ClassificationApiTest.register
    upload = base.ClassificationApiTest.upload
    detail = base.ClassificationApiTest.detail
    review = base.ClassificationApiTest.review

    def approved_unassigned(self, buyer=A, seller=SELLER, number=None):
        """An invoice approved before any client existed, the state of an upgraded ledger."""
        doc = self.upload(f"{number or self.next_number()}.xml", einvoice(number or self.next_number(), buyer=buyer, seller=seller))
        row = self.detail(doc)
        response = self.review(row, approve=True)
        self.assertEqual(response.status_code, 200, response.text)
        return doc

    def legacy_open(self, buyer=A, seller=SELLER):
        """An open row from before classification: the late-client repair leaves it alone."""
        doc = self.upload(f"{self.next_number()}.xml", einvoice(self.next_number(), buyer=buyer, seller=seller))
        conn = sqlite3.connect(self.data / "ledger.sqlite3")
        with conn:
            conn.execute("UPDATE docs SET classification='' WHERE id=?", (doc,))
        conn.close()
        return doc

    def member_client(self):
        invite = self.web.post("/api/admin/invites", json={"email": "member@ledger.example.test"})
        invite.raise_for_status()
        member = TestClient(service.app, base_url="http://127.0.0.1")
        self.addCleanup(member.close)
        member.post("/api/auth/invite/activate", json={
            "token": invite.json()["token"], "password": "member-password-ok",
        }).raise_for_status()
        return member

    def candidate(self, key):
        body = self.web.get("/api/clients/discover")
        self.assertEqual(body.status_code, 200, body.text)
        found = [item for item in body.json()["candidates"] if item["key"] == key]
        self.assertEqual(len(found), 1, body.json())
        return found[0]

    def selection(self, candidate, role=None):
        return [{"id": d["id"], "revision": d["revision"]} for d in candidate["docs"]
                if not d["note"] and not d["locked"] and (role is None or d["role"] == role)]

    def test_discover_groups_buyers_and_batch_creates_and_assigns(self):
        first = self.approved_unassigned()
        second = self.legacy_open()
        found = self.candidate("tax:" + A[1])
        self.assertIsNone(found["client_id"])
        self.assertEqual(found["name"], A[0])
        self.assertEqual(found["buyer_count"], 2)
        self.assertEqual({d["id"] for d in found["docs"]}, {first, second})
        seller = self.candidate("tax:" + SELLER[1])
        self.assertEqual(seller["seller_count"], 2)

        response = self.web.post("/api/clients/assign", json={
            "name": found["name"], "tax_id": found["tax_id"], "docs": self.selection(found),
        })
        self.assertEqual(response.status_code, 200, response.text)
        body = response.json()
        self.assertTrue(body["created"])
        self.assertEqual(sorted(body["assigned"]), sorted([first, second]))
        self.assertEqual(body["skipped"], [])
        for doc in (first, second):
            row = self.detail(doc)
            self.assertEqual(row["fields"]["client_id"], str(body["client"]["id"]))
            self.assertEqual(row["fields"]["direction"], "purchase")
            self.assertEqual(row["classification"]["status"], "manual")
            self.assertEqual(row["history"][0]["action"], "批量确认归属")
            self.assertEqual(row["history"][0]["actor_email"], ADMIN_EMAIL)
        self.assertEqual(self.detail(first)["status"], "approved")
        keys = {item["key"] for item in self.web.get("/api/clients/discover").json()["candidates"]}
        self.assertNotIn("tax:" + A[1], keys)
        export = self.web.get("/api/export.csv", params={"client_id": str(body["client"]["id"])})
        self.assertEqual(export.status_code, 200, export.text)
        self.assertIn(A[0], export.text)

    def test_existing_client_collects_historical_rows_and_members_can_assign(self):
        doc = self.approved_unassigned()
        created = self.register(A)
        self.assertEqual(self.detail(doc)["fields"]["client_id"], "")
        found = self.candidate("tax:" + A[1])
        self.assertEqual(found["client_id"], created["id"])
        member = self.member_client()
        denied = member.post("/api/clients/assign", json={
            "name": B[0], "tax_id": B[1], "docs": self.selection(found),
        })
        self.assertEqual(denied.status_code, 403)
        allowed = member.post("/api/clients/assign", json={
            "client_id": created["id"], "docs": self.selection(found),
        })
        self.assertEqual(allowed.status_code, 200, allowed.text)
        self.assertEqual(allowed.json()["assigned"], [doc])

    def test_batch_skips_two_client_stale_and_foreign_rows(self):
        both = self.approved_unassigned(buyer=A, seller=B)
        plain = self.approved_unassigned(buyer=A, seller=OTHER)
        other_party = self.approved_unassigned(buyer=OTHER, seller=SELLER)
        owner_b = self.register(B)
        found = self.candidate("tax:" + A[1])
        notes = {d["id"]: d["note"] for d in found["docs"]}
        self.assertIn("也是公司", notes[both])
        self.assertEqual(notes[plain], "")
        self.assertFalse(any(d["locked"] for d in found["docs"]))
        stale = self.detail(plain)
        response = self.web.post("/api/clients/assign", json={
            "name": A[0], "tax_id": A[1], "docs": [
                {"id": both, "revision": self.detail(both)["revision"]},
                {"id": plain, "revision": stale["revision"] - 1},
                {"id": other_party, "revision": self.detail(other_party)["revision"]},
            ],
        })
        self.assertEqual(response.status_code, 200, response.text)
        reasons = {item["id"]: item["reason"] for item in response.json()["skipped"]}
        self.assertIn("买卖双方都是公司", reasons[both])
        self.assertIn("单据已更新", reasons[plain])
        self.assertIn("都不是该公司", reasons[other_party])
        self.assertEqual(response.json()["assigned"], [])
        self.assertEqual(self.detail(both)["fields"]["client_id"], "")
        self.assertNotEqual(owner_b["id"], response.json()["client"]["id"])
        opted = self.web.post("/api/clients/assign", json={
            "client_id": response.json()["client"]["id"], "allow_two_client": True,
            "docs": [{"id": both, "revision": self.detail(both)["revision"]}],
        })
        self.assertEqual(opted.json()["assigned"], [both], opted.text)
        self.assertEqual(self.detail(both)["fields"]["direction"], "purchase")

    def test_batch_refuses_a_second_copy_in_the_same_ledger(self):
        number = self.next_number()
        owner = self.register(A)
        kept = self.upload("kept.xml", einvoice(number))
        self.assertEqual(self.review(self.detail(kept), approve=True).status_code, 200)
        conn = sqlite3.connect(self.data / "ledger.sqlite3")
        with conn:
            conn.execute("UPDATE clients SET active=0 WHERE id=?", (owner["id"],))
        conn.close()
        copy = self.upload("copy.pdf", einvoice(number) + b" ")
        row = self.detail(copy)
        self.assertEqual(self.review(row, approve=True).status_code, 200)
        conn = sqlite3.connect(self.data / "ledger.sqlite3")
        with conn:
            conn.execute("UPDATE clients SET active=1 WHERE id=?", (owner["id"],))
        conn.close()
        response = self.web.post("/api/clients/assign", json={
            "client_id": owner["id"], "docs": [{"id": copy, "revision": self.detail(copy)["revision"]}],
        })
        self.assertEqual(response.status_code, 200, response.text)
        self.assertIn("同一号码", response.json()["skipped"][0]["reason"])

    def test_rename_deactivate_and_reactivate(self):
        created = self.register(A)
        doc = self.upload("owned.xml", einvoice(self.next_number()))
        self.assertEqual(self.detail(doc)["fields"]["client_id"], str(created["id"]))
        renamed = self.web.patch(f"/api/clients/{created['id']}", json={"name": "客户甲新名"})
        self.assertEqual(renamed.status_code, 200, renamed.text)
        self.assertEqual(renamed.json()["name"], "客户甲新名")
        self.assertEqual(self.detail(doc)["fields"]["client_name"], "客户甲新名")
        clash = self.register(B)
        dup = self.web.patch(f"/api/clients/{created['id']}", json={"tax_id": B[1]})
        self.assertEqual(dup.status_code, 422)

        off = self.web.patch(f"/api/clients/{created['id']}", json={"active": False})
        self.assertEqual(off.status_code, 200, off.text)
        self.assertFalse(off.json()["active"])
        self.assertEqual([c["id"] for c in self.web.get("/api/clients").json()["clients"]], [clash["id"]])
        everyone = self.web.get("/api/clients", params={"all": "1"}).json()["clients"]
        self.assertEqual({c["id"]: c["active"] for c in everyone}, {created["id"]: False, clash["id"]: True})
        row = self.detail(doc)
        self.assertEqual(row["fields"]["client_id"], "")
        fresh = self.detail(self.upload("after.xml", einvoice(self.next_number())))
        self.assertEqual(fresh["fields"]["client_id"], "")
        self.assertEqual(self.upload_status("hint.xml", einvoice(self.next_number()), created["id"]), 422)
        pick = self.review(fresh, {"client_id": str(created["id"])}, confirm_client=True)
        self.assertEqual(pick.status_code, 422)

        on = self.web.patch(f"/api/clients/{created['id']}", json={"active": True})
        self.assertTrue(on.json()["active"])
        self.assertEqual(self.detail(doc)["fields"]["client_id"], str(created["id"]))

    def upload_status(self, name, data, hint):
        response = self.web.post("/api/import", files={"file": (name, data, "application/octet-stream")},
                                 data={"client_hint": str(hint)})
        return response.status_code

    def test_deactivated_owner_stays_on_approved_rows_and_reviews(self):
        created = self.register(A)
        doc = self.upload("held.xml", einvoice(self.next_number()))
        row = self.detail(doc)
        self.assertEqual(self.review(row, {"category": "其他"}).status_code, 200)
        self.web.patch(f"/api/clients/{created['id']}", json={"active": False}).raise_for_status()
        row = self.detail(doc)
        self.assertEqual(row["fields"]["client_id"], str(created["id"]))
        self.assertEqual(row["fields"]["client_name"], A[0])
        saved = self.review(row, {"category": "技术服务"})
        self.assertEqual(saved.status_code, 200, saved.text)

    def test_merge_moves_rows_rules_and_hints_then_removes_source(self):
        target = self.register(A)
        source = self.register(("客户甲重复", "91310000123456789Z"))
        moved = self.upload("moved.xml", einvoice(self.next_number(), buyer=("客户甲重复", "91310000123456789Z")))
        row = self.detail(moved)
        self.assertEqual(row["fields"]["client_id"], str(source["id"]))
        self.assertEqual(self.review(row, approve=True).status_code, 200)
        conn = sqlite3.connect(self.data / "ledger.sqlite3")
        with conn:
            conn.execute(
                "INSERT INTO client_rules(client_id, supplier_name, keyword, category, created) VALUES (?,?,?,?,?)",
                (source["id"], SELLER[0], "云服务器", "技术服务", "2026-12-11"),
            )
        conn.close()
        self.assertEqual(self.web.post(f"/api/clients/{source['id']}/merge", json={"into": source["id"]}).status_code, 422)
        response = self.web.post(f"/api/clients/{source['id']}/merge", json={"into": target["id"]})
        self.assertEqual(response.status_code, 200, response.text)
        self.assertEqual(response.json()["moved"], 1)
        row = self.detail(moved)
        self.assertEqual(row["status"], "approved")
        self.assertEqual(row["fields"]["client_id"], str(target["id"]))
        self.assertEqual(row["history"][0]["action"], "合并公司")
        ids = [c["id"] for c in self.web.get("/api/clients", params={"all": "1"}).json()["clients"]]
        self.assertEqual(ids, [target["id"]])
        conn = sqlite3.connect(self.data / "ledger.sqlite3")
        rules = conn.execute("SELECT client_id FROM client_rules").fetchall()
        conn.close()
        self.assertEqual(rules, [(target["id"],)])

    def test_delete_only_an_unused_client(self):
        used = self.register(A)
        spare = self.register(B)
        self.upload("used.xml", einvoice(self.next_number()))
        blocked = self.web.delete(f"/api/clients/{used['id']}")
        self.assertEqual(blocked.status_code, 409)
        self.assertIn("1 份单据", blocked.json()["detail"])
        self.assertEqual(self.web.delete(f"/api/clients/{spare['id']}").status_code, 200)
        self.assertEqual(self.web.delete(f"/api/clients/{spare['id']}").status_code, 404)
        member = self.member_client()
        self.assertEqual(member.delete(f"/api/clients/{used['id']}").status_code, 403)
        self.assertEqual(member.patch(f"/api/clients/{used['id']}", json={"active": False}).status_code, 403)

    def test_review_queue_groups_blockers_and_skips_clean_rows(self):
        self.register(A)
        self.register(B)
        clean = self.upload("clean.xml", einvoice(self.next_number()))
        conflict = self.upload("conflict.xml", einvoice(self.next_number(), buyer=A, seller=B))
        missing = self.upload("missing.xml", einvoice(self.next_number()))
        row = self.detail(missing)
        self.assertEqual(self.review(row, {"date": ""}).status_code, 200)
        number = self.next_number()
        first = self.upload("first.xml", einvoice(number))
        self.assertEqual(self.review(self.detail(first), approve=True).status_code, 200)
        again = self.upload("again.xml", einvoice(number) + b" ")
        body = self.web.get("/api/review-queue").json()
        kinds = {item["id"]: item["kinds"] for item in body["items"]}
        self.assertNotIn(clean, kinds)
        self.assertIn("attribution", kinds[conflict])
        self.assertIn("missing", kinds[missing])
        self.assertIn("duplicate", kinds[again])
        self.assertEqual([item["id"] for item in body["items"]], sorted(kinds, reverse=True))
        self.assertEqual(body["counts"]["attribution"], 1)
        self.assertEqual(service.queue_kind("请指定公司后再确认"), "attribution")
        self.assertEqual(service.queue_kind("税额超过含税金额"), "amount")
        self.assertEqual(service.queue_kind("全新的提示"), "other")
        member = self.member_client()
        self.assertEqual(member.get("/api/review-queue").status_code, 200)


if __name__ == "__main__":
    unittest.main()
