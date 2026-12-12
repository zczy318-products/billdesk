"""Pull invoice attachments from a shared IMAP mailbox into the ledger inbox."""
import base64
import email
import imaplib
import io
import json
import os
import re
import secrets
import socket
import ssl
import threading
import time
import zipfile
import zlib
from contextlib import contextmanager
from datetime import datetime, timedelta
from email import policy
from email.header import decode_header, make_header
from pathlib import PurePosixPath

from fastapi import Body, Depends, HTTPException
from PIL import Image
from pydantic import BaseModel

from processing import sniff_document

ORIGIN = "邮箱收票"
SECRET_FILE = "mail-intake.secret"
DEFAULT_PORT = 993
DEFAULT_FOLDER = "INBOX"
DEFAULT_INTERVAL = 10
MIN_INTERVAL = 5
MAX_INTERVAL = 1440
DEFAULT_LOOKBACK = 30
MAX_LOOKBACK = 365
MAX_MESSAGES = 200
MAX_MESSAGE_BYTES = 50 * 1024 * 1024
MAX_RUN_BYTES = 300 * 1024 * 1024
ZIP_MEMBERS = 50
ZIP_TOTAL = 100 * 1024 * 1024
TINY_IMAGE_BYTES = 2048
TINY_IMAGE_SIDE = 64
INLINE_IMAGE_BYTES = 50 * 1024
TIMEOUT = 30
TICK_SECONDS = 30
LOG_KEEP = 5000
STATUS_LOG = 50
CLIENT_ID = '("name" "billdesk" "version" "1.0")'
MONTHS = ("Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec")
OAUTH_DOMAINS = ("office365.com", "outlook.com", "office.com", "hotmail.com", "live.com")
HOST_PATTERN = re.compile(r"^(?=.{1,253}$)[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*$")
NOT_INVOICE = "不是发票文件（支持 PDF、图片、XML、OFD 和 ZIP）"
NO_ATTACHMENT = "邮件中没有附件"
# Top-level MIME types that can hold a file. Alternative and related bodies carry only text and inline images.
ATTACHMENT_MULTIPARTS = ("mixed", "report", "signed")


class MailError(Exception):
    def __init__(self, message):
        super().__init__(message)
        self.message = message


class MailNotConfigured(MailError):
    pass


class MailBusy(MailError):
    def __init__(self):
        super().__init__("正在收取邮件，请稍候")


class MailSettingsBody(BaseModel):
    host: str = ""
    port: int = DEFAULT_PORT
    username: str = ""
    password: str | None = None
    folder: str = DEFAULT_FOLDER
    enabled: bool = False
    interval_minutes: int = DEFAULT_INTERVAL
    lookback_days: int = DEFAULT_LOOKBACK


def now():
    return datetime.now().astimezone().isoformat(timespec="seconds")


def ensure_schema(c):
    c.execute("""CREATE TABLE IF NOT EXISTS mail_settings (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        host TEXT NOT NULL DEFAULT '',
        port INTEGER NOT NULL DEFAULT 993,
        username TEXT NOT NULL DEFAULT '',
        folder TEXT NOT NULL DEFAULT 'INBOX',
        enabled INTEGER NOT NULL DEFAULT 0,
        interval_minutes INTEGER NOT NULL DEFAULT 10,
        lookback_days INTEGER NOT NULL DEFAULT 30,
        updated TEXT NOT NULL DEFAULT '')""")
    c.execute("""CREATE TABLE IF NOT EXISTS mail_cursor (
        account TEXT NOT NULL,
        folder TEXT NOT NULL,
        uidvalidity INTEGER NOT NULL,
        last_uid INTEGER NOT NULL,
        PRIMARY KEY (account, folder))""")
    c.execute("""CREATE TABLE IF NOT EXISTS mail_status (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        last_attempt REAL NOT NULL DEFAULT 0,
        last_attempt_at TEXT NOT NULL DEFAULT '',
        last_sync TEXT NOT NULL DEFAULT '',
        last_result TEXT NOT NULL DEFAULT '',
        last_error TEXT NOT NULL DEFAULT '',
        source TEXT NOT NULL DEFAULT '')""")
    c.execute("""CREATE TABLE IF NOT EXISTS mail_log (
        id INTEGER PRIMARY KEY,
        created TEXT NOT NULL,
        uid INTEGER,
        message_id TEXT NOT NULL DEFAULT '',
        sender TEXT NOT NULL DEFAULT '',
        subject TEXT NOT NULL DEFAULT '',
        sent TEXT NOT NULL DEFAULT '',
        filename TEXT NOT NULL DEFAULT '',
        result TEXT NOT NULL,
        reason TEXT NOT NULL DEFAULT '',
        doc INTEGER)""")


