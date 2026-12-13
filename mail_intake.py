"""Pull invoice attachments from shared IMAP mailboxes into the ledger inbox."""
import base64
import email
import imaplib
import io
import json
import logging
import os
import re
import secrets
import socket
import ssl
import threading
import time
import zipfile
import zlib
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from datetime import datetime, timedelta
from email import policy
from email.header import decode_header, make_header
from pathlib import PurePosixPath

from fastapi import Body, Depends, HTTPException, Path, Query, Request
from PIL import Image
from pydantic import BaseModel

import mail_links
from processing import sniff_document

logger = logging.getLogger(__name__)
NOT_CONFIGURED = "No mailbox has been configured by the administrator."
ORIGIN = "邮箱收票"
ACCOUNT_CHANGE_NOTICE = "Re-enter the app password after changing the server or mailbox."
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
    name: str | None = None
    host: str = ""
    port: int = DEFAULT_PORT
    username: str = ""
    password: str | None = None
    folder: str = DEFAULT_FOLDER
    enabled: bool = False
    interval_minutes: int = DEFAULT_INTERVAL
    lookback_days: int = DEFAULT_LOOKBACK
    link_hosts: str | None = None
    link_senders: str | None = None


def now():
    return datetime.now().astimezone().isoformat(timespec="seconds")


