#!/usr/bin/env python3
"""Bundle a relocatable Billdesk Python backend into a built Flutter desktop deliverable.

On macOS, builds a standalone arm64 CPython 3.11 runtime (via uv's python-build-standalone)
with zero Homebrew/host symlinks, audits Mach-O linkages, strips bytecode caches, and applies
a local ad-hoc code signature after all resources are in place.
"""
import argparse
import json
import os
import plistlib
import shutil
import stat
import subprocess
import sys
import tempfile
from pathlib import Path

import public_bundle

ROOT = Path(__file__).resolve().parent.parent

BACKEND_FILES = [
    "serve.py",
    "app.py",
    "web_routes.py",
    "ai_assist.py",
    "ai_vision.py",
    "mail_links.py",
    "document_links.py",
    "rule_center.py",
    "ledger_backup.py",
    "odoo_vendor_bills.py",
    "workspace_auth.py",
    "pairing.py",
    "processing.py",
    "client_classification.py",
    "intake_formats.py",
    "ofd_reader.py",
    "invoice_layout.py",
    "invoice_drop.py",
    "mail_intake.py",
    "invoice_query.py",
    "agent_invoices.py",
    "aliyun_portal.py",
    "dashboard.py",
    "samples.py",
    "setup_models.py",
    "requirements.txt",
    "LICENSE",
]

BACKEND_DIRS = [
    "resources",
    "browser",
    "mobile/assets/samples",
]

ALLOWED_MACOS_LIB_PREFIXES = (
    "/System/Library/",
    "/usr/lib/",
    "@rpath/",
    "@loader_path/",
    "@executable_path/",
)


def git_commit() -> str:
    try:
        return subprocess.check_output(
            ["git", "rev-parse", "--short", "HEAD"],
            cwd=ROOT,
            text=True,
        ).strip()
    except (OSError, subprocess.SubprocessError):
        return "unknown"


def target_backend_dir(platform: str, app_path: Path) -> Path:
    if platform == "macos":
        if not app_path.name.endswith(".app"):
            raise ValueError(f"Expected a .app bundle on macOS, got: {app_path}")
        return app_path / "Contents" / "Resources" / "backend"
    return app_path / "backend"


def copy_tree(src: Path, dst: Path) -> None:
    if dst.exists():
        shutil.rmtree(dst)
    shutil.copytree(
        src,
        dst,
        symlinks=True,
        ignore=shutil.ignore_patterns("__pycache__", "*.pyc", "*.pyo", ".DS_Store"),
    )


def strip_bytecode_and_ds_store(root: Path) -> None:
    for dirpath, dirnames, filenames in os.walk(root):
        for d in list(dirnames):
            if d == "__pycache__":
                shutil.rmtree(Path(dirpath) / d)
                dirnames.remove(d)
        for f in filenames:
            if f.endswith((".pyc", ".pyo")) or f == ".DS_Store":
                (Path(dirpath) / f).unlink(missing_ok=True)


def resolve_standalone_python_dir(explicit: Path | None) -> Path:
    if explicit is not None:
        resolved = explicit.resolve()
        if resolved.is_file():
            # Windows standalone distributions place python.exe at runtime root, while POSIX uses bin/python3.11.
            if resolved.parent.name.lower() in ("bin", "scripts"):
                resolved = resolved.parent.parent
            else:
                resolved = resolved.parent
        if not resolved.is_dir():
            raise FileNotFoundError(f"Standalone Python directory not found: {explicit}")
        return resolved

    uv_bin = shutil.which("uv")
    if not uv_bin:
        raise RuntimeError(
            "uv is required to build a relocatable standalone Python runtime "
            "(or pass --standalone-python explicitly)."
        )
    out = subprocess.check_output(
        [uv_bin, "python", "find", "3.11", "--python-preference", "only-managed"],
        text=True,
    ).strip()
    python_exe = Path(out).resolve()
    return python_exe.parent.parent if python_exe.parent.name.lower() in ("bin", "scripts") else python_exe.parent


