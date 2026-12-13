"""Private local SQLite snapshots and transactional ledger recovery."""
import logging
import os
import re
import secrets
import sqlite3
import stat
import tempfile
import threading
from contextlib import closing, contextmanager
from datetime import datetime, timezone
from pathlib import Path

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
from fastapi import Depends, HTTPException
from fastapi.responses import JSONResponse
from pydantic import BaseModel, ConfigDict, StrictBool


API = '/api/admin/backups'
ID = re.compile(r'(\d{8}T\d{12}Z)-(auto|manual|rollback)-[0-9a-f]{16}')
STAMP = '%Y%m%dT%H%M%S%fZ'
TABLES = ('clients', 'client_rules', 'docs', 'history', 'history_actors', 'attachments',
          'aliyun_imports', 'invoice_periods', 'mail_cursor', 'mail_log', 'mail_sources',
          'default_companies', 'document_links')
LEGACY_OPTIONAL = ('default_companies', 'document_links', 'mail_sources')
CHUNK = 1024 * 1024
BUSY = '账本正在写入或备份，请稍后重试。'
INVALID = '备份校验失败或版本不兼容，未更改账本。'


class Confirmation(BaseModel):
    model_config = ConfigDict(extra='forbid')
    confirm: StrictBool
    backup_id: str


def private_file(path, create=False):
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL if create else os.O_RDONLY
    fd = os.open(path, flags | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    info = os.fstat(fd)
    if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
            or info.st_nlink != 1 or info.st_mode & 0o077):
        os.close(fd)
        raise OSError('Unsafe backup file')
    return os.fdopen(fd, 'wb' if create else 'rb')


def synced(stream):
    stream.flush()
    os.fsync(stream.fileno())


def sync_directory(path):
    fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def key(root, create):
    path = root.parent / '.ledger-backup.key'
    if create and not path.exists() and not any(root.glob('*.enc')):
        with private_file(path, True) as stream:
            stream.write(secrets.token_bytes(32))
            synced(stream)
        sync_directory(root.parent)
    with private_file(path) as stream:
        value = stream.read(33)
        if len(value) != 32:
            raise OSError('Invalid backup key')
        return value


def transform(source, target, secret, identity, decrypt=False):
    # Bind the timestamp, kind and random identifier to the authenticated ciphertext.
    if decrypt:
        end = source.seek(0, os.SEEK_END) - 16
        if end < 12:
            raise ValueError('Truncated snapshot')
        source.seek(end)
        tag = source.read(16)
        source.seek(0)
        cipher = Cipher(algorithms.AES(secret), modes.GCM(source.read(12), tag)).decryptor()
    else:
        end = os.fstat(source.fileno()).st_size
        nonce = secrets.token_bytes(12)
        target.write(nonce)
        cipher = Cipher(algorithms.AES(secret), modes.GCM(nonce)).encryptor()
    cipher.authenticate_additional_data(identity.encode('ascii'))
    while source.tell() < end:
        chunk = source.read(min(CHUNK, end - source.tell()))
        if not chunk:
            raise ValueError('Truncated snapshot')
        target.write(cipher.update(chunk))
    target.write(cipher.finalize())
    if not decrypt:
        target.write(cipher.tag)
    synced(target)


def validate(conn, schema):
    if conn.execute(f'PRAGMA {schema}.integrity_check').fetchone()[0] != 'ok' or conn.execute(
            f'PRAGMA {schema}.foreign_key_check').fetchone():
        raise ValueError('Ledger integrity check failed')
    if conn.execute(f"SELECT 1 FROM {schema}.docs WHERE status='processing' LIMIT 1").fetchone():
        raise HTTPException(409, '请等待单据识别完成后重试。')


def entries(root):
    result = []
    for path in sorted(root.glob('*.enc'), reverse=True):
        match = ID.fullmatch(path.stem)
        if not match or not stat.S_ISREG(path.lstat().st_mode):
            continue
        try:
            stamp = datetime.strptime(match[1], STAMP).replace(tzinfo=timezone.utc)
        except ValueError:
            continue
        result.append(dict(id=path.stem, kind=match[2], created=stamp.isoformat(), size=path.lstat().st_size))
    return result


def missing_snapshot_tables(conn):
    # Never rewind account permissions, sessions, device tokens or external submissions.
    for table in ('workspace', 'odoo_vendor_bill_audits', 'odoo_source'):
        for a, b in [('main', 'snapshot'), ('snapshot', 'main')]:
            if conn.execute(f'SELECT * FROM {a}.{table} EXCEPT SELECT * FROM {b}.{table} LIMIT 1').fetchone():
                raise HTTPException(409, '工作区或外部记账记录已变化，无法安全恢复。')
    missing = set()
    for table in TABLES:
        live, saved = [[tuple(row) for row in conn.execute(f'PRAGMA {schema}.table_info({table})')]
                       for schema in ('main', 'snapshot')]
        if live and not saved and table in LEGACY_OPTIONAL:
            missing.add(table)
        elif not live or live != saved:
            raise ValueError('Schema mismatch')
    return missing


