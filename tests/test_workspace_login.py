import json
import os
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import patch
from urllib.parse import parse_qs, unquote, urlsplit

from fastapi.testclient import TestClient
from playwright.sync_api import expect, sync_playwright

import app as service
from serve import office_web_config


ADMIN_EMAIL = "owner@ledger.example.test"
ADMIN_PASSWORD = "workspace-test-password"


def admin_setup_payload(data):
    return {"bootstrap_token": (data / "bootstrap.token").read_text().strip(),
            "email": ADMIN_EMAIL, "password": ADMIN_PASSWORD}


def initialize_admin(web, data):
    web.post("/api/auth/setup", json=admin_setup_payload(data)).raise_for_status()


class WorkspaceLoginTest(unittest.TestCase):
    def setUp(self):
        self.data = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.object(service, "DATA", self.data))
        self.enterContext(patch.object(service, "workers", ThreadPoolExecutor(max_workers=1)))
        self.web = self.enterContext(TestClient(service.app, base_url="http://127.0.0.1"))

    def test_desk_requires_authentication_before_data_access(self):
        for path in ("/api/docs", "/api/docs/1/original", "/api/export", "/api/devices", "/api/intake"):
            with self.subTest(path=path):
                self.assertEqual(self.web.get(path).status_code, 401)
        for path in ("/api/samples", "/api/import", "/api/devices/invite"):
            with self.subTest(path=path):
                self.assertEqual(self.web.post(path).status_code, 401)

    def test_language_is_per_request_and_preserves_auth_status(self):
        endpoint = "/api/docs"
        original = self.web.get(endpoint)
        english = self.web.get(endpoint, headers={"Accept-Language": "en-US"})
        self.assertEqual(english.status_code, 401)
        self.assertEqual(english.json()["detail"], "Sign in to the workspace first.")
        self.assertNotEqual(original.json(), english.json())
        self.assertEqual(original.json(), self.web.get(endpoint).json())
        initialize_admin(self.web, self.data)
        local = self.web.get("/api/dashboard").json()
        translated = self.web.get("/api/dashboard", headers={"Accept-Language": "en"}).json()
        self.assertEqual(translated["sources"][0]["name"], "Mail intake")
        self.assertNotEqual(local.pop("sources"), translated.pop("sources"))
        self.assertEqual(translated, local)

    def test_device_and_workspace_guards_respect_language(self):
        headers = {"Accept-Language": "en"}
        device = TestClient(service.device_app)
        response = device.get("/api/device/me", headers=headers)
        self.assertEqual(response.status_code, 401)
        self.assertEqual(response.json()["detail"], "This device is not paired or has been unpaired")
        self.assertNotEqual(response.json(), device.get("/api/device/me").json())
        blocked = self.web.post("/api/samples", headers={**headers, "Origin": "https://example.org"})
        self.assertEqual(blocked.status_code, 403)
        self.assertEqual(blocked.json()["detail"], "Submit this request from the workspace page.")

    def test_install_owner_claims_existing_workspace_once(self):
        self.assertFalse(self.web.get("/api/auth/status").json()["initialized"])
        setup = admin_setup_payload(self.data)
        self.assertFalse((self.data / "bootstrap.token").stat().st_mode & 0o077)
        for invalid_code in ("incorrect-proof", "无效初始化码"):
            wrong = self.web.post("/api/auth/setup", json={**setup, "bootstrap_token": invalid_code})
            self.assertEqual(wrong.status_code, 403)
        self.web.post("/api/auth/setup", json=setup).raise_for_status()
        self.assertEqual(self.web.get("/api/auth/status").json()["user"]["email"], ADMIN_EMAIL)
        self.assertFalse((self.data / "bootstrap.token").exists())
        self.assertEqual(self.web.post("/api/auth/setup", json=setup).status_code, 409)

    def test_invite_activation_permissions_and_immediate_deactivation(self):
        initialize_admin(self.web, self.data)
        email, password = "finance@ledger.example.test", "invited-user-password"
        member = TestClient(service.app, base_url="http://127.0.0.1")
        self.addCleanup(member.close)
        direct = member.post("/api/auth/login", json={"email": email, "password": password})
        self.assertEqual(direct.status_code, 401)
        office = "https://ledger.example.test:8878"
        with patch.object(service.app.state, "web_origin", office, create=True):
            invite = self.web.post("/api/admin/invites", json={"email": email})
        invite.raise_for_status()
        link = urlsplit(invite.json()["invite_url"])
        self.assertEqual(f"{link.scheme}://{link.netloc}", office)
        self.assertFalse(link.query)
        token = invite.json()["token"]
        inspected = member.post("/api/auth/invite/inspect", json={"token": token})
        inspected.raise_for_status()
        self.assertEqual(inspected.json()["email"], email)
        activation = {"token": token, "password": password}
        member.post("/api/auth/invite/activate", json=activation).raise_for_status()
        self.assertGreaterEqual(member.post("/api/auth/invite/activate", json=activation).status_code, 400)
        self.assertEqual(member.get("/api/docs").status_code, 200)
        self.assertEqual(member.get("/api/admin/members").status_code, 403)
        self.assertEqual(member.post("/api/devices/invite").status_code, 403)
        self.assertEqual(member.post("/api/admin/invites", json={"email": email}).status_code, 403)
        member.post("/api/auth/logout").raise_for_status()
        self.assertEqual(member.get("/api/docs").status_code, 401)
        member.post("/api/auth/login", json={"email": email, "password": password}).raise_for_status()
        user_id = member.get("/api/auth/status").json()["user"]["id"]
        self.web.patch(f"/api/admin/users/{user_id}", json={"active": False}).raise_for_status()
        self.assertEqual(member.get("/api/docs").status_code, 401)
        self.assertIn(member.post("/api/auth/login", json={"email": email, "password": password}).status_code, (401, 403))
        self.assertEqual(self.web.get("/api/docs").status_code, 200)

    def test_appearance_profiles_distinguish_new_accounts_from_upgrades(self):
        import workspace_auth

        owner = self.web.post('/api/auth/setup', json=admin_setup_payload(self.data)).json()['user']
        self.assertTrue(owner['modern_default'])
        self.assertEqual(owner, self.web.get('/api/auth/status').json()['user'])
        # Re-open the populated account table as it existed before this migration.
        with service.db() as conn:
            conn.execute('ALTER TABLE users DROP COLUMN modern_default')
            workspace_auth.init_auth_schema(conn)
            workspace_auth.init_auth_schema(conn)
        upgraded = self.web.get('/api/auth/status').json()['user']
        self.assertFalse(upgraded['modern_default'])
        self.assertEqual(upgraded['appearance_id'], owner['appearance_id'])
        invite = self.web.post('/api/admin/invites', json={'email': 'new@ledger.example.test'}).json()
        self.web.post('/api/auth/logout').raise_for_status()
        member = self.web.post('/api/auth/invite/activate', json={
            'token': invite['token'], 'password': ADMIN_PASSWORD}).json()['user']
        self.assertTrue(member['modern_default'])
        self.assertNotEqual(member['appearance_id'], owner['appearance_id'])
        self.web.post('/api/auth/logout').raise_for_status()
        self.assertIsNone(self.web.get('/api/auth/status').json()['user'])
        login = self.web.post('/api/auth/login', json={'email': ADMIN_EMAIL, 'password': ADMIN_PASSWORD})
        self.assertEqual(login.json()['user'], upgraded)

    def test_office_desk_uses_configured_https_address(self):
        origin = "https://ledger.example.test:8878"
        with patch.object(service.app.state, "web_origin", origin, create=True):
            self.assertEqual(self.web.get(origin + "/assets/ledger-mark.png").status_code, 200)
            self.assertEqual(self.web.get(origin + "/api/docs").status_code, 401)
            self.assertEqual(self.web.get("http://ledger.example.test:8878/api/docs").status_code, 403)
            self.assertEqual(self.web.post(origin + "/api/samples", headers={"Origin": "https://different.example.test"}).status_code, 403)

    def test_company_email_button_opens_a_prefilled_draft(self):
        mailbox = "https://drafts.example.test/compose"
        recipient = "accounts+finance@ledger.example.test"
        initialize_admin(self.web, self.data)

        def serve_workspace(route):
            request = route.request
            response = self.web.request(request.method, request.url, content=request.post_data_buffer,
                                        headers={"Content-Type": request.headers.get("content-type", "text/plain")})
            route.fulfill(status=response.status_code, content_type=response.headers.get("content-type"),
                          body=response.content)

        with sync_playwright() as driver, tempfile.TemporaryDirectory() as profile:
            if not Path(driver.firefox.executable_path).is_file():
                self.skipTest("Install Playwright Firefox to test the isolated mail composer.")
            handler = {"name": "Test mailbox", "uriTemplate": mailbox + "?uri=%s"}
            mailto = {"action": 2, "ask": False, "handlers": [handler]}
            handlers = {"defaultHandlersVersion": {}, "mimeTypes": {}, "schemes": {"mailto": mailto}}
            Path(profile, "handlers.json").write_text(json.dumps(handlers))
            browser = driver.firefox.launch_persistent_context(profile, headless=True, firefox_user_prefs={
                "security.external_protocol_requires_permission": False,
            })
            try:
                browser.route("http://127.0.0.1/**", serve_workspace)
                # A no-content response keeps the workspace visible like a native mail app.
                browser.route(mailbox + "**", lambda route: route.fulfill(status=204))
                page = browser.pages[0]
                page.goto("http://127.0.0.1/#members")
                email = page.get_by_label("成员企业邮箱")
                invite_button = page.get_by_role("button", name="用我的企业邮箱邀请")
                email.fill(ADMIN_EMAIL)
                invite_button.click()
                expect(page.locator("#createInviteAlert")).to_contain_text("已存在账号")
                expect(page.locator("#generatedInvite")).to_be_hidden()
                email.fill(recipient)

                def open_draft(control):
                    with browser.expect_event("request", predicate=lambda req: req.url.startswith(mailbox + "?")) as draft:
                        control.click()
                    return parse_qs(urlsplit(draft.value.url).query)["uri"][0]

                uri = open_draft(invite_button)
                draft = urlsplit(uri)
                self.assertEqual((draft.scheme, unquote(draft.path), draft.fragment), ("mailto", recipient, ""))
                fields = parse_qs(draft.query, strict_parsing=True)
                self.assertEqual(set(fields), {"subject", "body"})
                self.assertIn("青账", fields["subject"][0])
                body = fields["body"][0]
                invite = page.locator("#generatedInviteUrl").input_value()
                self.assertTrue(invite.startswith("http://127.0.0.1/#invite="))
                self.assertIn(invite, body.splitlines())
                self.assertIn("\r\n", body)
                browser.unroute(mailbox + "**")
                browser.route(mailbox + "**", lambda route: route.fulfill(content_type="text/html", body="<title>Draft</title>"))
                self.assertEqual(open_draft(page.get_by_role("link", name="再次打开邮件草稿")), uri)
                expect(page).to_have_title("Draft")
                invites = self.web.get("/api/admin/members").json()["invites"]
                self.assertEqual([(item["email"], item["status"]) for item in invites], [(recipient, "pending")])
            finally:
                browser.close()

    def test_reissued_and_revoked_invites_cannot_activate_a_member(self):
        initialize_admin(self.web, self.data)
        email = "finance@ledger.example.test"
        self.assertGreaterEqual(self.web.post("/api/admin/invites", json={"email": "finance@outside.example.test"}).status_code, 400)
        first = self.web.post("/api/admin/invites", json={"email": email}).json()
        second = self.web.post("/api/admin/invites", json={"email": email}).json()
        self.assertNotEqual(first["token"], second["token"])
        self.web.delete(f"/api/admin/invites/{second['id']}").raise_for_status()
        self.web.post("/api/auth/logout").raise_for_status()
        for token in (first["token"], second["token"]):
            self.assertGreaterEqual(self.web.post("/api/auth/invite/activate", json={"token": token, "password": "sample-invite-password"}).status_code, 400)
        self.assertEqual(self.web.get("/api/docs").status_code, 401)

    def test_expired_invite_cannot_be_redeemed(self):
        initialize_admin(self.web, self.data)
        issued = self.web.post("/api/admin/invites", json={"email": "finance@ledger.example.test"})
        issued.raise_for_status()
        token = issued.json()["token"]
        with patch("workspace_auth.utc_now", return_value=datetime.now(timezone.utc) + timedelta(days=4)):
            self.assertEqual(self.web.post("/api/auth/invite/inspect", json={"token": token}).status_code, 404)
            self.assertEqual(self.web.post("/api/auth/invite/activate", json={"token": token, "password": "test-activation-password"}).status_code, 404)

    def test_office_configuration_requires_tls(self):
        with patch.dict(os.environ, {"BILLDESK_WEB_ORIGIN": "http://ledger.example.test"}):
            with self.assertRaises(ValueError):
                office_web_config()
        with patch.dict(os.environ, {"BILLDESK_WEB_ORIGIN": "https://ledger.example.test", "BILLDESK_WEB_KEY": ""}):
            with self.assertRaises(ValueError):
                office_web_config()
