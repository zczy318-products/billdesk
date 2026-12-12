#!/usr/bin/env python3
"""Product-path local signed-update rehearsal (negative tamper, success upgrade, and failure rollback).

Exercises the ACTUAL DesktopUpdater code compiled inside Billdesk.app (via BILLDESK_UPDATE_AUTO_APPLY=1),
using a disposable test-only Ed25519 keypair, an isolated local HTTP feed, an isolated test ledger, and
a paired test mobile device token. Never touches customer data, real ports, or production signing keys.
"""
import argparse
import base64
import hashlib
import http.cookiejar
import http.server
import json
import os
import plistlib
import shutil
import socket
import socketserver
import ssl
import subprocess
import tarfile
import tempfile
import threading
import time
import urllib.request
from pathlib import Path

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

ROOT = Path(__file__).resolve().parent.parent
BUNDLE_ID = "com.billdesk.qingzhang"
PLATFORM_TAG = "macos-arm64"


def free_port() -> int:
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def canonical_payload(bundle_id: str, platform: str, version: str, sha256_hex: str) -> bytes:
    return f"billdesk-update-v1\n{bundle_id}\n{platform}\n{version}\n{sha256_hex.lower()}\n".encode("utf-8")


def read_bundle_version(app_path: Path) -> str:
    with (app_path / "Contents" / "Info.plist").open("rb") as f:
        return str(plistlib.load(f).get("CFBundleShortVersionString", ""))


def set_plist_fields(app_path: Path, **updates: str) -> None:
    plist_path = app_path / "Contents" / "Info.plist"
    with plist_path.open("rb") as f:
        info = plistlib.load(f)
    info.update(updates)
    with plist_path.open("wb") as f:
        plistlib.dump(info, f)


def adhoc_resign(app_path: Path) -> None:
    subprocess.run(["codesign", "--force", "--deep", "--sign", "-", str(app_path)], check=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app_path)], check=True)


def build_signed_package(
    *,
    source_app: Path,
    work_dir: Path,
    feed_dir: Path,
    version: str,
    priv_key: Ed25519PrivateKey,
    bundle_id: str = BUNDLE_ID,
    simulate_crash: bool = False,
    tamper_archive: bool = False,
) -> dict:
    staged = work_dir / f"pkg-{version}-{int(simulate_crash)}-{int(tamper_archive)}" / source_app.name
    staged.parent.mkdir(parents=True, exist_ok=True)
    shutil.copytree(source_app, staged, symlinks=True)
    set_plist_fields(staged, CFBundleShortVersionString=version, CFBundleIdentifier=bundle_id)
    if simulate_crash:
        # Replace the main Mach-O executable with a script that crashes immediately on launch,
        # simulating a broken release binary while still being validly signed and codesigned.
        exe = staged / "Contents" / "MacOS" / "Billdesk"
        exe.unlink()
        exe.write_text("#!/bin/sh\necho 'Simulated broken release crash' >&2\nexit 17\n", encoding="utf-8")
        os.chmod(exe, 0o755)
    adhoc_resign(staged)

    archive_name = f"Billdesk-{version}{'-crash' if simulate_crash else ''}{'-tampered' if tamper_archive else ''}.tar.gz"
    archive_path = feed_dir / archive_name
    with tarfile.open(archive_path, "w:gz") as tar:
        tar.add(staged, arcname=source_app.name)

    digest_hex = hashlib.sha256(archive_path.read_bytes()).hexdigest()
    sig_b64 = base64.b64encode(
        priv_key.sign(canonical_payload(bundle_id, PLATFORM_TAG, version, digest_hex))
    ).decode("ascii")

    if tamper_archive:
        with archive_path.open("ab") as f:
            f.write(b"\x00")

    return {
        "version": version,
        "bundle_id": bundle_id,
        "platform": PLATFORM_TAG,
        "download_url": archive_name,
        "sha256": digest_hex,
        "signature": sig_b64,
        "notes": f"Local rehearsal package {version}",
    }


