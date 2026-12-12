"""Read user-visible invoice records from a dedicated, signed-in desktop browser."""
import hashlib
import http.client
import os
import re
import shutil
from pathlib import Path
from urllib.parse import urlsplit, urlunsplit


RECORD_URL = "https://billing-cost.console.aliyun.com/invoice/home/record/aliyun"
RECORD_HOSTS = {"billing-cost.console.aliyun.com", "usercenter2.aliyun.com"}
PAGE_SIZE = 20
SCRIPT_DIR = Path(__file__).resolve().parent / "browser" / "aliyun"
READ_ROWS = (SCRIPT_DIR / "rows.js").read_text(encoding="utf-8")
READ_DETAIL = (SCRIPT_DIR / "detail.js").read_text(encoding="utf-8")
READ_PDF = (SCRIPT_DIR / "pdf.js").read_text(encoding="utf-8")
SOURCE_FIELDS = ("number", "code", "ref", "date", "requested", "buyer", "seller", "amount", "tax", "status", "item")


def record_url(page, base=RECORD_URL):
    return f"{base}?pageIndex={page}&pageSize={PAGE_SIZE}"


def is_records_page(url):
    parts = urlsplit(url)
    return (parts.scheme == "https" and not parts.username and not parts.password
            and parts.hostname in RECORD_HOSTS and parts.port in (None, 443)
            and parts.path.rstrip("/") == "/invoice/home/record/aliyun")


def pdf_link(url):
    try:
        parts = urlsplit(url)
        host = parts.hostname or ""
        return bool(parts.scheme == "https" and not parts.username and not parts.password
                    and parts.port in (None, 443) and (host in RECORD_HOSTS or
                    re.fullmatch(r"[a-z0-9.-]+\.oss(?:-[a-z0-9-]+)?\.aliyuncs\.com", host)))
    except ValueError:
        return False


def read_oss_pdf(url, limit, allow_zip=False):
    # A signed OSS link is readable without the console's cookies, even if browser CORS blocks it.
    if not pdf_link(url):
        return None
    parts = urlsplit(url)
    if parts.hostname in RECORD_HOSTS:
        return None
    conn = http.client.HTTPSConnection(parts.hostname, timeout=10)
    try:
        conn.request("GET", urlunsplit(("", "", parts.path or "/", parts.query, "")))
        response = conn.getresponse()
        size = response.getheader("Content-Length")
        if response.status != 200 or (size and int(size) > limit):
            return None
        prefix = response.read(5)
        if prefix != b"%PDF-" and not (allow_zip and prefix.startswith(b"PK\x03\x04")):
            return None
        content = prefix + response.read(limit - 4)
        return content if len(content) <= limit else None
    except (OSError, ValueError, http.client.HTTPException):
        return None
    finally:
        conn.close()


def issued(row):
    status = re.sub(r"\s+", "", row.get("status", ""))
    if status:
        return status in {"已开票", "已开具", "开票成功", "已完成", "出票成功", "已出票", "已开票成功", "Issued"}
    return bool(re.fullmatch(r"(?:\d{8}|\d{20})", re.sub(r"\s+", "", row.get("number", ""))))


def record_id(row):
    # A full digital invoice number is nationally unique. Older numbers need a code or application reference.
    number = re.sub(r"\s+", "", row.get("number", ""))
    code = re.sub(r"\s+", "", row.get("code", ""))
    ref = row.get("ref", "").strip()
    if not issued(row):
        return None
    if not re.fullmatch(r"\d{10}|\d{12}", code):
        code = ""
    if not re.fullmatch(r"[A-Za-z0-9_-]{4,80}", ref):
        ref = ""
    if re.fullmatch(r"\d{20}", number):
        identity = number
    elif re.fullmatch(r"\d{8}", number) and (code or ref):
        identity = f"{code or ref}/{number}"
    elif ref and row.get("status"):
        identity = "application/" + ref
    else:
        return None
    return hashlib.sha256(("aliyun-issued/" + identity).encode()).hexdigest()


def chrome_executable():
    for name in ("google-chrome", "chromium", "chromium-browser", "microsoft-edge", "brave-browser"):
        if path := shutil.which(name):
            return path
    paths = [Path("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"),
             Path("/Applications/Brave Browser.app/Contents/MacOS/Brave Browser")]
    for base in ("PROGRAMFILES", "PROGRAMFILES(X86)", "LOCALAPPDATA"):
        if root := os.environ.get(base):
            paths.extend([Path(root) / "Google/Chrome/Application/chrome.exe",
                          Path(root) / "Microsoft/Edge/Application/msedge.exe"])
    return next((str(p) for p in paths if p.is_file()), None)
