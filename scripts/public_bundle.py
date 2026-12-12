"""Release-only checks and runtime preparation for Billdesk desktop packages."""
import ast
import hashlib
import json
import os
import re
import shutil
import sys
from email.parser import BytesHeaderParser
from pathlib import Path

import public_source

# Model contents are pinned individually. Files adjacent to the weights never ship.
MODEL_DIGESTS = {
    "PP-OCRv5_mobile_det/inference.json": "05feef1acb00aa4cd7362b15f7f501fc4f99d7b1fa73c1c871e0c7b1504b0f5c",
    "PP-OCRv5_mobile_det/inference.pdiparams": "afa1820cb16c1fd0dad589d0f8b389139061c1ef6d68019685fd07be997dda5b",
    "PP-OCRv5_mobile_det/inference.yml": "98069072e1b6b37d727fd9d9f11725faa46d6ea0de012f2ed26caea011c37699",
    "PP-OCRv5_mobile_rec/inference.json": "24587345250c7332d0fc6f9a44e794d078cdaeb64c302fef906f325619de2569",
    "PP-OCRv5_mobile_rec/inference.pdiparams": "2460da90875937c94db97eba74ae3d9e5d4c4c57c42f1f41531c09a26bcc771a",
    "PP-OCRv5_mobile_rec/inference.yml": "5dfeb2777f6d0db8177d8128a8acfcf6e6276dc4ac73ea3bf0dc06d6a5e85d8e",
}

SENSITIVE = re.compile(
    r'(?i)\.(?:env|secret|token|bak)(?:\..*)?$|\.(?:key|p12|p8|pfx|keystore|jks|mobileprovision|crt|cer|der|zip|whl|'
    r'kdbx|netrc|npmrc|pypirc|log|eml|ofd|xlsx?|db|sqlite3?)(?:-.*)?$|'
    r'^(?:id_rsa|id_ed25519|passwd|login data|cookies|(?:service[-_]account.*|credentials|'
    r'cookies|auth|sessions?|secrets?)\.(?:json|ya?ml))$'
)
# Match actual key data, not the delimiter constants in TLS parsers.
EMBEDDED = re.compile(
    rb'-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----\s+[A-Za-z0-9+/=]{32,}|'
    rb'(?:LTAI[a-zA-Z0-9]{16,}|(?:AKIA|ASIA)[A-Z0-9]{16}|'
    rb'gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[\w]{36,}|glpat-[\w-]{20,}|'
    rb'sk-(?:proj-|ant-)?[A-Za-z0-9_-]{30,}|AIza[\w-]{34,})'
)


def digest(file):
    sha = hashlib.sha256()
    with file.open('rb') as stream:
        while chunk := stream.read(1024 * 1024):
            sha.update(chunk)
    return sha.hexdigest()


def check_models(root):
    files = {p.relative_to(root).as_posix(): p for p in root.rglob('*') if not p.is_dir()}
    if (any(p.is_symlink() for p in root.rglob('*')) or files.keys() != MODEL_DIGESTS.keys()
            or any(not p.is_file() or digest(p) != MODEL_DIGESTS[k] for k, p in files.items())):
        raise ValueError('Unexpected model files or hashes. Check the approved OCR models.')


