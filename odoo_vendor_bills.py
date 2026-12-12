"""Draft vendor bills on self-hosted Odoo 18 Community.

Billdesk sends an approved CNY ledger row to ``account.move`` (``in_invoice``)
through ``/xmlrpc/2/common`` and ``/xmlrpc/2/object``. The move stays a draft:
this module never calls ``action_post``, ``write``, or ``unlink``, and it never
creates or edits companies, partners, taxes, accounts, or journals.

Server environment (values stay in this process):

- ``BILLDESK_ODOO_URL`` — site root. HTTPS is required except for a loopback host.
- ``BILLDESK_ODOO_DB`` — database name.
- ``BILLDESK_ODOO_LOGIN`` / ``BILLDESK_ODOO_API_KEY`` — XML-RPC user and key.
- ``BILLDESK_ODOO_COMPANY`` — exact active ``res.company`` name. Its currency must be CNY.
- ``BILLDESK_ODOO_EXPENSE_ACCOUNT`` — exact expense account code for the invoice line.
- ``BILLDESK_ODOO_PURCHASE_TAX`` — optional exact purchase-tax name.
- ``BILLDESK_ODOO_PURCHASE_JOURNAL`` — optional purchase-journal code.
- ``BILLDESK_ODOO_TIMEOUT_SECONDS`` — per-call timeout, 3 to 30. Default 15.

Odoo 18 cannot return ``account.tax.compute_all`` over XML-RPC: passing ids
raises ``'int' object has no attribute '_origin'``, and omitting the relational
arguments still fails because the result contains ``account.tax`` recordsets.
This module never calls ``compute_all``. A standard single percentage purchase
tax with the price tax-excluded is checked locally with currency half-up
rounding. One hundred net at 6% is six tax and 106 gross, then the created
draft is read back and must show those totals. Price-included, grouped,
compound, split, and other complex taxes are rejected. A blank tax is unknown:
the accountant enters ``0.00`` or a known tax before transfer. The line uses
the configured expense account (``expense``, ``expense_direct_cost``, or
``expense_depreciation``).

Idempotency is the approved document id plus the target (canonical URL, database,
company name). ``invoice_origin`` stores ``billdesk:<source>:<doc>:<target>``.
A lost create response is reconciled by that marker and by the stored Odoo id.
An existing draft is never overwritten.
"""

from __future__ import annotations

import hashlib
import ipaddress
import json
import math
import re
import secrets
import socket
import sqlite3
import time
import xmlrpc.client
from contextlib import contextmanager
from datetime import date, datetime, timedelta
from decimal import Decimal, InvalidOperation, ROUND_HALF_UP
from pathlib import Path
from typing import Mapping
from urllib.parse import urlsplit, urlunsplit

import http.client

CALL_BUDGET = 24
EXPENSE_TYPES = {"expense", "expense_depreciation", "expense_direct_cost"}
RETRY_STATES = {"failed", "claimed", "uncertain", "pending", "unverified", "none"}
CONFIRMED_STATES = {"created", "diverged", "posted", "cancelled", "missing", "blocked"}
MONEY = re.compile(r"\d{1,12}(?:\.\d{1,2})?")
READ_CALLS = {
    ("res.company", "search_read"),
    ("res.currency", "search_read"),
    ("res.partner", "search_read"),
    ("account.tax", "search_read"),
    ("account.tax", "fields_get"),
    ("account.tax.repartition.line", "search_read"),
    ("account.account", "search_read"),
    ("account.account", "fields_get"),
    ("account.journal", "search_read"),
    ("account.move", "search_read"),
    ("account.move", "read"),
    ("account.move.line", "read"),
}
WRITE_CALLS = {("account.move", "create")}


class OdooRpcError(Exception):
    def __init__(self, detail: str, *, uncertain: bool = False):
        super().__init__(detail)
        self.detail = detail
        self.uncertain = uncertain


class ConfigError(Exception):
    def __init__(self, detail: str):
        super().__init__(detail)
        self.detail = detail


class OdooWorkError(Exception):
    def __init__(self, detail: str, *, state: str = "failed", retry: bool = True, remote_id=None):
        super().__init__(detail)
        self.detail = detail
        self.state = state
        self.retry = retry
        self.remote_id = remote_id


def ensure_allowed(model: str, method: str) -> None:
    """Reject every XML-RPC call except reads and draft vendor-bill create."""
    if (model, method) not in READ_CALLS and (model, method) not in WRITE_CALLS:
        raise OdooRpcError("拒绝调用未允许的 Odoo 操作。", uncertain=False)


def xmlrpc_endpoints(base: str) -> tuple[str, str]:
    root = base.rstrip("/")
    return f"{root}/xmlrpc/2/common", f"{root}/xmlrpc/2/object"


def _host_is_loopback(host: str) -> bool:
    if host == "localhost":
        return True
    try:
        return ipaddress.ip_address(host).is_loopback
    except ValueError:
        return False


def canonical_base(url: str) -> str:
    raw = url.strip()
    if not raw or any(ch.isspace() for ch in raw):
        raise ConfigError("Odoo 地址无效。")
    parts = urlsplit(raw)
    host = (parts.hostname or "").lower()
    if parts.scheme not in ("https", "http") or not host:
        raise ConfigError("Odoo 地址无效。")
    if parts.username is not None or parts.password is not None:
        raise ConfigError("Odoo 地址不能包含账号或密钥。")
    if parts.query or parts.fragment:
        raise ConfigError("Odoo 地址不能包含查询参数。")
    if "xmlrpc" in parts.path.lower():
        raise ConfigError("Odoo 地址应填写站点根路径，不要包含 xmlrpc。")
    if parts.scheme != "https" and not _host_is_loopback(host):
        raise ConfigError("非本机 Odoo 地址必须使用 HTTPS。")
    netloc = f"[{host}]" if ":" in host else host
    default_port = 443 if parts.scheme == "https" else 80
    try:
        port = parts.port
    except ValueError as exc:
        raise ConfigError("Odoo 地址无效。") from exc
    if port and port != default_port:
        netloc = f"{netloc}:{port}"
    path = parts.path.rstrip("/")
    return urlunsplit((parts.scheme, netloc, path, "", ""))


def _optional(environ: Mapping[str, str], name: str) -> str:
    return (environ.get(name) or "").strip()


