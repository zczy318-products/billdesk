import json
import sqlite3
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch

from fastapi.testclient import TestClient

import app as service
from pairing import Invitations, token_hash
from samples import samples
from workspace_auth import hash_password, init_auth_schema, iso_utc, utc_now


def setup_admin(client: TestClient, data_dir: Path, email: str = "admin@acme.com"):
    token = (data_dir / "bootstrap.token").read_text().strip()
    resp = client.post(
        "/api/auth/setup",
        json={"bootstrap_token": token, "email": email, "password": "AdminPassword123!"},
    )
    resp.raise_for_status()
    return resp.json()


class MobileWorkflowsBackendTest(unittest.TestCase):
    def test_old_phone_transcript_supplies_separate_buyer_and_seller_ids(self):
        raw = ("电子发票\n购买名称：客户乙有限公司\n购买纳税识别号：91310000987654321B\n"
               "销售方名称：某服务商\n销售方纳税人识别号：91330100111122223C")
        fields = service.normalize_mobile_fields({"currency": "CNY", "document_type": "invoice"},
                                                 raw, "image/jpeg", b"camera")
        self.assertEqual(fields["buyer"], "客户乙有限公司")
        self.assertEqual(fields["buyer_tax_id"], "91310000987654321B")
        self.assertEqual(fields["supplier_tax_id"], "91330100111122223C")

    def _configure_service(self, data_dir: Path):
        self.enterContext(patch.object(service, "DATA", data_dir))
        self.enterContext(patch.object(service, "workers", ThreadPoolExecutor(max_workers=1)))
        self.enterContext(patch.object(service, "invitations", Invitations()))
        service.app.state.fingerprint = "a" * 64
        service.app.state.device_url = "https://127.0.0.1:8877"
        service.app.state.web_origin = None

    def _activate_member(self, admin_client: TestClient, email: str, password: str) -> tuple[int, TestClient]:
        invite = admin_client.post("/api/admin/invites", json={"email": email})
        self.assertEqual(invite.status_code, 200, invite.text)
        token = invite.json()["token"]

        member_client = TestClient(service.app, base_url="http://127.0.0.1:8876")
        activated = member_client.post(
            "/api/auth/invite/activate",
            json={"token": token, "password": password},
        )
        self.assertEqual(activated.status_code, 200, activated.text)
        return activated.json()["user"]["id"], member_client

    def test_member_bound_pairing_operator_attribution_spoof_resistance_and_deactivation(self):
        with tempfile.TemporaryDirectory() as tmp:
            data = Path(tmp)
            self._configure_service(data)
            device = TestClient(service.device_app, base_url="https://127.0.0.1:8877")
            with TestClient(service.app, base_url="http://127.0.0.1:8876") as admin:
                setup_admin(admin, data, email="admin@acme.com")
                member_id, _ = self._activate_member(admin, "finance@acme.com", "FinancePass123!")

                # Admin issues a pairing QR explicitly bound to finance@acme.com.
                invite_resp = admin.post(f"/api/devices/invite?owner_user_id={member_id}")
                self.assertEqual(invite_resp.status_code, 200, invite_resp.text)
                invite = invite_resp.json()
                self.assertEqual(invite["owner_user_id"], member_id)
                self.assertEqual(invite["owner_email"], "finance@acme.com")

                pair_resp = device.post(
                    "/api/pair",
                    json={"code": invite["code"], "name": "青账 · iPhone 财务"},
                )
                self.assertEqual(pair_resp.status_code, 200, pair_resp.text)
                paired = pair_resp.json()
                self.assertEqual(paired["operator_email"], "finance@acme.com")
                self.assertTrue(paired["operator_verified"])
                headers = {"Authorization": f"Bearer {paired['token']}"}

                me = device.get("/api/device/me", headers=headers)
                self.assertEqual(me.status_code, 200)
                self.assertEqual(me.json()["operator_email"], "finance@acme.com")
                self.assertTrue(me.json()["operator_verified"])

                sample_name, sample_kind, sample_bytes = samples()[0]
                fields = {
                    "supplier": "顺达物流有限公司",
                    "date": "2026-12-01",
                    "number": "INV-2026-001",
                    "item": "运输服务",
                    "category": "物流运输",
                    "total": "860.50",
                    "tax": "51.63",
                }
                imported = device.post(
                    "/api/mobile/import",
                    headers=headers,
                    files={"file": (sample_name, sample_bytes, sample_kind)},
                    data={"fields": json.dumps(fields), "raw": "供应商：顺达物流有限公司"},
                )
                self.assertEqual(imported.status_code, 200, imported.text)
                doc = imported.json()
                self.assertEqual(doc["status"], "review")
                self.assertEqual(doc["history"][0]["actor_email"], "finance@acme.com")
                self.assertEqual(doc["history"][0]["actor_device"], "青账 · iPhone 财务")

                # Client-supplied spoofed operator fields/headers must be ignored completely.
                approved = device.post(
                    f"/api/docs/{doc['id']}/review",
                    headers={**headers, "X-Operator-Email": "spoofed@evil.com"},
                    json={
                        "fields": fields,
                        "revision": doc["revision"],
                        "approve": True,
                        "approved_by": "spoofed@evil.com",
                        "operator": "admin@acme.com",
                    },
                )
                self.assertEqual(approved.status_code, 200, approved.text)
                ack = approved.json()
                self.assertTrue(ack["operator_recorded"])
                self.assertEqual(ack["approved_by"], "finance@acme.com")
                self.assertEqual(ack["operator_device"], "青账 · iPhone 财务")

                detail = admin.get(f"/api/docs/{doc['id']}/detail").json()
                self.assertEqual(detail["status"], "approved")
                self.assertEqual(detail["approved_by"], "finance@acme.com")
                self.assertEqual(detail["history"][0]["action"], "确认复核")
                self.assertEqual(detail["history"][0]["actor_email"], "finance@acme.com")
                self.assertEqual(detail["history"][0]["actor_device"], "青账 · iPhone 财务")

                # Deactivating the bound member immediately invalidates their paired phone token.
                deactivated = admin.patch(
                    f"/api/admin/users/{member_id}",
                    json={"active": False},
                )
                self.assertEqual(deactivated.status_code, 200)
                blocked = device.get("/api/docs", headers=headers)
                self.assertEqual(blocked.status_code, 401)

    def test_legacy_unbound_device_draft_allowed_approval_rejected_then_bound_succeeds(self):
        with tempfile.TemporaryDirectory() as tmp:
            data = Path(tmp)
            self._configure_service(data)
            device = TestClient(service.device_app, base_url="https://127.0.0.1:8877")
            with TestClient(service.app, base_url="http://127.0.0.1:8876") as admin:
                setup_admin(admin, data, email="admin@acme.com")
                member_id, _ = self._activate_member(admin, "clerk@acme.com", "ClerkPass123!")

                # Insert a genuine legacy paired device row with owner_user_id = NULL.
                legacy_token = "legacy-device-token-041"
                with service.db() as conn:
                    cur = conn.execute(
                        "INSERT INTO devices(name, token, created, owner_user_id) VALUES (?, ?, ?, NULL)",
                        ("旧版 iPhone", token_hash(legacy_token), "2026-11-01T09:00:00+08:00"),
                    )
                    device_id = cur.lastrowid

                headers = {"Authorization": f"Bearer {legacy_token}"}
                me = device.get("/api/device/me", headers=headers)
                self.assertEqual(me.status_code, 200)
                self.assertEqual(me.json()["operator_email"], "")
                self.assertFalse(me.json()["operator_verified"])

                # Legacy phone can upload and save drafts without inventing any fake email.
                sample_name, sample_kind, sample_bytes = samples()[0]
                fields = {
                    "supplier": "旧设备供应商",
                    "date": "2026-12-01",
                    "number": "LEG-001",
                    "item": "办公采购",
                    "category": "办公采购",
                    "total": "120.00",
                    "tax": "7.20",
                }
                uploaded = device.post(
                    "/api/mobile/import",
                    headers=headers,
                    files={"file": (sample_name, sample_bytes, sample_kind)},
                    data={"fields": json.dumps(fields), "raw": "供应商：旧设备供应商"},
                )
                self.assertEqual(uploaded.status_code, 200)
                doc = uploaded.json()

                draft = device.post(
                    f"/api/docs/{doc['id']}/review",
                    headers=headers,
                    json={"fields": {**fields, "item": "修订草稿"}, "revision": doc["revision"], "approve": False},
                )
                self.assertEqual(draft.status_code, 200)
                self.assertFalse(draft.json()["operator_recorded"])
                self.assertEqual(draft.json()["approved_by"], "")

                before_reject = admin.get(f"/api/docs/{doc['id']}/detail").json()
                self.assertEqual(before_reject["status"], "review")
                self.assertEqual(before_reject["revision"], 1)
                history_count_before = len(before_reject["history"])

                # Formal approval from an unbound legacy phone MUST be rejected without mutating status, revision, or history.
                rejected = device.post(
                    f"/api/docs/{doc['id']}/review",
                    headers=headers,
                    json={"fields": {**fields, "item": "修订草稿"}, "revision": before_reject["revision"], "approve": True},
                )
                self.assertEqual(rejected.status_code, 403)

                after_reject = admin.get(f"/api/docs/{doc['id']}/detail").json()
                self.assertEqual(after_reject["status"], "review")
                self.assertEqual(after_reject["revision"], before_reject["revision"])
                self.assertEqual(after_reject["approved_by"], "")
                self.assertEqual(len(after_reject["history"]), history_count_before)

                # Admin binds the existing legacy device to clerk@acme.com without re-pairing.
                bound = admin.patch(
                    f"/api/devices/{device_id}",
                    json={"owner_user_id": member_id},
                )
                self.assertEqual(bound.status_code, 200, bound.text)
                self.assertEqual(bound.json()["owner_email"], "clerk@acme.com")

                # The exact same token now has verified identity and approval succeeds with full audit trail.
                me_after = device.get("/api/device/me", headers=headers).json()
                self.assertTrue(me_after["operator_verified"])
                self.assertEqual(me_after["operator_email"], "clerk@acme.com")

                approved = device.post(
                    f"/api/docs/{doc['id']}/review",
                    headers=headers,
                    json={"fields": {**fields, "item": "修订草稿"}, "revision": after_reject["revision"], "approve": True},
                )
                self.assertEqual(approved.status_code, 200, approved.text)
                self.assertTrue(approved.json()["operator_recorded"])
                self.assertEqual(approved.json()["approved_by"], "clerk@acme.com")

                final_detail = admin.get(f"/api/docs/{doc['id']}/detail").json()
                self.assertEqual(final_detail["status"], "approved")
                self.assertEqual(final_detail["approved_by"], "clerk@acme.com")
                self.assertEqual(final_detail["history"][0]["action"], "确认复核")
                self.assertEqual(final_detail["history"][0]["actor_email"], "clerk@acme.com")
                self.assertEqual(final_detail["history"][0]["actor_device"], "旧版 iPhone")

    def test_mobile_ocr_failure_preserved_and_two_client_sync_conflict(self):
        with tempfile.TemporaryDirectory() as tmp:
            data = Path(tmp)
            self._configure_service(data)
            device = TestClient(service.device_app, base_url="https://127.0.0.1:8877")
            with TestClient(service.app, base_url="http://127.0.0.1:8876") as admin:
                setup_admin(admin, data, email="admin@acme.com")
                invite = admin.post("/api/devices/invite").json()
                token = device.post("/api/pair", json={"code": invite["code"], "name": "iPhone"}).json()["token"]
                headers = {"Authorization": f"Bearer {token}"}

                sample_name, sample_kind, sample_bytes = samples()[0]
                empty_fields = {k: "" for k in service.FIELDS}
                imported = device.post(
                    "/api/mobile/import",
                    headers=headers,
                    files={"file": (sample_name, sample_bytes, sample_kind)},
                    data={
                        "fields": json.dumps(empty_fields),
                        "raw": "",
                        "ocr_status": "failed",
                        "ocr_detail": "未识别到文字，请对照原件补录",
                    },
                )
                self.assertEqual(imported.status_code, 200, imported.text)
                doc = imported.json()
                self.assertEqual(doc["status"], "failed")
                self.assertEqual(doc["detail"], "未识别到文字，请对照原件补录")

                # Two clients: desktop reads rev 0, phone saves draft (rev 1), desktop stale approve gets 409.
                desktop_rev0 = admin.get(f"/api/docs/{doc['id']}/detail").json()
                self.assertEqual(desktop_rev0["revision"], 0)

                valid_fields = {
                    "supplier": "手工补录公司",
                    "date": "2026-12-01",
                    "number": "MAN-100",
                    "item": "技术服务",
                    "category": "技术服务",
                    "total": "500.00",
                    "tax": "30.00",
                    "currency": "CNY",
                }
                phone_draft = device.post(
                    f"/api/docs/{doc['id']}/review",
                    headers=headers,
                    json={"fields": valid_fields, "revision": 0, "approve": False},
                )
                self.assertEqual(phone_draft.status_code, 200)

                stale_desktop = admin.post(
                    f"/api/docs/{doc['id']}/review",
                    json={"fields": valid_fields, "revision": 0, "approve": True},
                )
                self.assertEqual(stale_desktop.status_code, 409)

                # Desktop reloads rev 1 and approves; phone sees verified approval.
                desktop_rev1 = admin.get(f"/api/docs/{doc['id']}/detail").json()
                self.assertEqual(desktop_rev1["revision"], 1)
                approved = admin.post(
                    f"/api/docs/{doc['id']}/review",
                    json={"fields": valid_fields, "revision": 1, "approve": True},
                )
                self.assertEqual(approved.status_code, 200)
                phone_view = device.get(f"/api/docs/{doc['id']}/detail", headers=headers).json()
                self.assertEqual(phone_view["status"], "approved")
                self.assertEqual(phone_view["approved_by"], "admin@acme.com")

    def test_legacy_041_db_upgrade_and_rollback_compatibility(self):
        """Upgrading a real 0.4.1 SQLite DB must preserve all data AND allow 0.4.1 rollback writes."""
        with tempfile.TemporaryDirectory() as tmp:
            data = Path(tmp)
            db_path = data / "ledger.sqlite3"
            now_str = iso_utc(utc_now())

            # Create an authentic 0.4.1 database before starting the 0.4.2 backend.
            conn = sqlite3.connect(db_path)
            conn.row_factory = sqlite3.Row
            with conn:
                conn.execute("""CREATE TABLE docs (
                    id INTEGER PRIMARY KEY, digest TEXT UNIQUE, name TEXT, kind TEXT, content BLOB,
                    created TEXT, status TEXT DEFAULT 'processing', fields TEXT, raw TEXT DEFAULT '',
                    source TEXT DEFAULT '', pages INTEGER DEFAULT 0, revision INTEGER DEFAULT 0,
                    detail TEXT DEFAULT '', approved TEXT DEFAULT '', origin TEXT NOT NULL DEFAULT '网页导入')""")
                conn.execute("CREATE TABLE history(doc INTEGER,stamp TEXT,action TEXT,fields TEXT)")
                conn.execute("CREATE TABLE devices(id INTEGER PRIMARY KEY, name TEXT NOT NULL, token TEXT UNIQUE NOT NULL, created TEXT NOT NULL)")
                init_auth_schema(conn)
                conn.execute("INSERT INTO workspace(id, domain, created_at) VALUES (1, 'acme.com', ?)", (now_str,))
                conn.execute(
                    """INSERT INTO users(email, name, role, password_hash, active, created_at, last_login_at)
                       VALUES ('boss@acme.com', 'boss', 'admin', ?, 1, ?, ?)""",
                    (hash_password("BossSecret123!"), now_str, now_str),
                )
                legacy_token = "old-041-phone-token"
                conn.execute(
                    "INSERT INTO devices(name, token, created) VALUES (?, ?, ?)",
                    ("旧手机 0.4.1", token_hash(legacy_token), now_str),
                )
                _, sample_kind, sample_bytes = samples()[0]
                old_fields = json.dumps({
                    "supplier": "老账单供应商",
                    "date": "2026-11-15",
                    "number": "OLD-041",
                    "item": "办公采购",
                    "category": "办公采购",
                    "total": "99.00",
                    "tax": "",
                })
                cur = conn.execute(
                    """INSERT INTO docs(digest, name, kind, content, created, status, fields, raw, source, pages, revision, detail, approved, origin)
                       VALUES (?, 'old.png', ?, ?, ?, 'review', ?, 'old raw', 'OCR', 1, 0, '', '', '手机采集')""",
                    ("b" * 64, sample_kind, sample_bytes, now_str, old_fields),
                )
                old_doc_id = cur.lastrowid
                conn.execute("INSERT INTO history VALUES (?,?,?,?)", (old_doc_id, now_str, "手机提交", old_fields))
            conn.close()

            # Upgrade via 0.4.2 lifespan and verify all existing rows remain usable.
            self._configure_service(data)
            device = TestClient(service.device_app, base_url="https://127.0.0.1:8877")
            with TestClient(service.app, base_url="http://127.0.0.1:8876") as admin:
                login = admin.post("/api/auth/login", json={"email": "boss@acme.com", "password": "BossSecret123!"})
                self.assertEqual(login.status_code, 200, login.text)

                devices_resp = admin.get("/api/devices").json()
                self.assertEqual(len(devices_resp["devices"]), 1)
                self.assertEqual(devices_resp["devices"][0]["name"], "旧手机 0.4.1")
                self.assertEqual(devices_resp["devices"][0]["owner_email"], "")

                # Existing legacy phone token still reads existing receipt.
                phone_docs = device.get("/api/docs", headers={"Authorization": f"Bearer {legacy_token}"})
                self.assertEqual(phone_docs.status_code, 200)
                self.assertEqual(phone_docs.json()[0]["id"], old_doc_id)

                # 0.4.2 admin approves the old receipt (writes to history + history_actors).
                approve = admin.post(
                    f"/api/docs/{old_doc_id}/review",
                    json={"fields": json.loads(old_fields), "revision": 0, "approve": True},
                )
                self.assertEqual(approve.status_code, 200, approve.text)

            # Verify rollback compatibility: legacy 0.4.1 SQL writes (4-column positional history insert,
            # 3-column devices insert, 7-column docs insert) MUST all succeed on the upgraded DB!
            rollback_conn = sqlite3.connect(db_path)
            rollback_conn.row_factory = sqlite3.Row
            with rollback_conn:
                history_cols = [r["name"] for r in rollback_conn.execute("PRAGMA table_info(history)")]
                self.assertEqual(history_cols, ["doc", "stamp", "action", "fields"])
                rollback_conn.execute(
                    "INSERT INTO history VALUES (?,?,?,?)",
                    (old_doc_id, now_str, "0.4.1 回退保存", old_fields),
                )
                rollback_conn.execute(
                    "INSERT INTO devices(name,token,created) VALUES (?,?,?)",
                    ("回退配对手机", token_hash("rollback-token"), now_str),
                )
                rollback_conn.execute(
                    """INSERT OR IGNORE INTO docs(digest,name,kind,content,created,fields,origin)
                       VALUES (?,?,?,?,?,?,?)""",
                    ("c" * 64, "rollback.png", "image/png", b"\x89PNG\r\n\x1a\n", now_str, old_fields, "网页导入"),
                )
            rollback_conn.close()

            # Reopen on 0.4.2 and verify rollback-written history and 0.4.2 audit history both read cleanly!
            self.enterContext(patch.object(service, "workers", ThreadPoolExecutor(max_workers=1)))
            with TestClient(service.app, base_url="http://127.0.0.1:8876") as admin:
                login = admin.post("/api/auth/login", json={"email": "boss@acme.com", "password": "BossSecret123!"})
                self.assertEqual(login.status_code, 200)
                detail = admin.get(f"/api/docs/{old_doc_id}/detail").json()
                self.assertEqual(detail["approved_by"], "boss@acme.com")
                actions = [(h["action"], h["actor_email"]) for h in detail["history"]]
                self.assertEqual(
                    actions,
                    [
                        ("0.4.1 回退保存", ""),
                        ("确认复核", "boss@acme.com"),
                        ("手机提交", ""),
                    ],
                )


if __name__ == "__main__":
    unittest.main()
