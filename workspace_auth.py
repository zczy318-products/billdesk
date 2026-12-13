"""Workspace authentication, bootstrap setup, and member invite management."""
from collections import deque
from datetime import datetime, timedelta, timezone
import hmac
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import stat
import threading
import time
from typing import Literal

from fastapi import Depends, HTTPException, Request, Response
from pydantic import BaseModel, ConfigDict, Field

from pairing import token_hash

SESSION_COOKIE = "billdesk_session"
BOOTSTRAP_TOKEN_FILE = "bootstrap.token"
SESSION_TTL = timedelta(days=7)
INVITE_TTL = timedelta(hours=72)
MIN_PASSWORD_LEN = 10
MAX_PASSWORD_LEN = 128

SCRYPT_N = 16384
SCRYPT_R = 8
SCRYPT_P = 1
SCRYPT_DKLEN = 32
RATE_WINDOW_SECONDS = 300

EMAIL_LOCAL_RE = re.compile(r"^[a-z0-9.!#$%&'*+/=?^_`{|}~-]+$")
DOMAIN_LABEL_RE = re.compile(r"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$")


def utc_now() -> datetime:
    return datetime.now(timezone.utc)


def iso_utc(dt: datetime) -> str:
    # Fixed-width UTC ISO timestamps sort lexicographically in SQLite.
    return dt.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def normalize_email(raw: str) -> tuple[str, str]:
    if not isinstance(raw, str):
        raise HTTPException(422, "请输入有效的企业邮箱地址")
    email = raw.strip().lower()
    if not email or len(email) > 254 or "@" not in email or any(ch.isspace() for ch in email):
        raise HTTPException(422, "请输入有效的企业邮箱地址")
    local, domain = email.split("@", 1)
    if (
        not local
        or len(local) > 64
        or local.startswith(".")
        or local.endswith(".")
        or ".." in local
        or not EMAIL_LOCAL_RE.fullmatch(local)
    ):
        raise HTTPException(422, "请输入有效的企业邮箱地址")
    if (
        not domain
        or len(domain) > 253
        or "." not in domain
        or not all(DOMAIN_LABEL_RE.fullmatch(label) for label in domain.split("."))
    ):
        raise HTTPException(422, "请输入有效的企业邮箱地址")
    return email, domain


def validate_password(password: str) -> str:
    if (
        not isinstance(password, str)
        or len(password) < MIN_PASSWORD_LEN
        or len(password) > MAX_PASSWORD_LEN
        or not password.strip()
    ):
        raise HTTPException(422, "密码长度须为 10 至 128 位，且不能全为空白字符")
    return password


def hash_password(password: str) -> str:
    salt = secrets.token_bytes(16)
    derived = hashlib.scrypt(
        password.encode("utf-8"),
        salt=salt,
        n=SCRYPT_N,
        r=SCRYPT_R,
        p=SCRYPT_P,
        dklen=SCRYPT_DKLEN,
    )
    return f"scrypt${SCRYPT_N}${SCRYPT_R}${SCRYPT_P}${salt.hex()}${derived.hex()}"


def verify_password(password: str, stored: str) -> bool:
    if not isinstance(password, str) or not isinstance(stored, str):
        return False
    parts = stored.split("$")
    if len(parts) != 6 or parts[0] != "scrypt":
        return False
    try:
        n = int(parts[1])
        r = int(parts[2])
        p = int(parts[3])
        salt = bytes.fromhex(parts[4])
        expected = bytes.fromhex(parts[5])
        if n <= 1 or r <= 0 or p <= 0 or not salt or not expected:
            return False
        derived = hashlib.scrypt(
            password.encode("utf-8"),
            salt=salt,
            n=n,
            r=r,
            p=p,
            dklen=len(expected),
        )
    except (ValueError, TypeError):
        return False
    return hmac.compare_digest(derived, expected)


# Precomputed hash keeps timing uniform when checking non-existent accounts.
_DUMMY_HASH = hash_password("billdesk-timing-guard-placeholder")


class RateLimiter:
    """In-memory sliding-window rate limiter keyed by endpoint and client IP."""

    def __init__(self, window_seconds: int = RATE_WINDOW_SECONDS):
        self.window = window_seconds
        self.lock = threading.Lock()
        self.events: dict[str, deque[float]] = {}

    def _prune(self, key: str, now_ts: float) -> deque[float]:
        bucket = self.events.get(key)
        if bucket is None:
            bucket = deque()
            self.events[key] = bucket
        cutoff = now_ts - self.window
        while bucket and bucket[0] <= cutoff:
            bucket.popleft()
        return bucket

    def check(self, key: str, limit: int) -> None:
        now_ts = time.monotonic()
        with self.lock:
            bucket = self._prune(key, now_ts)
            if len(bucket) >= limit:
                raise HTTPException(429, "操作过于频繁，请稍后再试")

    def record(self, key: str) -> None:
        now_ts = time.monotonic()
        with self.lock:
            bucket = self._prune(key, now_ts)
            bucket.append(now_ts)

    def clear(self, key: str) -> None:
        with self.lock:
            self.events.pop(key, None)