def find_runtime_python(runtime_dir: Path, target_platform: str) -> Path:
    candidates = (
        [
            runtime_dir / "python.exe",
            runtime_dir / "Scripts" / "python.exe",
        ]
        if target_platform == "windows"
        else [
            runtime_dir / "bin" / "python3.11",
            runtime_dir / "bin" / "python3",
            runtime_dir / "bin" / "python",
        ]
    )
    for candidate in candidates:
        if candidate.is_file():
            return candidate
    raise FileNotFoundError(
        f"Standalone interpreter missing inside {runtime_dir} for platform {target_platform}"
    )


def extra_index_args(target_platform: str, arch: str | None = None) -> list[str]:
    machine = (arch or (os.uname().machine if hasattr(os, "uname") else "")).lower()
    if target_platform == "linux" and machine in ("aarch64", "arm64"):
        # Official PaddlePaddle CPU wheel link page providing pinned paddlepaddle==3.3.1
        # for Linux aarch64 without shadowing PyPI packages such as paddleocr==3.8.0.
        return [
            "--find-links",
            "https://www.paddlepaddle.org.cn/packages/stable/cpu/paddlepaddle/",
        ]
    return []


def normalize_bin_shebangs(bin_dir: Path) -> None:
    if not bin_dir.is_dir():
        return
    for entry in bin_dir.iterdir():
        if entry.is_symlink() or not entry.is_file():
            continue
        try:
            raw = entry.read_bytes()
        except OSError:
            continue
        if not raw.startswith(b"#!"):
            continue
        newline = raw.find(b"\n")
        if newline < 0:
            continue
        first_line = raw[:newline].decode("utf-8", errors="ignore")
        if "python" in first_line and (first_line.startswith("#!/") and "/env " not in first_line):
            rewritten = b"#!/usr/bin/env python3" + raw[newline:]
            entry.write_bytes(rewritten)


def build_standalone_runtime(
    dest_backend: Path,
    standalone_python: Path,
    requirements_file: Path,
    target_platform: str = "macos",
    skip_install: bool = False,
) -> Path:
    runtime_dir = dest_backend / "runtime"
    print(f"Copying standalone CPython from {standalone_python} -> {runtime_dir}...")
    copy_tree(standalone_python, runtime_dir)
    audit_relocatability(runtime_dir, check_macho=False)

    # Remove unneeded test suites / docs to keep bundle lean across POSIX and Windows layouts.
    for prune in (
        runtime_dir / "lib" / "python3.11" / "test",
        runtime_dir / "lib" / "python3.11" / "idlelib",
        runtime_dir / "lib" / "python3.11" / "turtledemo",
        runtime_dir / "Lib" / "test",
        runtime_dir / "Lib" / "idlelib",
        runtime_dir / "Lib" / "turtledemo",
        runtime_dir / "share",
    ):
        if prune.exists():
            shutil.rmtree(prune)

    python_bin = find_runtime_python(runtime_dir, target_platform)

    # Remove PEP 668 marker from our private copied runtime so packages install cleanly into its site-packages.
    for marker in list(runtime_dir.glob("lib/python*/EXTERNALLY-MANAGED")) + list(
        runtime_dir.glob("Lib/EXTERNALLY-MANAGED")
    ):
        marker.unlink(missing_ok=True)

    if not skip_install:
        index_args = extra_index_args(target_platform)
        uv_bin = shutil.which("uv")
        if uv_bin:
            print(f"Installing requirements into relocatable runtime with {uv_bin}...")
            subprocess.run(
                [
                    uv_bin,
                    "pip",
                    "install",
                    "--python",
                    str(python_bin),
                    "--break-system-packages",
                    "--no-compile",
                    *index_args,
                    "-r",
                    str(requirements_file),
                ],
                check=True,
            )
        else:
            subprocess.run(
                [
                    str(python_bin),
                    "-m",
                    "pip",
                    "install",
                    "--break-system-packages",
                    "--no-compile",
                    *index_args,
                    "-r",
                    str(requirements_file),
                ],
                check=True,
            )

    if target_platform == "macos":
        # Upstream paddlepaddle 3.3.1 macOS wheel ships two unreferenced OpenBLAS copies
        # linked against the wheel builder's /opt/homebrew/opt/gcc paths (Paddle on macOS arm64
        # links Apple's Accelerate.framework instead). Remove those broken wheel leftovers.
        paddle_libs = runtime_dir / "lib" / "python3.11" / "site-packages" / "paddle" / "libs"
        for broken in ("liblapack.dylib", "libblas.dylib"):
            (paddle_libs / broken).unlink(missing_ok=True)
        normalize_bin_shebangs(runtime_dir / "bin")
    elif target_platform != "windows":
        normalize_bin_shebangs(runtime_dir / "bin")
    strip_bytecode_and_ds_store(runtime_dir)
    return runtime_dir