def replace_rows(conn, missing):
    # An identifier reused for a different client must not inherit access grants.
    conn.execute('''DELETE FROM user_client_access WHERE NOT EXISTS (
        SELECT 1 FROM main.clients c JOIN snapshot.clients s USING(id)
        WHERE c.id=user_client_access.client_id AND c.created=s.created
        AND c.name=s.name AND c.tax_id=s.tax_id)''')
    revision = conn.execute('SELECT coalesce(max(revision),0)+1 FROM main.docs').fetchone()[0]
    for table in reversed(TABLES):
        conn.execute(f'DELETE FROM main.{table}')
    for table in TABLES:
        if table in missing:
            continue
        # History actors refer to implicit rowids, including gaps.
        dest, source = ('(rowid,doc,stamp,action,fields)', 'rowid,*') if table == 'history' else ('', '*')
        conn.execute(f'INSERT INTO main.{table}{dest} SELECT {source} FROM snapshot.{table}')
    conn.execute('UPDATE main.docs SET revision=revision+?', (revision,))
    validate(conn, 'main')


class Backups:
    def __init__(self, db, data, mail):
        self.db, self.data, self.mail = db, data, mail
        self.operation = threading.Lock()
        self.guard = threading.Lock()
        self.active = 0
        self.restoring = False
        self.auto_failed = False

    @contextmanager
    def storage(self):
        if not self.operation.acquire(False):
            raise HTTPException(409, BUSY)
        try:
            data = self.data()
            info = data.stat()
            if info.st_uid != os.geteuid() or info.st_mode & 0o022:
                raise OSError('Unsafe backup key directory')
            root = data / 'backups'
            root.mkdir(mode=0o700, exist_ok=True)
            info = root.lstat()
            if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o077:
                raise OSError('Unsafe backup directory')
            yield root
        except (InvalidTag, ValueError, sqlite3.DatabaseError) as exc:
            raise HTTPException(409, INVALID) from exc
        except OSError as exc:
            raise HTTPException(503, '请检查本机备份目录、密钥权限和可用空间。') from exc
        finally:
            self.operation.release()

    def create(self, root, kind):
        identity = datetime.now(timezone.utc).strftime(STAMP) + '-' + kind + '-' + secrets.token_hex(8)
        secret = key(root, True)
        with tempfile.TemporaryDirectory(dir=root) as work:
            plain, sealed = Path(work) / 'ledger', Path(work) / 'sealed'
            private_file(plain, True).close()
            with self.db() as live, closing(sqlite3.connect(plain)) as copy:
                live.backup(copy, pages=256)
                validate(copy, 'main')
            with plain.open('rb') as source, private_file(sealed, True) as target:
                transform(source, target, secret, identity)
            sealed.rename(root / (identity + '.enc'))
            sync_directory(root)
        return identity

    def automatic(self):
        if (self.data() / '.maintenance-readonly').exists():
            return
        try:
            with self.storage() as root:
                today = datetime.now(timezone.utc).strftime('%Y%m%d')
                snapshots = [item for item in entries(root) if item['kind'] == 'auto']
                if any(item['id'].startswith(today) for item in snapshots):
                    key(root, False)
                else:
                    with self.db() as conn:
                        if not conn.execute('SELECT 1 FROM workspace').fetchone():
                            return
                    self.create(root, 'auto')
                    snapshots = [item for item in entries(root) if item['kind'] == 'auto']
                for item in snapshots[14:]:
                    (root / (item['id'] + '.enc')).unlink()
                self.auto_failed = False
        except Exception:
            self.auto_failed = True
            logging.exception('Automatic ledger backup deferred')

    @contextmanager
    def running(self):
        stop = threading.Event()

        def poll():
            while not stop.wait(3600):
                self.automatic()

        self.auto_failed = False
        self.automatic()
        thread = threading.Thread(target=poll, daemon=True, name='ledger-backup')
        thread.start()
        try:
            yield
        finally:
            stop.set()
            thread.join()

    def restore(self, root, identity):
        if not ID.fullmatch(identity):
            raise HTTPException(404, '未找到备份。')
        path = root / (identity + '.enc')
        if not path.exists() or path.is_symlink():
            raise HTTPException(404, '未找到备份。')
        with tempfile.TemporaryDirectory(dir=root) as work, self.db() as conn:
            plain = Path(work) / 'ledger'
            with private_file(path) as source, private_file(plain, True) as target:
                transform(source, target, key(root, False), identity, True)
            conn.execute('ATTACH DATABASE ? AS snapshot', (str(plain),))
            conn.execute('BEGIN IMMEDIATE')
            validate(conn, 'snapshot')
            missing = missing_snapshot_tables(conn)
            # A separate WAL reader captures the committed state under this writer lock.
            safety = self.create(root, 'rollback')
            replace_rows(conn, missing)
            conn.commit()
            return {'rollback_id': safety}

    async def gate(self, request, call_next):
        with self.guard:
            if self.restoring:
                return JSONResponse({'detail': BUSY}, status_code=409)
            self.active += 1
        try:
            return await call_next(request)
        finally:
            with self.guard:
                self.active -= 1

    def register(self, app, auth):
        app.middleware('http')(self.gate)

        @app.get(API)
        def listing(_admin: dict = Depends(auth.require_admin)):
            with self.storage() as root:
                return {'backups': entries(root), 'auto_failed': self.auto_failed}

        @app.post(API)
        def manual(_admin: dict = Depends(auth.require_admin)):
            with self.storage() as root:
                return {'id': self.create(root, 'manual')}

        @app.post(API + '/{identity}/restore')
        def restore(identity: str, body: Confirmation, _admin: dict = Depends(auth.require_admin)):
            if not body.confirm or body.backup_id != identity:
                raise HTTPException(400, '请确认要恢复的备份。')
            with self.storage() as root:
                with self.guard:
                    if self.active != 1 or not self.mail._lock.acquire(False):
                        raise HTTPException(409, BUSY)
                    self.restoring = True
                try:
                    return self.restore(root, identity)
                finally:
                    self.mail._lock.release()
                    with self.guard:
                        self.restoring = False