def init_auth_schema(conn) -> None:
    conn.execute(
        """CREATE TABLE IF NOT EXISTS workspace (
           id INTEGER PRIMARY KEY CHECK (id = 1),
           domain TEXT NOT NULL,
           created_at TEXT NOT NULL)"""
    )
    conn.execute(
        """CREATE TABLE IF NOT EXISTS users (
           id INTEGER PRIMARY KEY,
           email TEXT UNIQUE NOT NULL,
           name TEXT NOT NULL,
           role TEXT NOT NULL CHECK (role IN ('admin', 'member')),
           password_hash TEXT NOT NULL,
           active INTEGER NOT NULL DEFAULT 1 CHECK (active IN (0, 1)),
           created_at TEXT NOT NULL,
           deactivated_at TEXT,
           last_login_at TEXT)"""
    )
    conn.execute(
        """CREATE TABLE IF NOT EXISTS user_invites (
           id INTEGER PRIMARY KEY,
           email TEXT NOT NULL,
           name TEXT NOT NULL DEFAULT '',
           role TEXT NOT NULL CHECK (role IN ('admin', 'member')),
           token_hash TEXT UNIQUE NOT NULL,
           created_by INTEGER NOT NULL REFERENCES users(id),
           created_at TEXT NOT NULL,
           expires_at TEXT NOT NULL,
           used_at TEXT,
           revoked_at TEXT)"""
    )
    conn.execute("CREATE INDEX IF NOT EXISTS idx_user_invites_email ON user_invites(email)")
    conn.execute(
        """CREATE TABLE IF NOT EXISTS sessions (
           token_hash TEXT PRIMARY KEY,
           user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
           created_at TEXT NOT NULL,
           expires_at TEXT NOT NULL,
           last_seen_at TEXT NOT NULL)"""
    )
    conn.execute("CREATE INDEX IF NOT EXISTS idx_sessions_user ON sessions(user_id)")
    user_cols = {row[1] for row in conn.execute("PRAGMA table_info(users)")}
    if "modern_default" not in user_cols:
        # Freeze the upgrade cohort. Later signups and invites inherit the new layout.
        conn.execute("ALTER TABLE users ADD COLUMN modern_default INTEGER NOT NULL DEFAULT 1")
        conn.execute("UPDATE users SET modern_default=0")
    if "client_scope" not in user_cols:
        conn.execute("ALTER TABLE users ADD COLUMN client_scope TEXT NOT NULL DEFAULT 'all'")
    if "include_unassigned" not in user_cols:
        conn.execute("ALTER TABLE users ADD COLUMN include_unassigned INTEGER NOT NULL DEFAULT 0")
    conn.execute(
        """CREATE TABLE IF NOT EXISTS user_client_access (
           user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
           client_id INTEGER NOT NULL,
           PRIMARY KEY (user_id, client_id))"""
    )
    conn.execute("CREATE INDEX IF NOT EXISTS idx_user_client_access_client ON user_client_access(client_id)")


def user_scope_record(conn, user_id) -> dict:
    """Stored entity scope of one user, as shown to administrators."""
    row = conn.execute(
        "SELECT role, client_scope, include_unassigned FROM users WHERE id=?", (user_id,),
    ).fetchone()
    if row is None or row["role"] == "admin" or row["client_scope"] != "limited":
        return {"mode": "all", "client_ids": [], "include_unassigned": False}
    ids = [r[0] for r in conn.execute(
        "SELECT client_id FROM user_client_access WHERE user_id=? ORDER BY client_id", (user_id,),
    )]
    return {"mode": "limited", "client_ids": ids, "include_unassigned": bool(row["include_unassigned"])}


def actor_scope(conn, actor: dict | None):
    """None for full access, else (allowed client ids as strings, include_unassigned).

    A paired phone takes the scope of its owner. A phone without an owner keeps
    full read access; it still cannot approve (enforced by the review route).
    Read on every request so a scope change applies to existing sessions.
    """
    if not actor:
        return None
    user_id = actor.get("id")
    if user_id is None:
        return None
    record = user_scope_record(conn, user_id)
    if record["mode"] != "limited":
        return None
    return {str(ident) for ident in record["client_ids"]}, record["include_unassigned"]