def is_macho_file(path: Path) -> bool:
    if path.is_symlink() or not path.is_file():
        return False
    try:
        with path.open("rb") as f:
            magic = f.read(4)
    except OSError:
        return False
    return magic in (
        b"\xcf\xfa\xed\xfe",  # MH_MAGIC_64
        b"\xfe\xed\xfa\xcf",  # MH_CIGAM_64
        b"\xca\xfe\xba\xbe",  # FAT_MAGIC
        b"\xbe\xba\xfe\xca",  # FAT_CIGAM
    )


def audit_relocatability(backend_dir: Path, check_macho: bool) -> dict:
    absolute_symlinks = []
    escaping_symlinks = []
    pyvenv_configs = []
    bad_macho_links = []
    macho_files = []

    backend_resolved = backend_dir.resolve()
    for dirpath, dirnames, filenames in os.walk(backend_dir):
        for name in list(dirnames) + list(filenames):
            full = Path(dirpath) / name
            if name == "pyvenv.cfg":
                pyvenv_configs.append(str(full))
            if full.is_symlink():
                target = os.readlink(full)
                if os.path.isabs(target):
                    absolute_symlinks.append((str(full), target))
                else:
                    resolved = (full.parent / target).resolve()
                    try:
                        resolved.relative_to(backend_resolved)
                    except ValueError:
                        escaping_symlinks.append((str(full), target))
            elif check_macho and is_macho_file(full):
                macho_files.append(full)

    if check_macho:
        for binary in macho_files:
            id_lines = subprocess.check_output(["otool", "-D", str(binary)], text=True).splitlines()
            own_ids = {
                line.strip()
                for line in id_lines
                if line.strip() and not line.strip().endswith(":")
            }
            out = subprocess.check_output(["otool", "-L", str(binary)], text=True)
            for line in out.splitlines():
                stripped = line.strip()
                if not stripped or stripped.endswith(":"):
                    continue
                dep = stripped.split(" (", 1)[0].strip()
                if not dep or dep == str(binary) or dep in own_ids:
                    continue
                if not dep.startswith(ALLOWED_MACOS_LIB_PREFIXES):
                    bad_macho_links.append((str(binary.relative_to(backend_dir)), dep))

    errors = []
    if pyvenv_configs:
        errors.append(f"Non-relocatable pyvenv.cfg found: {pyvenv_configs}")
    if absolute_symlinks:
        errors.append(f"Absolute symlinks found: {absolute_symlinks[:10]}")
    if escaping_symlinks:
        errors.append(f"Symlinks escaping bundle found: {escaping_symlinks[:10]}")
    if bad_macho_links:
        errors.append(f"Non-relocatable Mach-O dylib references found: {bad_macho_links[:10]}")
    if errors:
        raise RuntimeError("Relocatability audit failed:\n- " + "\n- ".join(errors))

    return {
        "macho_binaries_checked": len(macho_files),
        "absolute_symlinks": 0,
        "escaping_symlinks": 0,
        "non_system_dylibs": 0,
    }


def adhoc_sign_macos_bundle(app_path: Path, write_inventory: bool = False) -> None:
    """Apply local ad-hoc signatures (no production certificates) after all resources are placed."""
    # Ensure writable permissions before re-signing any read-only dylibs from wheels.
    runtime_dir = app_path / "Contents" / "Resources" / "backend" / "runtime"
    nested_macho = []
    if runtime_dir.is_dir():
        for dirpath, _, filenames in os.walk(runtime_dir):
            for name in filenames:
                full = Path(dirpath) / name
                if is_macho_file(full):
                    try:
                        mode = full.stat().st_mode
                        if not (mode & stat.S_IWUSR):
                            os.chmod(full, mode | stat.S_IWUSR)
                    except OSError:
                        pass
                    nested_macho.append(full)

    print(f"Ad-hoc signing {len(nested_macho)} nested Python runtime Mach-O binaries...")
    # Sign in batches for speed.
    batch_size = 64
    for i in range(0, len(nested_macho), batch_size):
        batch = [str(p) for p in nested_macho[i : i + batch_size]]
        subprocess.run(["codesign", "--force", "--sign", "-", *batch], check=True)

    if write_inventory:
        public_bundle.inventory(runtime_dir.parent)

    frameworks_dir = app_path / "Contents" / "Frameworks"
    if frameworks_dir.is_dir():
        for fw in sorted(frameworks_dir.iterdir()):
            if fw.suffix in (".framework", ".dylib"):
                subprocess.run(["codesign", "--force", "--deep", "--sign", "-", str(fw)], check=True)

    print(f"Ad-hoc signing outer bundle {app_path}...")
    subprocess.run(["codesign", "--force", "--deep", "--sign", "-", str(app_path)], check=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app_path)], check=True)
    print("codesign --verify --deep --strict PASSED.")


