#!/usr/bin/env python3
"""Strict end-to-end verification of the built macOS Billdesk.app in a moved clean environment.

Verifies:
1. Pre-launch codesign --verify --deep --strict and zero absolute symlinks / zero pyvenv.cfg.
2. Moved-directory standalone launch with minimal system PATH, isolated empty HOME, and isolated
   BILLDESK_DATA — confirming the running backend interpreter is strictly the bundled runtime.
3. Member bootstrap setup, sample PDF + scanned PNG import with REAL PaddleOCR text extraction,
   PDF page PNG preview, field edit & approval, and real Excel export containing the edited record.
4. Mobile pairing protocol compatibility and member/device route isolation.
5. Strict lifecycle shutdown: terminating Billdesk.app cleanly exits its own managed serve.py child
   (no hidden pkill), while an externally running serve.py stays alive when Billdesk.app exits.
6. Post-run codesign --verify --deep --strict passes, proving runtime execution never mutated the .app.
"""
import argparse
import http.cookiejar
import io
import json
import os
import shutil
import socket
import ssl
import subprocess
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

from openpyxl import load_workbook

ROOT = Path(__file__).resolve().parent.parent


def free_port() -> int:
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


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
    raise RuntimeError(f"Service at {origin} did not become ready within {timeout}s: {last_err}")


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
    boundary = "----BilldeskVerifyBoundary7MA4YWxkTrZu0gW"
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


def find_listening_pid(port: int) -> int | None:
    res = subprocess.run(
        ["lsof", "-nP", "-t", f"-iTCP:{port}", "-sTCP:LISTEN"],
        capture_output=True,
        text=True,
    )
    lines = [line.strip() for line in res.stdout.splitlines() if line.strip().isdigit()]
    return int(lines[0]) if lines else None


def pid_command(pid: int) -> str:
    res = subprocess.run(["ps", "-p", str(pid), "-o", "command="], capture_output=True, text=True)
    return res.stdout.strip()


def pid_alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def stop_process(proc: subprocess.Popen | None) -> None:
    if proc is None or proc.poll() is not None:
        return
    try:
        proc.terminate()
        proc.wait(timeout=8)
    except subprocess.TimeoutExpired:
        proc.kill()
        proc.wait(timeout=3)


def verify_codesign(app_path: Path) -> None:
    res = subprocess.run(
        ["codesign", "--verify", "--deep", "--strict", str(app_path)],
        capture_output=True,
        text=True,
    )
    if res.returncode != 0:
        raise AssertionError(
            f"codesign --verify --deep --strict failed for {app_path}:\n{res.stderr}"
        )


def verify_no_host_links(app_path: Path) -> None:
    backend = app_path / "Contents" / "Resources" / "backend"
    for dirpath, dirnames, filenames in os.walk(backend):
        for name in list(dirnames) + list(filenames):
            full = Path(dirpath) / name
            assert name != "pyvenv.cfg", f"Found non-relocatable pyvenv.cfg: {full}"
            if full.is_symlink():
                target = os.readlink(full)
                assert not os.path.isabs(target), f"Found absolute symlink: {full} -> {target}"