def scope_client_key(fields) -> str:
    if isinstance(fields, str):
        try:
            fields = json.loads(fields or "{}")
        except json.JSONDecodeError:
            fields = {}
    if not isinstance(fields, dict):
        return ""
    return str(fields.get("client_id") or "").strip()


def doc_visible(scope, fields) -> bool:
    """Whether an invoice with these stored fields is within the scope."""
    if scope is None:
        return True
    allowed, include_unassigned = scope
    ident = scope_client_key(fields)
    return ident in allowed if ident else include_unassigned


def client_allowed(scope, client_id) -> bool:
    return scope is None or str(client_id) in scope[0]


def move_client_access(conn, source_id: int, target_id: int) -> None:
    conn.execute(
        """INSERT OR IGNORE INTO user_client_access(user_id, client_id)
           SELECT user_id, ? FROM user_client_access WHERE client_id=?""",
        (int(target_id), int(source_id)),
    )
    conn.execute("DELETE FROM user_client_access WHERE client_id=?", (int(source_id),))


def delete_client_access(conn, client_id: int) -> None:
    conn.execute("DELETE FROM user_client_access WHERE client_id=?", (int(client_id),))


def read_bootstrap_token(data_dir: Path) -> str | None:
    token_path = data_dir / BOOTSTRAP_TOKEN_FILE
    if token_path.is_symlink():
        return None
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
    try:
        with os.fdopen(os.open(token_path, flags), "r", encoding="ascii") as stream:
            info = os.fstat(stream.fileno())
            if not stat.S_ISREG(info.st_mode) or (hasattr(os, "getuid") and info.st_uid != os.getuid()):
                return None
            value = stream.read(512).strip()
        return value or None
    except (OSError, UnicodeError):
        return None


def remove_bootstrap_token(data_dir: Path) -> None:
    token_path = data_dir / BOOTSTRAP_TOKEN_FILE
    try:
        if token_path.is_symlink() or token_path.is_file():
            token_path.unlink(missing_ok=True)
    except OSError:
        pass