def default_connect(host, port, timeout):
    return imaplib.IMAP4_SSL(host, port, ssl_context=ssl.create_default_context(), timeout=timeout)


def imap_utf7(name):
    """Encode a mailbox name with IMAP modified UTF-7 (RFC 3501 section 5.1.3)."""
    out, pending = [], []

    def flush():
        if pending:
            raw = base64.b64encode("".join(pending).encode("utf-16-be")).decode("ascii")
            out.append("&" + raw.rstrip("=").replace("/", ",") + "-")
            pending.clear()

    for char in name:
        if 0x20 <= ord(char) <= 0x7E:
            flush()
            out.append("&-" if char == "&" else char)
        else:
            pending.append(char)
    flush()
    return "".join(out)


def quote_mailbox(name):
    encoded = imap_utf7(name)
    return '"' + encoded.replace("\\", "\\\\").replace('"', '\\"') + '"'


def imap_date(day):
    return f"{day.day:02d}-{MONTHS[day.month - 1]}-{day.year}"


def _text(value):
    if isinstance(value, bytes):
        return value.decode("utf-8", "replace")
    return str(value)


def redact(text, secret):
    if secret and len(secret) >= 3:
        text = text.replace(secret, "…")
    return text


def login_error(exc):
    detail = " ".join(_text(arg) for arg in exc.args).lower()
    if "unsafe login" in detail:
        return "邮箱服务器拒绝了本次登录（Unsafe Login）。请在邮箱网页版开启 IMAP 服务后重试。"
    return "邮箱账号或授权码不正确。请使用邮箱设置里生成的授权码，不是网页登录密码。"


def describe_error(exc, secret=""):
    if isinstance(exc, MailError):
        return exc.message
    if isinstance(exc, (socket.timeout, TimeoutError)):
        return "连接邮箱服务器超时，请检查服务器地址、端口和网络"
    if isinstance(exc, socket.gaierror):
        return "找不到邮箱服务器，请检查服务器地址"
    if isinstance(exc, ssl.SSLCertVerificationError):
        return "邮箱服务器的安全证书校验失败，请确认服务器地址"
    if isinstance(exc, ssl.SSLError):
        return "无法与邮箱服务器建立加密连接，请确认端口是 SSL 端口（通常是 993）"
    if isinstance(exc, ConnectionRefusedError):
        return "邮箱服务器拒绝连接，请检查端口"
    if isinstance(exc, imaplib.IMAP4.abort):
        return "邮箱服务器断开了连接，请稍后重试"
    if isinstance(exc, imaplib.IMAP4.error):
        detail = redact(" ".join(_text(arg) for arg in exc.args), secret).strip()[:160]
        return "邮箱服务器返回错误：" + (detail or "未知错误")
    if isinstance(exc, OSError):
        return "无法连接邮箱服务器，请检查网络"
    return "收取邮件失败，请稍后重试"


