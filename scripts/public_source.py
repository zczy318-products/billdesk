"""Check an explicit set of public sources and optionally export a clean ZIP."""
import argparse
import json
import os
import re
import stat
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MANIFEST = 'scripts/public-files.txt'
BLOCKED_DIRS = {
    'data', 'models', 'releases', 'backup', 'backups', 'internal', 'research',
    'installers', 'history', 'unlicensed', 'private', 'node_modules', '__pycache__', 'build', 'dist',
}
BACKUP_SOURCES = {'ledger_backup.py', 'tests/test_ledger_backup.py', 'static/backups.js',
                  'mobile/lib/desktop/desktop_backups.dart'}
BLOCKED_NAME = re.compile(
    r'cookie|credential|hand[_-]?off|^backups?[.-]|(?:^|[._-])(?:secrets?|tokens?|private[_-]?key|'
    r'api[_-]?key|service[_-]?account|passwords?|id_rsa|id_ed25519|backups?|bak)(?:[._-]|$)|'
    r'^(?:key|local)\.properties$|^(?:auth|sessions?)\.(?:json|ya?ml)$|^passwd$|\.(?:db|sqlite3?)(?:-.*)?$|'
    r'\.(?:key|pem|p7b|p8|p12|pfx|crt|cer|cert|csr|der|jks|jwk|kdbx|keystore|mobileprovision|'
    r'provisionprofile|zip|tar|gz|tgz|7z|rar|bundle|patch|diff|dump|sql|log|old|orig|'
    r'eml|csv|xlsx?|ofd|docx?|dmg|pkg|exe|apk|ipa)$'
)
PRIVATE_PATH = re.compile(r'(?i)(?<!\w)(?:/(?:Users|home|Volumes|root|private/var/folders)/|[a-z]:[\\/]+Users[\\/]+)[\w.-]+')
KEY = re.compile(
    r'-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----|\b(?:AKIA|ASIA)[A-Z0-9]{16}\b|'
    r'\b(?:LTAI|sk-|gh[pousr]_|github_pat_|glpat-|AIza)[a-zA-Z0-9_-]{16,}|\b(?i:Bearer) [a-zA-Z0-9_.+/=-]{16,}'
)
ASSIGNMENT = re.compile(
    r'''(?ix)(?<![\w-])(["']?)(?:\w+_)?(?:api[_-]?key|access[_-]?key(?:[_-]?(?:id|secret))?|'''
    r'''secret(?:[_-]?key)?|token|password|passwd|private[_-]?key)\1\s*[:=]\s*'''
    r'''(?:["'`]((?!\s*\+\s)[^"'`\r\n]{8,})["'`]|([\w./+-]{8,})(?=\s*(?:\#.*)?$))'''
)


class Rejected(ValueError):
    pass


def check_name(name, number):
    parts = name.lower().split('/')
    for part in parts:
        if (not re.fullmatch(r'[a-z0-9_@+.-]+', part) or part.endswith('.')
                or part.startswith('.') and part not in {'.gitignore', '.gitattributes', '.metadata', '.github', '.githooks'}
                or part in BLOCKED_DIRS
                or BLOCKED_NAME.search(part) and name not in BACKUP_SOURCES
                or part.endswith('.pdf') and name != 'mobile/assets/samples/office.pdf'):
            raise Rejected(f'Manifest line {number}: invalid or restricted path')


def parse_manifest(data):
    entries = {}
    seen = set()
    for number, name in enumerate(data.decode('utf-8').splitlines(), 1):
        check_name(name, number)
        if name.lower() in seen:
            raise Rejected(f'Manifest line {number}: duplicate path')
        entries[name] = number
        seen.add(name.lower())
    if MANIFEST not in entries:
        raise Rejected('The manifest must list itself')
    return entries


def check_content(name, data, number):
    if data.startswith(b'SQLite format 3\0'):
        raise Rejected(f'Manifest line {number}: database content')
    if name.endswith(('.png', '.ttf', '.ico', '.pdf')):
        text = data.replace(b'\0', b'').decode('utf-8', errors='replace')
    else:
        try:
            text = data.decode('utf-8')
        except UnicodeError:
            raise Rejected(f'Manifest line {number}: invalid UTF-8') from None
        if '\x00' in text:
            raise Rejected(f'Manifest line {number}: unexpected binary data')
    for line_no, line in enumerate(text.splitlines(), 1):
        issue = f'Manifest line {number}, source line {line_no}'
        if re.search(r'\b(?:DEVELOPMENT_TEAM|DevelopmentTeam)\s*=\s*"?[A-Z0-9]{10}\b', line):
            raise Rejected(f'{issue}: personal signing team')
        if PRIVATE_PATH.search(line):
            raise Rejected(f'{issue}: private path')
        if KEY.search(line):
            raise Rejected(f'{issue}: possible embedded key')
        for match in ASSIGNMENT.finditer(line):
            _, literal, bare = match.groups()
            if bare and bare.startswith(('your_', 'os.', 'self.')):
                continue
            if name.startswith(('tests/', 'mobile/test/', 'mobile/integration_test/')) or name in {
                    'scripts/rehearse_local_update.py', 'scripts/verify_macos_app.py'}:
                if literal and re.search(r'(?i)test|sample|legacy|password|token|secret|wrong|desktop|example|mail|new', literal):
                    continue
            raise Rejected(f'{issue}: possible hard-coded credential')