def load_config(environ: Mapping[str, str]):
    required = (
        "BILLDESK_ODOO_URL",
        "BILLDESK_ODOO_DB",
        "BILLDESK_ODOO_LOGIN",
        "BILLDESK_ODOO_API_KEY",
        "BILLDESK_ODOO_COMPANY",
        "BILLDESK_ODOO_EXPENSE_ACCOUNT",
    )
    if any(not _optional(environ, name) for name in required):
        raise ConfigError("服务器未配置 Odoo 连接。")
    url = canonical_base(_optional(environ, "BILLDESK_ODOO_URL"))
    raw_timeout = _optional(environ, "BILLDESK_ODOO_TIMEOUT_SECONDS")
    if not raw_timeout:
        timeout = 15.0
    else:
        try:
            timeout = float(raw_timeout)
        except ValueError as exc:
            raise ConfigError("Odoo 超时配置无效。") from exc
        if timeout < 3 or timeout > 30:
            raise ConfigError("Odoo 超时需在 3 到 30 秒之间。")
    overall = min(60.0, timeout * 4)
    return OdooConfig(
        url=url,
        database=_optional(environ, "BILLDESK_ODOO_DB"),
        login=_optional(environ, "BILLDESK_ODOO_LOGIN"),
        api_key=_optional(environ, "BILLDESK_ODOO_API_KEY"),
        company=_optional(environ, "BILLDESK_ODOO_COMPANY"),
        expense_account=_optional(environ, "BILLDESK_ODOO_EXPENSE_ACCOUNT"),
        purchase_tax=_optional(environ, "BILLDESK_ODOO_PURCHASE_TAX"),
        purchase_journal=_optional(environ, "BILLDESK_ODOO_PURCHASE_JOURNAL"),
        timeout=timeout,
        overall=overall,
        lease_seconds=int(overall + timeout + 30),
    )


class OdooConfig:
    def __init__(self, **kwargs):
        self.__dict__.update(kwargs)

    @property
    def secrets(self) -> list[str]:
        return [self.api_key, self.login, self.database]

    @property
    def target_key(self) -> str:
        material = f"{self.url}\n{self.database}\n{self.company}"
        return hashlib.sha256(material.encode()).hexdigest()


def redact(text: str, secrets: list[str]) -> str:
    cleaned = text or ""
    for secret in secrets:
        if secret and len(secret) >= 4:
            cleaned = cleaned.replace(secret, "…")
    cleaned = re.sub(r"\s+", " ", cleaned).strip()
    return cleaned[:180]


def _concise_rpc_text(text: str, secrets: list[str]) -> str:
    """Keep a short fault reason. Drop remote tracebacks, paths, and secrets."""
    raw = text or ""
    if "\\n" in raw and "\n" not in raw:
        raw = raw.replace("\\n", "\n").replace("\\t", " ")
    chosen = ""
    for line in raw.splitlines() or [raw]:
        stripped = line.strip()
        if not stripped:
            continue
        if stripped.startswith(("Traceback", "File ", 'File "', "During handling", "The above exception", "^")):
            continue
        if "/odoo/" in stripped or "site-packages" in stripped:
            continue
        chosen = stripped
    if ": " in chosen:
        head, tail = chosen.split(": ", 1)
        if re.fullmatch(r"[A-Za-z_][\w.]*", head):
            chosen = tail.strip()
    cleaned = redact(chosen, secrets)
    if not cleaned or cleaned.strip("… .") == "" or "Traceback" in cleaned or 'File "' in cleaned:
        return "Odoo 拒绝了这次调用。"
    return cleaned


def format_cents(cents: int) -> str:
    sign = "-" if cents < 0 else ""
    cents = abs(int(cents))
    return f"{sign}{cents // 100}.{cents % 100:02d}"


def parse_cents(value, label: str) -> int:
    text = "" if value is None else str(value).strip()
    if not MONEY.fullmatch(text):
        raise OdooWorkError(f"{label}无效。")
    amount = Decimal(text).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
    return int(amount * 100)


def cents_to_price(cents: int) -> float:
    return float(Decimal(int(cents)) / Decimal(100))


def odoo_cents(value):
    if value is None or value is False:
        return None
    try:
        amount = Decimal(str(value)).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
    except (InvalidOperation, ValueError):
        return None
    return int(amount * 100)


def m2o_id(value):
    if isinstance(value, bool) or value is None:
        return None
    if isinstance(value, int):
        return value
    if isinstance(value, (list, tuple)) and value and isinstance(value[0], int) and not isinstance(value[0], bool):
        return value[0]
    return None


def m2o_name(value) -> str:
    if isinstance(value, (list, tuple)) and len(value) > 1 and isinstance(value[1], str):
        return value[1]
    return ""


def _is_one(value) -> bool:
    try:
        return Decimal(str(value)) == 1
    except (InvalidOperation, ValueError):
        return False


def _ledger_currency(fields: dict) -> str:
    """Old rows omit currency and stay CNY. A blank or foreign code never reaches Odoo."""
    if "currency" not in fields:
        return "CNY"
    value = str(fields.get("currency") or "").strip()
    if value in {"人民币", "RMB", "rmb", "CNH", "cnh"}:
        return "CNY"
    return value.upper()


def parse_bill(fields: dict) -> dict:
    direction = str(fields.get("direction") or "").strip()
    if direction == "sale" or (fields.get("client_id") and direction != "purchase"):
        raise OdooWorkError("仅可发送已确认的采购进项，销项或业务方向待确认的单据不能创建供应商账单。")
    currency = _ledger_currency(fields)
    if currency != "CNY":
        raise OdooWorkError("仅可传输人民币单据，外币或未确认币种未发送。")
    kind = str(fields.get("document_type") or "").strip().lower().replace(" ", "").replace("-", "").replace("_", "")
    if kind in {"quote", "quotation", "proforma", "proformainvoice", "credit", "creditnote", "unsupported"}:
        raise OdooWorkError("该单据类型不能传输到 Odoo。")
    supplier = str(fields.get("supplier") or "")
    number = str(fields.get("number") or "")
    item = str(fields.get("item") or "")
    issued = str(fields.get("date") or "")
    if not supplier.strip():
        raise OdooWorkError("缺少供应商。")
    if not number.strip():
        raise OdooWorkError("缺少发票号码。")
    if not item.strip():
        raise OdooWorkError("缺少商品或服务摘要。")
    try:
        date.fromisoformat(issued)
    except ValueError as exc:
        raise OdooWorkError("单据日期无效。") from exc
    gross = parse_cents(fields.get("total"), "含税金额")
    if "tax" not in fields or fields.get("tax") is None or str(fields.get("tax")).strip() == "":
        raise OdooWorkError("税额未填写。传输前请填写 0.00，或填写已知税额。")
    tax_text = str(fields.get("tax")).strip()
    if re.search(r"[A-Za-z$€£¥￥]|美元|欧元|英镑|日元|港币", tax_text):
        raise OdooWorkError("税额无法确认，未发送。")
    tax = parse_cents(fields.get("tax"), "税额")
    if tax > gross:
        raise OdooWorkError("税额超过含税金额。")
    return {
        "supplier": supplier,
        "number": number,
        "item": item,
        "date": issued,
        "gross": gross,
        "tax": tax,
        "net": gross - tax,
    }


def present(doc_id: int, state: str, remote_id, detail: str, *, retry: bool | None = None) -> dict:
    if retry is None:
        retry = state in RETRY_STATES
    if remote_id is not None and (isinstance(remote_id, bool) or not isinstance(remote_id, int) or remote_id <= 0):
        remote_id = None
    return {
        "doc_id": doc_id,
        "ok": state == "created",
        "state": state,
        "remote_id": remote_id,
        "retry": retry,
        "detail": detail[:240],
    }


def _now() -> str:
    return datetime.now().astimezone().isoformat(timespec="seconds")


def _lease_active(lease_until: str, now: datetime) -> bool:
    if not lease_until:
        return False
    try:
        return datetime.fromisoformat(lease_until) > now
    except ValueError:
        return False


