"""Stage and audit the same pinned model files the offline app loads."""

import argparse
import hashlib
import json
import os
import re
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile

ROOT = Path(__file__).resolve().parents[1]
LOCK = 'assets/offline-models.json'
APK_PREFIX = 'assets/flutter_assets/'
MODEL_DIRECTORIES = ('assets/ocr/models/', 'assets/dictation/gigaam/')
PACK_FILES = {
    'paddle': (
        'paddle-db-ctc-v6-medium-geometry',
        MODEL_DIRECTORIES[0],
        {'det.onnx', 'rec.onnx', 'rec.txt', 'orient.onnx', 'unwarp.onnx'},
    ),
    'russianDocs': ('rdocs-latin-ctc', MODEL_DIRECTORIES[0], {'mrz.onnx', 'mrz.json'}),
    'dictation': ('sherpa-nemo-ctc-16k-64', MODEL_DIRECTORIES[1], {'model.int8.onnx', 'tokens.txt'}),
}


def load_lock(root=ROOT):
    lock = json.loads((root / LOCK).read_bytes())
    if lock['schema'] != 1 or set(lock['packs']) != PACK_FILES.keys():
        raise ValueError('Unsupported offline model manifest')
    for cache in ('ocrCache', 'dictationCache'):
        if not re.fullmatch(r'[a-z0-9][a-z0-9-]*', lock[cache]):
            raise ValueError(f'Invalid model cache directory: {cache}')

    packs = lock['packs']
    for key, pack in packs.items():
        model_format, directory, names = PACK_FILES[key]
        if pack['format'] != model_format or {item['path'] for item in pack['files']} != {
            directory + name for name in names
        }:
            raise ValueError(f'Incompatible files or model format: {key}')

    entries = {}
    for component in [*packs.values(), lock['onnxRuntime']]:
        name = component['name']
        if not name or component['license'] not in {'MIT', 'Apache-2.0'} or not component['notices']:
            raise ValueError(f'Missing or unreviewed license: {name}')
        if not component['source'].startswith('https://'):
            raise ValueError(f'Missing upstream source: {name}')
        for item in component.get('files', []) + component['notices']:
            path = item['path']
            if (
                path in entries
                or not re.fullmatch(r'assets/(?:ocr/models|dictation/gigaam|legal)/[a-zA-Z0-9][a-zA-Z0-9._-]*', path)
                or not re.fullmatch(r'[0-9a-f]{64}', item['sha256'])
                or not isinstance(item['size'], int)
                or item['size'] <= 0
                or ('url' in item and not item['url'].startswith('https://'))
            ):
                raise ValueError(f'Invalid offline model entry: {path}')
            entries[path] = item
    return entries


def matches(stream, size, digest):
    remaining = size
    hashed = hashlib.sha256()
    while chunk := stream.read(min(1024 * 1024, remaining + 1)):
        remaining -= len(chunk)
        if remaining < 0:
            return False
        hashed.update(chunk)
    return remaining == 0 and hashed.hexdigest() == digest


def fetch(path, item):
    # A model host may be temporarily saturated. Retry only transient HTTP
    # responses for longer, and still verify the exact size and hash each time.
    for attempt in range(7):
        pending = None
        try:
            with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as output:
                pending = Path(output.name)
                with urllib.request.urlopen(item['url'], timeout=90) as response:
                    remaining = item['size']
                    while chunk := response.read(min(1024 * 1024, remaining + 1)):
                        remaining -= len(chunk)
                        if remaining < 0:
                            raise ValueError(f'Oversized offline model file: {path.name}')
                        output.write(chunk)
            with pending.open('rb') as stream:
                if not matches(stream, item['size'], item['sha256']):
                    raise ValueError(f'Unexpected offline model file: {path.name}')
            os.replace(pending, path)
            return
        except (OSError, ValueError) as error:
            is_http = isinstance(error, urllib.error.HTTPError)
            if is_http and error.code not in {408, 429, 500, 502, 503, 504}:
                raise
            if attempt >= (6 if is_http else 2):
                raise
            delay = 2 ** attempt
            if is_http:
                retry_after = (error.headers or {}).get('Retry-After', '')
                if retry_after.isdecimal():
                    delay = max(delay, min(60, int(retry_after)))
            print(f'Retrying {path.name} in {delay}s after {error}', flush=True)
            time.sleep(delay)
        finally:
            if pending is not None:
                pending.unlink(missing_ok=True)