def git(*args):
    return subprocess.check_output(['git', *args], cwd=ROOT, stderr=subprocess.DEVNULL)


def read_tree(name, number):
    path = ROOT / name
    if path.resolve() != path or not path.is_file():
        raise Rejected(f'Manifest line {number}: expected a regular file without symlinks')
    return path.read_bytes(), path.stat().st_mode


def collect(mode, dest):
    if os.path.lexists(ROOT / 'scripts/enterprise-resources.txt'):
        raise Rejected('Cannot publish an enterprise build as community source')
    if mode:
        index = {}
        for entry in git('ls-files', '--stage', '-z').split(b'\0')[:-1]:
            meta, path = entry.split(b'\t', 1)
            bits, oid, stage = meta.split()
            if stage != b'0':
                raise Rejected('Unmerged index entries')
            index[os.fsdecode(path)] = (int(bits, 8), oid)

        def read(name, number):
            if name not in index or not stat.S_ISREG(index[name][0]):
                raise Rejected(f'Manifest line {number}: missing or non-regular index entry')
            bits, oid = index[name]
            return git('cat-file', 'blob', oid), bits
    else:
        read = read_tree

    manifest, _ = read(MANIFEST, 0)
    entries = parse_manifest(manifest)
    selected = set(entries)
    if mode:
        selected = set(index)
        if mode == 'staged':
            changes = git('diff', '--cached', '--name-only', '--no-renames', '--diff-filter=d', '-z')
            selected = {os.fsdecode(p) for p in changes.split(b'\0')[:-1]}
            if MANIFEST in selected:
                selected.update(entries)
        if selected - entries.keys():
            raise Rejected('Unlisted file in the Git selection')
        if entries.keys() - index.keys():
            raise Rejected('Manifest contains files missing from the index')

    for name, number in entries.items():
        if name not in selected:
            continue
        data, bits = (manifest, 0o644) if name == MANIFEST else read(name, number)
        check_content(name, data, number)
        target = dest / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)
        target.chmod(0o755 if bits & 0o111 else 0o644)
    return selected


def scan(folder, reviewed=None):
    env = {k: v for k, v in os.environ.items() if not k.startswith('GITLEAKS_')}
    with tempfile.TemporaryDirectory() as tmp:
        report = Path(tmp).resolve() / 'redacted.json'
        try:
            result = subprocess.run(
                ['gitleaks', 'dir', '--redact=100', '--ignore-gitleaks-allow',
                 '--exit-code=42', '--report-format=json', '--report-path', report, '.'],
                cwd=folder, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )
        except OSError:
            raise Rejected('Gitleaks is required and could not be started') from None
        if result.returncode == 0:
            return
        if result.returncode == 42 and reviewed is not None:
            matches = json.loads(report.read_bytes())
            if matches and all(reviewed(m) for m in matches):
                return
        raise Rejected('Gitleaks found possible secrets or failed to scan (output suppressed)')


def export(folder, output, names):
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        archive = Path(tmp) / 'source.zip'
        with zipfile.ZipFile(archive, 'x', zipfile.ZIP_DEFLATED) as z:
            for name in sorted(names):
                z.write(folder / name, name)
        # Publish only a complete archive, without replacing an existing path.
        os.link(archive, output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument('--output', type=Path, help='new absolute ZIP path outside the source tree')
    group.add_argument('--staged', dest='mode', action='store_const', const='staged', help='check staged changes')
    group.add_argument('--tracked', dest='mode', action='store_const', const='tracked', help='check the entire Git index')
    args = parser.parse_args()
    output = args.output
    try:
        if output and (not output.is_absolute() or output.suffix.lower() != '.zip'
                       or ROOT in output.resolve().parents or os.path.lexists(output)):
            raise Rejected('Expected a new absolute ZIP path outside the source tree')
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            names = collect(args.mode, folder)
            scan(folder)
            if output:
                export(folder, output, names)
        print(f'Checked {len(names)} files' + (' and created ZIP' if output else ''))
        return 0
    except Rejected as exc:
        print(f'Publication blocked: {exc}', file=sys.stderr)
    except (OSError, UnicodeError, subprocess.CalledProcessError, RuntimeError):
        print('Publication blocked: check files, encoding, Git and output directory', file=sys.stderr)
    return 1


if __name__ == '__main__':
    sys.exit(main())