def bundle_backend(
    platform: str,
    app_path: Path,
    standalone_python: Path | None = None,
    models_path: Path | None = None,
    build_runtime: bool = False,
    sign_adhoc: bool = True,
    skip_install: bool = False,
    legacy_web: bool = False,
    public_opencv: Path | None = None,
) -> Path:
    dest = target_backend_dir(platform, app_path)
    if public_opencv is not None:
        if platform != "macos" or not standalone_python or not models_path or build_runtime:
            raise ValueError("Public packaging requires macOS, a frozen standalone runtime and models")
        if dest.exists() or dest.is_symlink():
            raise ValueError("Use a fresh copy of the Flutter application for distribution")
        if dest.resolve() != app_path.resolve() / "Contents/Resources/backend":
            raise ValueError("Invalid application resource directory")
        audit_relocatability(app_path, check_macho=False)
        public_bundle.check_models(models_path)
        skip_install = True
    if dest.exists():
        shutil.rmtree(dest)
    dest.mkdir(parents=True, exist_ok=True)

    for rel in BACKEND_FILES:
        src = ROOT / rel
        if not src.is_file() or src.is_symlink():
            raise FileNotFoundError(f"Required backend file missing: {src}")
        shutil.copy2(src, dest / rel)

    web_dirs = ["static", "mobile/assets/brand", "mobile/assets/fonts"] if legacy_web else []
    public_bundle.copy_resources(ROOT, dest, BACKEND_DIRS + web_dirs)

    bundled_runtime = False
    if build_runtime or standalone_python is not None:
        python_root = resolve_standalone_python_dir(standalone_python)
        build_standalone_runtime(
            dest,
            python_root,
            ROOT / "requirements.txt",
            target_platform=platform,
            skip_install=skip_install,
        )
        if public_opencv is not None:
            public_bundle.prepare_runtime(dest / "runtime", public_opencv)
        bundled_runtime = True

    bundled_models = False
    if models_path is not None:
        if not models_path.is_dir():
            raise FileNotFoundError(f"Specified models dir not found: {models_path}")
        copy_tree(models_path, dest / "models")
        public_bundle.check_models(dest / "models")
        bundled_models = True

    strip_bytecode_and_ds_store(dest)
    audit = audit_relocatability(dest, check_macho=(platform == "macos" and bundled_runtime))

    manifest = {
        "platform": platform,
        "commit": None if public_opencv else git_commit(),
        "delivery_channel": "local-delivery",
        "online_update_enabled": False,
        "bundled_runtime": bundled_runtime,
        "bundled_models": bundled_models,
        "legacy_web": legacy_web,
        "relocatability_audit": audit,
    }
    (dest / "backend_manifest.json").write_text(
        json.dumps(manifest, indent=2) + "\n",
        encoding="utf-8",
    )

    if public_opencv is not None:
        if not sign_adhoc:
            public_bundle.inventory(dest)
        shutil.copyfile(ROOT / "THIRD_PARTY_NOTICES.md", dest / "THIRD_PARTY_NOTICES.md")
    if platform == "macos" and sign_adhoc:
        adhoc_sign_macos_bundle(app_path, write_inventory=public_opencv is not None)

    if public_opencv is not None:
        public_bundle.verify(app_path)
    return dest


