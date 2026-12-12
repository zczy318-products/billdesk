import base64
import io
import json
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch

from fastapi.testclient import TestClient
from openpyxl import load_workbook

import app as service
from pairing import Invitations
from test_workspace_login import initialize_admin


class SharedWorkspaceTest(unittest.TestCase):
    def test_invitation_rotation_and_expiry(self):
        invitations = Invitations()
        with patch("pairing.time.monotonic", return_value=10):
            first, _, _ = invitations.issue()
            second, code, _ = invitations.issue()
            self.assertNotEqual(second, first)
        with patch("pairing.time.monotonic", return_value=309):
            self.assertEqual(invitations.issue(reuse=True), (second, code, 1))
        with patch("pairing.time.monotonic", return_value=310):
            self.assertEqual(invitations.status()["status"], "expired")
            self.assertFalse(invitations.consume(code))
            fresh, _, ttl = invitations.issue(reuse=True)
            self.assertNotEqual(fresh, second)
            self.assertEqual(ttl, 300)

    def test_pair_submit_review_conflict_export_and_revoke(self):
        fields = dict(supplier="Example", number="TEST-0001", date="2026-12-01",
                      item="Paper", category="办公采购", total="12.34", tax="0.50")
        image = (service.ROOT / "mobile/assets/samples/freight.png").read_bytes()
        with tempfile.TemporaryDirectory() as tmp, \
                patch.object(service, "DATA", Path(tmp)), \
                patch.object(service, "workers", ThreadPoolExecutor(max_workers=1)), \
                patch.object(service, "invitations", Invitations()), \
                patch.object(service.app.state, "fingerprint", "a" * 64, create=True), \
                patch.object(service.app.state, "device_url", "https://127.0.0.1:8877", create=True), \
                TestClient(service.app, base_url="http://127.0.0.1") as web:
            initialize_admin(web, Path(tmp))
            device = TestClient(service.device_app)
            self.addCleanup(device.close)
            self.assertEqual(device.get("/api/docs").status_code, 401)
            self.assertEqual(device.get("/api/devices").status_code, 404)
            invitation = web.post("/api/devices/invite").json()
            self.assertEqual(invitation["link"], invitation["address"] + "#" + invitation["pin"] + invitation["code"])
            landing = device.get(invitation["link"])
            self.assertEqual(landing.status_code, 200)
            self.assertEqual(landing.headers["content-type"], "text/html; charset=utf-8")
            self.assertEqual(landing.headers["cache-control"], "no-store")
            self.assertIn("复制配对链接", landing.text)
            self.assertNotIn(invitation["pin"] + invitation["code"], landing.text)
            self.assertEqual(device.head("/").content, b"")
            self.assertEqual(device.get("/pairing.js").status_code, 200)
            self.assertEqual(device.get("/static/app.js").status_code, 404)
            self.assertEqual(web.get("/api/devices").json()["invitation"]["status"], "active")
            mime, image_data = invitation["qr_image"].split(",", 1)
            self.assertEqual(mime, "data:image/svg+xml;base64")
            self.assertIn(b"<svg", base64.b64decode(image_data, validate=True))
            same = web.post("/api/devices/invite?reuse=true").json()
            self.assertEqual(same["link"], invitation["link"])
            self.assertEqual(device.post("/api/devices/invite").status_code, 404)
            body = {"code": invitation["code"], "name": "Test phone"}
            paired = device.post("/api/pair", json=body)
            self.assertEqual(paired.status_code, 200)
            self.assertEqual(web.get("/api/devices").json()["invitation"], {"id": invitation["id"], "status": "used"})
            self.assertEqual(device.post("/api/pair", json=body).status_code, 403)
            device.headers["Authorization"] = "Bearer " + paired.json()["token"]
            form = {"fields": json.dumps(fields), "raw": "Example receipt"}
            files = {"file": ("receipt.png", image, "image/png")}
            submitted = device.post("/api/mobile/import", data=form, files=files).json()
            repeated = device.post("/api/mobile/import", data=form, files=files).json()
            self.assertEqual(submitted["id"], repeated["id"])
            self.assertEqual(len(web.get("/api/docs").json()), 1)
            self.assertEqual(submitted["origin"], "手机采集")
            self.assertEqual(web.get("/api/export").status_code, 409)
            path = f"/api/docs/{submitted['id']}"
            self.assertEqual(web.get(path + "/original").content, image)
            self.assertEqual(web.post(path + "/review", json={
                "revision": 0, "approve": False, "fields": dict(fields, supplier="Updated")
            }).status_code, 200)
            self.assertEqual(device.post(path + "/review", json={
                "revision": 0, "approve": True, "fields": fields
            }).status_code, 409)
            latest = device.get(path + "/detail").json()
            self.assertEqual(latest["fields"]["supplier"], "Updated")
            self.assertEqual(device.post(path + "/review", json={
                "revision": latest["revision"], "approve": True, "fields": latest["fields"]
            }).status_code, 200)
            self.assertEqual(web.get(path + "/detail").json()["status"], "approved")
            sheet = load_workbook(io.BytesIO(web.get("/api/export").content)).active
            self.assertEqual(sheet["F2"].value, 12.34)
            self.assertEqual(sheet.max_row, 2)
            device_id = web.get("/api/devices").json()["devices"][0]["id"]
            self.assertEqual(web.delete(f"/api/devices/{device_id}").status_code, 200)
            self.assertEqual(device.get(path + "/original").status_code, 401)
