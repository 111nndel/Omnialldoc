"""Verify an ordinary offline APK and prepare data for the isolated signing job."""
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tomllib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from verify_android_apk import verify, verify_release_manifest, verify_update_permissions
from offline_models import LOCK as OFFLINE_MODELS_LOCK, export_packs, verify_apk as verify_models
from rewrite_release_metadata import DESKTOP, render

from structured_ocr import (
    BUILD as OCR_BUILD, MODEL_LOCK, RDOCS_PORT_COMMIT, RDOCS_REFERENCE_COMMIT,
    verify_apk as verify_structured_ocr,
)


def file_sha256(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def release_tag(ref, version):
    if not ref.startswith('refs/tags/'):
        return ''
    tag = ref.removeprefix('refs/tags/')
    if not re.fullmatch('v' + re.escape(version) + r'-alpha\.[0-9]+', tag):
        raise ValueError('Release ref must match the application version')
    return tag


def release_assets(repo, version, tag, *, include_desktop):
    assets = [f'{repo.split("/")[-1]}-{version}-arm64-preview.apk', 'SHA256SUMS.txt']
    if tag and include_desktop:
        assets.extend(filename for _, filename in DESKTOP)
    return assets


def main():
    apk = Path('build/app/outputs/flutter-apk/app-arm64-v8a-release.apk')
    report = verify(apk)
    libraries = {item['path'] for item in report['libraries']}
    required = {
        'lib/arm64-v8a/libsherpa-onnx-c-api.so',
        'lib/arm64-v8a/libonnxruntime.so',
    }
    if not required.issubset(libraries):
        raise ValueError('Missing GigaAM runtime libraries: ' + ', '.join(sorted(required - libraries)))
    verify_models(apk)
    verify_structured_ocr(apk, 'arm64-v8a')
    if apk.stat().st_size > 768 * 1024 * 1024:
        raise ValueError('APK exceeds the app updater limit')
    report['structuredOcrAssetsVerified'] = True
    report['gigaAmRuntimeVerified'] = True
    report['gigaAmAssetsVerified'] = True
    report['pdfOcrAssetsVerified'] = True
    sdk = Path(os.environ['ANDROID_HOME']) / 'build-tools' / '36.0.0'
    permissions = subprocess.check_output([str(sdk / 'aapt'), 'dump', 'permissions', str(apk)], text=True)
    report['androidPermissions'] = verify_update_permissions(permissions)
    subprocess.run([str(sdk / 'zipalign'), '-c', '-P', '16', '4', str(apk)], check=True)
    identity = subprocess.check_output([str(sdk / 'aapt'), 'dump', 'badging', str(apk)], text=True)
    report['targetSdk'] = verify_release_manifest(identity)
    report['nonDebuggable'] = True
    version = re.search(r'^version: ([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)$', Path('pubspec.yaml').read_text(), re.M)
    if version is None:
        raise ValueError('Unsupported pubspec version')
    name, base = version.groups()
    if f"name='ai.artofficecraft.artofficecraft_mobile'" not in identity or f"versionName='{name}'" not in identity or f"versionCode='{2000 + int(base)}'" not in identity:
        raise ValueError('Unexpected Android application identity')
    tag = release_tag(os.environ.get('GITHUB_REF', ''), name)
    dest = Path('build/apk-candidate')
    dest.mkdir(parents=True, exist_ok=True)
    export_packs(dest)
    shutil.copy2(apk, dest / apk.name)
    shutil.copy2('assets/legal/rust-licenses.json', dest / 'rust-licenses.json')
    pins = json.loads(Path('upstream/engines.lock.json').read_text())
    models = json.loads(Path(OFFLINE_MODELS_LOCK).read_bytes())
    structured = json.loads((OCR_BUILD / 'russian-docs-reference' / MODEL_LOCK).read_bytes())
    sdk = json.loads(Path('tools/ci/flutter.json').read_text())
    rust = tomllib.loads(Path('rust-toolchain.toml').read_text())['toolchain']['channel']
    metadata = dict(sourceCommit=os.environ['GITHUB_SHA'], version=name,
                    versionCode=2000 + int(base), workflowRun=os.environ['GITHUB_RUN_ID'],
                    sha256BeforeSigning=file_sha256(apk),
                    engines=pins['engines'], offlineModels=models['packs'],
                    structuredOcr={'models': structured['models_version'], 'port': RDOCS_PORT_COMMIT,
                                   'reference': RDOCS_REFERENCE_COMMIT},
                    onnxRuntime=models['onnxRuntime'],
                    checks=report, updatePermissionsVerified=True,
                    documentProcessing='on-device image OCR and dictation; bundled models',
                    flutter=sdk['flutter'], dart=sdk['dart'], rust=rust, ndk='28.2.13676358')
    (dest / 'build-info.json').write_text(json.dumps(metadata, indent=2) + '\n')
    (dest / 'verification.json').write_text(json.dumps(report, indent=2) + '\n')
    (dest / 'permissions.txt').write_text(permissions)
    current_tag = tag or f'v{name}-alpha.1'
    repo = os.environ['GITHUB_REPOSITORY']
    assets = release_assets(repo, name, tag, include_desktop=os.getenv('INCLUDE_DESKTOP') == 'true')
    notes = render(repo, current_tag, assets,
                   os.environ['GITHUB_SHA'], os.environ['GITHUB_RUN_ID'])
    (dest / 'release-notes.md').write_text(notes, encoding='utf-8')
    print(json.dumps(metadata, indent=2))


if __name__ == '__main__':
    main()