def build_macos_installer(app_path: Path, output: Path) -> None:
    """Stage only the sealed app and keep upgrades at the intended install path."""
    info = plistlib.loads((app_path / "Contents/Info.plist").read_bytes())
    version = f"{info['CFBundleShortVersionString']}.{info['CFBundleVersion']}"
    with tempfile.TemporaryDirectory(prefix="billdesk-installer-") as tmp:
        root = Path(tmp) / "payload"
        shutil.copytree(app_path, root / app_path.name, symlinks=True)
        components = Path(tmp) / "components.plist"
        components.write_bytes(plistlib.dumps([{
            "RootRelativeBundlePath": app_path.name,
            "BundleIsRelocatable": False,
            "BundleIsVersionChecked": True,
            "BundleHasStrictIdentifier": True,
            "BundleOverwriteAction": "upgrade",
        }]))
        subprocess.run([
            "pkgbuild", "--root", root, "--component-plist", components,
            "--identifier", info["CFBundleIdentifier"] + ".installer", "--version", version,
            "--install-location", "/Applications", output,
        ], check=True)


def checked_installer(app_path: Path, output: Path) -> None:
    """Expose the completed installer only after scanning the actual payload."""
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        package = Path(tmp) / "candidate.pkg"
        expanded = Path(tmp) / "expanded"
        build_macos_installer(app_path, package)
        subprocess.run(["pkgutil", "--expand-full", package, expanded], check=True)
        public_bundle.verify(expanded)
        payload = expanded / "Payload" / app_path.name
        inventory = Path("Contents/Resources/backend/runtime-inventory.json")
        if (payload / inventory).read_bytes() != (app_path / inventory).read_bytes():
            raise ValueError("Installer inventory changed")
        subprocess.run(["codesign", "--verify", "--deep", "--strict", payload], check=True)
        os.link(package, output)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--platform", choices=("macos", "windows", "linux"), required=True)
    parser.add_argument(
        "--app",
        type=Path,
        required=True,
        help="Path to built .app (macOS) or bundle dir (Windows/Linux)",
    )
    parser.add_argument(
        "--standalone-python",
        type=Path,
        default=None,
        help="Path to a relocatable standalone CPython directory (e.g. from uv python-build-standalone)",
    )
    parser.add_argument(
        "--build-runtime",
        action="store_true",
        help="Resolve standalone Python 3.11 via uv and install requirements.txt into backend/runtime",
    )
    parser.add_argument(
        "--models",
        type=Path,
        default=None,
        help="Optional PaddleOCR models directory to bundle inside backend/models",
    )
    parser.add_argument(
        "--public-opencv", type=Path,
        help="Use an image-only OpenCV build, frozen runtime and mandatory distribution scans",
    )
    parser.add_argument(
        "--legacy-web", action="store_true",
        help="Include the legacy browser workbench for existing installations",
    )
    parser.add_argument(
        "--no-sign",
        action="store_true",
        help="Skip local ad-hoc codesign on macOS",
    )
    parser.add_argument(
        "--macos-pkg", type=Path,
        help="Also create a local macOS Installer package containing the standalone app",
    )
    args = parser.parse_args()
    if args.macos_pkg:
        if args.platform != "macos" or not args.models or not (args.standalone_python or args.build_runtime):
            parser.error("--macos-pkg requires macos, --models and a bundled Python runtime")
        if args.public_opencv and args.no_sign:
            parser.error("The checked installer requires a sealed app")
        if args.public_opencv and os.path.lexists(args.macos_pkg):
            parser.error("Choose a new installer output path")
        if args.macos_pkg.suffix != ".pkg" or args.macos_pkg.resolve().is_relative_to(args.app.resolve()):
            parser.error("Choose a .pkg output path outside the app")

    dest = bundle_backend(
        platform=args.platform,
        app_path=args.app.resolve(),
        standalone_python=args.standalone_python.resolve() if args.standalone_python else None,
        models_path=args.models.resolve() if args.models else None,
        build_runtime=args.build_runtime,
        sign_adhoc=not args.no_sign,
        legacy_web=args.legacy_web,
        public_opencv=args.public_opencv,
    )
    print(f"Bundled relocatable backend into: {dest}")
    if args.macos_pkg:
        build = checked_installer if args.public_opencv else build_macos_installer
        build(args.app.resolve(), args.macos_pkg.resolve())
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
