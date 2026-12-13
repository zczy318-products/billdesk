"""Publication checks use isolated source trees, indexes and synthetic inputs."""
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = 'scripts/public_source.py'
MANIFEST = 'scripts/public-files.txt'
HOOK = '.githooks/pre-commit'


class PublicationTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name).resolve()
        self.root = self.base / 'source'
        self.output = self.base / 'candidate.zip'
        self.names = [MANIFEST, SCRIPT, HOOK, 'main.py']
        for name in (SCRIPT, HOOK, '.gitignore'):
            (self.root / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(ROOT / name, self.root / name)
        self.source = self.root / 'main.py'
        self.source.write_text('print(42)\n')
        self.manifest = self.root / MANIFEST
        self.write_list()
        self.env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
        self.env.update(GIT_CONFIG_NOSYSTEM='1', GIT_CONFIG_GLOBAL=os.devnull)

    def write_list(self, *extra):
        self.manifest.write_text('\n'.join(self.names + list(extra)) + '\n')

    def invoke(self, *args, root=None, ok=True, hook=False):
        cwd = root or self.root
        cmd = [str(cwd / HOOK)] if hook else [sys.executable, '-I', SCRIPT, *args]
        result = subprocess.run(cmd, cwd=cwd, env=self.env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0 if ok else 1, result.stderr if ok else None)
        return result.stdout + result.stderr

    def git(self, *args):
        return subprocess.check_output(['git', *args], cwd=self.root, env=self.env, stderr=subprocess.DEVNULL)

    def test_manifest_covers_publication_tools_and_excludes_private_material(self):
        names = (ROOT / MANIFEST).read_text().splitlines()
        self.assertEqual(len(set(names)), len(names))
        for name in (SCRIPT, MANIFEST, HOOK, '.gitignore', '.github/workflows/security.yml',
                     'tests/test_public_source.py', 'docs/source-publication.md', 'LICENSE'):
            self.assertIn(name, names)
        self.assertFalse(any(n.startswith(('docs/internal/', 'docs/research/', 'scripts/installers/',
                                           'PRE_ERP_HANDOFF', '.git/')) for n in names))

    def test_enterprise_build_cannot_be_exported_with_a_community_manifest(self):
        (self.root / 'scripts/enterprise-resources.txt').write_text('browser/example.js\n')
        self.assertIn('enterprise', self.invoke('--output', self.output, ok=False))
        self.assertFalse(self.output.exists())

    def test_exact_root_and_round_trip_with_real_gitleaks(self):
        for name in ('.git/config', 'docs/internal/note.md', 'scripts/unreviewed.py', 'bootstrap.token'):
            path = self.root / name
            path.parent.mkdir(exist_ok=True, parents=True)
            path.write_text('excluded')
        self.source.write_text('print(43)\n')
        self.invoke('--output', self.output)
        unpacked = self.base / 'unpacked'
        with zipfile.ZipFile(self.output) as archive:
            self.assertCountEqual(archive.namelist(), self.names)
            self.assertEqual(archive.read('main.py'), self.source.read_bytes())
            self.assertTrue(archive.getinfo(HOOK).external_attr >> 16 & 0o111)
            archive.extractall(unpacked)
        self.invoke('--output', self.base / 'again.zip', root=unpacked)

    def test_no_overwrite_or_unsafe_destination(self):
        self.output.write_bytes(b'original')
        for path in (self.output, 'relative.zip', self.root / 'inside.zip', self.base / 'wrong.txt'):
            with self.subTest(path=path):
                self.invoke('--output', path, ok=False)
        self.assertEqual(self.output.read_bytes(), b'original')

    def test_invalid_duplicate_missing_or_forbidden_paths(self):
        for name in ('', 'main.py', 'MAIN.py', './main.py', '../escape', '/absolute', 'a//b',
                     'docs/*.md', 'a\\b', 'scripts', 'missing', '.git/config', '.secret',
                     'docs/internal/a.md', 'docs/research/a.md', 'scripts/installers/page.html',
                     'PRE_ERP_HANDOFF.md', 'bootstrap.token', 'db.sqlite-wal', 'old.bak',
                     'cookies.txt', 'credentials.json', 'cert.P12', 'history.bundle', 'copy.zip'):
            with self.subTest(name=name):
                self.write_list(name)
                log = self.invoke('--output', self.output, ok=False)
                if name not in ('missing', 'scripts'):
                    self.assertIn('Manifest line', log)
                self.assertFalse(self.output.exists())

    def test_symlink_file_and_directory(self):
        (self.root / 'copy').symlink_to(self.source)
        (self.root / 'alias').symlink_to(self.root / 'scripts', target_is_directory=True)
        for name in ('copy', 'alias/public_source.py'):
            self.write_list(name)
            self.assertIn('symlinks', self.invoke(ok=False))

    def test_supplemental_checks_do_not_echo_matches(self):
        marker = 'sensitive' + 'Marker123'
        for line in ('DEVELOPMENT_TEAM = ' + 'A' * 10 + ';', 'api_key = ' + repr(marker), 'ACCESS_KEY_SECRET=' + marker,
                     'token: ' + repr(marker), '/Us' + 'ers/' + marker + '/project',
                     '/ho' + 'me/' + marker, 'C:' + '\\Users\\' + marker,
                     'sk' + '-' + marker + '123456789'):
            self.source.write_text(line)
            log = self.invoke('--output', self.output, ok=False)
            self.assertIn('source line 1', log)
            self.assertNotIn(marker, log)
            self.assertFalse(self.output.exists())

    def test_translation_keys_are_not_credential_fields(self):
        self.source.write_text('{"Enter a token": "Label for token entry"}')
        self.invoke()
        self.source.write_text('{"token": "' + 'opaque' + 'Value123"}')
        self.assertIn('credential', self.invoke(ok=False))

    def test_binary_metadata_and_disguised_ledger(self):
        self.write_list('badge.png')
        badge = self.root / 'badge.png'
        badge.write_bytes(b'SQLite format 3\0')
        self.assertIn('database', self.invoke(ok=False))
        badge.write_bytes(('/Us' + 'ers/hidden/project').encode('utf-16le'))
        self.assertIn('private path', self.invoke(ok=False))

    def test_missing_or_failing_scanner_never_publishes_or_echoes(self):
        self.env['PATH'] = str(self.base)
        self.assertIn('Gitleaks', self.invoke('--output', self.output, ok=False))
        scanner = self.base / 'gitleaks'
        self.env['ARGV_LOG'] = str(self.base / 'args')
        scanner.write_text('#!/bin/sh\necho "$@" > "$ARGV_LOG"\n'
                           'echo scanner-marker\necho scanner-marker >&2\nexit 2\n')
        scanner.chmod(0o755)
        log = self.invoke('--output', self.output, ok=False)
        self.assertIn('Gitleaks', log)
        self.assertNotIn('scanner-marker', log)
        self.assertIn('--redact=100', (self.base / 'args').read_text().split())
        self.assertFalse(self.output.exists())

    def test_hook_reads_index_bytes_and_index_manifest(self):
        self.git('init', '-q')
        self.source.write_text('password = ' + repr('opaque' + 'Value123'))
        self.git('add', '--', *self.names)
        self.source.write_text('print(1)')
        self.assertIn('credential', self.invoke(hook=True, ok=False))
        self.git('add', 'main.py')
        self.source.write_text('/ho' + 'me/hidden/file')
        self.invoke(hook=True)
        self.invoke('--tracked')
        (self.root / 'extra.py').write_text('print(2)')
        self.git('add', 'extra.py')
        self.write_list('extra.py')
        self.assertIn('Unlisted', self.invoke(hook=True, ok=False))
        self.assertIn('Unlisted', self.invoke('--tracked', ok=False))
        self.git('add', MANIFEST)
        self.invoke(hook=True)

    def test_gitignore(self):
        self.git('init', '-q')
        files = ['.secret', 'ai-assist.secret', 'bootstrap.token', 'backups/a', 'ledger.bak',
                 'cookies.txt', 'credentials.json', 'server.crt', 'key.p12', '.env.local']
        self.assertCountEqual(self.git('check-ignore', '--', *files).decode().splitlines(), files)