def ensure_schema(conn: sqlite3.Connection) -> None:
    conn.execute("""CREATE TABLE IF NOT EXISTS odoo_source (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        source_key TEXT NOT NULL)""")
    conn.execute("""CREATE TABLE IF NOT EXISTS odoo_vendor_bill_audits (
        doc_id INTEGER NOT NULL,
        target_key TEXT NOT NULL,
        marker TEXT NOT NULL,
        state TEXT NOT NULL,
        remote_id INTEGER,
        detail TEXT NOT NULL DEFAULT '',
        actor_email TEXT NOT NULL DEFAULT '',
        payload_hash TEXT NOT NULL DEFAULT '',
        lease_until TEXT NOT NULL DEFAULT '',
        updated_at TEXT NOT NULL DEFAULT '',
        send_intent INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (doc_id, target_key))""")
    columns = {
        (row["name"] if isinstance(row, sqlite3.Row) else row[1])
        for row in conn.execute("PRAGMA table_info(odoo_vendor_bill_audits)")
    }
    if "send_intent" not in columns:
        conn.execute(
            "ALTER TABLE odoo_vendor_bill_audits ADD COLUMN send_intent INTEGER NOT NULL DEFAULT 0"
        )
        conn.execute(
            "UPDATE odoo_vendor_bill_audits SET send_intent=1 WHERE state='uncertain'"
        )


def _source_key(conn: sqlite3.Connection) -> str:
    row = conn.execute("SELECT source_key FROM odoo_source WHERE id=1").fetchone()
    if row:
        return row["source_key"]
    key = secrets.token_hex(16)
    conn.execute("INSERT OR IGNORE INTO odoo_source(id, source_key) VALUES (1, ?)", (key,))
    return conn.execute("SELECT source_key FROM odoo_source WHERE id=1").fetchone()["source_key"]


def _marker(source_key: str, doc_id: int, target_key: str) -> str:
    return f"billdesk:{source_key}:{doc_id}:{target_key[:12]}"


@contextmanager
def _immediate(database: Path):
    conn = sqlite3.connect(database, timeout=15)
    conn.row_factory = sqlite3.Row
    conn.isolation_level = None
    try:
        conn.execute("BEGIN IMMEDIATE")
        ensure_schema(conn)
        yield conn
        conn.execute("COMMIT")
    except Exception:
        try:
            conn.execute("ROLLBACK")
        except sqlite3.Error:
            pass
        raise
    finally:
        conn.close()


def _history(conn, doc_id: int, detail: str, actor: str) -> None:
    payload = json.dumps({"detail": detail[:240]}, ensure_ascii=False)
    cursor = conn.execute(
        "INSERT INTO history(doc,stamp,action,fields) VALUES (?,?,?,?)",
        (doc_id, _now(), "发送到 Odoo", payload),
    )
    if actor:
        conn.execute(
            "INSERT OR REPLACE INTO history_actors(history_rowid,actor_email,actor_device) VALUES (?,?,?)",
            (cursor.lastrowid, actor, ""),
        )


def _finish(database: Path, doc_id: int, target_key: str, marker: str, state: str,
            remote_id, detail: str, actor: str, *, history: bool) -> None:
    with _immediate(database) as conn:
        row = conn.execute(
            "SELECT state, remote_id, detail, marker FROM odoo_vendor_bill_audits WHERE doc_id=? AND target_key=?",
            (doc_id, target_key),
        ).fetchone()
        changed = row is None or row["state"] != state or row["remote_id"] != remote_id or row["detail"] != detail
        if row is None:
            conn.execute(
                """INSERT INTO odoo_vendor_bill_audits
                   (doc_id, target_key, marker, state, remote_id, detail, actor_email, payload_hash, lease_until, updated_at)
                   VALUES (?,?,?,?,?,?,?,?,?,?)""",
                (doc_id, target_key, marker, state, remote_id, detail, actor, "", "", _now()),
            )
        else:
            conn.execute(
                """UPDATE odoo_vendor_bill_audits
                   SET state=?, remote_id=?, detail=?, actor_email=?, lease_until='', updated_at=?, marker=?
                   WHERE doc_id=? AND target_key=?""",
                (state, remote_id, detail, actor, _now(), marker or row["marker"], doc_id, target_key),
            )
        if history and changed:
            _history(conn, doc_id, detail, actor)


def _send_intended(previous) -> bool:
    """True once a create may have reached Odoo. Only the durable flag counts."""
    if not previous:
        return False
    try:
        return int(previous.get("send_intent") or 0) == 1
    except (TypeError, ValueError):
        return True


def _arm_send_intent(database: Path, doc_id: int, target_key: str, actor: str) -> bool:
    """Commit the write intent before create. Only the first caller may create."""
    detail = "正在等待 Odoo 确认草稿。"
    with _immediate(database) as conn:
        cursor = conn.execute(
            """UPDATE odoo_vendor_bill_audits
               SET send_intent=1, state='uncertain', detail=?, actor_email=?, updated_at=?
               WHERE doc_id=? AND target_key=? AND send_intent=0 AND remote_id IS NULL""",
            (detail, actor, _now(), doc_id, target_key),
        )
        return cursor.rowcount == 1


def _clear_send_intent(database: Path, doc_id: int, target_key: str) -> None:
    """A definite create refusal means the draft was not stored. A lost response is not cleared."""
    with _immediate(database) as conn:
        conn.execute(
            """UPDATE odoo_vendor_bill_audits
               SET send_intent=0, state='failed', updated_at=?
               WHERE doc_id=? AND target_key=? AND send_intent=1 AND remote_id IS NULL""",
            (_now(), doc_id, target_key),
        )


def _persisted_intent(database: Path, doc_id: int, target_key: str) -> bool:
    """Fail closed when the intent row cannot be read."""
    try:
        with _immediate(database) as conn:
            row = conn.execute(
                "SELECT send_intent, state FROM odoo_vendor_bill_audits WHERE doc_id=? AND target_key=?",
                (doc_id, target_key),
            ).fetchone()
    except sqlite3.Error:
        return True
    if row is None:
        return False
    return _send_intended(dict(row))


def _take_lease(database: Path, doc_id: int, target_key: str, actor: str, lease_seconds: int):
    with _immediate(database) as conn:
        source = _source_key(conn)
        marker = _marker(source, doc_id, target_key)
        row = conn.execute(
            "SELECT * FROM odoo_vendor_bill_audits WHERE doc_id=? AND target_key=?",
            (doc_id, target_key),
        ).fetchone()
        now = datetime.now().astimezone()
        if row and _lease_active(row["lease_until"], now):
            return {"busy": True, "marker": row["marker"], "previous": dict(row)}
        if row and row["marker"]:
            marker = row["marker"]
        lease_until = (now + timedelta(seconds=lease_seconds)).isoformat(timespec="seconds")
        previous = dict(row) if row else None
        if row is None:
            conn.execute(
                """INSERT INTO odoo_vendor_bill_audits
                   (doc_id, target_key, marker, state, remote_id, detail, actor_email, payload_hash, lease_until, updated_at)
                   VALUES (?,?,?,?,?,?,?,?,?,?)""",
                (doc_id, target_key, marker, "pending", None, "", actor, "", lease_until, _now()),
            )
        else:
            conn.execute(
                """UPDATE odoo_vendor_bill_audits
                   SET lease_until=?, marker=?, actor_email=?, updated_at=?
                   WHERE doc_id=? AND target_key=?""",
                (lease_until, marker, actor, _now(), doc_id, target_key),
            )
        return {"busy": False, "marker": marker, "previous": previous}