def ensure_bootstrap_token(data_dir: Path, conn) -> None:
    has_user = conn.execute("SELECT 1 FROM users LIMIT 1").fetchone() is not None
    if has_user:
        remove_bootstrap_token(data_dir)
        return
    token_path = data_dir / BOOTSTRAP_TOKEN_FILE
    existing = read_bootstrap_token(data_dir)
    if existing:
        try:
            os.chmod(token_path, 0o600)
        except OSError:
            pass
        return
    remove_bootstrap_token(data_dir)
    token = secrets.token_urlsafe(24)
    tmp_path = data_dir / f".{BOOTSTRAP_TOKEN_FILE}.{secrets.token_hex(6)}"
    fd = os.open(tmp_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        os.chmod(tmp_path, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as stream:
            stream.write(token + "\n")
        os.replace(tmp_path, token_path)
    finally:
        if tmp_path.exists():
            tmp_path.unlink(missing_ok=True)


def resolve_web_origin(request: Request) -> tuple[str, bool]:
    configured = (getattr(request.app.state, "web_origin", None) or "").strip().rstrip("/")
    if configured:
        return configured, True
    return str(request.base_url).rstrip("/"), False


def set_session_cookie(response: Response, request: Request, raw_token: str) -> None:
    response.set_cookie(
        key=SESSION_COOKIE,
        value=raw_token,
        max_age=int(SESSION_TTL.total_seconds()),
        httponly=True,
        samesite="lax",
        secure=(request.url.scheme == "https"),
        path="/",
    )


def clear_session_cookie(response: Response, request: Request) -> None:
    response.delete_cookie(
        key=SESSION_COOKIE,
        httponly=True,
        samesite="lax",
        secure=(request.url.scheme == "https"),
        path="/",
    )


def serialize_user(row) -> dict:
    return {
        "id": row["id"],
        "email": row["email"],
        "role": row["role"],
        "active": bool(row["active"]),
        "created_at": row["created_at"],
        "deactivated_at": row["deactivated_at"],
        "last_login_at": row["last_login_at"],
    }


def serialize_session_user(row) -> dict:
    identity = json.dumps([row["id"], row["email"], row["created_at"]]).encode()
    return {
        "appearance_id": hashlib.sha256(identity).hexdigest(),
        "modern_default": bool(row["modern_default"]),
        "id": row["id"],
        "email": row["email"],
        "role": row["role"],
    }


def invite_status(row, now_str: str) -> str:
    if row["used_at"]:
        return "used"
    if row["revoked_at"]:
        return "revoked"
    if row["expires_at"] <= now_str:
        return "expired"
    return "pending"


def serialize_invite(row, now_str: str) -> dict:
    return {
        "id": row["id"],
        "email": row["email"],
        "status": invite_status(row, now_str),
        "created_at": row["created_at"],
        "expires_at": row["expires_at"],
        "used_at": row["used_at"],
        "revoked_at": row["revoked_at"],
    }


class SetupRequest(BaseModel):
    bootstrap_token: str = Field(min_length=1, max_length=256)
    email: str = Field(min_length=3, max_length=254)
    password: str


class LoginRequest(BaseModel):
    email: str = Field(min_length=1, max_length=254)
    password: str = Field(min_length=1, max_length=512)


class InviteInspectRequest(BaseModel):
    token: str = Field(min_length=1, max_length=256)


class InviteActivateRequest(BaseModel):
    token: str = Field(min_length=1, max_length=256)
    password: str


class CreateInviteRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    email: str = Field(min_length=3, max_length=254)


class UpdateUserRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    active: Literal[False]


class UserScopeRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    mode: Literal["all", "limited"]
    client_ids: list[int] = Field(default_factory=list, max_length=1000)
    include_unassigned: bool = False


class WorkspaceAuth:
    """Binds workspace authentication dependencies and HTTP routes to the FastAPI app."""

    def __init__(self, get_db, get_data_dir):
        self.get_db = get_db
        self.get_data_dir = get_data_dir

    def _limiter(self, request: Request) -> RateLimiter:
        limiter = getattr(request.app.state, "auth_limiter", None)
        if limiter is None:
            limiter = RateLimiter()
            request.app.state.auth_limiter = limiter
        return limiter

    def _client_ip(self, request: Request) -> str:
        return request.client.host if request.client else "unknown"

    def init_lifespan(self, app, conn) -> None:
        init_auth_schema(conn)
        ensure_bootstrap_token(self.get_data_dir(), conn)
        app.state.auth_limiter = RateLimiter()

    def _create_session(self, conn, user_id: int, old_cookie: str | None = None) -> str:
        now_dt = utc_now()
        now_str = iso_utc(now_dt)
        expires_str = iso_utc(now_dt + SESSION_TTL)
        if old_cookie:
            conn.execute("DELETE FROM sessions WHERE token_hash=?", (token_hash(old_cookie),))
        conn.execute("DELETE FROM sessions WHERE expires_at <= ?", (now_str,))
        raw_token = secrets.token_urlsafe(32)
        conn.execute(
            "INSERT INTO sessions(token_hash, user_id, created_at, expires_at, last_seen_at) VALUES (?,?,?,?,?)",
            (token_hash(raw_token), user_id, now_str, expires_str, now_str),
        )
        return raw_token

    def _session_user(self, conn, raw_cookie: str | None) -> dict | None:
        if not raw_cookie:
            return None
        digest = token_hash(raw_cookie)
        row = conn.execute(
            """SELECT u.id, u.email, u.role, u.active, u.created_at, u.modern_default, s.expires_at
               FROM sessions s
               JOIN users u ON u.id = s.user_id
               WHERE s.token_hash = ?""",
            (digest,),
        ).fetchone()
        if row is None:
            return None
        if row["active"] != 1 or row["expires_at"] <= iso_utc(utc_now()):
            conn.execute("DELETE FROM sessions WHERE token_hash=?", (digest,))
            return None
        return serialize_session_user(row)

    def _workspace_domain(self, conn) -> str | None:
        row = conn.execute("SELECT domain FROM workspace WHERE id=1").fetchone()
        return row["domain"] if row else None

    def require_member(self, request: Request) -> dict:
        raw_cookie = request.cookies.get(SESSION_COOKIE)
        with self.get_db() as conn:
            user = self._session_user(conn, raw_cookie)
        if user is None:
            raise HTTPException(401, "请先登录工作区")
        return user

    def require_member_or_device(self, request: Request) -> dict:
        # Paired phones arrive through device_app after Bearer token validation.
        if request.scope.get("billdesk_device"):
            info = request.scope.get("billdesk_device_info") or {}
            return {
                "device": True,
                "device_id": info.get("id"),
                "device_name": info.get("name", ""),
                "id": info.get("owner_user_id"),
                "email": info.get("owner_email", ""),
                "role": "device",
            }
        user = self.require_member(request)
        return {**user, "device": False, "device_id": None, "device_name": ""}

    def require_mobile_device(self, request: Request) -> dict:
        if request.scope.get("billdesk_device"):
            info = request.scope.get("billdesk_device_info") or {}
            return {
                "device": True,
                "device_id": info.get("id"),
                "device_name": info.get("name", ""),
                "id": info.get("owner_user_id"),
                "email": info.get("owner_email", ""),
                "role": "device",
            }
        self.require_member(request)
        raise HTTPException(403, "仅限已配对手机设备提交")

    def require_admin(self, request: Request) -> dict:
        if request.scope.get("billdesk_device"):
            raise HTTPException(403, "仅管理员可执行此操作")
        user = self.require_member(request)
        if user["role"] != "admin":
            raise HTTPException(403, "仅管理员可执行此操作")
        return user

    def register_routes(self, app) -> None:
        @app.get("/api/auth/status")
        def auth_status(request: Request, response: Response):
            raw_cookie = request.cookies.get(SESSION_COOKIE)
            with self.get_db() as conn:
                initialized = conn.execute("SELECT 1 FROM users LIMIT 1").fetchone() is not None
                user = self._session_user(conn, raw_cookie)
                domain = self._workspace_domain(conn) if user is not None else None
            if raw_cookie and user is None:
                clear_session_cookie(response, request)
            workspace = None
            if user is not None and domain:
                origin, _ = resolve_web_origin(request)
                workspace = {"domain": domain, "web_origin": origin}
            return {
                "initialized": initialized,
                "authenticated": user is not None,
                "user": user,
                "workspace": workspace,
            }

        @app.post("/api/auth/setup")
        def auth_setup(body: SetupRequest, request: Request, response: Response):
            limiter = self._limiter(request)
            ip = self._client_ip(request)
            limiter.check(f"setup:{ip}", 10)
            data_dir = self.get_data_dir()

            with self.get_db() as conn:
                if conn.execute("SELECT 1 FROM users LIMIT 1").fetchone() is not None:
                    raise HTTPException(409, "工作区已完成初始化，请直接登录")

            expected = read_bootstrap_token(data_dir)
            supplied = body.bootstrap_token.strip()
            if not expected or not supplied.isascii() or not hmac.compare_digest(supplied, expected):
                limiter.record(f"setup:{ip}")
                raise HTTPException(403, "初始化令牌无效，请查看数据目录中的 bootstrap.token")

            email, domain = normalize_email(body.email)
            password = validate_password(body.password)
            internal_name = email.split("@", 1)[0][:80]
            password_hash = hash_password(password)
            now_str = iso_utc(utc_now())

            with self.get_db() as conn:
                conn.execute("BEGIN IMMEDIATE")
                if conn.execute("SELECT 1 FROM users LIMIT 1").fetchone() is not None:
                    raise HTTPException(409, "工作区已完成初始化，请直接登录")
                expected_inner = read_bootstrap_token(data_dir)
                if not expected_inner or not hmac.compare_digest(supplied, expected_inner):
                    limiter.record(f"setup:{ip}")
                    raise HTTPException(403, "初始化令牌无效，请查看数据目录中的 bootstrap.token")
                conn.execute("DELETE FROM workspace WHERE id=1")
                conn.execute("INSERT INTO workspace(id, domain, created_at) VALUES (1, ?, ?)", (domain, now_str))
                res = conn.execute(
                    """INSERT INTO users(email, name, role, password_hash, active, created_at, last_login_at)
                       VALUES (?, ?, 'admin', ?, 1, ?, ?)""",
                    (email, internal_name, password_hash, now_str, now_str),
                )
                user_id = res.lastrowid
                raw_token = self._create_session(conn, user_id, request.cookies.get(SESSION_COOKIE))
                user = serialize_session_user(
                    conn.execute("SELECT id, email, role, created_at, modern_default FROM users WHERE id=?", (user_id,)).fetchone()
                )

            remove_bootstrap_token(data_dir)
            limiter.clear(f"setup:{ip}")
            set_session_cookie(response, request, raw_token)
            origin, _ = resolve_web_origin(request)
            return {"user": user, "workspace": {"domain": domain, "web_origin": origin}}

        @app.post("/api/auth/login")
        def auth_login(body: LoginRequest, request: Request, response: Response):
            limiter = self._limiter(request)
            ip = self._client_ip(request)
            limiter.check(f"login_ip:{ip}", 30)

            try:
                email, _ = normalize_email(body.email)
            except HTTPException:
                verify_password(body.password, _DUMMY_HASH)
                limiter.record(f"login_ip:{ip}")
                raise HTTPException(401, "企业邮箱或密码不正确")

            limiter.check(f"login_acct:{ip}:{email}", 10)

            with self.get_db() as conn:
                if conn.execute("SELECT 1 FROM users LIMIT 1").fetchone() is None:
                    raise HTTPException(409, "工作区尚未初始化，请先使用初始化令牌创建管理员账号")
                row = conn.execute(
                    "SELECT id, email, role, password_hash, active FROM users WHERE email=?",
                    (email,),
                ).fetchone()

            if row is None or len(body.password) > MAX_PASSWORD_LEN:
                verify_password("invalid-length-guard", _DUMMY_HASH)
                limiter.record(f"login_ip:{ip}")
                limiter.record(f"login_acct:{ip}:{email}")
                raise HTTPException(401, "企业邮箱或密码不正确")

            if not verify_password(body.password, row["password_hash"]):
                limiter.record(f"login_ip:{ip}")
                limiter.record(f"login_acct:{ip}:{email}")
                raise HTTPException(401, "企业邮箱或密码不正确")

            if row["active"] != 1:
                raise HTTPException(403, "该账号已被停用，请联系管理员")

            limiter.clear(f"login_acct:{ip}:{email}")
            now_str = iso_utc(utc_now())
            with self.get_db() as conn:
                conn.execute("BEGIN IMMEDIATE")
                fresh = conn.execute(
                    "SELECT id, email, role, active, created_at, modern_default FROM users WHERE id=?",
                    (row["id"],),
                ).fetchone()
                if fresh is None or fresh["active"] != 1:
                    raise HTTPException(403, "该账号已被停用，请联系管理员")
                conn.execute("UPDATE users SET last_login_at=? WHERE id=?", (now_str, fresh["id"]))
                raw_token = self._create_session(conn, fresh["id"], request.cookies.get(SESSION_COOKIE))
                domain = self._workspace_domain(conn) or ""
                user = serialize_session_user(fresh)

            set_session_cookie(response, request, raw_token)
            origin, _ = resolve_web_origin(request)
            return {"user": user, "workspace": {"domain": domain, "web_origin": origin}}

        @app.post("/api/auth/logout")
        def auth_logout(request: Request, response: Response):
            raw_cookie = request.cookies.get(SESSION_COOKIE)
            if raw_cookie:
                with self.get_db() as conn:
                    conn.execute("DELETE FROM sessions WHERE token_hash=?", (token_hash(raw_cookie),))
            clear_session_cookie(response, request)
            return {"ok": True}

        @app.post("/api/auth/invite/inspect")
        def invite_inspect(body: InviteInspectRequest, request: Request):
            limiter = self._limiter(request)
            ip = self._client_ip(request)
            limiter.check(f"invite:{ip}", 15)
            raw_token = body.token.strip()
            now_str = iso_utc(utc_now())

            with self.get_db() as conn:
                row = conn.execute(
                    """SELECT i.email, i.expires_at, i.used_at, i.revoked_at, w.domain
                       FROM user_invites i
                       JOIN workspace w ON w.id = 1
                       WHERE i.token_hash = ?""",
                    (token_hash(raw_token),),
                ).fetchone()
                existing = (
                    conn.execute("SELECT 1 FROM users WHERE email=?", (row["email"],)).fetchone()
                    if row is not None
                    else None
                )

            if (
                row is None
                or row["used_at"]
                or row["revoked_at"]
                or row["expires_at"] <= now_str
                or existing is not None
            ):
                limiter.record(f"invite:{ip}")
                raise HTTPException(404, "邀请链接无效或已过期，请联系管理员重新生成")

            return {
                "email": row["email"],
                "role": "member",
                "domain": row["domain"],
                "expires_at": row["expires_at"],
            }

        @app.post("/api/auth/invite/activate")
        def invite_activate(body: InviteActivateRequest, request: Request, response: Response):
            limiter = self._limiter(request)
            ip = self._client_ip(request)
            limiter.check(f"invite:{ip}", 15)
            raw_token = body.token.strip()
            digest = token_hash(raw_token)
            now_str = iso_utc(utc_now())

            with self.get_db() as conn:
                row = conn.execute(
                    """SELECT id, email, expires_at, used_at, revoked_at
                       FROM user_invites
                       WHERE token_hash = ?""",
                    (digest,),
                ).fetchone()
                if row is None or row["used_at"] or row["revoked_at"] or row["expires_at"] <= now_str:
                    limiter.record(f"invite:{ip}")
                    raise HTTPException(404, "邀请链接无效或已过期，请联系管理员重新生成")
                if conn.execute("SELECT 1 FROM users WHERE email=?", (row["email"],)).fetchone() is not None:
                    raise HTTPException(409, "该邮箱已激活，请直接登录")

            # Validate password and compute scrypt hash outside the SQLite write transaction.
            password = validate_password(body.password)
            password_hash = hash_password(password)

            with self.get_db() as conn:
                conn.execute("BEGIN IMMEDIATE")
                now_str = iso_utc(utc_now())
                fresh = conn.execute(
                    """SELECT id, email, expires_at, used_at, revoked_at
                       FROM user_invites
                       WHERE token_hash = ?""",
                    (digest,),
                ).fetchone()
                if fresh is None or fresh["used_at"] or fresh["revoked_at"] or fresh["expires_at"] <= now_str:
                    limiter.record(f"invite:{ip}")
                    raise HTTPException(404, "邀请链接无效或已过期，请联系管理员重新生成")
                if conn.execute("SELECT 1 FROM users WHERE email=?", (fresh["email"],)).fetchone() is not None:
                    raise HTTPException(409, "该邮箱已激活，请直接登录")

                consumed = conn.execute(
                    "UPDATE user_invites SET used_at=? WHERE id=? AND used_at IS NULL AND revoked_at IS NULL",
                    (now_str, fresh["id"]),
                )
                if consumed.rowcount != 1:
                    raise HTTPException(404, "邀请链接无效或已过期，请联系管理员重新生成")

                internal_name = fresh["email"].split("@", 1)[0][:80]
                created = conn.execute(
                    """INSERT INTO users(email, name, role, password_hash, active, created_at, last_login_at)
                       VALUES (?, ?, 'member', ?, 1, ?, ?)""",
                    (fresh["email"], internal_name, password_hash, now_str, now_str),
                )
                user_id = created.lastrowid
                raw_session = self._create_session(conn, user_id, request.cookies.get(SESSION_COOKIE))
                domain = self._workspace_domain(conn) or ""
                user = serialize_session_user(
                    conn.execute("SELECT id, email, role, created_at, modern_default FROM users WHERE id=?", (user_id,)).fetchone()
                )

            limiter.clear(f"invite:{ip}")
            set_session_cookie(response, request, raw_session)
            origin, _ = resolve_web_origin(request)
            return {"user": user, "workspace": {"domain": domain, "web_origin": origin}}

        @app.get("/api/admin/members")
        def admin_members(request: Request, _admin: dict = Depends(self.require_admin)):
            now_str = iso_utc(utc_now())
            with self.get_db() as conn:
                domain = self._workspace_domain(conn) or ""
                users = conn.execute(
                    """SELECT id, email, role, active, created_at, deactivated_at, last_login_at
                       FROM users
                       ORDER BY active DESC, id ASC"""
                ).fetchall()
                invites = conn.execute(
                    """SELECT id, email, created_at, expires_at, used_at, revoked_at
                       FROM user_invites
                       ORDER BY id DESC"""
                ).fetchall()
                scopes = {row["id"]: user_scope_record(conn, row["id"]) for row in users}
            origin, configured = resolve_web_origin(request)
            return {
                "workspace": {
                    "domain": domain,
                    "web_origin": origin,
                    "configured_web_origin": configured,
                },
                "users": [{**serialize_user(row), "client_scope": scopes[row["id"]]} for row in users],
                "invites": [serialize_invite(row, now_str) for row in invites],
            }

        @app.post("/api/admin/invites")
        def admin_create_invite(
            body: CreateInviteRequest,
            request: Request,
            admin: dict = Depends(self.require_admin),
        ):
            email, domain = normalize_email(body.email)
            now_dt = utc_now()
            now_str = iso_utc(now_dt)
            expires_str = iso_utc(now_dt + INVITE_TTL)
            raw_token = secrets.token_urlsafe(32)
            digest = token_hash(raw_token)

            with self.get_db() as conn:
                conn.execute("BEGIN IMMEDIATE")
                ws_domain = self._workspace_domain(conn)
                if not ws_domain:
                    raise HTTPException(409, "工作区尚未完成初始化")
                if domain != ws_domain:
                    raise HTTPException(422, f"仅可邀请当前企业域（{ws_domain}）下的邮箱")
                if conn.execute("SELECT 1 FROM users WHERE email=?", (email,)).fetchone() is not None:
                    raise HTTPException(409, "该邮箱已存在账号，请在成员列表中管理")
                # Revoke older unredeemed links for the same email so only the latest link works.
                conn.execute(
                    "UPDATE user_invites SET revoked_at=? WHERE email=? AND used_at IS NULL AND revoked_at IS NULL",
                    (now_str, email),
                )
                res = conn.execute(
                    """INSERT INTO user_invites(email, name, role, token_hash, created_by, created_at, expires_at)
                       VALUES (?, '', 'member', ?, ?, ?, ?)""",
                    (email, digest, admin["id"], now_str, expires_str),
                )
                invite_id = res.lastrowid

            origin, _ = resolve_web_origin(request)
            invite_url = f"{origin}/#invite={raw_token}"
            return {
                "id": invite_id,
                "email": email,
                "role": "member",
                "expires_at": expires_str,
                "web_origin": origin,
                "token": raw_token,
                "invite_url": invite_url,
            }

        @app.delete("/api/admin/invites/{invite_id}")
        def admin_revoke_invite(invite_id: int, _admin: dict = Depends(self.require_admin)):
            now_str = iso_utc(utc_now())
            with self.get_db() as conn:
                conn.execute("BEGIN IMMEDIATE")
                row = conn.execute(
                    "SELECT id, used_at, revoked_at FROM user_invites WHERE id=?",
                    (invite_id,),
                ).fetchone()
                if row is None:
                    raise HTTPException(404, "未找到该邀请记录")
                if row["used_at"]:
                    raise HTTPException(409, "该邀请已激活，无法撤回")
                if not row["revoked_at"]:
                    conn.execute("UPDATE user_invites SET revoked_at=? WHERE id=?", (now_str, invite_id))
            return {"ok": True}

        @app.patch("/api/admin/users/{user_id}")
        def admin_update_user(
            user_id: int,
            _body: UpdateUserRequest,
            admin: dict = Depends(self.require_admin),
        ):
            now_str = iso_utc(utc_now())
            with self.get_db() as conn:
                conn.execute("BEGIN IMMEDIATE")
                target = conn.execute(
                    """SELECT id, email, role, active, created_at, deactivated_at, last_login_at
                       FROM users WHERE id=?""",
                    (user_id,),
                ).fetchone()
                if target is None:
                    raise HTTPException(404, "未找到该成员")
                if user_id == admin["id"]:
                    raise HTTPException(400, "不能停用当前登录的管理员账号")
                if target["active"] == 1 and target["role"] == "admin":
                    others = conn.execute(
                        "SELECT COUNT(*) FROM users WHERE role='admin' AND active=1 AND id != ?",
                        (user_id,),
                    ).fetchone()[0]
                    if others == 0:
                        raise HTTPException(409, "工作区至少需要保留一位在用管理员")

                conn.execute("UPDATE users SET active=0, deactivated_at=? WHERE id=? AND active=1",
                             (now_str, user_id))
                # Immediate session revocation ensures deactivated members lose access right away.
                conn.execute("DELETE FROM sessions WHERE user_id=?", (user_id,))
                conn.execute(
                    "UPDATE user_invites SET revoked_at=? WHERE email=? AND used_at IS NULL AND revoked_at IS NULL",
                    (now_str, target["email"]),
                )
                updated = conn.execute(
                    """SELECT id, email, role, active, created_at, deactivated_at, last_login_at
                       FROM users WHERE id=?""",
                    (user_id,),
                ).fetchone()
            return {"user": serialize_user(updated)}

        @app.put("/api/admin/users/{user_id}/scope")
        def admin_update_user_scope(
            user_id: int,
            body: UserScopeRequest,
            _admin: dict = Depends(self.require_admin),
        ):
            ids = sorted(set(body.client_ids))
            with self.get_db() as conn:
                conn.execute("BEGIN IMMEDIATE")
                target = conn.execute("SELECT id, role FROM users WHERE id=?", (user_id,)).fetchone()
                if target is None:
                    raise HTTPException(404, "未找到该成员")
                if target["role"] == "admin":
                    raise HTTPException(422, "管理员始终可处理全部主体")
                if body.mode == "limited":
                    known = {row[0] for row in conn.execute("SELECT id FROM clients")} if ids else set()
                    if any(ident not in known for ident in ids):
                        raise HTTPException(422, "所选主体不存在，请刷新后重试")
                conn.execute("DELETE FROM user_client_access WHERE user_id=?", (user_id,))
                if body.mode == "limited":
                    conn.executemany(
                        "INSERT INTO user_client_access(user_id, client_id) VALUES (?, ?)",
                        [(user_id, ident) for ident in ids],
                    )
                conn.execute(
                    "UPDATE users SET client_scope=?, include_unassigned=? WHERE id=?",
                    (body.mode, 1 if body.mode == "limited" and body.include_unassigned else 0, user_id),
                )
                scope = user_scope_record(conn, user_id)
            return {"user_id": user_id, "client_scope": scope}


def create_auth(get_db, get_data_dir) -> WorkspaceAuth:
    return WorkspaceAuth(get_db, get_data_dir)
