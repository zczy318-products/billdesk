"""Backup and recovery against the real API with a disposable ledger."""
import secrets
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import patch

from fastapi.testclient import TestClient

import app as service
from ledger_backup import API


class BackupTest(unittest.TestCase):
    def setUp(self):
        self.data = Path(self.enterContext(tempfile.TemporaryDirectory(dir='/tmp')))
        self.enterContext(patch.object(service, 'DATA', self.data))
        self.enterContext(patch.object(service, 'workers', ThreadPoolExecutor(max_workers=1)))
        self.enterContext(patch.object(service.mail, 'start'))
        self.enterContext(patch.object(service.mail, 'stop'))
        self.web = self.enterContext(TestClient(service.app, base_url='http://127.0.0.1'))
        self.web.post('/api/auth/setup', json={
            'bootstrap_token': (self.data / 'bootstrap.token').read_text().strip(),
            'email': 'admin@ledger.example.test', 'password': secrets.token_urlsafe(24),
        }).raise_for_status()
        self.root = self.data / 'backups'

    def manual(self):
        return self.web.post(API).raise_for_status().json()['id']

    def listing(self):
        return self.web.get(API).raise_for_status().json()

    def restore(self, ident, **body):
        return self.web.post(f'{API}/{ident}/restore', json={'confirm': True, 'backup_id': ident, **body})

    def rows(self, sql):
        with service.db() as conn:
            return [tuple(row) for row in conn.execute(sql)]

    def seed(self):
        with service.db() as conn:
            conn.executemany('INSERT INTO clients(id,name,created) VALUES (?,?,?)',
                             [(1, 'First Company', 'original'), (2, 'Second Company', 'original')])
            conn.execute('INSERT INTO default_companies VALUES (1,1)')
            conn.executemany('INSERT INTO docs(id,content,status,revision) VALUES (?,?,?,?)',
                             [(1, b'original invoice', 'review', 3), (2, b'original receipt', 'review', 1)])
            conn.execute("INSERT INTO document_links VALUES (1,2,'linked',1)")
            conn.execute("INSERT INTO attachments VALUES (1,1,'digest','receipt','pdf',?,'original')",
                         (b'private attachment',))
            conn.execute("INSERT INTO history(rowid,doc,action) VALUES (5,1,'created')")
            conn.execute("INSERT INTO history_actors VALUES (5,'admin@ledger.example.test','')")
            conn.execute("INSERT INTO mail_cursor VALUES ('mailbox','INBOX',1,4)")

    def test_admin_only_and_confirmation(self):
        ident = self.manual()
        invite = self.web.post('/api/admin/invites', json={'email': 'member@ledger.example.test'})
        invite.raise_for_status()
        member = TestClient(service.app, base_url='http://127.0.0.1')
        self.addCleanup(member.close)
        member.post('/api/auth/invite/activate', json={
            'token': invite.json()['token'], 'password': secrets.token_urlsafe(24),
        }).raise_for_status()
        stranger = TestClient(service.app, base_url='http://127.0.0.1')
        device = TestClient(service.device_app)
        self.addCleanup(stranger.close)
        self.addCleanup(device.close)
        for client, status in [(stranger, 401), (member, 403), (device, 404)]:
            for method, path, options in [
                ('GET', API, {}), ('POST', API, {}),
                ('POST', f'{API}/{ident}/restore', {'json': {'confirm': True, 'backup_id': ident}}),
            ]:
                with self.subTest(status=status, method=method, path=path):
                    self.assertEqual(client.request(method, path, **options).status_code, status)
        self.assertEqual(self.restore(ident, confirm=False).status_code, 400)
        self.assertEqual(self.restore(ident, confirm='true').status_code, 422)
        self.assertEqual(self.restore(ident, backup_id='another').status_code, 400)
        self.assertEqual(self.restore('missing').status_code, 404)
        self.assertEqual(self.web.post(API, headers={'Origin': 'https://other.example.test'}).status_code, 403)
        (self.data / '.maintenance-readonly').touch()
        self.assertEqual(self.web.post(API).status_code, 503)
        self.assertEqual(self.restore(ident).status_code, 503)
        self.assertEqual([item['id'] for item in self.listing()['backups']], [ident])

    def test_restore_round_trip_and_rollback(self):
        self.seed()
        ident = self.manual()
        with service.db() as conn:
            conn.execute('UPDATE default_companies SET client_id=2')
            conn.execute("UPDATE document_links SET state='ignored', primary_id=NULL")
            conn.execute("UPDATE docs SET content=?,revision=19 WHERE id=1", (b'edited invoice',))
            conn.execute('DELETE FROM attachments')
            conn.execute('DELETE FROM history')
            conn.execute('DELETE FROM history_actors')
            conn.execute('UPDATE mail_cursor SET last_uid=8')
            conn.execute("UPDATE clients SET created='replacement' WHERE id=2")
            conn.execute("UPDATE users SET name='Current Admin', client_scope='selected' WHERE id=1")
            conn.executemany('INSERT INTO user_client_access VALUES (1,?)', [(1,), (2,)])
        rollback = self.restore(ident).raise_for_status().json()['rollback_id']
        self.assertEqual({item['kind'] for item in self.listing()['backups']}, {'manual', 'rollback'})
        self.assertEqual(self.rows('SELECT * FROM default_companies'), [(1, 1)])
        self.assertEqual(self.rows('SELECT * FROM document_links'), [(1, 2, 'linked', 1)])
        content, revision = self.rows('SELECT content,revision FROM docs WHERE id=1')[0]
        self.assertEqual(content, b'original invoice')
        self.assertGreater(revision, 19)
        self.assertEqual(self.rows('SELECT content FROM attachments'), [(b'private attachment',)])
        self.assertEqual(self.rows('SELECT rowid FROM history'), [(5,)])
        self.assertEqual(self.rows('SELECT history_rowid FROM history_actors'), [(5,)])
        self.assertEqual(self.rows('SELECT last_uid FROM mail_cursor'), [(4,)])
        self.assertEqual(self.rows('SELECT client_id FROM user_client_access'), [(1,)])
        self.assertTrue(self.web.get('/api/auth/status').json()['authenticated'])
        self.assertEqual(self.rows('SELECT name FROM users'), [('Current Admin',)])
        self.restore(rollback).raise_for_status()
        self.assertEqual(self.rows('SELECT content FROM docs WHERE id=1'), [(b'edited invoice',)])
        self.assertEqual(self.rows('SELECT * FROM default_companies'), [(1, 2)])
        self.assertEqual(self.rows('SELECT * FROM document_links'), [(1, 2, 'ignored', None)])
        self.assertEqual(self.rows('SELECT client_id FROM user_client_access'), [(1,)])

    def test_legacy_snapshot_without_new_tables(self):
        self.seed()
        with service.db() as conn:
            for table in ('default_companies', 'document_links', 'mail_sources'):
                conn.execute(f'DROP TABLE {table}')
        ident = self.manual()
        with service.db() as conn:
            conn.execute('CREATE TABLE default_companies (user_id INTEGER PRIMARY KEY, client_id INTEGER NOT NULL)')
            service.document_links.ensure_schema(conn)
            service.mail_intake.ensure_schema(conn)
            conn.execute('INSERT INTO default_companies VALUES (1,1)')
            conn.execute("INSERT INTO document_links VALUES (1,2,'linked',1)")
        self.restore(ident).raise_for_status()
        self.assertEqual(self.rows('SELECT * FROM default_companies'), [])
        self.assertEqual(self.rows('SELECT * FROM document_links'), [])
        self.assertEqual(self.rows('SELECT id FROM docs ORDER BY id'), [(1,), (2,)])

    def test_mail_history_restore_keeps_current_accounts_and_credentials(self):
        payload = dict(host='imap.example.test', username='one', password='test-app-code')
        self.web.post('/api/mail/accounts', json=payload).raise_for_status()
        with service.db() as conn:
            conn.execute("INSERT INTO mail_log(id,created,result) VALUES(1,'old','skipped')")
            conn.execute("INSERT INTO mail_sources VALUES(1,1,'one')")
        original = self.manual()
        self.web.delete('/api/mail/accounts/1').raise_for_status()
        self.web.post('/api/mail/accounts', json={**payload, 'username': 'two'}).raise_for_status()
        self.restore(original).raise_for_status()
        status = self.web.get('/api/mail/status').json()
        self.assertEqual(status['log'][0]['mailbox'], 'one')
        self.assertEqual(status['accounts'][0]['address'], 'two')
        self.assertTrue(status['accounts'][0]['configured'])
        self.assertFalse(status['accounts'][0]['log'])

    def test_private_storage_and_tampered_backup(self):
        self.seed()
        ident = self.manual()
        archive = self.root / f'{ident}.enc'
        key = self.data / '.ledger-backup.key'
        self.assertEqual(self.root.stat().st_mode & 0o777, 0o700)
        for path in (archive, key):
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        encrypted = archive.read_bytes()
        self.assertNotIn(b'SQLite format 3', encrypted)
        self.assertNotIn(b'private attachment', encrypted)
        with service.db() as conn:
            conn.execute("UPDATE document_links SET state='ignored', primary_id=NULL")
        archive.write_bytes(encrypted[:-1] + bytes([encrypted[-1] ^ 1]))
        self.assertEqual(self.restore(ident).status_code, 409)
        self.assertEqual(self.rows('SELECT state FROM document_links'), [('ignored',)])
        self.assertEqual([item['id'] for item in self.listing()['backups']], [ident])
        archive.write_bytes(b'incomplete')
        self.assertEqual(self.restore(ident).status_code, 409)
        archive.write_bytes(encrypted)
        self.data.chmod(0o770)
        self.assertEqual(self.web.post(API).status_code, 503)
        self.data.chmod(0o700)
        key.unlink()
        self.assertEqual(self.web.post(API).status_code, 503)
        self.assertFalse(key.exists())
        key.symlink_to(archive)
        self.assertEqual(self.restore(ident).status_code, 503)
        self.assertEqual(archive.read_bytes(), encrypted)

    def test_unsafe_restore_leaves_live_rows_intact(self):
        self.seed()
        ident = self.manual()
        with service.mail._lock:
            self.assertEqual(self.restore(ident).status_code, 409)
        with service.db() as conn:
            conn.execute("UPDATE docs SET status='processing' WHERE id=1")
        self.assertEqual(self.web.post(API).status_code, 409)
        self.assertEqual(self.restore(ident).status_code, 409)
        with service.db() as conn:
            conn.execute("UPDATE docs SET status='review' WHERE id=1")
            conn.execute("INSERT INTO odoo_vendor_bill_audits(doc_id,target_key,marker,state) VALUES (1,'target','marker','sent')")
        self.assertEqual(self.restore(ident).status_code, 409)
        self.assertEqual([item['id'] for item in self.listing()['backups']], [ident])
        with service.db() as conn:
            conn.execute('DELETE FROM odoo_vendor_bill_audits')
            conn.execute('UPDATE default_companies SET client_id=2')
            conn.execute("CREATE TRIGGER fail_restore BEFORE INSERT ON document_links BEGIN SELECT RAISE(ABORT,'test'); END")
        self.assertEqual(self.restore(ident).status_code, 409)
        self.assertEqual(self.rows('SELECT * FROM default_companies'), [(1, 2)])
        self.assertEqual(self.rows('SELECT * FROM document_links'), [(1, 2, 'linked', 1)])
        self.assertEqual(self.rows('SELECT revision FROM docs WHERE id=1'), [(3,)])
        self.assertEqual({item['kind'] for item in self.listing()['backups']}, {'manual', 'rollback'})

    def test_daily_retention_and_retry(self):
        manual = self.manual()
        today = datetime(2027, 1, 1, tzinfo=timezone.utc)
        with patch('ledger_backup.datetime', wraps=datetime) as clock:
            for day in range(14):
                clock.now.return_value = today + timedelta(days=day)
                service.backups.automatic()
            clock.now.return_value += timedelta(days=1)
            with patch.object(Path, 'unlink', autospec=True, side_effect=PermissionError('test')):
                with self.assertLogs(level='ERROR'):
                    service.backups.automatic()
            self.assertTrue(self.listing()['auto_failed'])
            service.backups.automatic()
            service.backups.automatic()
            data = self.listing()
            self.assertFalse(data['auto_failed'])
            dates = [item['id'][:8] for item in data['backups'] if item['kind'] == 'auto']
            self.assertEqual(dates, [(today + timedelta(days=i)).strftime('%Y%m%d') for i in range(14, 0, -1)])
            self.assertIn(manual, [item['id'] for item in data['backups']])
            (self.data / '.ledger-backup.key').unlink()
            with self.assertLogs(level='ERROR'):
                service.backups.automatic()
            self.assertTrue(self.listing()['auto_failed'])
            self.assertEqual(self.listing()['backups'], data['backups'])
            clock.now.return_value += timedelta(days=1)
            (self.data / '.maintenance-readonly').touch()
            service.backups.automatic()
            self.assertEqual(self.listing()['backups'], data['backups'])