def _load_doc(database: Path, doc_id: int):
    with _immediate(database) as conn:
        columns = {column["name"] for column in conn.execute("PRAGMA table_info(docs)")}
        mismatch = "mismatch" if "mismatch" in columns else "0 AS mismatch"
        return conn.execute(f"SELECT id, status, fields, {mismatch} FROM docs WHERE id=?", (doc_id,)).fetchone()


def _we_created(previous) -> bool:
    if not previous:
        return False
    state = previous.get("state") or ""
    remote = previous.get("remote_id")
    if state in CONFIRMED_STATES and state != "blocked":
        return True
    return state == "uncertain" and bool(remote)


class _NoReplay:
    """Stdlib Transport.request replays a dropped socket once. Never do that for create."""

    def request(self, host, handler, request_body, verbose=False):
        self.close()
        return self.single_request(host, handler, request_body, verbose)


class _TimeoutTransport(xmlrpc.client.Transport):
    def __init__(self, timeout: float):
        super().__init__()
        self._timeout = timeout

    def make_connection(self, host):
        if self._connection and host == self._connection[0]:
            return self._connection[1]
        chost, self._extra_headers, _x509 = self.get_host_info(host)
        self._connection = host, http.client.HTTPConnection(chost, timeout=self._timeout)
        return self._connection[1]


class _TimeoutHTTPSTransport(xmlrpc.client.SafeTransport):
    def __init__(self, timeout: float):
        super().__init__()
        self._timeout = timeout

    def make_connection(self, host):
        if self._connection and host == self._connection[0]:
            return self._connection[1]
        chost, self._extra_headers, x509 = self.get_host_info(host)
        self._connection = host, http.client.HTTPSConnection(
            chost, timeout=self._timeout, context=self.context, **(x509 or {})
        )
        return self._connection[1]


class _WriteTimeoutTransport(_NoReplay, _TimeoutTransport):
    pass


class _WriteTimeoutHTTPSTransport(_NoReplay, _TimeoutHTTPSTransport):
    pass


class XmlRpcOdooClient:
    """Official Odoo 18 XML-RPC client with a hard call budget and socket timeout."""

    def __init__(self, config: OdooConfig):
        self.config = config
        self._uid = None
        self._calls = 0
        self._deadline = 0.0
        common, obj = xmlrpc_endpoints(config.url)
        https = config.url.startswith("https://")
        read_type = _TimeoutHTTPSTransport if https else _TimeoutTransport
        write_type = _WriteTimeoutHTTPSTransport if https else _WriteTimeoutTransport
        self._write_transport = write_type(config.timeout)
        self._common = xmlrpc.client.ServerProxy(
            common, transport=read_type(config.timeout), allow_none=True
        )
        self._models = xmlrpc.client.ServerProxy(
            obj, transport=read_type(config.timeout), allow_none=True
        )
        self._models_write = xmlrpc.client.ServerProxy(
            obj, transport=self._write_transport, allow_none=True
        )

    def _reserve(self) -> None:
        if self._calls >= CALL_BUDGET or time.monotonic() > self._deadline:
            raise OdooRpcError("Odoo 调用超过上限，已停止。", uncertain=False)
        self._calls += 1

    def reset_budget(self) -> None:
        self._calls = 0
        self._deadline = time.monotonic() + self.config.overall

    def _rpc(self, func, *args, writing: bool = False):
        try:
            return func(*args)
        except xmlrpc.client.Fault as exc:
            raise OdooRpcError(_concise_rpc_text(exc.faultString, self.config.secrets), uncertain=False) from exc
        except xmlrpc.client.Error as exc:
            message = _concise_rpc_text(str(exc), self.config.secrets)
            if message == "Odoo 拒绝了这次调用。":
                message = "Odoo 响应无法确认。" if writing else "无法连接 Odoo，未创建草稿。"
            raise OdooRpcError(message, uncertain=writing) from exc
        except (TimeoutError, socket.timeout, ConnectionError, OSError) as exc:
            raise OdooRpcError("连接 Odoo 超时或中断。", uncertain=writing) from exc

    def authenticate(self) -> int:
        self._calls = 0
        self._deadline = time.monotonic() + self.config.timeout + 5
        self._reserve()
        uid = self._rpc(
            self._common.authenticate,
            self.config.database,
            self.config.login,
            self.config.api_key,
            {},
        )
        if isinstance(uid, bool) or not isinstance(uid, int) or uid <= 0:
            raise OdooRpcError("Odoo 账号无法登录，未创建草稿。", uncertain=False)
        self._uid = uid
        return uid

    def _execute(self, model: str, method: str, args: list, kwargs: dict | None = None, *, writing: bool = False):
        ensure_allowed(model, method)
        if self._uid is None:
            raise OdooRpcError("Odoo 账号无法登录，未创建草稿。", uncertain=False)
        self._reserve()
        proxy = self._models_write if writing else self._models
        return self._rpc(
            proxy.execute_kw,
            self.config.database,
            self._uid,
            self.config.api_key,
            model,
            method,
            args,
            kwargs or {},
            writing=writing,
        )

    def search_read(self, model, domain, fields, limit, context):
        rows = self._execute(model, "search_read", [domain], {"fields": fields, "limit": limit, "context": context})
        if rows is False or rows is None:
            return []
        if not isinstance(rows, list):
            raise OdooRpcError("Odoo 返回了无法识别的查询结果。", uncertain=False)
        return rows

    def fields_present(self, model, names) -> set[str]:
        info = self._execute(model, "fields_get", [], {"attributes": ["type"], "context": {}})
        if not isinstance(info, dict):
            return set()
        return {name for name in names if name in info}

    def create_move(self, values, context) -> int:
        created = self._execute("account.move", "create", [values], {"context": context}, writing=True)
        if isinstance(created, bool) or not isinstance(created, int) or created <= 0:
            raise OdooRpcError("Odoo 没有返回草稿编号。", uncertain=True)
        return created

    def read_moves(self, ids, context):
        if not ids:
            return []
        rows = self._execute(
            "account.move",
            "read",
            [list(ids)],
            {"fields": [
                "id", "state", "name", "ref", "invoice_date", "date", "invoice_origin",
                "amount_total", "amount_tax", "partner_id", "currency_id", "company_id",
                "move_type", "journal_id", "invoice_line_ids",
            ], "context": context},
        )
        return rows if isinstance(rows, list) else []

    def read_lines(self, ids, context):
        if not ids:
            return []
        rows = self._execute(
            "account.move.line",
            "read",
            [list(ids)],
            {"fields": ["id", "name", "quantity", "price_unit", "account_id", "tax_ids", "display_type", "move_id"],
             "context": context},
        )
        return rows if isinstance(rows, list) else []


