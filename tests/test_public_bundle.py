"""Distribution checks use only generated fixtures and temporary trees."""
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))
import package_desktop as pkg
import public_bundle as public


class PublicBundleTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)

    def test_credential_and_ledger_names_are_blocked_even_when_ignored_by_git(self):
        for filename in ['ai-assist.secret', '.mail-intake.secret.0123', '.bootstrap.token.tmp',
                         '.env.local', 'Login Data', 'backup.sqlite3-wal', 'backup.db', 'Cookies',
                         'credentials.json', 'client.p12', 'session.token', 'private.key']:
            with self.subTest(filename=filename):
                path = self.root / filename
                path.touch()
                with self.assertRaises(ValueError):
                    public.inspect_tree(self.root)
                path.unlink()

    def test_binary_scan_rejects_key_material_private_paths_and_disguised_ledger(self):
        path = self.root / 'app.binary'
        home = str(Path.home()) + '/private-project'
        for data in [home.encode(), home.encode('utf-16le'), b'SQLite format 3\0',
                     b'-----BEGIN ' + b'PRIVATE KEY-----\n' + b'M' * 80,
                     b'sk-' + b'a1B' * 14, b'ghp_' + b'3F2q' * 10]:
            with self.subTest(size=len(data)):
                path.write_bytes(data if data.startswith(b'SQLite') else b'\0' * 100 + data)
                with self.assertRaises(ValueError) as caught:
                    public.inspect_tree(self.root)
                self.assertNotIn(home, str(caught.exception))
        path.write_bytes(b'-----BEGIN ' + b'PRIVATE KEY-----\0')
        public.inspect_tree(self.root)

    def test_reject_empty_tree_and_sensitive_links(self):
        with self.assertRaises(ValueError):
            public.inspect_tree(self.root)
        (self.root / 'regular').touch()
        (self.root / 'local.secret').symlink_to('regular')
        with self.assertRaises(ValueError):
            public.inspect_tree(self.root)

    def test_words_with_key_like_substrings_are_not_credentials(self):
        (self.root / 'words').write_bytes(b'task-' + b'sample' * 7 + b' EURASIA' + b'A' * 16)
        public.inspect_tree(self.root)

    def test_resource_injection_cannot_enter_package(self):
        (self.root / 'scripts').mkdir()
        (self.root / 'scripts/public-files.txt').write_text('scripts/public-files.txt\nbrowser/approved.js\n')
        (self.root / 'browser').mkdir()
        (self.root / 'browser/extra.js').touch()
        with self.assertRaises(ValueError):
            public.copy_resources(self.root, self.root / 'dest', ['browser'])

    def test_inventory_covers_nested_notices_and_verifies_signed_bytes(self):
        packages = self.root / 'runtime/lib/python3.11/site-packages'
        info = packages / 'example-1.dist-info'
        nested = info / 'licenses/BUILD_LICENSES/vendor.txt'
        nested.parent.mkdir(parents=True)
        nested.write_text('vendor')
        (info / 'METADATA').write_text('Name: example\nVersion: 1\n')
        binary = packages / 'cv2.example.so'
        binary.write_bytes(b'signed')
        public.inventory(self.root)
        inventory = json.loads((self.root / 'runtime-inventory.json').read_bytes())
        self.assertEqual(len(inventory['distributions'][0]['notices']), 1)
        binary.write_bytes(b'changed')
        with self.assertRaises(ValueError):
            public.verify_inventory(self.root)

    def test_failed_installer_scan_leaves_no_output(self):
        output = self.root / 'candidate.pkg'
        def build(app, path):
            path.write_bytes(b'package')
        with patch.object(pkg, 'build_macos_installer', side_effect=build), \
                patch.object(pkg.subprocess, 'run'), \
                patch.object(public, 'verify', side_effect=ValueError('blocked')):
            with self.assertRaises(ValueError):
                pkg.checked_installer(self.root / 'Test.app', output)
        self.assertFalse(output.exists())

    def test_dependency_review_is_bound_to_rule_location_and_file_bytes(self):
        path = self.root / 'upstream.py'
        path.write_bytes(b'example')
        match = {'RuleID': 'generic-api-key', 'File': path.name, 'StartLine': 7}
        reviewed = {path.name: {'sha256': public.digest(path), 'lines': [7]}}
        self.assertTrue(public.reviewed_match(self.root, match, reviewed))
        for change in [{'RuleID': 'private-key'}, {'File': 'other.py'}, {'StartLine': 8}]:
            self.assertFalse(public.reviewed_match(self.root, match | change, reviewed))
        path.write_bytes(b'changed')
        self.assertFalse(public.reviewed_match(self.root, match, reviewed))

    def test_unexpected_models_or_modified_weights_abort(self):
        path = self.root / 'innocent.txt'
        path.write_bytes(b'example')
        with self.assertRaises(ValueError):
            public.check_models(self.root)
        with patch.object(public, 'MODEL_DIGESTS', {'innocent.txt': '0' * 64}):
            with self.assertRaises(ValueError):
                public.check_models(self.root)

    def test_symlinks_cannot_escape_or_mutate_external_files(self):
        source = self.root / 'source'
        source.mkdir()
        (source / 'lib').symlink_to(self.root, target_is_directory=True)
        with self.assertRaises(ValueError):
            public.inspect_tree(source)

    def test_release_packaging_requires_separate_output_and_frozen_inputs(self):
        app = self.root / 'Billdesk.app'
        app.mkdir()
        marker = app / 'Contents/Resources/backend/keep'
        marker.parent.mkdir(parents=True)
        marker.touch()
        with self.assertRaises(ValueError):
            pkg.bundle_backend('macos', app, public_opencv=self.root)
        self.assertTrue(marker.exists())

    def test_runtime_prefix_follows_moved_interpreter(self):
        config = self.root / '_sysconfigdata__darwin_darwin.py'
        old = '/build/local/python'
        config.write_text('build_time_vars = ' + repr({'prefix': old, 'BINDIR': old + '/bin', 'flag': 2}))
        public.relocate_config(config)
        text = config.read_text()
        self.assertNotIn(old, text)
        env = {}
        exec(text, env)
        self.assertEqual(env['build_time_vars']['BINDIR'], sys.base_prefix + '/bin')
        self.assertEqual(env['build_time_vars']['flag'], 2)