def stage(root=ROOT, *, notices_only=False):
    entries = load_lock(root)
    for directory in MODEL_DIRECTORIES:
        (root / directory).mkdir(parents=True, exist_ok=True)
        for path in (root / directory).glob('*'):
            if path.relative_to(root).as_posix() not in entries:
                raise ValueError(f'Undeclared offline model file: {path}')
    weights = {directory + name for _, directory, names in PACK_FILES.values() for name in names}
    for name, item in entries.items():
        if notices_only and name in weights:
            continue
        path = root / name
        if path.is_file():
            with path.open('rb') as stream:
                if matches(stream, item['size'], item['sha256']):
                    continue
        if 'url' not in item:
            raise ValueError(f'Invalid checked-in offline model file: {name}')
        path.parent.mkdir(parents=True, exist_ok=True)
        fetch(path, item)
    print('Pinned notices verified' if notices_only else 'Pinned offline models and notices verified')


def verify_apk(apk, root=ROOT):
    entries = load_lock(root)
    with ZipFile(apk) as archive:
        if archive.read(APK_PREFIX + LOCK) != (root / LOCK).read_bytes():
            raise ValueError('APK contains a different offline model manifest')
        files = archive.namelist()
        if any('tesseract' in name.lower() or name.endswith('.traineddata') for name in files):
            raise ValueError('APK contains legacy OCR files')
        if any(name.endswith('/libsherpa-onnx-cxx-api.so') for name in files):
            raise ValueError('APK contains the unused Sherpa C++ API')
        model_files = [
            name.removeprefix(APK_PREFIX) for name in files
            if name.startswith(tuple(APK_PREFIX + directory for directory in MODEL_DIRECTORIES))
            and not name.endswith('/')
        ]
        expected = {name for name in entries if name.startswith(MODEL_DIRECTORIES)}
        if set(model_files) != expected or len(model_files) != len(expected):
            raise ValueError('APK contains missing, duplicate or undeclared model files')
        for name, item in entries.items():
            with archive.open(APK_PREFIX + name) as stream:
                if not matches(stream, item['size'], item['sha256']):
                    raise ValueError(f'Unexpected offline model file in APK: {name}')


def export_packs(destination, root=ROOT):
    entries = load_lock(root)
    lock = json.loads((root / LOCK).read_bytes())
    destination.mkdir(parents=True, exist_ok=True)
    for key, pack in lock['packs'].items():
        path = destination / f'Omnialldoc-{key}-model.zip'
        with ZipFile(path, 'w', ZIP_DEFLATED, compresslevel=1) as archive:
            archive.writestr('model-pack.json', json.dumps({'schema': 1, 'id': key, 'pack': pack}))
            for group, items in [('files', pack['files']), ('licenses', pack['notices'])]:
                for item in items:
                    source = root / item['path']
                    pinned = entries[item['path']]
                    with source.open('rb') as stream:
                        if not matches(stream, pinned['size'], pinned['sha256']):
                            raise ValueError(f'Model package file changed: {source.name}')
                    archive.write(source, f'{group}/{source.name}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--notices-only', action='store_true',
                      help='Prepare Flutter analysis and widget tests without model weights')
    mode.add_argument('--verify-apk', type=Path)
    mode.add_argument('--export-packs', type=Path)
    args = parser.parse_args()
    if args.verify_apk:
        verify_apk(args.verify_apk)
    elif args.export_packs:
        export_packs(args.export_packs)
    else:
        stage(notices_only=args.notices_only)