def build_opener() -> urllib.request.OpenerDirector:
    jar = http.cookiejar.CookieJar()
    return urllib.request.build_opener(
        urllib.request.ProxyHandler({}),
        urllib.request.HTTPCookieProcessor(jar),
    )


def wait_for_status(origin: str, timeout: float = 30.0) -> dict:
    opener = build_opener()
    deadline = time.monotonic() + timeout
    last_err = None
    while time.monotonic() < deadline:
        try:
            with opener.open(f"{origin}/api/auth/status", timeout=2) as res:
                if res.status == 200:
                    return json.loads(res.read().decode("utf-8"))
        except Exception as exc:
            last_err = exc
        time.sleep(0.25)
    raise RuntimeError(f"Service at {origin} not ready within {timeout}s: {last_err}")


def wait_for_down(origin: str, timeout: float = 10.0) -> bool:
    opener = build_opener()
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            with opener.open(f"{origin}/api/auth/status", timeout=1):
                pass
        except Exception:
            return True
        time.sleep(0.2)
    return False


def json_post(opener: urllib.request.OpenerDirector, url: str, payload: dict) -> dict:
    req = urllib.request.Request(
        url,
        data=json.dumps(payload).encode("utf-8"),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    with opener.open(req, timeout=30) as res:
        return json.loads(res.read().decode("utf-8"))


def multipart_upload(
    opener: urllib.request.OpenerDirector,
    url: str,
    filename: str,
    content_type: str,
    data: bytes,
) -> dict:
    boundary = "----BilldeskRehearsalUploadBoundary"
    body = (
        f"--{boundary}\r\n"
        f'Content-Disposition: form-data; name="file"; filename="{filename}"\r\n'
        f"Content-Type: {content_type}\r\n\r\n"
    ).encode("utf-8") + data + f"\r\n--{boundary}--\r\n".encode("utf-8")
    req = urllib.request.Request(
        url,
        data=body,
        headers={"Content-Type": f"multipart/form-data; boundary={boundary}"},
        method="POST",
    )
    with opener.open(req, timeout=60) as res:
        return json.loads(res.read().decode("utf-8"))


def query_docs_as_paired_phone(device_port: int, device_token: str) -> list[dict]:
    ctx = ssl._create_unverified_context()
    req = urllib.request.Request(
        f"https://127.0.0.1:{device_port}/api/docs",
        headers={"Authorization": f"Bearer {device_token}"},
    )
    with urllib.request.urlopen(req, context=ctx, timeout=5) as res:
        return json.loads(res.read().decode("utf-8"))


def stop_pid(pid: int) -> None:
    try:
        os.kill(pid, 15)
    except OSError:
        return
    deadline = time.monotonic() + 8.0
    while time.monotonic() < deadline:
        try:
            os.kill(pid, 0)
        except OSError:
            return
        time.sleep(0.2)
    try:
        os.kill(pid, 9)
    except OSError:
        pass


def wait_result_file(path: Path, timeout: float = 90.0) -> dict:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if path.is_file():
            raw = path.read_text(encoding="utf-8").strip()
            if raw:
                return json.loads(raw)
        time.sleep(0.25)
    raise RuntimeError(f"Timed out waiting for product updater result file {path}")


def rehearse(app_bundle: Path) -> None:
    app_bundle = app_bundle.resolve()
    if not app_bundle.is_dir() or not app_bundle.name.endswith(".app"):
        raise ValueError(f"Expected macOS .app bundle, got: {app_bundle}")

    with tempfile.TemporaryDirectory(prefix="billdesk-product-update-") as tmp:
        tmp_path = Path(tmp)
        installed_app = tmp_path / "installed" / app_bundle.name
        installed_app.parent.mkdir(parents=True)
        shutil.copytree(app_bundle, installed_app, symlinks=True)
        before_version = read_bundle_version(installed_app)
        assert before_version == "0.4.1", f"Expected initial 0.4.1 bundle, got {before_version}"

        isolated_home = tmp_path / "home"
        isolated_home.mkdir(mode=0o700)
        data_dir = tmp_path / "ledger-data"
        data_dir.mkdir(mode=0o700)
        web_port = free_port()
        device_port = free_port()
        origin = f"http://127.0.0.1:{web_port}"

        feed_dir = tmp_path / "feed"
        feed_dir.mkdir()
        pkg_work = tmp_path / "pkg-work"
        pkg_work.mkdir()

        # Disposable test-only Ed25519 keypair (never committed or reused for production).
        priv = Ed25519PrivateKey.generate()
        pub_b64 = base64.b64encode(
            priv.public_key().public_bytes(
                serialization.Encoding.Raw,
                serialization.PublicFormat.Raw,
            )
        ).decode("ascii")

        print("[1/5] Building signed test feed packages (tampered, wrong-id, valid 0.4.2, crashing 0.4.3)...")
        good_manifest = build_signed_package(
            source_app=app_bundle,
            work_dir=pkg_work,
            feed_dir=feed_dir,
            version="0.4.2-rehearsal",
            priv_key=priv,
        )
        tampered_manifest = build_signed_package(
            source_app=app_bundle,
            work_dir=pkg_work,
            feed_dir=feed_dir,
            version="0.4.2-tampered",
            priv_key=priv,
            tamper_archive=True,
        )
        wrong_id_manifest = build_signed_package(
            source_app=app_bundle,
            work_dir=pkg_work,
            feed_dir=feed_dir,
            version="0.4.2-wrongid",
            priv_key=priv,
            bundle_id="com.untrusted.impostor",
        )
        crash_manifest = build_signed_package(
            source_app=app_bundle,
            work_dir=pkg_work,
            feed_dir=feed_dir,
            version="0.4.3-broken",
            priv_key=priv,
            simulate_crash=True,
        )

        (feed_dir / "feed-good.json").write_text(json.dumps(good_manifest), encoding="utf-8")
        (feed_dir / "feed-tampered.json").write_text(json.dumps(tampered_manifest), encoding="utf-8")
        (feed_dir / "feed-wrongid.json").write_text(json.dumps(wrong_id_manifest), encoding="utf-8")
        (feed_dir / "feed-crash.json").write_text(json.dumps(crash_manifest), encoding="utf-8")

        class QuietHandler(http.server.SimpleHTTPRequestHandler):
            def __init__(self, *a, **kw):
                super().__init__(*a, directory=str(feed_dir), **kw)
            def log_message(self, format, *args):
                return

        httpd = socketserver.TCPServer(("127.0.0.1", 0), QuietHandler)
        feed_port = httpd.server_address[1]
        threading.Thread(target=httpd.serve_forever, daemon=True).start()

        base_env = {
            "HOME": str(isolated_home),
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "BILLDESK_DATA": str(data_dir),
            "BILLDESK_LAN_IP": "127.0.0.1",
            "BILLDESK_WEB_PORT": str(web_port),
            "BILLDESK_DEVICE_PORT": str(device_port),
        }

        live_pid = None
        try:
            # [2/5] Seed isolated ledger with an approved invoice + paired test phone token.
            print("[2/5] Seeding isolated v0.4.1 ledger with reviewed invoice and paired test phone token...")
            exe = installed_app / "Contents" / "MacOS" / "Billdesk"
            seed_proc = subprocess.Popen([str(exe)], cwd=str(installed_app.parent), env=base_env)
            try:
                wait_for_status(origin, timeout=30.0)
                bootstrap_token = (data_dir / "bootstrap.token").read_text(encoding="utf-8").strip()
                opener = build_opener()
                json_post(
                    opener,
                    f"{origin}/api/auth/setup",
                    {
                        "bootstrap_token": bootstrap_token,
                        "email": "updater@rehearsal.example",
                        "password": "rehearsal-password-2026",
                    },
                )
                pdf_bytes = (ROOT / "mobile" / "assets" / "samples" / "office.pdf").read_bytes()
                imp = multipart_upload(opener, f"{origin}/api/import", "office.pdf", "application/pdf", pdf_bytes)
                deadline = time.monotonic() + 30.0
                while time.monotonic() < deadline:
                    with opener.open(f"{origin}/api/docs/{imp['id']}/detail", timeout=5) as res:
                        det = json.loads(res.read().decode("utf-8"))
                    if det["status"] == "review":
                        break
                    time.sleep(0.3)
                fields = dict(det["fields"])
                fields["supplier"] = "升级前留存供应商"
                fields["category"] = "办公采购"
                json_post(
                    opener,
                    f"{origin}/api/docs/{imp['id']}/review",
                    {"fields": fields, "revision": det["revision"], "approve": True},
                )
                invite = json_post(opener, f"{origin}/api/devices/invite", {})
                ctx = ssl._create_unverified_context()
                pair_req = urllib.request.Request(
                    f"https://127.0.0.1:{device_port}/api/pair",
                    data=json.dumps({"code": invite["code"], "name": "Rehearsal Phone"}).encode("utf-8"),
                    headers={"Content-Type": "application/json"},
                    method="POST",
                )
                with urllib.request.urlopen(pair_req, context=ctx, timeout=5) as res:
                    device_token = json.loads(res.read().decode("utf-8"))["token"]
                phone_docs = query_docs_as_paired_phone(device_port, device_token)
                assert len(phone_docs) == 1 and phone_docs[0]["fields"]["supplier"] == "升级前留存供应商"
            finally:
                seed_proc.terminate()
                seed_proc.wait(timeout=8)
                assert wait_for_down(origin, timeout=10.0), "Seed backend did not stop cleanly"
            print("  OK: Seeded approved invoice and verified paired test phone token.")

            # [3/5] Negative tests via ACTUAL product updater inside Billdesk.app.
            print("[3/5] Verifying product updater rejects tampered archive and wrong bundle_id...")
            for case_name, feed_file in (
                ("tampered-archive", "feed-tampered.json"),
                ("wrong-bundle-id", "feed-wrongid.json"),
            ):
                res_file = tmp_path / f"result-{case_name}.json"
                neg_env = {
                    **base_env,
                    "BILLDESK_UPDATE_FEED_URL": f"http://127.0.0.1:{feed_port}/{feed_file}",
                    "BILLDESK_UPDATE_PUBLIC_KEY": pub_b64,
                    "BILLDESK_UPDATE_AUTO_APPLY": "1",
                    "BILLDESK_UPDATE_RESULT_FILE": str(res_file),
                }
                proc = subprocess.run(
                    [str(exe)],
                    cwd=str(installed_app.parent),
                    env=neg_env,
                    timeout=60,
                    capture_output=True,
                    text=True,
                )
                assert proc.returncode == 2, f"{case_name}: expected exit 2, got {proc.returncode}"
                outcome = json.loads(res_file.read_text(encoding="utf-8"))
                assert outcome["status"] == "rejected", f"{case_name}: {outcome}"
                assert read_bundle_version(installed_app) == "0.4.1"
                assert wait_for_down(origin, timeout=8.0)
            print("  OK: Product updater rejected tampered archive and mismatched bundle_id without touching .app.")

            # [4/5] Successful transactional upgrade: 0.4.1 -> 0.4.2-rehearsal.
            print("[4/5] Running product updater for valid signed 0.4.2-rehearsal upgrade...")
            ok_result_file = tmp_path / "result-upgrade-ok.json"
            up_env = {
                **base_env,
                "BILLDESK_UPDATE_FEED_URL": f"http://127.0.0.1:{feed_port}/feed-good.json",
                "BILLDESK_UPDATE_PUBLIC_KEY": pub_b64,
                "BILLDESK_UPDATE_AUTO_APPLY": "1",
                "BILLDESK_UPDATE_RESULT_FILE": str(ok_result_file),
            }
            up_proc = subprocess.Popen([str(exe)], cwd=str(installed_app.parent), env=up_env)
            up_proc.wait(timeout=60)
            up_result = wait_result_file(ok_result_file, timeout=90.0)
            assert up_result["status"] == "committed", f"Expected committed upgrade, got {up_result}"
            live_pid = int(up_result["pid"])
            assert read_bundle_version(installed_app) == "0.4.2-rehearsal"
            assert Path(up_result["backup_data"]).is_dir(), "Pre-update ledger backup directory missing!"
            subprocess.run(["codesign", "--verify", "--deep", "--strict", str(installed_app)], check=True)
            wait_for_status(origin, timeout=15.0)
            phone_docs = query_docs_as_paired_phone(device_port, device_token)
            assert len(phone_docs) == 1 and phone_docs[0]["fields"]["supplier"] == "升级前留存供应商"
            stop_pid(live_pid)
            live_pid = None
            assert wait_for_down(origin, timeout=10.0)
            print(
                "  OK: Product updater committed v0.4.2-rehearsal, preserved ledger + paired phone token, "
                "and retained pre-update snapshot."
            )

            # [5/5] Simulated startup failure & automatic rollback: 0.4.2-rehearsal -> 0.4.3-broken -> auto-restored 0.4.2-rehearsal.
            print("[5/5] Running product updater against crashing v0.4.3-broken to verify automatic rollback...")
            fail_result_file = tmp_path / "result-upgrade-rollback.json"
            fail_env = {
                **base_env,
                "BILLDESK_UPDATE_FEED_URL": f"http://127.0.0.1:{feed_port}/feed-crash.json",
                "BILLDESK_UPDATE_PUBLIC_KEY": pub_b64,
                "BILLDESK_UPDATE_AUTO_APPLY": "1",
                "BILLDESK_UPDATE_RESULT_FILE": str(fail_result_file),
            }
            fail_proc = subprocess.Popen([str(exe)], cwd=str(installed_app.parent), env=fail_env)
            fail_proc.wait(timeout=60)
            fail_result = wait_result_file(fail_result_file, timeout=90.0)
            assert fail_result["status"] == "rolled_back", f"Expected rolled_back, got {fail_result}"
            live_pid = int(fail_result["pid"])
            assert read_bundle_version(installed_app) == "0.4.2-rehearsal", (
                f"Expected rollback to 0.4.2-rehearsal, got {read_bundle_version(installed_app)}"
            )
            subprocess.run(["codesign", "--verify", "--deep", "--strict", str(installed_app)], check=True)
            wait_for_status(origin, timeout=20.0)
            # Confirm existing phone token STILL works AND writes reopened after rollback!
            phone_docs = query_docs_as_paired_phone(device_port, device_token)
            assert len(phone_docs) == 1 and phone_docs[0]["fields"]["supplier"] == "升级前留存供应商"
            opener = build_opener()
            json_post(
                opener,
                f"{origin}/api/auth/login",
                {"email": "updater@rehearsal.example", "password": "rehearsal-password-2026"},
            )
            png_bytes = (ROOT / "mobile" / "assets" / "samples" / "freight.png").read_bytes()
            post_rollback = multipart_upload(
                opener, f"{origin}/api/import", "freight.png", "image/png", png_bytes
            )
            assert post_rollback.get("id"), f"Write after rollback failed: {post_rollback}"
            stop_pid(live_pid)
            live_pid = None
            assert wait_for_down(origin, timeout=10.0)
            print(
                "  OK: Product updater detected crash on v0.4.3-broken, automatically rolled back "
                "bundle + data snapshot to v0.4.2-rehearsal, preserved paired phone token, and reopened writes."
            )
        finally:
            if live_pid is not None:
                stop_pid(live_pid)
            httpd.shutdown()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True, help="Path to built standalone macOS Billdesk.app")
    args = parser.parse_args()
    rehearse(args.app)
    print("PRODUCT-PATH SIGNED UPDATE & ROLLBACK REHEARSAL PASSED.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
