import os
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch

from fastapi.testclient import TestClient

import app
from test_workspace_login import initialize_admin


STATUS = "/api/admin/settings/status"
ODOO = {
    "BILLDESK_ODOO_URL": "https://odoo.example.test",
    "BILLDESK_ODOO_DB": "private-ledger",
    "BILLDESK_ODOO_LOGIN": "integration@example.test",
    "BILLDESK_ODOO_API_KEY": "test-only-key",
    "BILLDESK_ODOO_COMPANY": "  Example Company  ",
    "BILLDESK_ODOO_EXPENSE_ACCOUNT": "6401",
}


class SettingsStatusTest(unittest.TestCase):
    def setUp(self):
        self.data = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        self.enterContext(patch.object(app, "DATA", self.data))
        self.enterContext(patch.object(app, "workers", ThreadPoolExecutor(max_workers=1)))
        self.enterContext(patch.dict(os.environ))
        for key in list(os.environ):
            if key.startswith("BILLDESK_ODOO_"):
                del os.environ[key]
        connect = self.enterContext(patch.object(app.odoo_vendor_bills, "connect_odoo"))
        self.addCleanup(connect.assert_not_called)
        self.web = self.enterContext(TestClient(app.app, base_url="http://127.0.0.1", client=("127.0.0.1", 50000)))
        initialize_admin(self.web, self.data)

    def test_local_validation_only_returns_public_fields(self):
        os.environ.update(ODOO)
        response = self.web.get(STATUS)
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.headers["cache-control"], "no-store")
        self.assertEqual(response.json(), {
            "odoo_status": "configured", "odoo_company": "Example Company", "data_directory": str(self.data),
        })
        for method in ("POST", "PUT", "PATCH", "DELETE"):
            with self.subTest(method=method):
                self.assertEqual(self.web.request(method, STATUS).status_code, 405)

    def test_missing_and_invalid_settings_hide_company_and_errors(self):
        for values, expected in (
            ({}, "missing"),
            ({"BILLDESK_ODOO_URL": "  "}, "missing"),
            ({"BILLDESK_ODOO_COMPANY": "Private"}, "invalid"),
            ({**ODOO, "BILLDESK_ODOO_URL": "https://user@example.test"}, "invalid"),
            ({**ODOO, "BILLDESK_ODOO_URL": "https://[bad-host"}, "invalid"),
            ({**ODOO, "BILLDESK_ODOO_TIMEOUT_SECONDS": "31"}, "invalid"),
        ):
            with self.subTest(values=values), patch.dict(os.environ, values):
                response = self.web.get(STATUS)
                self.assertEqual(response.status_code, 200)
                self.assertEqual(response.json(), {
                    "odoo_status": expected, "odoo_company": "", "data_directory": str(self.data),
                })

    def test_directory_requires_both_local_host_and_loopback_peer(self):
        os.environ.update(ODOO)
        for origin, peer, local in (
            ("https://localhost:8878", "::1", True),
            ("https://[::1]:8878", "::1", True),
            ("https://ledger.example.test:8878", "127.0.0.1", False),
            ("https://ledger.example.test:8878", "192.0.2.10", False),
            ("https://localhost:8878", "192.0.2.10", False),
        ):
            with self.subTest(origin=origin, peer=peer), patch.object(app.app.state, "web_origin", origin, create=True):
                client = TestClient(app.app, base_url=origin, client=(peer, 50000), cookies=dict(self.web.cookies))
                self.addCleanup(client.close)
                response = client.get(STATUS, headers={"X-Forwarded-For": "127.0.0.1", "X-Forwarded-Host": "localhost"})
                self.assertEqual(response.status_code, 200)
                self.assertEqual(response.json(), {
                    "odoo_status": "configured", "odoo_company": "Example Company",
                    "data_directory": str(self.data) if local else "",
                })

    def test_guests_members_and_phone_cannot_read_settings(self):
        os.environ.update(ODOO)
        member = TestClient(app.app, base_url="http://127.0.0.1")
        self.addCleanup(member.close)
        phone = TestClient(app.device_app, cookies=dict(self.web.cookies))
        self.addCleanup(phone.close)
        invite = self.web.post("/api/admin/invites", json={"email": "member@ledger.example.test"})
        invite.raise_for_status()
        with patch.object(app.odoo_vendor_bills, "load_config") as load:
            self.assertEqual(member.get(STATUS).status_code, 401)
            member.post("/api/auth/invite/activate", json={
                "token": invite.json()["token"], "password": "invited-user-password",
            }).raise_for_status()
            self.assertEqual(member.get(STATUS).status_code, 403)
            self.assertEqual(phone.get(STATUS).status_code, 404)
            load.assert_not_called()