def clean_settings(body, has_password):
    host = body.host.strip().lower().rstrip(".")
    if not HOST_PATTERN.match(host):
        raise HTTPException(400, "请填写正确的收信服务器地址，例如 imap.exmail.qq.com")
    if any(host == domain or host.endswith("." + domain) for domain in OAUTH_DOMAINS):
        raise HTTPException(400, "Microsoft 365 和 Outlook 邮箱需要 OAuth 登录，青账暂不支持")
    if not 1 <= body.port <= 65535:
        raise HTTPException(400, "端口应在 1 到 65535 之间")
    username = body.username.strip()
    if not username or len(username) > 254 or not username.isascii() or re.search(r"[\s\"\\]", username):
        raise HTTPException(400, "请填写邮箱账号，例如 fapiao@company.com")
    folder = body.folder.strip() or DEFAULT_FOLDER
    if len(folder) > 200 or any(ord(char) < 0x20 or ord(char) == 0x7F for char in folder):
        raise HTTPException(400, "邮箱文件夹名称不正确，默认是 INBOX")
    if not MIN_INTERVAL <= body.interval_minutes <= MAX_INTERVAL:
        raise HTTPException(400, f"自动收取间隔应在 {MIN_INTERVAL} 到 {MAX_INTERVAL} 分钟之间")
    if not 1 <= body.lookback_days <= MAX_LOOKBACK:
        raise HTTPException(400, f"首次收取范围应在 1 到 {MAX_LOOKBACK} 天之间")
    password = (body.password or "").strip()
    if password and (len(password) > 256 or not password.isascii() or not password.isprintable()):
        raise HTTPException(400, "授权码只能包含英文字母、数字和符号")
    if body.enabled and not (password or has_password):
        raise HTTPException(400, "请填写授权码后再开启自动收取")
    return {
        "host": host, "port": body.port, "username": username, "folder": folder,
        "enabled": bool(body.enabled), "interval_minutes": body.interval_minutes,
        "lookback_days": body.lookback_days,
    }, password


def part_filename(part):
    try:
        name = part.get_filename() or ""
    except Exception:
        name = ""
    if "=?" in name:
        try:
            name = str(make_header(decode_header(name)))
        except Exception:
            pass
    return PurePosixPath(name.replace("\\", "/")).name.strip()[:200]


def zip_member_name(info):
    name = info.filename
    if not info.flag_bits & 0x800:
        try:
            name = name.encode("cp437").decode("gbk")
        except (UnicodeEncodeError, UnicodeDecodeError):
            pass
    return name


def may_carry_attachment(content_type):
    maintype, _, subtype = str(content_type or "text/plain").lower().partition("/")
    if maintype == "multipart":
        return subtype in ATTACHMENT_MULTIPARTS
    return maintype in ("application", "image")


def tiny_image_reason(data, inline):
    if len(data) < TINY_IMAGE_BYTES:
        return "图片过小，可能是签名或图标"
    try:
        with Image.open(io.BytesIO(data)) as picture:
            width, height = picture.size
    except Exception:
        return ""
    if min(width, height) < TINY_IMAGE_SIDE:
        return "图片过小，可能是签名或图标"
    if inline and len(data) < INLINE_IMAGE_BYTES:
        return "正文中的小图片，不是发票附件"
    return ""


EXTENSIONS = {
    "application/pdf": ".pdf", "image/png": ".png", "image/jpeg": ".jpg", "image/webp": ".webp",
    "application/ofd": ".ofd", "application/xml": ".xml",
}


def _header(msg, key):
    try:
        value = msg.get(key)
    except Exception:
        return ""
    return " ".join(str(value or "").split())


def message_meta(msg, uid):
    sent = ""
    try:
        header = msg.get("date")
        stamp = getattr(header, "datetime", None)
        sent = stamp.isoformat(timespec="seconds") if stamp else str(header or "")
    except Exception:
        sent = _header(msg, "date")
    return {
        "uid": uid,
        "message_id": _header(msg, "message-id")[:300],
        "sender": _header(msg, "from")[:200],
        "subject": _header(msg, "subject")[:300],
        "sent": sent[:60],
    }


def _parse_uids(data):
    found = []
    for chunk in data or ():
        if isinstance(chunk, bytes):
            found.extend(int(token) for token in chunk.split() if token.isdigit())
    return found


