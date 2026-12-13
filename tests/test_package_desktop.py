"""Deterministic tests for cross-platform desktop backend packaging (Windows, Linux, macOS)."""
import json
import os
import plistlib
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "scripts"))
import package_desktop as pkg


class PackageDesktopTest(unittest.TestCase):
    def test_default_bundle_runs_without_workbench_and_legacy_is_optional(self):
        with tempfile.TemporaryDirectory() as tmp:
            bundle = Path(tmp) / "release"
            dest = pkg.bundle_backend("linux", bundle)
            self.assertFalse((dest / "static").exists())
            self.assertFalse((dest / "mobile/assets/fonts").exists())
            self.assertTrue((dest / "mobile/assets/samples/office.pdf").is_file())
            self.check_service(dest, False)
            dest = pkg.bundle_backend("linux", bundle, legacy_web=True)
            self.check_service(dest, True)
            self.check_service(dest, False, BILLDESK_LEGACY_WEB="0")

    def check_service(self, dest, legacy, **options):
        # Import from the delivered files, with the source tree off sys.path.
        env = dict(os.environ, BILLDESK_DATA=str(dest.parent / "test-data"))
        env.pop("BILLDESK_LEGACY_WEB", None)
        env.update(options)
        subprocess.run([sys.executable, "-E", "-B", "-c", """
import sys
from fastapi.testclient import TestClient
import app
legacy = sys.argv[1] == 'True'
with TestClient(app.app, base_url='http://127.0.0.1') as client:
    assert client.get('/api/auth/status').json()['initialized'] is False
    assert client.get('/api/docs', headers={'Accept-Language': 'en'}).json()['detail'] == 'Sign in to the workspace first.'
    page = client.get('/')
    assert page.status_code == 200 and page.headers['cache-control'] == 'no-store'
    for path in ['/static/app.js', '/assets/ledger-mark.png', '/resources/service.en.json']:
        assert client.get(path).status_code == (200 if legacy else 404), path
    if not legacy:
        assert '/invite.js' in page.text
        assert client.get('/invite.js').status_code == 200
    phone = TestClient(app.device_app)
    assert '/pairing.js' in phone.get('/').text
    assert phone.get('/pairing.js').status_code == 200
    for path in ['/static/app.js', '/api/auth/status', '/invite.js']:
        assert phone.get(path).status_code == 404, path
""", str(legacy)], check=True, cwd=dest, env=env)

    @unittest.skipUnless(sys.platform == "darwin", "macOS Installer tools required")
    def test_macos_installer_only_delivers_the_app_to_applications(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app = root / "Billdesk.app"
            (app / "Contents/MacOS").mkdir(parents=True)
            (app / "Contents/MacOS/Billdesk").write_bytes(b"test")
            (app / "Contents/Info.plist").write_bytes(plistlib.dumps({
                "CFBundleIdentifier": "com.billdesk.qingzhang",
                "CFBundlePackageType": "APPL", "CFBundleExecutable": "Billdesk",
                "CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "4",
            }))
            (root / "private.sqlite").write_bytes(b"private")
            package = root / "test.pkg"
            pkg.build_macos_installer(app, package)
            entries = subprocess.check_output(["pkgutil", "--payload-files", package], text=True)
            self.assertIn("Billdesk.app/Contents/MacOS/Billdesk", entries)
            self.assertNotIn("private.sqlite", entries)
            expanded = root / "expanded"
            subprocess.run(["pkgutil", "--expand", package, expanded], check=True)
            from xml.etree import ElementTree
            info = ElementTree.parse(expanded / "PackageInfo").getroot()
            self.assertEqual(info.get("install-location"), "/Applications")
            self.assertEqual(info.get("version"), "1.2.3.4")
            self.assertIsNone(info.find("relocate/bundle"))

    def test_windows_root_python_exe_layout_resolution_and_bundling(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            win_python = tmp_path / "cpython-3.11-windows-x86_64"
            (win_python / "Lib" / "site-packages").mkdir(parents=True)
            exe = win_python / "python.exe"
            exe.write_bytes(b"MZ-stub-python-exe")

            # Passing python.exe at runtime root must resolve to the runtime root, not its parent!
            self.assertEqual(pkg.resolve_standalone_python_dir(exe), win_python.resolve())
            self.assertEqual(pkg.find_runtime_python(win_python, "windows"), exe)

            win_bundle = tmp_path / "Release"
            win_bundle.mkdir()
            dest = pkg.bundle_backend(
                platform="windows",
                app_path=win_bundle,
                standalone_python=exe,
                sign_adhoc=False,
                skip_install=True,
            )
            self.assertEqual(dest, win_bundle / "backend")
            self.assertTrue((dest / "serve.py").is_file())
            for name in ("ai_assist.py", "ai_vision.py", "mail_links.py", "document_links.py", "rule_center.py", "ledger_backup.py"):
                self.assertTrue((dest / name).is_file())
            self.assertTrue((dest / "dashboard.py").is_file())
            self.assertTrue((dest / "odoo_vendor_bills.py").is_file())
            self.assertTrue((dest / "intake_formats.py").is_file())
            self.assertTrue((dest / "runtime" / "python.exe").is_file())
            manifest = json.loads((dest / "backend_manifest.json").read_text(encoding="utf-8"))
            self.assertTrue(manifest["bundled_runtime"])
            self.assertEqual(manifest["platform"], "windows")

    def test_posix_bin_python_layout_and_linux_aarch64_index(self):
        with tempfile.TemporaryDirectory() as tmp:
            posix_python = Path(tmp) / "cpython-3.11-linux-aarch64"
            (posix_python / "bin").mkdir(parents=True)
            py311 = posix_python / "bin" / "python3.11"
            py311.write_text("#!/bin/sh\n", encoding="utf-8")

            self.assertEqual(pkg.resolve_standalone_python_dir(py311), posix_python.resolve())
            self.assertEqual(pkg.find_runtime_python(posix_python, "linux"), py311)

        self.assertEqual(
            pkg.extra_index_args("linux", arch="aarch64"),
            [
                "--find-links",
                "https://www.paddlepaddle.org.cn/packages/stable/cpu/paddlepaddle/",
            ],
        )
        self.assertEqual(pkg.extra_index_args("linux", arch="x86_64"), [])
        self.assertEqual(pkg.extra_index_args("windows", arch="amd64"), [])

    def test_relocatability_audit_rejects_pyvenv_and_absolute_symlinks(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "pyvenv.cfg").write_text("home = /opt/homebrew\n", encoding="utf-8")
            with self.assertRaises(RuntimeError):
                pkg.audit_relocatability(root, check_macho=False)

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            os.symlink("/usr/bin/python3", root / "python")
            with self.assertRaises(RuntimeError):
                pkg.audit_relocatability(root, check_macho=False)