def ensure_schema(c):
    # SQLite cannot drop the single-row CHECK constraint in place.
    columns = {row[1] for row in c.execute('PRAGMA table_info(mail_settings)')}
    legacy = columns and 'secret_id' not in columns
    if legacy:
        c.execute('SAVEPOINT mailbox_upgrade')
        c.execute('ALTER TABLE mail_settings RENAME TO mail_settings_old')
        c.execute('ALTER TABLE mail_status RENAME TO mail_status_old')
    c.execute("""CREATE TABLE IF NOT EXISTS mail_settings (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL DEFAULT '',
        secret_id TEXT NOT NULL DEFAULT '',
        host TEXT NOT NULL DEFAULT '',
        port INTEGER NOT NULL DEFAULT 993,
        username TEXT NOT NULL DEFAULT '',
        folder TEXT NOT NULL DEFAULT 'INBOX',
        enabled INTEGER NOT NULL DEFAULT 0,
        interval_minutes INTEGER NOT NULL DEFAULT 10,
        lookback_days INTEGER NOT NULL DEFAULT 30,
        updated TEXT NOT NULL DEFAULT '')""")
    for column in ('link_hosts', 'link_senders'):
        if legacy or column not in columns:
            c.execute(f"ALTER TABLE mail_settings ADD COLUMN {column} TEXT NOT NULL DEFAULT ''")
    c.execute("""CREATE TABLE IF NOT EXISTS mail_cursor (
        account TEXT NOT NULL,
        folder TEXT NOT NULL,
        uidvalidity INTEGER NOT NULL,
        last_uid INTEGER NOT NULL,
        PRIMARY KEY (account, folder))""")
    c.execute("""CREATE TABLE IF NOT EXISTS mail_status (
        id INTEGER PRIMARY KEY,
        last_attempt REAL NOT NULL DEFAULT 0,
        last_attempt_at TEXT NOT NULL DEFAULT '',
        last_sync TEXT NOT NULL DEFAULT '',
        last_result TEXT NOT NULL DEFAULT '',
        last_error TEXT NOT NULL DEFAULT '',
        source TEXT NOT NULL DEFAULT '')""")
    if legacy:
        c.execute("""INSERT INTO mail_settings(id,host,port,username,folder,enabled,interval_minutes,lookback_days,updated)
                     SELECT id,host,port,username,folder,enabled,interval_minutes,lookback_days,updated
                     FROM mail_settings_old""")
        c.execute("""INSERT INTO mail_status SELECT id,last_attempt,last_attempt_at,last_sync,last_result,last_error,source
                     FROM mail_status_old""")
        c.execute('DROP TABLE mail_settings_old')
        c.execute('DROP TABLE mail_status_old')
    c.execute("""CREATE TABLE IF NOT EXISTS mail_sources (
        log_id INTEGER PRIMARY KEY, account_id INTEGER NOT NULL, mailbox TEXT NOT NULL)""")
    c.execute('CREATE INDEX IF NOT EXISTS mail_source_account ON mail_sources(account_id,log_id)')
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
    # Snapshot the legacy address before the first account can be edited or removed.
    c.execute("""INSERT OR IGNORE INTO mail_sources(log_id,account_id,mailbox)
                 SELECT l.id,m.id,m.username FROM mail_log l JOIN mail_settings m ON m.id=1""")
    if legacy:
        c.execute('RELEASE mailbox_upgrade')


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
    if folder.upper() == DEFAULT_FOLDER:
        folder = DEFAULT_FOLDER
    if len(folder) > 200 or any(ord(char) < 0x20 or ord(char) == 0x7F for char in folder):
        raise HTTPException(400, "邮箱文件夹名称不正确，默认是 INBOX")
    if not MIN_INTERVAL <= body.interval_minutes <= MAX_INTERVAL:
        raise HTTPException(400, f"自动收取间隔应在 {MIN_INTERVAL} 到 {MAX_INTERVAL} 分钟之间")
    if not 1 <= body.lookback_days <= MAX_LOOKBACK:
        raise HTTPException(400, f"首次收取范围应在 1 到 {MAX_LOOKBACK} 天之间")
    try:
        link_hosts = mail_links.normalize(body.link_hosts or '')
        link_senders = mail_links.normalize(body.link_senders or '', senders=True)
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from None
    password = (body.password or "").strip()
    if password and (len(password) > 256 or not password.isascii() or not password.isprintable()):
        raise HTTPException(400, "授权码只能包含英文字母、数字和符号")
    if body.enabled and not (password or has_password):
        raise HTTPException(400, "请填写授权码后再开启自动收取")
    return {
        "host": host, "port": body.port, "username": username, "folder": folder,
        "enabled": bool(body.enabled), "interval_minutes": body.interval_minutes,
        "lookback_days": body.lookback_days, "link_hosts": link_hosts, "link_senders": link_senders,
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
        # Backup restore holds _lock exclusively. Independent mailbox runs share it.
        self._lock = threading.Lock()
        self._guard = threading.RLock()
        self._running = set()
        self._stop = threading.Event()
        self._thread = None

    # ---- settings ----
    def _rows(self):
        with self.get_db() as c:
            return [dict(row) for row in c.execute('SELECT * FROM mail_settings ORDER BY id')]

    def _account(self, account_id):
        # Older clients address the first mailbox without an ID. Zero means an unsaved draft.
        if account_id != 0:
            with self.get_db() as c:
                if account_id is None:
                    row = c.execute('SELECT * FROM mail_settings ORDER BY id LIMIT 1').fetchone()
                else:
                    row = c.execute('SELECT * FROM mail_settings WHERE id=?', (account_id,)).fetchone()
            if row:
                return dict(row)
        if account_id:
            raise HTTPException(404, 'Mailbox not found.')
        return dict(id=0, name='', host='', port=DEFAULT_PORT, username='', folder=DEFAULT_FOLDER,
                    link_hosts='', link_senders='',
                    enabled=False, interval_minutes=DEFAULT_INTERVAL, lookback_days=DEFAULT_LOOKBACK, secret_id='')

    def _secret_path(self, row):
        key = row['secret_id']
        if key and not re.fullmatch('[0-9a-f]{32}', key):
            raise ValueError('Invalid mailbox credential reference')
        return self.data_dir() / (f'mail-intake-{key}.secret' if key else SECRET_FILE)

    def read_secret(self, row):
        if not row['id']:
            return ''
        path = self._secret_path(row)
        try:
            if path.is_symlink():
                return ''
            return path.read_text('utf-8')
        except (OSError, UnicodeError):
            return ''

    def write_secret(self, row, value):
        temporary = self.data_dir() / f'.{SECRET_FILE}.{secrets.token_hex(6)}'
        descriptor = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        try:
            with os.fdopen(descriptor, 'w', encoding='utf-8') as stream:
                stream.write(value)
            os.chmod(temporary, 0o600)
            os.replace(temporary, self._secret_path(row))
        finally:
            temporary.unlink(missing_ok=True)

    def _public(self, row):
        return {**{k: row[k] for k in ('id', 'name', 'host', 'port', 'username', 'folder',
                                      'interval_minutes', 'lookback_days', 'link_hosts', 'link_senders')},
                'enabled': bool(row['enabled']), 'has_password': bool(self.read_secret(row))}

    def public_settings(self):
        with self._guard:
            return self._public(self._account(None))

    def accounts(self):
        with self._guard:
            return [self._public(row) for row in self._rows()]

    @staticmethod
    def _identity(settings):
        return settings['host'], settings['port'], settings['username'].lower()

    def save_settings(self, body, account_id=None):
        with self._guard:
            row = self._account(account_id)
            if row['id'] in self._running:
                raise HTTPException(409, MailBusy().message)
            stored = self.read_secret(row)
            settings, password = clean_settings(body, bool(stored))
            changed = self._identity(settings) != self._identity(row)
            if not password and stored and changed:
                raise HTTPException(400, ACCOUNT_CHANGE_NOTICE)
            # Clients predating link recovery omit both fields when pausing a mailbox.
            if not changed:
                for key in ('link_hosts', 'link_senders'):
                    if getattr(body, key) is None:
                        settings[key] = row[key]
            settings['name'] = body.name.strip() if body.name is not None else row['name']
            if len(settings['name']) > 80 or not (settings['name'] or ' ').isprintable():
                raise HTTPException(400, 'Use up to 80 printable characters for the mailbox name.')
            settings['id'] = row['id'] or None
            settings['updated'] = now()
            settings['secret_id'] = row['secret_id']
            if not row['id'] or changed:
                settings['secret_id'] = secrets.token_hex(16)
            with self.get_db() as c:
                c.execute('BEGIN IMMEDIATE')
                if c.execute('''SELECT 1 FROM mail_settings WHERE host=:host AND port=:port
                                AND username=:username COLLATE NOCASE
                                AND (folder=:folder OR (:folder='INBOX' AND upper(folder)='INBOX'))
                                AND id IS NOT :id''', settings).fetchone():
                    raise HTTPException(409, 'This mailbox and folder are already configured.')
                cursor = c.execute('''INSERT INTO mail_settings
                    (id,name,host,port,username,folder,enabled,interval_minutes,lookback_days,updated,secret_id,
                     link_hosts,link_senders)
                    VALUES (:id,:name,:host,:port,:username,:folder,:enabled,:interval_minutes,:lookback_days,:updated,
                            :secret_id,:link_hosts,:link_senders)
                    ON CONFLICT(id) DO UPDATE SET name=:name,host=:host,port=:port,username=:username,folder=:folder,
                        enabled=:enabled,interval_minutes=:interval_minutes,lookback_days=:lookback_days,
                        link_hosts=:link_hosts,link_senders=:link_senders,updated=:updated,secret_id=:secret_id''', settings)
                if not row['id']:
                    settings['id'] = cursor.lastrowid
                    if settings['id'] == 1 and password:
                        # Keep the original credential location for the first mailbox.
                        settings['secret_id'] = ''
                        c.execute("UPDATE mail_settings SET secret_id='' WHERE id=1")
                if changed or settings['folder'] != row['folder']:
                    c.execute('DELETE FROM mail_status WHERE id=?', (settings['id'],))
                if password:
                    self.write_secret(settings, password)
            if row['id'] and changed:
                self._secret_path(row).unlink(missing_ok=True)
            return self._public(settings)

    def remove(self, account_id):
        with self._guard:
            row = self._account(account_id)
            if account_id in self._running:
                raise HTTPException(409, MailBusy().message)
            with self.get_db() as c:
                c.execute('DELETE FROM mail_status WHERE id=?', (account_id,))
                c.execute('DELETE FROM mail_settings WHERE id=?', (account_id,))
                self._secret_path(row).unlink(missing_ok=True)
            return {'ok': True}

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

    def test(self, body=None, account_id=None):
        with self._guard:
            row = self._account(account_id)
            settings, password = row, self.read_secret(row)
            if body is not None:
                settings, supplied = clean_settings(body, bool(password))
                if not supplied and password and self._identity(row) != self._identity(settings):
                    raise HTTPException(400, ACCOUNT_CHANGE_NOTICE)
                password = supplied or password
        if not password:
            raise MailNotConfigured("请先填写服务器地址、邮箱账号和授权码")
        try:
            with self._session(settings, password) as (_conn, count):
                return {"ok": True, "messages": count, "folder": settings["folder"]}
        except Exception as exc:
            raise MailError(describe_error(exc, password)) from exc

    # ---- sync ----
    @staticmethod
    def _empty_counts():
        return dict(messages=0, imported=0, duplicate=0, skipped=0, failed=0, more=False)

    def store_attachment(self, meta, name, kind, data):
        return self.store(name, kind, data)

    def account_access(self, member):
        """Map visible account IDs to log predicates, or None for unrestricted access."""
        return None

    def sync(self, source='manual', account_id=None, member=None):
        with self._guard:
            settings = self._account(account_id)
            account_id = settings['id']
            access = self.account_access(member) if member else None
            if access is not None and account_id not in access:
                raise HTTPException(403, 'Mailbox access denied.')
            password = self.read_secret(settings)
            if source == 'auto' and not self._due(settings, password):
                return None
            if not password:
                raise MailNotConfigured(NOT_CONFIGURED)
            if account_id in self._running or (not self._running and not self._lock.acquire(False)):
                raise MailBusy()
            self._running.add(account_id)
        try:
            return self._sync_locked(source, settings, password)
        finally:
            with self._guard:
                self._running.remove(account_id)
                if not self._running:
                    self._lock.release()

    def _sync_locked(self, source, settings, password):
        account_id = settings['id']
        with self.get_db() as c:
            c.execute('''INSERT INTO mail_status(id,last_attempt,last_attempt_at,source) VALUES (?,?,?,?)
                         ON CONFLICT(id) DO UPDATE SET last_attempt=excluded.last_attempt,
                           last_attempt_at=excluded.last_attempt_at, source=excluded.source''',
                      (account_id, time.time(), now(), source))
        counts = self._empty_counts()
        error = ''
        try:
            with self._session(settings, password) as (conn, _count):
                self._pull(conn, settings, counts)
        except Exception as exc:
            error = describe_error(exc, password)
        with self.get_db() as c:
            c.execute('''UPDATE mail_status SET last_error=?, last_result=?,
                         last_sync=COALESCE(?,last_sync) WHERE id=?''',
                      (error, json.dumps(counts), None if error else now(), account_id))
            c.execute('DELETE FROM mail_log WHERE id <= (SELECT MAX(id) FROM mail_log) - ?', (LOG_KEEP,))
            c.execute('DELETE FROM mail_sources WHERE log_id < (SELECT MIN(id) FROM mail_log)')
        return {**counts, 'error': error}

    def _batch(self, ids, source, member=None):
        def run(account_id):
            try:
                if self._stop.is_set():
                    return None
                result = self.sync(source, account_id, member)
                if result is None:
                    return None
            except (MailError, HTTPException) as exc:
                if source == 'auto':
                    return None
                result = {**self._empty_counts(), 'error': exc.detail if isinstance(exc, HTTPException) else exc.message}
            except Exception as exc:
                result = {**self._empty_counts(), 'error': describe_error(exc)}
            return {'id': account_id, **result}

        if not ids:
            return []
        with ThreadPoolExecutor(max_workers=min(4, len(ids)), thread_name_prefix='mailbox') as pool:
            return [result for result in pool.map(run, ids) if result is not None]

    def sync_all(self, member=None):
        access = self.account_access(member) if member else None
        rows = self._rows()
        ids = [row['id'] for row in rows if access is None or row['id'] in access]
        if rows and not ids:
            raise HTTPException(403, 'Mailbox access denied.')
        if not ids:
            raise MailNotConfigured(NOT_CONFIGURED)
        results = self._batch(ids, 'manual', member)
        totals = self._empty_counts()
        for result in results:
            for key in totals:
                if key == 'more':
                    totals[key] |= result[key]
                else:
                    totals[key] += result[key]
        return {**totals, 'results': results, 'failed_accounts': sum(bool(r['error']) for r in results)}

    def _cursor(self, account, folder):
        with self.get_db() as c:
            # Old clients stored the original casing of the special IMAP inbox.
            if folder.upper() == DEFAULT_FOLDER:
                return c.execute("""SELECT uidvalidity,last_uid FROM mail_cursor
                                    WHERE account=? AND upper(folder)='INBOX'
                                    ORDER BY uidvalidity DESC,last_uid DESC LIMIT 1""", (account,)).fetchone()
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
        source = {'account_id': settings['id'], 'mailbox': settings['username']}
        budget = MAX_RUN_BYTES
        downloads = mail_links.Downloads(settings['link_hosts'], self.limit) if settings['link_hosts'] else None
        if downloads:
            source['redact_links'] = True
        for uid in uids:
            if self._stop.is_set() or (downloads and downloads.exhausted):
                counts["more"] = True
                break
            size = sizes.get(uid, 0)
            if size > MAX_MESSAGE_BYTES:
                meta = {**self._headers(conn, uid), **source}
                self._log(meta, "", "skipped", counts, f"邮件超过 {MAX_MESSAGE_BYTES // 1024 // 1024} MB，未下载")
            else:
                meta, carries = self._peek(conn, uid, links=bool(downloads))
                meta.update(source)
                if not carries:
                    self._log(meta, "", "skipped", counts, NO_ATTACHMENT)
                elif size > budget and counts["messages"]:
                    counts["more"] = True
                    break
                else:
                    raw = self._fetch(conn, uid)
                    if raw is not None:
                        budget -= len(raw)
                        self._handle_message(meta, raw, counts, downloads, settings['link_senders'])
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

    def _peek(self, conn, uid, *, links=False):
        """Only fetch body-only messages for mailboxes that opted in."""
        raw = self._literal(conn, uid, "(BODY.PEEK[HEADER.FIELDS (FROM SUBJECT DATE MESSAGE-ID CONTENT-TYPE)])") or b""
        try:
            msg = email.message_from_bytes(raw, policy=policy.default)
            content_type = msg.get_content_type()
            body = links and (content_type in ('text/plain', 'text/html') or content_type.startswith('multipart/'))
            return message_meta(msg, uid), body or may_carry_attachment(content_type)
        except Exception:
            return {"uid": uid, "message_id": "", "sender": "", "subject": "", "sent": ""}, True

    def _log(self, meta, filename, result, counts, reason="", doc=None):
        counts[result] += 1
        if meta.get('redact_links'):
            meta = {**meta, **{key: mail_links.LINK.sub('[link]', meta[key])
                              for key in ('subject', 'sender', 'sent', 'message_id')}}
            filename = mail_links.LINK.sub('[link]', filename)
            reason = mail_links.LINK.sub('[link]', reason)
        with self.get_db() as c:
            entry = c.execute("""INSERT INTO mail_log(created,uid,message_id,sender,subject,sent,filename,result,reason,doc)
                         VALUES (?,?,?,?,?,?,?,?,?,?)""",
                      (now(), meta["uid"], meta["message_id"], meta["sender"], meta["subject"], meta["sent"],
                       filename[:255], result, reason, doc))

            c.execute('INSERT INTO mail_sources(log_id,account_id,mailbox) VALUES (?,?,?)',
                      (entry.lastrowid, meta['account_id'], meta['mailbox']))

    def _handle_message(self, meta, raw, counts, downloads=None, link_senders=""):
        if len(raw) > MAX_MESSAGE_BYTES:
            self._log(meta, "", "skipped",
                      counts, f"邮件超过 {MAX_MESSAGE_BYTES // 1024 // 1024} MB，未下载")
            return
        try:
            msg = email.message_from_bytes(raw, policy=policy.default)
            meta.update(message_meta(msg, meta["uid"]))
            parts = list(msg.walk())
        except Exception:
            self._log(meta, "", "failed",
                      counts, "邮件格式无法解析")
            return
        accepted = counts['imported'] + counts['duplicate']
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
        if downloads and accepted == counts['imported'] + counts['duplicate']:
            if not mail_links.sender_allowed(msg, link_senders):
                self._log(meta, 'invoice-link', 'skipped', counts, mail_links.SENDER)
                return
            for index, (data, error) in enumerate(downloads.recover(msg), 1):
                seen = True
                name = f"invoice-link-{meta['uid']}-{index}"
                if error:
                    result = 'skipped' if error == mail_links.BLOCKED else 'failed'
                    self._log(meta, name, result, counts, error)
                    continue
                # Neither the signed URL nor remote response headers are safe filenames.
                suffix = EXTENSIONS.get(sniff_document(data), '.zip' if data.startswith(b'PK\x03\x04') else '')
                self._consider(meta, name + suffix, data, False, counts)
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
            result = self.store_attachment(meta, name, kind, data)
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
    def overview(self, scope=None):
        return self.status(include_logs=False)

    def member_status(self, member):
        return self.status()

    def status(self, *, include_logs=True, access=None):
        with self._guard, self.get_db() as c:
            settings = self.accounts()
            running = self._running.copy()
            if access is not None:
                settings = [row for row in settings if row['id'] in access]
                running.intersection_update(access)
            states = {r['id']: r for r in c.execute('SELECT * FROM mail_status')}
            logs = []
            by_id = {}
            if include_logs:
                # A busy mailbox must not push other accounts out of their individual histories.
                query = """WITH recent AS (
                               SELECT l.id, COALESCE(s.account_id,1) AS account_id, s.mailbox,
                                      ROW_NUMBER() OVER (PARTITION BY COALESCE(s.account_id,1)
                                                         ORDER BY l.id DESC) AS position
                               FROM mail_log l LEFT JOIN mail_sources s ON s.log_id=l.id)
                           SELECT l.*, r.account_id, COALESCE(r.mailbox,m.username,'') AS mailbox,
                                  CASE WHEN d.status='linked' AND d.detail LIKE 'linked:%'
                                       THEN CAST(substr(d.detail,8) AS INTEGER) ELSE l.doc END AS target
                           FROM recent r JOIN mail_log l ON l.id=r.id
                           LEFT JOIN mail_settings m ON m.id=r.account_id
                           LEFT JOIN docs d ON d.id=l.doc
                           WHERE r.position<=? ORDER BY l.id DESC"""
                for record in c.execute(query, (STATUS_LOG,)):
                    item = dict(record)
                    item['doc'] = item.pop('target')
                    if access is not None and (item['account_id'] not in access or not access[item['account_id']](item)):
                        continue
                    by_id.setdefault(item['account_id'], []).append(item)
                    if len(logs) < STATUS_LOG:
                        logs.append(item)
        accounts = []
        for account in settings:
            account_id = account['id']
            state = states.get(account_id)
            try:
                result = json.loads(state['last_result']) if state and state['last_result'] else None
            except ValueError:
                result = None
            accounts.append({
                'id': account_id, 'name': account['name'], 'configured': account['has_password'],
                'enabled': account['enabled'], 'address': account['username'], 'folder': account['folder'],
                'interval_minutes': account['interval_minutes'], 'running': account_id in running,
                'last_attempt': state['last_attempt_at'] if state else '', 'last_sync': state['last_sync'] if state else '',
                'last_result': result, 'last_error': state['last_error'] if state else '',
                'log': by_id.get(account_id, []),
            })
        first = accounts[0] if accounts else {}
        latest = max(accounts, key=lambda a: a['last_attempt'], default={})
        return {
            'accounts': accounts, 'log': logs, 'running': bool(running),
            'configured': any(a['configured'] for a in accounts), 'enabled': any(a['enabled'] for a in accounts),
            'address': first.get('address', ''), 'folder': first.get('folder', DEFAULT_FOLDER),
            'interval_minutes': first.get('interval_minutes', DEFAULT_INTERVAL),
            'last_attempt': latest.get('last_attempt', ''), 'last_result': latest.get('last_result'),
            'last_sync': max((a['last_sync'] for a in accounts), default=''),
            'last_error': next((a['last_error'] for a in accounts if a['last_error']), ''),
        }

    # ---- background polling ----
    def _due(self, settings, password):
        if not settings['enabled'] or not password or (self.data_dir() / '.maintenance-readonly').exists():
            return False
        with self.get_db() as c:
            row = c.execute('SELECT last_attempt,last_result,last_error FROM mail_status WHERE id=?',
                            (settings['id'],)).fetchone()
        if not row:
            return True
        try:
            if not row['last_error'] and json.loads(row['last_result'] or '{}').get('more'):
                return True
        except ValueError:
            pass
        return time.time() >= row['last_attempt'] + settings['interval_minutes'] * 60

    def poll_once(self):
        ids = [row['id'] for row in self._rows() if row['enabled']]
        return bool(self._batch(ids, 'auto'))

    def _run(self):
        while not self._stop.wait(self.tick_seconds):
            try:
                self.poll_once()
            except Exception:
                # A temporary database failure must not terminate background polling.
                logger.exception('Mailbox polling failed')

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


def register_routes(app, auth, mail, visible_docs, service_text):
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

    @app.get('/api/mail/accounts')
    def accounts(_admin: dict = Depends(auth.require_admin)):
        return {'accounts': mail.accounts()}

    @app.post('/api/mail/accounts')
    def add_account(body: MailSettingsBody, _admin: dict = Depends(auth.require_admin)):
        return mail.save_settings(body, 0)

    @app.put('/api/mail/accounts/{account_id}')
    def update_account(body: MailSettingsBody, account_id: int = Path(gt=0), _admin: dict = Depends(auth.require_admin)):
        return mail.save_settings(body, account_id)

    @app.delete('/api/mail/accounts/{account_id}')
    def delete_account(account_id: int = Path(gt=0), _admin: dict = Depends(auth.require_admin)):
        return mail.remove(account_id)

    @app.post('/api/mail/test')
    def test_mail(body: MailSettingsBody | None = Body(default=None), account_id: int | None = Query(None, ge=0),
                  _admin: dict = Depends(auth.require_admin)):
        try:
            return mail.test(body, account_id)
        except MailError as exc:
            raise fail(exc) from None

    @app.post('/api/mail/sync')
    def sync_mail(account_id: int | None = Query(None, gt=0), _member: dict = Depends(auth.require_member)):
        try:
            result = mail.sync('manual', account_id, _member)
            if error := result.pop('error'):
                raise MailError(error)
            return result
        except MailError as exc:
            raise fail(exc) from None

    @app.post('/api/mail/sync-all')
    def sync_all(request: Request, _member: dict = Depends(auth.require_member)):
        try:
            body = mail.sync_all(_member)
            for result in body['results']:
                result['error'] = service_text(request, result['error'])
            return body
        except MailError as exc:
            raise fail(exc) from None

    @app.get('/api/mail/status')
    def mail_status(request: Request, member: dict = Depends(auth.require_member)):
        body = mail.member_status(member)
        sections = [body, *body['accounts']]
        ids = {item['doc'] for section in sections for item in section['log'] if item['doc'] is not None}
        shown = visible_docs(member, ids) if ids else set()
        for section in sections:
            section['last_error'] = service_text(request, section['last_error'])
            section['log'] = [item for item in section['log'] if item['doc'] is None or item['doc'] in shown]
            for item in section['log']:
                item['reason'] = service_text(request, item['reason'])
        return body