def connect_odoo(config: OdooConfig) -> XmlRpcOdooClient:
    return XmlRpcOdooClient(config)


def _one(rows, empty: str, many: str):
    if len(rows) == 1:
        return rows[0]
    raise OdooWorkError(empty if not rows else many)


def _currency_step(value) -> Decimal:
    if isinstance(value, bool) or value is None:
        raise OdooWorkError("无法确认人民币的舍入精度，未创建草稿。")
    try:
        number = float(value)
    except (TypeError, ValueError) as exc:
        raise OdooWorkError("无法确认人民币的舍入精度，未创建草稿。") from exc
    if not math.isfinite(number) or number <= 0:
        raise OdooWorkError("无法确认人民币的舍入精度，未创建草稿。")
    step = Decimal(format(number, ".10f")).normalize()
    if step != Decimal("0.01"):
        raise OdooWorkError("人民币的舍入精度不是 0.01，未创建草稿。")
    return Decimal("0.01")


def _resolve_currency(client, context):
    rows = client.search_read(
        "res.currency",
        [("name", "=", "CNY"), ("active", "=", True)],
        ["id", "name", "active", "rounding"],
        2,
        context,
    )
    currency = _one(rows, "没有找到已启用的人民币币种。", "人民币币种不唯一，未创建草稿。")
    return currency["id"], _currency_step(currency.get("rounding"))


def _round_money(amount: Decimal, step: Decimal) -> Decimal:
    return (amount / step).quantize(Decimal("1"), rounding=ROUND_HALF_UP) * step


def _decimal_cents(amount: Decimal) -> int:
    return int((amount * 100).quantize(Decimal("1"), rounding=ROUND_HALF_UP))


def percent_tax_amounts(net_cents: int, rate: Decimal, step: Decimal = Decimal("0.01")) -> tuple[int, int]:
    """Tax and gross cents for one excluded percentage, rounded half-up to the currency step."""
    base = _round_money(Decimal(int(net_cents)) / Decimal(100), step)
    tax = _round_money(base * rate / Decimal(100), step)
    total = _round_money(base + tax, step)
    return _decimal_cents(tax), _decimal_cents(total)


def _percent_rate(value):
    if isinstance(value, bool) or value is None:
        return None
    try:
        rate = Decimal(format(float(value), ".4f"))
    except (TypeError, ValueError, InvalidOperation):
        return None
    if rate <= 0 or rate > 100:
        return None
    return rate


def _is_hundred(value) -> bool:
    try:
        return Decimal(format(float(value), ".4f")) == Decimal("100")
    except (TypeError, ValueError, InvalidOperation):
        return False


def _resolve_company(client, config, currency_id, context):
    rows = client.search_read(
        "res.company",
        [("name", "=", config.company), ("active", "=", True)],
        ["id", "name", "currency_id", "active"],
        2,
        context,
    )
    company = _one(rows, "没有找到唯一的已启用公司。", "找到多家同名公司，未创建草稿。")
    if m2o_id(company.get("currency_id")) != currency_id:
        raise OdooWorkError("公司本位币不是人民币，未创建草稿。")
    return company["id"]


def _resolve_partner(client, bill, company_id, context):
    shared = ["|", ("company_id", "=", False), ("company_id", "=", company_id)]
    fields = ["id", "name", "supplier_rank", "company_id", "property_account_position_id", "active"]
    vendors = client.search_read(
        "res.partner",
        [("active", "=", True), ("name", "=", bill["supplier"]), ("supplier_rank", ">", 0), *shared],
        fields,
        3,
        context,
    )
    if len(vendors) > 1:
        raise OdooWorkError("找到多个同名供应商，未创建草稿。")
    if not vendors:
        others = client.search_read(
            "res.partner",
            [("active", "=", True), ("name", "=", bill["supplier"]), *shared],
            fields,
            2,
            context,
        )
        if others:
            raise OdooWorkError("找到同名联系人，但不是供应商，未创建草稿。")
        raise OdooWorkError("没有找到同名供应商，未创建草稿。")
    partner = vendors[0]
    if partner.get("name") != bill["supplier"]:
        raise OdooWorkError("供应商名称无法精确对应，未创建草稿。")
    if m2o_id(partner.get("property_account_position_id")):
        raise OdooWorkError("供应商设置了财务状况映射，无法确认税额，未创建草稿。")
    return partner["id"]


def _resolve_account(client, config, company_id, context):
    present = client.fields_present("account.account", ["company_ids", "company_id", "deprecated", "code", "account_type"])
    if "code" not in present or "account_type" not in present:
        raise OdooWorkError("无法读取费用科目，未创建草稿。")
    if "company_ids" in present:
        company_leaf = ("company_ids", "in", [company_id])
    elif "company_id" in present:
        company_leaf = ("company_id", "=", company_id)
    else:
        raise OdooWorkError("无法确认费用科目所属公司，未创建草稿。")
    domain = [("code", "=", config.expense_account), company_leaf]
    if "deprecated" in present:
        domain.append(("deprecated", "=", False))
    rows = client.search_read(
        "account.account", domain, ["id", "code", "account_type", "deprecated"], 2, context
    )
    account = _one(rows, f"没有找到费用科目 {config.expense_account}。", f"费用科目 {config.expense_account} 不唯一，未创建草稿。")
    if account.get("account_type") not in EXPENSE_TYPES:
        raise OdooWorkError(f"科目 {config.expense_account} 不是费用科目，未创建草稿。")
    return account["id"]


def _resolve_journal(client, config, company_id, currency_id, context):
    domain = [("type", "=", "purchase"), ("company_id", "=", company_id), ("active", "=", True)]
    if config.purchase_journal:
        domain.append(("code", "=", config.purchase_journal))
    rows = client.search_read(
        "account.journal", domain, ["id", "name", "code", "type", "company_id", "active", "currency_id"], 3, context
    )
    if len(rows) != 1:
        if config.purchase_journal:
            raise OdooWorkError(f"没有找到唯一的采购日记账 {config.purchase_journal}。")
        labels = "、".join((row.get("code") or row.get("name") or str(row.get("id"))) for row in rows) or "无"
        raise OdooWorkError(f"采购日记账不唯一（{labels}）。请设置 BILLDESK_ODOO_PURCHASE_JOURNAL。")
    journal_currency = m2o_id(rows[0].get("currency_id"))
    if journal_currency and journal_currency != currency_id:
        raise OdooWorkError("采购日记账币种不是人民币，未创建草稿。")
    return rows[0]["id"]


_TAX_FIELDS = (
    "id", "name", "amount", "amount_type", "price_include", "price_include_override",
    "include_base_amount", "children_tax_ids", "type_tax_use", "company_id", "active",
    "invoice_repartition_line_ids",
)


def _tax_shape_ready(present: set[str]) -> bool:
    if "amount" not in present or "amount_type" not in present:
        return False
    if "price_include" not in present and "price_include_override" not in present:
        return False
    if "include_base_amount" not in present or "children_tax_ids" not in present:
        return False
    return "invoice_repartition_line_ids" in present