class MailIntake:
    def __init__(self, get_db, data_dir, store, limit, connect=default_connect, check=None):
        self.get_db = get_db
        self.data_dir = data_dir
        self.store = store
        self.limit = limit
        # Returns why an attachment is not an invoice, or "" to import it.
        self.check = check
        self.connect = connect
        self.tick_seconds = TICK_SECONDS
        self._lock = threading.Lock()
        self._stop = threading.Event()
        self._thread = None

    # ---- settings ----
    def load_settings(self):
        with self.get_db() as c:
            row = c.execute("SELECT * FROM mail_settings WHERE id=1").fetchone()
        if row is None:
            return {
                "host": "", "port": DEFAULT_PORT, "username": "", "folder": DEFAULT_FOLDER, "enabled": False,
                "interval_minutes": DEFAULT_INTERVAL, "lookback_days": DEFAULT_LOOKBACK,
            }
        return {
            "host": row["host"], "port": row["port"], "username": row["username"], "folder": row["folder"],
            "enabled": bool(row["enabled"]), "interval_minutes": row["interval_minutes"],
            "lookback_days": row["lookback_days"],
        }

    def _secret_path(self):
        return self.data_dir() / SECRET_FILE

    def read_secret(self):
        path = self._secret_path()
        try:
            if path.is_symlink():
                return ""
            return path.read_text("utf-8")
        except OSError:
            return ""

    def write_secret(self, value):
        directory = self.data_dir()
        temporary = directory / f".{SECRET_FILE}.{secrets.token_hex(6)}"
        descriptor = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        try:
            with os.fdopen(descriptor, "w", encoding="utf-8") as stream:
                stream.write(value)
            os.chmod(temporary, 0o600)
            os.replace(temporary, self._secret_path())
        finally:
            temporary.unlink(missing_ok=True)

    def public_settings(self):
        return {**self.load_settings(), "has_password": bool(self.read_secret())}

    def configured(self, settings, password):
        return bool(settings["host"] and settings["username"] and password)

    def _same_account(self, settings):
        stored = self.load_settings()
        return (stored["host"], stored["username"].lower()) == (settings["host"], settings["username"].lower())

    def save_settings(self, body):
        stored = self.read_secret()
        settings, password = clean_settings(body, bool(stored))
        if not password and stored and not self._same_account(settings):
            # The saved auth code must never be sent to a server or account it was not entered for.
            raise HTTPException(400, "更换服务器或邮箱账号时，请重新填写授权码")
        if password:
            self.write_secret(password)
        with self.get_db() as c:
            c.execute("""INSERT INTO mail_settings(id,host,port,username,folder,enabled,interval_minutes,lookback_days,updated)
                         VALUES (1,?,?,?,?,?,?,?,?)
                         ON CONFLICT(id) DO UPDATE SET host=excluded.host, port=excluded.port,
                           username=excluded.username, folder=excluded.folder, enabled=excluded.enabled,
                           interval_minutes=excluded.interval_minutes, lookback_days=excluded.lookback_days,
                           updated=excluded.updated""",
                      (settings["host"], settings["port"], settings["username"], settings["folder"],
                       int(settings["enabled"]), settings["interval_minutes"], settings["lookback_days"], now()))
        return self.public_settings()

    # ---- mailbox session ----
    @contextmanager
    def _session(self, settings, password):
        conn = self.connect(settings["host"], settings["port"], TIMEOUT)
        try:
            try:
                conn.login(settings["username"], password)
            except imaplib.IMAP4.abort:
                raise
            except imaplib.IMAP4.error as exc:
                raise MailError(login_error(exc)) from exc
            if "ID" in tuple(getattr(conn, "capabilities", ()) or ()):
                # 163/126 reply "Unsafe Login" to SELECT unless the client identifies itself first.
                try:
                    conn.xatom("ID", CLIENT_ID)
                except imaplib.IMAP4.abort:
                    raise
                except imaplib.IMAP4.error:
                    pass
            typ, data = conn.select(quote_mailbox(settings["folder"]), readonly=True)
            if typ != "OK":
                detail = " ".join(_text(item) for item in data or ()).lower()
                if "unsafe login" in detail:
                    raise MailError("邮箱服务器拒绝了本次登录（Unsafe Login）。请在邮箱网页版开启 IMAP 服务后重试。")
                raise MailError(f"找不到邮箱文件夹「{settings['folder']}」，请检查文件夹名称")
            try:
                count = int((data or [b"0"])[0] or 0)
            except (TypeError, ValueError):
                count = 0
            yield conn, count
        finally:
            try:
                conn.logout()
            except Exception:
                pass

    def test(self, body=None):
        stored = self.read_secret()
        if body is None:
            settings, password = self.load_settings(), stored
        else:
            settings, password = clean_settings(body, bool(stored))
            if not password and self._same_account(settings):
                password = stored
        if not self.configured(settings, password):
            raise MailNotConfigured("请先填写服务器地址、邮箱账号和授权码")
        try:
            with self._session(settings, password) as (_conn, count):
                return {"ok": True, "messages": count, "folder": settings["folder"]}
        except Exception as exc:
            raise MailError(describe_error(exc, password)) from exc

    # ---- sync ----
    def sync(self, source="manual"):
        if not self._lock.acquire(blocking=False):
            raise MailBusy()
        try:
            return self._sync_locked(source)
        finally:
            self._lock.release()

    def _sync_locked(self, source):
        settings, password = self.load_settings(), self.read_secret()
        if not self.configured(settings, password):
            raise MailNotConfigured("管理员还没有配置收票邮箱")
        with self.get_db() as c:
            c.execute("""INSERT INTO mail_status(id,last_attempt,last_attempt_at,source) VALUES (1,?,?,?)
                         ON CONFLICT(id) DO UPDATE SET last_attempt=excluded.last_attempt,
                           last_attempt_at=excluded.last_attempt_at, source=excluded.source""",
                      (time.time(), now(), source))
        counts = {"messages": 0, "imported": 0, "duplicate": 0, "skipped": 0, "failed": 0, "more": False}
        error = ""
        try:
            with self._session(settings, password) as (conn, _count):
                self._pull(conn, settings, counts)
        except Exception as exc:
            error = describe_error(exc, password)
        with self.get_db() as c:
            if error:
                c.execute("UPDATE mail_status SET last_error=?, last_result=? WHERE id=1",
                          (error, json.dumps(counts)))
            else:
                c.execute("UPDATE mail_status SET last_error='', last_sync=?, last_result=? WHERE id=1",
                          (now(), json.dumps(counts)))
            c.execute("DELETE FROM mail_log WHERE id <= (SELECT MAX(id) FROM mail_log) - ?", (LOG_KEEP,))
        if error:
            raise MailError(error)
        return counts

    def _cursor(self, account, folder):
        with self.get_db() as c:
            return c.execute("SELECT uidvalidity,last_uid FROM mail_cursor WHERE account=? AND folder=?",
                             (account, folder)).fetchone()

    def _advance(self, account, folder, uidvalidity, uid):
        with self.get_db() as c:
            c.execute("""INSERT INTO mail_cursor(account,folder,uidvalidity,last_uid) VALUES (?,?,?,?)
                         ON CONFLICT(account,folder) DO UPDATE SET uidvalidity=excluded.uidvalidity,
                           last_uid=excluded.last_uid""", (account, folder, uidvalidity, uid))

    def _pull(self, conn, settings, counts):
        account = f"{settings['username']}@{settings['host']}:{settings['port']}".lower()
        folder = settings["folder"]
        try:
            uidvalidity = int(conn.response("UIDVALIDITY")[1][0])
        except (TypeError, ValueError, IndexError, KeyError):
            uidvalidity = 0
        cursor = self._cursor(account, folder)
        last = cursor["last_uid"] if cursor and cursor["uidvalidity"] == uidvalidity else 0
        if last:
            typ, data = conn.uid("SEARCH", "UID", f"{last + 1}:*")
        else:
            # Until a message has been processed, keep the first-sync window instead of reading the whole mailbox.
            since = datetime.now().date() - timedelta(days=settings["lookback_days"])
            typ, data = conn.uid("SEARCH", "SINCE", imap_date(since))
        if typ != "OK":
            raise MailError("邮箱服务器无法列出邮件，请稍后重试")
        uids = sorted({uid for uid in _parse_uids(data) if uid > last})
        if len(uids) > MAX_MESSAGES:
            counts["more"] = True
            uids = uids[:MAX_MESSAGES]
        sizes = self._sizes(conn, uids)
        budget = MAX_RUN_BYTES
        for uid in uids:
            if self._stop.is_set():
                counts["more"] = True
                break
            size = sizes.get(uid, 0)
            if size > MAX_MESSAGE_BYTES:
                meta = self._headers(conn, uid)
                self._log(meta, "", "skipped", counts, f"邮件超过 {MAX_MESSAGE_BYTES // 1024 // 1024} MB，未下载")
            else:
                meta, carries = self._peek(conn, uid)
                if not carries:
                    self._log(meta, "", "skipped", counts, NO_ATTACHMENT)
                elif size > budget and counts["messages"]:
                    counts["more"] = True
                    break
                else:
                    raw = self._fetch(conn, uid)
                    if raw is not None:
                        budget -= len(raw)
                        self._handle_message(uid, raw, counts)
            counts["messages"] += 1
            self._advance(account, folder, uidvalidity, uid)

    def _sizes(self, conn, uids):
        sizes = {}
        for start in range(0, len(uids), 100):
            chunk = ",".join(str(uid) for uid in uids[start:start + 100])
            typ, data = conn.uid("FETCH", chunk, "(RFC822.SIZE)")
            if typ != "OK":
                continue
            for item in data or ():
                line = item[0] if isinstance(item, tuple) else item
                if not isinstance(line, bytes):
                    continue
                uid, size = re.search(rb"UID (\d+)", line), re.search(rb"RFC822\.SIZE (\d+)", line)
                if uid and size:
                    sizes[int(uid.group(1))] = int(size.group(1))
        return sizes

    def _literal(self, conn, uid, query):
        typ, data = conn.uid("FETCH", str(uid), query)
        if typ != "OK":
            raise MailError("读取邮件失败，请稍后重试")
        for item in data or ():
            if isinstance(item, tuple) and len(item) >= 2 and isinstance(item[1], bytes):
                return item[1]
        return None

    def _fetch(self, conn, uid):
        return self._literal(conn, uid, "(BODY.PEEK[])")

    def _headers(self, conn, uid):
        return self._peek(conn, uid)[0]

    def _peek(self, conn, uid):
        """Read headers only, so mail without a file part is never downloaded."""
        raw = self._literal(conn, uid, "(BODY.PEEK[HEADER.FIELDS (FROM SUBJECT DATE MESSAGE-ID CONTENT-TYPE)])") or b""
        try:
            msg = email.message_from_bytes(raw, policy=policy.default)
            return message_meta(msg, uid), may_carry_attachment(msg.get_content_type())
        except Exception:
            return {"uid": uid, "message_id": "", "sender": "", "subject": "", "sent": ""}, True

    def _log(self, meta, filename, result, counts, reason="", doc=None):
        counts[result] += 1
        with self.get_db() as c:
            c.execute("""INSERT INTO mail_log(created,uid,message_id,sender,subject,sent,filename,result,reason,doc)
                         VALUES (?,?,?,?,?,?,?,?,?,?)""",
                      (now(), meta["uid"], meta["message_id"], meta["sender"], meta["subject"], meta["sent"],
                       filename[:255], result, reason, doc))

    def _handle_message(self, uid, raw, counts):
        if len(raw) > MAX_MESSAGE_BYTES:
            self._log({"uid": uid, "message_id": "", "sender": "", "subject": "", "sent": ""}, "", "skipped",
                      counts, f"邮件超过 {MAX_MESSAGE_BYTES // 1024 // 1024} MB，未下载")
            return
        try:
            msg = email.message_from_bytes(raw, policy=policy.default)
            meta = message_meta(msg, uid)
            parts = list(msg.walk())
        except Exception:
            self._log({"uid": uid, "message_id": "", "sender": "", "subject": "", "sent": ""}, "", "failed",
                      counts, "邮件格式无法解析")
            return
        seen = False
        for part in parts:
            if part.is_multipart():
                continue
            name = part_filename(part)
            disposition = part.get_content_disposition()
            if part.get_content_maintype() == "text" and not name and disposition != "attachment":
                continue
            try:
                payload = part.get_payload(decode=True)
            except Exception:
                payload = None
            if not payload:
                continue
            seen = True
            inline = disposition != "attachment" and bool(part.get("content-id"))
            self._consider(meta, name, payload, inline, counts)
        if not seen:
            self._log(meta, "", "skipped", counts, NO_ATTACHMENT)

    def _consider(self, meta, name, data, inline, counts, label="", nested=False):
        label = label or name
        if len(data) > self.limit:
            self._log(meta, label, "skipped", counts, "附件超过 20 MB")
            return
        kind = sniff_document(data)
        if not kind:
            if data.startswith(b"PK\x03\x04"):
                if nested:
                    self._log(meta, label, "skipped", counts, "压缩包内的压缩包不再解压")
                else:
                    self._unpack(meta, name or f"邮件附件-{meta['uid']}.zip", data, counts)
                return
            self._log(meta, label, "skipped", counts, NOT_INVOICE)
            return
        if kind.startswith("image/"):
            reason = tiny_image_reason(data, inline)
            if reason:
                self._log(meta, label, "skipped", counts, reason)
                return
        if not name:
            name = f"邮件附件-{meta['uid']}{EXTENSIONS.get(kind, '')}"
            label = label or name
        if self.check is not None:
            try:
                reason = self.check(name, kind, data)
            except Exception:
                reason = "附件无法识别，无法确认是不是发票"
            if reason:
                self._log(meta, label, "skipped", counts, reason)
                return
        try:
            result = self.store(name, kind, data)
        except Exception:
            self._log(meta, label, "failed", counts, "保存到收件箱失败")
            return
        outcome = "duplicate" if result.get("result") == "duplicate" else "imported"
        self._log(meta, label, outcome, counts, "", result.get("id"))

    def _unpack(self, meta, name, data, counts):
        try:
            archive = zipfile.ZipFile(io.BytesIO(data))
            members = [info for info in archive.infolist() if not info.is_dir()]
        except (zipfile.BadZipFile, zipfile.LargeZipFile, ValueError, OSError):
            self._log(meta, name, "skipped", counts, "压缩包无法打开")
            return
        if len(members) > ZIP_MEMBERS:
            self._log(meta, name, "skipped", counts, f"压缩包内文件超过 {ZIP_MEMBERS} 个")
            return
        if sum(info.file_size for info in members) > ZIP_TOTAL:
            self._log(meta, name, "skipped", counts, f"压缩包解压后超过 {ZIP_TOTAL // 1024 // 1024} MB")
            return
        total = 0
        with archive:
            for info in members:
                member = zip_member_name(info)
                path = PurePosixPath(member.replace("\\", "/"))
                label = f"{name}/{member}"
                if path.name.startswith("._") or "__MACOSX" in path.parts:
                    continue
                if path.is_absolute() or ".." in path.parts:
                    self._log(meta, label, "skipped", counts, "压缩包内的文件路径不安全")
                    continue
                if info.flag_bits & 0x1:
                    self._log(meta, label, "skipped", counts, "压缩包内的文件已加密")
                    continue
                if info.file_size > self.limit:
                    self._log(meta, label, "skipped", counts, "附件超过 20 MB")
                    continue
                try:
                    with archive.open(info) as stream:
                        blob = stream.read(self.limit + 1)
                except (zipfile.BadZipFile, RuntimeError, NotImplementedError, OSError, zlib.error, EOFError):
                    self._log(meta, label, "skipped", counts, "压缩包内的文件无法读取")
                    continue
                total += len(blob)
                if total > ZIP_TOTAL:
                    self._log(meta, label, "skipped", counts, f"压缩包解压后超过 {ZIP_TOTAL // 1024 // 1024} MB")
                    return
                self._consider(meta, path.name[:200], blob, False, counts, label=label, nested=True)

    # ---- status ----
    def status(self):
        settings, password = self.load_settings(), self.read_secret()
        with self.get_db() as c:
            row = c.execute("SELECT * FROM mail_status WHERE id=1").fetchone()
            log = c.execute("""SELECT id,created,uid,message_id,sender,subject,sent,filename,result,reason,doc
                               FROM mail_log ORDER BY id DESC LIMIT ?""", (STATUS_LOG,)).fetchall()
        result = None
        if row is not None and row["last_result"]:
            try:
                result = json.loads(row["last_result"])
            except ValueError:
                result = None
        return {
            "configured": self.configured(settings, password),
            "enabled": settings["enabled"],
            "address": settings["username"],
            "folder": settings["folder"],
            "interval_minutes": settings["interval_minutes"],
            "running": self._lock.locked(),
            "last_attempt": row["last_attempt_at"] if row else "",
            "last_sync": row["last_sync"] if row else "",
            "last_result": result,
            "last_error": row["last_error"] if row else "",
            "log": [dict(item) for item in log],
        }

    # ---- background polling ----
    def poll_once(self):
        """Run one automatic sync when it is due. Returns True if a sync ran."""
        if (self.data_dir() / ".maintenance-readonly").exists():
            return False
        settings, password = self.load_settings(), self.read_secret()
        if not settings["enabled"] or not self.configured(settings, password):
            return False
        with self.get_db() as c:
            row = c.execute("SELECT last_attempt,last_result,last_error FROM mail_status WHERE id=1").fetchone()
        due = 0.0
        if row is not None:
            backlog = False
            try:
                backlog = bool(json.loads(row["last_result"] or "{}").get("more")) and not row["last_error"]
            except ValueError:
                pass
            if not backlog:
                due = row["last_attempt"] + settings["interval_minutes"] * 60
        if time.time() < due:
            return False
        if not self._lock.acquire(blocking=False):
            return False
        try:
            self._sync_locked("auto")
        except MailError:
            pass
        finally:
            self._lock.release()
        return True

    def _run(self):
        while not self._stop.wait(self.tick_seconds):
            try:
                self.poll_once()
            except Exception as exc:
                # A broken mailbox or a locked database must not stop the poller or the service.
                try:
                    with self.get_db() as c:
                        c.execute("""INSERT INTO mail_status(id,last_error) VALUES (1,?)
                                     ON CONFLICT(id) DO UPDATE SET last_error=excluded.last_error""",
                                  (describe_error(exc),))
                except Exception:
                    pass

    def start(self):
        if self._thread is not None and self._thread.is_alive():
            return
        self._stop.clear()
        self._thread = threading.Thread(target=self._run, name="mail-intake", daemon=True)
        self._thread.start()

    def stop(self):
        self._stop.set()
        if self._thread is not None:
            self._thread.join(timeout=TIMEOUT + 5)
            self._thread = None


