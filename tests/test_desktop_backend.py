"""Tests for cross-platform desktop backend support (signal fallback and PDF page preview)."""
import signal
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest.mock import MagicMock, patch

from fastapi.testclient import TestClient

import app as service
import serve
from test_workspace_login import initialize_admin


class DesktopBackendTest(unittest.TestCase):
    def test_signal_handlers_fall_back_when_loop_signals_unsupported(self):
        loop = MagicMock()
        loop.add_signal_handler.side_effect = NotImplementedError("Windows ProactorEventLoop")
        triggered = []

        def stop():
            triggered.append(True)

        fake_previous = object()
        registered = {}

        def fake_getsignal(sig):
            return fake_previous

        def fake_signal(sig, handler):
            registered[sig] = handler

        with patch("serve.signal.getsignal", side_effect=fake_getsignal), \
                patch("serve.signal.signal", side_effect=fake_signal):
            installed = serve.install_signal_handlers(loop, stop)
            self.assertTrue(installed)
            self.assertIn(signal.SIGINT, registered)
            registered[signal.SIGINT](signal.SIGINT, None)
            loop.call_soon_threadsafe.assert_called_once_with(stop)
            serve.restore_signal_handlers(loop, installed)
            self.assertIs(registered[signal.SIGINT], fake_previous)

    def test_pdf_page_endpoint_requires_member_auth_and_renders_png(self):
        pdf_bytes = (service.ROOT / "mobile/assets/samples/office.pdf").read_bytes()
        png_bytes = (service.ROOT / "mobile/assets/samples/freight.png").read_bytes()
        with tempfile.TemporaryDirectory() as tmp, \
                patch.object(service, "DATA", Path(tmp)), \
                patch.object(service, "workers", ThreadPoolExecutor(max_workers=1)), \
                TestClient(service.app, base_url="http://127.0.0.1") as web:
            self.assertEqual(web.get("/api/docs/1/page/1").status_code, 401)
            initialize_admin(web, Path(tmp))
            pdf_doc = web.post(
                "/api/import",
                files={"file": ("office.pdf", pdf_bytes, "application/pdf")},
            ).json()
            img_doc = web.post(
                "/api/import",
                files={"file": ("freight.png", png_bytes, "image/png")},
            ).json()
            rendered = web.get(f"/api/docs/{pdf_doc['id']}/page/1")
            self.assertEqual(rendered.status_code, 200)
            self.assertEqual(rendered.headers["content-type"], "image/png")
            self.assertTrue(rendered.content.startswith(b"\x89PNG\r\n\x1a\n"))
            self.assertEqual(web.get(f"/api/docs/{pdf_doc['id']}/page/2").status_code, 404)
            self.assertEqual(web.get(f"/api/docs/{img_doc['id']}/page/1").status_code, 400)
            # Paired device listener must not expose desktop-only PDF preview routes without member session.
            device = TestClient(service.device_app)
            self.addCleanup(device.close)
            self.assertEqual(device.get(f"/api/docs/{pdf_doc['id']}/page/1").status_code, 404)

    def test_maintenance_readonly_sentinel_blocks_writes_on_both_listeners(self):
        with tempfile.TemporaryDirectory() as tmp, \
                patch.object(service, "DATA", Path(tmp)), \
                patch.object(service, "workers", ThreadPoolExecutor(max_workers=1)), \
                TestClient(service.app, base_url="http://127.0.0.1") as web:
            initialize_admin(web, Path(tmp))
            sentinel = Path(tmp) / ".maintenance-readonly"
            sentinel.write_text("updating\n", encoding="utf-8")
            # Health probes and reads remain allowed during upgrade verification.
            self.assertEqual(web.get("/api/auth/status").status_code, 200)
            self.assertEqual(web.get("/api/docs").status_code, 200)
            # Mutating desktop requests return 503.
            self.assertEqual(web.post("/api/samples").status_code, 503)
            # Mutating device listener requests also return 503.
            device = TestClient(service.device_app)
            self.addCleanup(device.close)
            self.assertEqual(
                device.post("/api/pair", json={"code": "12345678", "name": "Phone"}).status_code,
                503,
            )
            sentinel.unlink()
            self.assertEqual(web.post("/api/samples").status_code, 200)

    def test_find_agent_browser_discovers_nvm_under_finder_path_and_prefers_bundled_or_override(self):
        import agent_invoices

        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            home = tmp_path / "home"
            nvm_bin = home / ".nvm" / "versions" / "node" / "v25.9.0" / "bin"
            nvm_bin.mkdir(parents=True)
            nvm_cli = nvm_bin / "agent-browser"
            nvm_cli.write_text("#!/usr/bin/env node\n", encoding="utf-8")
            nvm_cli.chmod(0o755)

            finder_env = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": str(home)}
            found, extra = agent_invoices.find_agent_browser(
                env=finder_env,
                home=home,
                root=tmp_path / "empty-root",
                platform_name="darwin",
            )
            self.assertEqual(found, str(nvm_cli))
            self.assertIn(str(nvm_bin), extra)

            # Explicit env override wins over nvm/standard dirs.
            override = tmp_path / "custom-agent-browser"
            override.write_text("#!/bin/sh\n", encoding="utf-8")
            override.chmod(0o755)
            found_ov, _ = agent_invoices.find_agent_browser(
                env={**finder_env, "BILLDESK_AGENT_BROWSER": str(override)},
                home=home,
                root=tmp_path / "empty-root",
                platform_name="darwin",
            )
            self.assertEqual(found_ov, str(override))

            # Bundled binary wins over explicit override and PATH.
            bundled_root = tmp_path / "bundled-root"
            bundled_bin = bundled_root / "bin"
            bundled_bin.mkdir(parents=True)
            bundled_cli = bundled_bin / "agent-browser"
            bundled_cli.write_text("#!/bin/sh\n", encoding="utf-8")
            bundled_cli.chmod(0o755)
            found_bundled, _ = agent_invoices.find_agent_browser(
                env={**finder_env, "BILLDESK_AGENT_BROWSER": str(override)},
                home=home,
                root=bundled_root,
                platform_name="darwin",
            )
            self.assertEqual(found_bundled, str(bundled_cli))