def _standard_excluded_percent(tax: dict) -> bool:
    """True only for one positive percentage tax that is not included, grouped, or compound."""
    if tax.get("amount_type") != "percent":
        return False
    if "price_include" in tax:
        if bool(tax.get("price_include")):
            return False
    elif tax.get("price_include_override") not in (False, None, "", "tax_excluded"):
        return False
    override = tax.get("price_include_override")
    if override not in (None, False, "", "tax_excluded"):
        return False
    if "include_base_amount" not in tax or bool(tax.get("include_base_amount")):
        return False
    if "children_tax_ids" not in tax or tax.get("children_tax_ids"):
        return False
    return _percent_rate(tax.get("amount")) is not None


def _standard_repartition(lines: list) -> bool:
    base = [line for line in lines if line.get("repartition_type") == "base"]
    tax = [line for line in lines if line.get("repartition_type") == "tax"]
    if len(base) != 1 or len(tax) != 1:
        return False
    return _is_hundred(base[0].get("factor_percent")) and _is_hundred(tax[0].get("factor_percent"))


def _invoice_repartitions(client, taxes: list, context) -> dict:
    ids = [tax["id"] for tax in taxes if isinstance(tax.get("id"), int) and not isinstance(tax.get("id"), bool)]
    if not ids:
        return {}
    rows = client.search_read(
        "account.tax.repartition.line",
        [("tax_id", "in", ids), ("document_type", "=", "invoice")],
        ["id", "tax_id", "repartition_type", "factor_percent", "document_type"],
        40,
        context,
    )
    if len(rows) >= 40:
        raise OdooWorkError("采购税的税目过多，无法确认，未创建草稿。")
    grouped = {}
    for row in rows:
        grouped.setdefault(m2o_id(row.get("tax_id")), []).append(row)
    return grouped


def _select_tax(client, config, company_id, bill, step, context):
    if bill["tax"] == 0:
        return None, bill["gross"]
    present = client.fields_present("account.tax", list(_TAX_FIELDS))
    if not _tax_shape_ready(present):
        raise OdooWorkError("无法确认采购税是否为价外单税率，未创建草稿。")
    domain = [("active", "=", True), ("type_tax_use", "=", "purchase"), ("company_id", "=", company_id)]
    if config.purchase_tax:
        domain.append(("name", "=", config.purchase_tax))
        limit = 2
    else:
        limit = 9
    fields = [name for name in _TAX_FIELDS if name in present and name != "invoice_repartition_line_ids"]
    rows = client.search_read("account.tax", domain, fields, limit, context)
    if config.purchase_tax and len(rows) != 1:
        raise OdooWorkError(f"没有找到唯一的采购税「{config.purchase_tax}」。")
    if not config.purchase_tax and len(rows) > 8:
        raise OdooWorkError("采购税超过 8 个。请设置 BILLDESK_ODOO_PURCHASE_TAX 为其中一个的准确名称。")
    repartitions = _invoice_repartitions(client, rows, context)
    matches = []
    named = rows[0] if config.purchase_tax and len(rows) == 1 else None
    if named is not None and not _standard_excluded_percent(named):
        raise OdooWorkError(f"采购税「{config.purchase_tax}」不是价外的单一百分比税率，未创建草稿。")
    if named is not None and not _standard_repartition(repartitions.get(named.get("id"), [])):
        raise OdooWorkError(f"采购税「{config.purchase_tax}」包含复合或拆分税目，未创建草稿。")
    for tax in rows:
        if not _standard_excluded_percent(tax):
            continue
        if not _standard_repartition(repartitions.get(tax.get("id"), [])):
            continue
        rate = _percent_rate(tax.get("amount"))
        got_tax, got_gross = percent_tax_amounts(bill["net"], rate, step)
        if got_tax == bill["tax"] and got_gross == bill["gross"]:
            matches.append((tax["id"], bill["net"]))
    if len(matches) == 1:
        return matches[0]
    gross = format_cents(bill["gross"])
    tax_label = format_cents(bill["tax"])
    if config.purchase_tax:
        raise OdooWorkError(f"采购税「{config.purchase_tax}」算不出税额 {tax_label} 与价税合计 {gross}，未创建草稿。")
    names = "、".join(str(row.get("name") or "") for row in rows if row.get("name")) or "无"
    raise OdooWorkError(
        f"没有唯一的采购税能算出税额 {tax_label} 与价税合计 {gross}。候选：{names}。请设置 BILLDESK_ODOO_PURCHASE_TAX。"
    )


def _product_lines(lines) -> list:
    return [line for line in lines if line.get("display_type") in (None, False, "product")]


def _classify(move, lines, bill, company_id, currency_id, account_id, marker) -> str:
    state = move.get("state")
    if state == "posted":
        return "posted"
    if state == "cancel":
        return "cancelled"
    if state != "draft":
        return "diverged"
    if m2o_id(move.get("company_id")) != company_id or m2o_id(move.get("currency_id")) != currency_id:
        return "diverged"
    if move.get("move_type") != "in_invoice":
        return "diverged"
    if (move.get("ref") or "") != bill["number"]:
        return "diverged"
    if str(move.get("invoice_date") or "")[:10] != bill["date"]:
        return "diverged"
    if (move.get("invoice_origin") or "") != marker:
        return "diverged"
    if odoo_cents(move.get("amount_total")) != bill["gross"] or odoo_cents(move.get("amount_tax")) != bill["tax"]:
        return "diverged"
    if m2o_name(move.get("partner_id")) != bill["supplier"]:
        return "diverged"
    products = _product_lines(lines)
    if len(products) != 1:
        return "diverged"
    line = products[0]
    if (line.get("name") or "") != bill["item"] or not _is_one(line.get("quantity")):
        return "diverged"
    price = odoo_cents(line.get("price_unit"))
    if bill["tax"] == 0:
        if price != bill["gross"] or line.get("tax_ids"):
            return "diverged"
    elif price not in (bill["net"], bill["gross"]):
        return "diverged"
    if m2o_id(line.get("account_id")) != account_id:
        return "diverged"
    return "match"


def _line_ids(move) -> list:
    ids = move.get("invoice_line_ids") or []
    return [item for item in ids if isinstance(item, int) and not isinstance(item, bool)]


def _reconcile(client, move, bill, company_id, currency_id, account_id, marker, context, previous=None):
    lines = client.read_lines(_line_ids(move), context)
    kind = _classify(move, lines, bill, company_id, currency_id, account_id, marker)
    remote_id = move.get("id")
    if kind == "match":
        kept = previous or {}
        if kept.get("remote_id") == remote_id and kept.get("state") == "created" and kept.get("detail"):
            detail = kept["detail"]
        else:
            detail = f"Odoo 已有对应草稿 #{remote_id}，未重复创建。"
        return present(0, "created", remote_id, detail, retry=False)
    if kind == "posted":
        return present(0, "posted", remote_id, f"远端账单 #{remote_id} 已过账，未修改。", retry=False)
    if kind == "cancelled":
        return present(0, "cancelled", remote_id, f"远端账单 #{remote_id} 已取消，未修改。", retry=False)
    return present(0, "diverged", remote_id, f"远端草稿 #{remote_id} 与台账不一致，未覆盖。", retry=False)