def copy_resources(root, dest, folders):
    root = root.resolve()
    manifest = public_source.parse_manifest((root / public_source.MANIFEST).read_bytes())
    for folder in folders:
        source = root / folder
        expected = {name for name in manifest if name.startswith(folder + '/')}
        actual = {p.relative_to(root).as_posix() for p in source.rglob('*') if not p.is_dir() or p.is_symlink()}
        if not expected or expected != actual or source.resolve() != source:
            raise ValueError(f'Unapproved or missing package resources in {folder}')
        for name in sorted(actual):
            f = root / name
            if f.is_symlink() or not f.is_file():
                raise ValueError('Only regular resource files can be distributed')
            (dest / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(f, dest / name)


def inspect_tree(root):
    root = root.resolve()
    found_file = False
    home = str(Path.home())
    markers = [home.encode('utf-8'), home.encode('utf-16le')] if len(home) > 3 else []
    for path in root.rglob('*'):
        relative = path.relative_to(root)
        if (path.suffix.lower() == '.pem' and
                (relative.parts[-3:] != ('site-packages', 'certifi', 'cacert.pem') or path.is_symlink())):
            raise ValueError(f'Unexpected PEM file: {relative}')
        if SENSITIVE.search(path.name):
            raise ValueError(f'Restricted name in package: {relative}')
        if path.is_symlink():
            if (os.path.isabs(os.readlink(path)) or not path.resolve().is_relative_to(root)
                    or not path.exists()):
                raise ValueError(f'Invalid distribution link: {relative}')
            continue
        if path.is_dir():
            if path.name.lower() in {'.git', '.ssh', '.aws', 'backups', 'originals', 'uploads'}:
                raise ValueError(f'Private directory in package: {relative}')
            continue
        if not path.is_file():
            raise ValueError(f'Restricted file in package: {relative}')
        found_file = True
        with path.open('rb') as stream:
            tail = b''
            while chunk := stream.read(1024 * 1024):
                data = tail + chunk
                if (not tail and data.startswith(b'SQLite format 3\x00')) or any(m in data for m in markers):
                    raise ValueError(f'Local data or private build path: {relative}')
                for match in EMBEDDED.finditer(data):
                    # Avoid suffixes of words such as task names and country names.
                    start = match.start()
                    if (match[0].startswith((b'sk-', b'ASIA', b'AKIA'))
                            and start and data[start-1:start].isalnum()):
                        continue
                    raise ValueError(f'Possible embedded credential: {relative}')
                tail = data[-512:]
    if not found_file:
        raise ValueError('Missing or empty distribution directory')


def relocate_config(path):
    # Standalone CPython caches the installer's absolute prefix in this dictionary.
    tree = ast.parse(path.read_text())
    assignment, = tree.body
    values = ast.literal_eval(assignment.value)
    old = values['prefix']
    if not old or old == '/':
        raise ValueError('Unsupported Python installation prefix')
    for name, value in values.items():
        if isinstance(value, str):
            values[name] = value.replace(old, '@RUNTIME@')
    values.update(abs_builddir='.', abs_srcdir='.')
    path.write_text(
        '# Relocated for the Billdesk desktop runtime.\nimport sys\n'
        'build_time_vars = ' + repr(values) + '\n'
        'for name, value in build_time_vars.items():\n'
        '    if isinstance(value, str):\n'
        '        build_time_vars[name] = value.replace("@RUNTIME@", sys.base_prefix)\n'
    )


def prepare_runtime(runtime, opencv):
    runtime = runtime.resolve()
    lib = runtime / 'lib/python3.11'
    packages = lib / 'site-packages'
    extension, = opencv.glob('cv2.cpython-311-darwin.so')
    if extension.is_symlink() or not extension.is_file() or (opencv / 'licenses').is_symlink():
        raise ValueError('Expected a local OpenCV build with license files')
    if not (packages / 'opencv_contrib_python-4.10.0.84.dist-info').is_dir():
        raise ValueError('Unexpected OpenCV version in runtime')
    for path in [lib, packages, runtime / 'bin', packages / 'cv2']:
        if path.resolve() != path:
            raise ValueError('Runtime inputs must be real directories')
    # This copy is an application runtime. Keep dependency metadata for PaddleX.
    for directory in [lib / 'ensurepip', lib / 'config-3.11-darwin', packages / 'cv2',
                      packages / 'Crypto/SelfTest', packages / 'future/backports/test',
                      packages / 'modelscope/models/multi_modal/videocomposer',
                      packages / 'pkg_resources/tests', packages / 'setuptools/tests',
                      packages / 'pandas/tests', packages / 'pip', *packages.glob('pip-*.dist-info')]:
        if directory.exists():
            shutil.rmtree(directory)
    for entry in (runtime / 'bin').iterdir():
        if entry.name not in {'python', 'python3', 'python3.11'}:
            entry.unlink()
    for meta in packages.glob('*.dist-info/direct_url.json'):
        meta.unlink()
    (packages / 'baidubce/services/dumemory/test_dumemory_client.py').unlink(missing_ok=True)
    relocate_config(lib / '_sysconfigdata__darwin_darwin.py')
    shutil.copy2(extension, packages / extension.name)
    shutil.copytree(opencv / 'licenses', runtime / 'OpenCV-licenses', symlinks=True)


def inventory_data(backend):
    runtime = backend / 'runtime'
    packages = runtime / 'lib/python3.11/site-packages'
    records = []
    for info in sorted(packages.glob('*.dist-info')):
        with (info / 'METADATA').open('rb') as stream:
            headers = BytesHeaderParser().parse(stream)
        licenses = [str(p.relative_to(runtime)) for p in sorted(info.rglob('*'))
                    if p.is_file() and ('licenses' in p.relative_to(info).parts or
                        p.name.lower().startswith(('license', 'licence', 'notice', 'copying')))]
        if headers['Name'] == 'bce-python-sdk':
            # This SDK puts its Apache notice in the module header.
            licenses.append('lib/python3.11/site-packages/baidubce/__init__.py')
        records.append({'name': headers['Name'], 'version': headers['Version'], 'notices': licenses})
    extra = [str(p.relative_to(runtime)) for p in sorted(packages.rglob('*'))
             if re.search(r'(?i)licen[cs]e|notices?|copying', p.name)
             and p.suffix.lower() in ('', '.md', '.txt', '.license') and p.is_file()
             and '.dist-info/' not in p.as_posix()]
    binary, = packages.glob('cv2.*.so')
    return {'distributions': records, 'models': MODEL_DIGESTS, 'other_notices': extra,
            'opencv': {'variant': 'local image-only build', 'sha256': digest(binary),
                       'notices': 'OpenCV-licenses'}, 'python_license': 'lib/python3.11/LICENSE.txt'}


def inventory(backend):
    document = inventory_data(backend)
    (backend / 'runtime-inventory.json').write_text(json.dumps(document, indent=2) + '\n')


def verify_inventory(backend):
    document = json.loads((backend / 'runtime-inventory.json').read_bytes())
    if document != inventory_data(backend):
        raise ValueError('Runtime contents differ from inventory')
    paths = [document['python_license'], document['opencv']['notices'] + '/OpenCV.txt']
    paths.extend(n for record in document['distributions'] for n in record['notices'])
    if any(not (backend / 'runtime' / n).is_file() for n in paths):
        raise ValueError('Missing runtime notice')
    check_models(backend / 'models')


def reviewed_match(packages, match, reviewed):
    record = reviewed.get(match['File'])
    return (record is not None and match['RuleID'] == 'generic-api-key'
            and match['StartLine'] in record['lines']
            and digest(packages / match['File']) == record['sha256'])


def verify(root):
    inspect_tree(root)
    public_source.scan(root)
    for path in root.rglob('runtime-inventory.json'):
        verify_inventory(path.parent)
    # Gitleaks skips site-packages when scanning its parent directory.
    reviewed = json.loads(Path(__file__).with_name('reviewed-runtime.json').read_bytes())
    for packages in root.rglob('site-packages'):
        if packages.is_dir() and not packages.is_symlink():
            public_source.scan(packages, lambda m: reviewed_match(packages, m, reviewed))


if __name__ == '__main__':
    verify(Path(sys.argv[1]))
    print('Distribution scan passed')