def register_routes(app, auth, mail, visible_docs=None):
    """``visible_docs(member, ids)`` returns the document ids the member may see in the log."""
    def fail(exc):
        if isinstance(exc, MailBusy):
            status = 409
        elif isinstance(exc, MailNotConfigured):
            status = 400
        else:
            status = 502
        return HTTPException(status, exc.message)

    @app.get("/api/mail/settings")
    def mail_settings(_admin: dict = Depends(auth.require_admin)):
        return mail.public_settings()

    @app.put("/api/mail/settings")
    def save_mail_settings(body: MailSettingsBody, _admin: dict = Depends(auth.require_admin)):
        return mail.save_settings(body)

    @app.post("/api/mail/test")
    def test_mail(body: MailSettingsBody | None = Body(default=None), _admin: dict = Depends(auth.require_admin)):
        try:
            return mail.test(body)
        except MailError as exc:
            raise fail(exc) from None

    @app.post("/api/mail/sync")
    def sync_mail(_member: dict = Depends(auth.require_member)):
        try:
            return mail.sync("manual")
        except MailError as exc:
            raise fail(exc) from None

    @app.get("/api/mail/status")
    def mail_status(member: dict = Depends(auth.require_member)):
        body = mail.status()
        if visible_docs is not None:
            ids = {item["doc"] for item in body["log"] if item["doc"] is not None}
            shown = visible_docs(member, ids) if ids else set()
            body["log"] = [item for item in body["log"] if item["doc"] is None or item["doc"] in shown]
        return body