def _find_saved(client, remote_id, company_id, context):
    if not remote_id:
        return None
    rows = client.read_moves([remote_id], context)
    if not rows:
        return None
    move = rows[0]
    if m2o_id(move.get("company_id")) != company_id or move.get("move_type") != "in_invoice":
        return "foreign"
    return move


def _search_marker(client, marker, company_id, context):
    return client.search_read(
        "account.move",
        [
            ("move_type", "=", "in_invoice"),
            ("company_id", "=", company_id),
            ("invoice_origin", "=", marker),
        ],
        ["id"],
        5,
        context,
    )


def _search_ref(client, partner_id, number, company_id, context):
    return client.search_read(
        "account.move",
        [
            ("move_type", "=", "in_invoice"),
            ("company_id", "=", company_id),
            ("partner_id", "=", partner_id),
            ("ref", "=", number),
        ],
        ["id"],
        5,
        context,
    )


_HOLD = "先前发送未确认，未再次创建。请稍后重试。"


def _located_move(client, previous, marker, company_id, context):
    """Return a move, 'foreign', 'many', 'unreadable', or None. Do not treat a failed read as absence."""
    saved = _find_saved(client, (previous or {}).get("remote_id"), company_id, context)
    if saved is not None:
        return saved
    found = _search_marker(client, marker, company_id, context)
    if len(found) > 1:
        return "many"
    if len(found) != 1:
        return None
    moves = client.read_moves([found[0]["id"]], context)
    if not moves:
        return "unreadable"
    return moves[0]


def _outcome_for_located(located, doc_id, client, bill, company_id, currency_id, account_id, marker, context, previous):
    if located == "foreign":
        remote = (previous or {}).get("remote_id")
        raise OdooWorkError(
            f"记录的草稿编号 #{remote} 已对不上这张台账，未修改。",
            state="blocked",
            retry=False,
            remote_id=remote,
        )
    if located == "many":
        raise OdooWorkError("Odoo 中有多张同源草稿，未修改。", state="blocked", retry=False)
    if located == "unreadable":
        remote = (previous or {}).get("remote_id")
        return present(doc_id, "uncertain", remote, "找到了同源草稿但无法读取，未再次创建。", retry=True)
    if isinstance(located, dict):
        outcome = _reconcile(client, located, bill, company_id, currency_id, account_id, marker, context, previous)
        outcome["doc_id"] = doc_id
        return outcome
    return None


def _hold_after_intent(doc_id, previous):
    remote = (previous or {}).get("remote_id")
    state = (previous or {}).get("state") or ""
    if state in CONFIRMED_STATES and state != "blocked":
        label = f" #{remote}" if remote else ""
        raise OdooWorkError(f"先前草稿{label}已不在 Odoo，未重新创建。", state="missing", retry=False, remote_id=remote)
    if state == "blocked":
        detail = (previous or {}).get("detail") or "上次发送已阻止，未再次创建。"
        raise OdooWorkError(detail, state="blocked", retry=False, remote_id=remote)
    return present(doc_id, "uncertain", remote, _HOLD, retry=True)


def _push(database, doc_id, config, client, bill, marker, previous, actor):
    client.reset_budget()
    context = {}
    currency_id, step = _resolve_currency(client, context)
    company_id = _resolve_company(client, config, currency_id, context)
    context = {"allowed_company_ids": [company_id], "default_company_id": company_id}
    account_id = _resolve_account(client, config, company_id, context)
    located = _located_move(client, previous, marker, company_id, context)
    located_outcome = _outcome_for_located(
        located, doc_id, client, bill, company_id, currency_id, account_id, marker, context, previous
    )
    if located_outcome is not None:
        return located_outcome
    # Marker absence after a committed send is not permission to create again.
    if _send_intended(previous):
        return _hold_after_intent(doc_id, previous)
    partner_id = _resolve_partner(client, bill, company_id, context)
    foreign = _search_ref(client, partner_id, bill["number"], company_id, context)
    if foreign:
        remote = foreign[0]["id"] if len(foreign) == 1 else None
        count = "" if len(foreign) == 1 else f"{len(foreign)} 张"
        raise OdooWorkError(
            f"Odoo 已有{count}相同供应商和发票号的账单，未新建也未覆盖。",
            state="blocked",
            retry=False,
            remote_id=remote,
        )
    if _we_created(previous):
        remote = previous.get("remote_id")
        label = f" #{remote}" if remote else ""
        raise OdooWorkError(f"先前草稿{label}已不在 Odoo，未重新创建。", state="missing", retry=False, remote_id=remote)
    journal_id = _resolve_journal(client, config, company_id, currency_id, context)
    tax_id, price_cents = _select_tax(client, config, company_id, bill, step, context)
    values = {
        "move_type": "in_invoice",
        "company_id": company_id,
        "partner_id": partner_id,
        "currency_id": currency_id,
        "journal_id": journal_id,
        "invoice_date": bill["date"],
        "date": bill["date"],
        "ref": bill["number"],
        "invoice_origin": marker,
        "auto_post": "no",
        "invoice_line_ids": [(0, 0, {
            "name": bill["item"],
            "quantity": 1,
            "price_unit": cents_to_price(price_cents),
            "account_id": account_id,
            "tax_ids": [(6, 0, [tax_id] if tax_id else [])],
            "display_type": "product",
            "company_id": company_id,
        })],
    }
    if not _arm_send_intent(database, doc_id, config.target_key, actor):
        raced = _located_move(client, previous, marker, company_id, context)
        raced_outcome = _outcome_for_located(
            raced, doc_id, client, bill, company_id, currency_id, account_id, marker, context, previous
        )
        if raced_outcome is not None:
            return raced_outcome
        return present(doc_id, "uncertain", (previous or {}).get("remote_id"), _HOLD, retry=True)
    try:
        remote_id = client.create_move(values, context)
    except OdooRpcError as exc:
        if not exc.uncertain:
            _clear_send_intent(database, doc_id, config.target_key)
        raise
    moves = client.read_moves([remote_id], context)
    if not moves:
        return present(doc_id, "uncertain", remote_id, f"Odoo 已返回草稿 #{remote_id}，但回读失败，未再写入。", retry=True)
    kind = _classify(moves[0], client.read_lines(_line_ids(moves[0]), context), bill, company_id, currency_id, account_id, marker)
    if kind == "match":
        return present(doc_id, "created", remote_id, f"已创建 Odoo 供应商账单草稿 #{remote_id}。", retry=False)
    if kind == "posted":
        return present(doc_id, "posted", remote_id, f"远端账单 #{remote_id} 已过账，未修改。", retry=False)
    return present(doc_id, "diverged", remote_id, f"远端草稿 #{remote_id} 与台账不一致，未覆盖。", retry=False)


def _public_rpc_error(exc: OdooRpcError, secrets: list[str] | None = None) -> str:
    if exc.uncertain:
        return "连接 Odoo 超时或中断，未确认草稿是否已创建。请重试。"
    text = _concise_rpc_text(exc.detail, secrets or [])
    if not text or text == "连接 Odoo 超时或中断。":
        return "无法连接 Odoo，未创建草稿。请重试。"
    return text