def verify(app_bundle: Path, export_artifact: Path | None) -> None:
    app_bundle = app_bundle.resolve()
    if not app_bundle.is_dir() or not app_bundle.name.endswith(".app"):
        raise ValueError(f"Expected macOS .app bundle, got: {app_bundle}")

    print("[1/6] Checking pre-launch codesign seal and relocatability...")
    verify_codesign(app_bundle)
    verify_no_host_links(app_bundle)
    print("  OK: codesign --verify --deep --strict passed; zero absolute symlinks or pyvenv.cfg.")

    with tempfile.TemporaryDirectory(prefix="billdesk-macos-clean-") as tmp:
        tmp_path = Path(tmp)
        clean_app = tmp_path / "moved-install" / app_bundle.name
        clean_app.parent.mkdir(parents=True, exist_ok=True)
        shutil.copytree(app_bundle, clean_app, symlinks=True)

        exe = clean_app / "Contents" / "MacOS" / "Billdesk"
        assert exe.is_file(), f"Executable missing inside bundle: {exe}"

        isolated_home = tmp_path / "isolated-home"
        isolated_home.mkdir(mode=0o700)
        data_dir = tmp_path / "test-ledger-data"
        data_dir.mkdir(mode=0o700)
        web_port = free_port()
        device_port = free_port()
        origin = f"http://127.0.0.1:{web_port}"

        clean_env = {
            "HOME": str(isolated_home),
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "BILLDESK_DATA": str(data_dir),
            "BILLDESK_LAN_IP": "127.0.0.1",
            "BILLDESK_WEB_PORT": str(web_port),
            "BILLDESK_DEVICE_PORT": str(device_port),
        }

        print(f"[2/6] Launching moved {clean_app} with system PATH and isolated HOME...")
        app_proc = subprocess.Popen(
            [str(exe)],
            cwd=str(clean_app.parent),
            env=clean_env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        external_proc = None
        try:
            status = wait_for_status(origin, timeout=30.0)
            assert status["initialized"] is False, f"Expected fresh ledger, got {status}"
            assert status["authenticated"] is False

            backend_pid = find_listening_pid(web_port)
            assert backend_pid is not None, f"Could not identify listening backend PID on {web_port}"
            cmd = pid_command(backend_pid)
            expected_runtime_prefix = str((clean_app / "Contents" / "Resources" / "backend" / "runtime").resolve())
            assert expected_runtime_prefix in cmd, (
                f"Backend is NOT using bundled standalone runtime!\nExpected prefix: {expected_runtime_prefix}\nActual command: {cmd}"
            )
            print(f"  OK: Bundled runtime started automatically (PID {backend_pid}: {cmd}).")

            print("[3/6] Testing member auth, PDF text + real PaddleOCR on freight.png, review, and Excel export...")
            token_file = data_dir / "bootstrap.token"
            assert token_file.is_file(), "bootstrap.token not created in isolated BILLDESK_DATA"
            bootstrap_token = token_file.read_text(encoding="utf-8").strip()

            opener = build_opener()
            setup_res = json_post(
                opener,
                f"{origin}/api/auth/setup",
                {
                    "bootstrap_token": bootstrap_token,
                    "email": "accountant@test-ledger.example",
                    "password": "desktop-e2e-password-2026",
                },
            )
            assert setup_res["user"]["role"] == "admin"

            pdf_bytes = (ROOT / "mobile" / "assets" / "samples" / "office.pdf").read_bytes()
            png_bytes = (ROOT / "mobile" / "assets" / "samples" / "freight.png").read_bytes()
            pdf_import = multipart_upload(
                opener, f"{origin}/api/import", "office.pdf", "application/pdf", pdf_bytes
            )
            png_import = multipart_upload(
                opener, f"{origin}/api/import", "freight.png", "image/png", png_bytes
            )

            deadline = time.monotonic() + 90.0
            docs = []
            while time.monotonic() < deadline:
                with opener.open(f"{origin}/api/docs", timeout=5) as res:
                    docs = json.loads(res.read().decode("utf-8"))
                if len(docs) == 2 and all(d["status"] != "processing" for d in docs):
                    break
                time.sleep(0.5)
            assert len(docs) == 2, f"Expected 2 docs, got {len(docs)}"
            by_id = {d["id"]: d for d in docs}
            assert by_id[pdf_import["id"]]["status"] == "review", by_id[pdf_import["id"]]
            assert by_id[png_import["id"]]["status"] == "review", by_id[png_import["id"]]
            # Verify real PaddleOCR extracted actual fields from freight.png!
            assert by_id[png_import["id"]]["source"] == "PaddleOCR", by_id[png_import["id"]]
            assert by_id[png_import["id"]]["fields"]["total"] == "860.50", by_id[png_import["id"]]["fields"]
            assert by_id[png_import["id"]]["fields"]["date"] == "2026-12-01", by_id[png_import["id"]]["fields"]

            with opener.open(f"{origin}/api/docs/{pdf_import['id']}/page/1", timeout=10) as res:
                page_png = res.read()
                assert page_png.startswith(b"\x89PNG\r\n\x1a\n")

            with opener.open(f"{origin}/api/docs/{pdf_import['id']}/detail", timeout=5) as res:
                detail = json.loads(res.read().decode("utf-8"))
            edited_fields = dict(detail["fields"])
            edited_fields["supplier"] = "测试核对办公供应商有限公司"
            edited_fields["category"] = "办公采购"
            json_post(
                opener,
                f"{origin}/api/docs/{pdf_import['id']}/review",
                {
                    "fields": edited_fields,
                    "revision": detail["revision"],
                    "approve": True,
                },
            )

            with opener.open(f"{origin}/api/export", timeout=15) as res:
                xlsx_bytes = res.read()
            if export_artifact is not None:
                export_artifact.parent.mkdir(parents=True, exist_ok=True)
                export_artifact.write_bytes(xlsx_bytes)

            wb = load_workbook(io.BytesIO(xlsx_bytes))
            ws = wb["已复核账单"]
            assert ws.max_row == 2
            assert ws["C2"].value == "测试核对办公供应商有限公司"
            assert float(ws["F2"].value) == 1280.0
            print(
                f"  OK: Real PaddleOCR extracted freight.png (¥860.50, 2026-12-01), "
                f"PDF page 1 previewed, approved office.pdf exported to Excel."
            )

            print("[4/6] Verifying mobile pairing compatibility and route boundary...")
            invite = json_post(opener, f"{origin}/api/devices/invite", {})
            insecure_ctx = ssl._create_unverified_context()
            pair_req = urllib.request.Request(
                f"https://127.0.0.1:{device_port}/api/pair",
                data=json.dumps({"code": invite["code"], "name": "E2E Test Phone"}).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with urllib.request.urlopen(pair_req, context=insecure_ctx, timeout=5) as res:
                paired = json.loads(res.read().decode("utf-8"))
            assert paired.get("token")
            export_dev_req = urllib.request.Request(
                f"https://127.0.0.1:{device_port}/api/export",
                headers={"Authorization": f"Bearer {paired['token']}"},
            )
            try:
                urllib.request.urlopen(export_dev_req, context=insecure_ctx, timeout=5)
                raise AssertionError("Device listener unexpectedly allowed /api/export")
            except urllib.error.HTTPError as err:
                assert err.code == 404
            print("  OK: Paired phone authenticated on device port and remained blocked from member routes.")

            print("[5/6] Verifying strict managed child shutdown AND external-service-reuse preservation...")
            stop_process(app_proc)
            app_proc = None
            assert wait_for_down(origin, timeout=10.0), (
                f"Managed backend on {origin} (PID {backend_pid}) stayed alive after Billdesk.app exited!"
            )
            assert not pid_alive(backend_pid), (
                f"Managed backend PID {backend_pid} was not cleanly terminated when Billdesk.app exited!"
            )
            print(f"  OK: Managed backend PID {backend_pid} exited cleanly when Billdesk.app closed.")

            # Now verify external reuse: external serve.py MUST stay alive after Billdesk.app closes.
            ext_web_port = free_port()
            ext_dev_port = free_port()
            ext_origin = f"http://127.0.0.1:{ext_web_port}"
            ext_data = tmp_path / "external-ledger-data"
            ext_data.mkdir(mode=0o700)
            backend_dir = clean_app / "Contents" / "Resources" / "backend"
            python_bin = backend_dir / "runtime" / "bin" / "python3.11"
            ext_env = {
                **clean_env,
                "BILLDESK_DATA": str(ext_data),
                "BILLDESK_WEB_PORT": str(ext_web_port),
                "BILLDESK_DEVICE_PORT": str(ext_dev_port),
                "PYTHONDONTWRITEBYTECODE": "1",
            }
            external_proc = subprocess.Popen(
                [str(python_bin), "-B", "serve.py"],
                cwd=str(backend_dir),
                env=ext_env,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
            )
            wait_for_status(ext_origin, timeout=20.0)
            reuse_proc = subprocess.Popen(
                [str(exe)],
                cwd=str(clean_app.parent),
                env=ext_env,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
            )
            time.sleep(3.0)
            stop_process(reuse_proc)
            time.sleep(1.0)
            assert external_proc.poll() is None, "Externally started serve.py was killed by Billdesk.app!"
            assert wait_for_status(ext_origin, timeout=5.0)["initialized"] is False
            print(f"  OK: External backend PID {external_proc.pid} remained alive after Billdesk.app closed.")

            print("[6/6] Re-verifying codesign --verify --deep --strict AFTER runtime execution...")
            verify_codesign(clean_app)
            print("  OK: Sealed bundle passed strict codesign verification after full OCR/review/export run.")
        finally:
            stop_process(app_proc)
            stop_process(external_proc)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True, help="Path to built macOS Billdesk.app")
    parser.add_argument(
        "--export-out",
        type=Path,
        default=None,
        help="Optional path to save the verified .xlsx artifact",
    )
    args = parser.parse_args()
    verify(args.app, args.export_out)
    print("ALL CLEAN-ENV MACOS DESKTOP E2E CHECKS PASSED.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