def submit_vendor_bills(database: Path, doc_ids: list[int], actor_email: str, *,
                         environ: Mapping[str, str] | None = None) -> list[dict]:
    unique = list(dict.fromkeys(int(doc_id) for doc_id in doc_ids))[:10]
    source = environ if environ is not None else __import__("os").environ
    try:
        config = load_config(source)
    except ConfigError as exc:
        return [present(doc_id, "failed", None, exc.detail, retry=True) for doc_id in unique]

    ready = []
    results = {}
    for doc_id in unique:
        row = _load_doc(database, doc_id)
        if row is None:
            results[doc_id] = present(doc_id, "failed", None, "未找到单据。", retry=False)
            continue
        if row["mismatch"]:
            results[doc_id] = present(doc_id, "failed", None, "原件存在冲突，请先核对。", retry=False)
            continue
        if row["status"] != "approved":
            results[doc_id] = present(doc_id, "failed", None, "仅已复核单据可以发送到 Odoo。", retry=False)
            continue
        try:
            fields = json.loads(row["fields"] or "{}")
            bill = parse_bill(fields if isinstance(fields, dict) else {})
            if fields.get("client_id") and fields.get("client_name") != config.company:
                raise OdooWorkError("归属客户与已配置的 Odoo 公司不一致，未发送。")
        except (OdooWorkError, json.JSONDecodeError) as exc:
            detail = exc.detail if isinstance(exc, OdooWorkError) else "单据字段无法读取。"
            marker = ""
            _finish(database, doc_id, config.target_key, marker, "failed", None, detail, actor_email, history=True)
            results[doc_id] = present(doc_id, "failed", None, detail, retry=True)
            continue
        ready.append((doc_id, bill))

    if ready:
        try:
            client = connect_odoo(config)
            client.authenticate()
        except OdooRpcError as exc:
            detail = _public_rpc_error(exc, config.secrets)
            for doc_id, _bill in ready:
                results[doc_id] = present(doc_id, "failed", None, detail, retry=True)
        except Exception as exc:
            detail = _concise_rpc_text(str(exc), config.secrets) or "Odoo 调用失败。"
            for doc_id, _bill in ready:
                results[doc_id] = present(doc_id, "failed", None, detail, retry=True)
        else:
            for doc_id, bill in ready:
                results[doc_id] = _submit_ready(database, doc_id, bill, config, client, actor_email)
    return [results[doc_id] for doc_id in unique]


def _submit_ready(database, doc_id, bill, config, client, actor) -> dict:
    try:
        lease = _take_lease(database, doc_id, config.target_key, actor, config.lease_seconds)
    except sqlite3.Error:
        if _persisted_intent(database, doc_id, config.target_key):
            return present(doc_id, "uncertain", None, "无法确认上次发送，未再次创建。请稍后重试。", retry=True)
        return present(doc_id, "failed", None, "无法锁定发送，未创建草稿。", retry=True)
    if lease["busy"]:
        return present(doc_id, "claimed", (lease.get("previous") or {}).get("remote_id"), "正在发送，请稍后重试。", retry=True)
    marker = lease["marker"]
    previous = lease["previous"]
    try:
        outcome = _push(database, doc_id, config, client, bill, marker, previous, actor)
    except OdooRpcError as exc:
        armed = _send_intended(previous) or _persisted_intent(database, doc_id, config.target_key)
        remote = (previous or {}).get("remote_id")
        detail = _public_rpc_error(exc, config.secrets)
        state = "uncertain" if exc.uncertain or armed else "failed"
        if armed and not exc.uncertain:
            detail = "无法确认 Odoo 草稿，未再次创建。请稍后重试。"
        _finish(database, doc_id, config.target_key, marker, state, remote, detail, actor, history=True)
        return present(doc_id, state, remote, detail, retry=True)
    except OdooWorkError as exc:
        remote = exc.remote_id if exc.remote_id is not None else (previous or {}).get("remote_id")
        _finish(database, doc_id, config.target_key, marker, exc.state, remote, exc.detail, actor, history=True)
        return present(doc_id, exc.state, remote, exc.detail, retry=exc.retry)
    except Exception as exc:
        armed = _send_intended(previous) or _persisted_intent(database, doc_id, config.target_key)
        detail = _concise_rpc_text(str(exc), config.secrets) or "Odoo 调用失败。"
        remote = (previous or {}).get("remote_id")
        state = "uncertain" if armed else "failed"
        if armed:
            detail = "无法确认 Odoo 草稿，未再次创建。请稍后重试。"
        _finish(database, doc_id, config.target_key, marker, state, remote, detail, actor, history=True)
        return present(doc_id, state, remote, detail, retry=True)
    _finish(database, doc_id, config.target_key, marker, outcome["state"], outcome["remote_id"], outcome["detail"], actor, history=True)
    return outcome


def _stored_outcome(row, now: datetime) -> dict:
    state = row["state"]
    remote = row["remote_id"]
    detail = row["detail"] or ""
    try:
        intended = int(row["send_intent"] or 0) == 1
    except (KeyError, IndexError, TypeError, ValueError):
        intended = False
    if state == "pending" and _lease_active(row["lease_until"], now):
        return present(row["doc_id"], "claimed", remote, "正在发送，请稍后重试。", retry=True)
    if intended and state in {"pending", "failed", "uncertain"}:
        return present(row["doc_id"], "uncertain", remote, detail or _HOLD, retry=True)
    if state == "pending":
        return present(row["doc_id"], "uncertain", remote, detail or "上次发送未完成，请重试。", retry=True)
    if state == "uncertain" and not detail:
        detail = "上次发送未确认，请重试。"
    return present(row["doc_id"], state, remote, detail or "尚未发送到 Odoo。")


def vendor_bill_status(database: Path, doc_ids: list[int], *, environ: Mapping[str, str] | None = None) -> list[dict]:
    unique = list(dict.fromkeys(int(doc_id) for doc_id in doc_ids))[:200]
    source = environ if environ is not None else __import__("os").environ
    target = ""
    try:
        target = load_config(source).target_key
    except ConfigError:
        target = ""
    results = {}
    now = datetime.now().astimezone()
    with _immediate(database) as conn:
        for doc_id in unique:
            doc = conn.execute("SELECT id, status FROM docs WHERE id=?", (doc_id,)).fetchone()
            if doc is None:
                results[doc_id] = present(doc_id, "failed", None, "未找到单据。", retry=False)
                continue
            if target:
                row = conn.execute(
                    "SELECT * FROM odoo_vendor_bill_audits WHERE doc_id=? AND target_key=?",
                    (doc_id, target),
                ).fetchone()
            else:
                row = conn.execute(
                    "SELECT * FROM odoo_vendor_bill_audits WHERE doc_id=? ORDER BY updated_at DESC LIMIT 1",
                    (doc_id,),
                ).fetchone()
            if row is None:
                if doc["status"] != "approved":
                    results[doc_id] = present(doc_id, "failed", None, "仅已复核单据可以发送到 Odoo。", retry=False)
                else:
                    results[doc_id] = present(doc_id, "none", None, "尚未发送到 Odoo。", retry=True)
            else:
                results[doc_id] = _stored_outcome(row, now)
    return [results[doc_id] for doc_id in unique]
