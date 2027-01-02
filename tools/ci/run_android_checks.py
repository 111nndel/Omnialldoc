"""Run real-engine Android scenarios, then verify an ordinary offline APK.

For a disposable API 36+ x86_64 emulator only. The test VM needs INTERNET;
the original debug manifest is restored before building the ordinary app.
Never upload or distribute the integration APK as a preview.
"""
import argparse
import hashlib
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from copy import copy
import json
import os
from pathlib import Path
import re
import shutil
import signal
import ssl
import subprocess
import sys
from tempfile import TemporaryDirectory
import time
import urllib.request
from zipfile import ZipFile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from ci.pub_package import package_root
from structured_ocr import (
    BUILD as STRUCTURED_OCR_BUILD,
    RELEASE_OCR_FIXTURES,
    TEST_FIXTURES,
    verify_apk as verify_structured_ocr,
)
from verify_android_apk import verify_release_manifest, verify_update_permissions

ROOT = Path(__file__).resolve().parents[2]
# Fail early on sheet/range regressions; every suite remains required.
SUITES = ('range_features', 'native_editors', 'office_features', 'clipboard_features')
PNG = b'\x89PNG\r\n\x1a\n'


@contextmanager
def test_manifest(path):
    original = path.read_bytes()
    try:
        path.write_text('<manifest xmlns:android="http://schemas.android.com/apk/res/android">'
                        '<uses-permission android:name="android.permission.INTERNET"/>'
                        '</manifest>\n')
        yield
    finally:
        path.write_bytes(original)


def run(command, log, *, env=None, timeout=900):
    """Log the process tree and stop it on timeout, including Flutter children."""
    print('Running: ' + ' '.join(map(str, command)), flush=True)
    log.parent.mkdir(parents=True, exist_ok=True)
    with log.open('wb') as stream:
        process = subprocess.Popen(list(map(str, command)), cwd=ROOT,
                                   env=env, stdout=stream, stderr=subprocess.STDOUT,
                                   start_new_session=True)
        try:
            code = process.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGTERM)
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid, signal.SIGKILL)
                process.wait()
            raise RuntimeError(f'Timed out; see {log}') from None
    if code:
        # Keep failure details visible in the Actions log as well as the artifact.
        print(log.read_text(errors='replace')[-20000:], flush=True)
        raise RuntimeError(f'Command exited {code}; see {log}')


def capture(command, *, timeout=30):
    return subprocess.check_output(list(map(str, command)), cwd=ROOT,
                                   text=True, timeout=timeout).strip()


def screenshot_names(directory):
    paths = sorted(directory.glob('*.png'))
    if not paths or any(not p.read_bytes().startswith(PNG) for p in paths):
        raise RuntimeError(f'Missing or invalid screenshots in {directory}')
    return [p.name for p in paths]


@contextmanager
def emulator_onnx_runtime(variant='debug'):
    package = package_root('sherpa_onnx_android_x86_64', ROOT)
    source = package / 'android/src/main/jniLibs/x86_64'
    destination = ROOT / f'android/app/src/{variant}/jniLibs/x86_64'
    destination.mkdir(parents=True, exist_ok=True)
    added = []
    try:
        for name in ('libonnxruntime.so', 'libsherpa-onnx-c-api.so'):
            target = destination / name
            with (source / name).open('rb') as original, target.open('xb') as staged:
                added.append(target)
                shutil.copyfileobj(original, staged)
        yield
    finally:
        for target in added:
            target.unlink()


@contextmanager
def offline_radios(adb):
    disabled = []
    try:
        for radio in ('wifi', 'data'):
            capture([*adb, 'shell', 'svc', radio, 'disable'])
            disabled.append(radio)
        yield
    finally:
        active_error = sys.exc_info()[1]
        for radio in disabled:
            try:
                capture([*adb, 'shell', 'svc', radio, 'enable'])
            except (OSError, subprocess.SubprocessError) as restore_error:
                if active_error is None:
                    raise
                active_error.add_note(f'Could not restore {radio}: {restore_error}')


def integration_check(device, adb, output, *, recognition_only):
    # Preinstall once so the camera, microphone and editor groups share the
    # same permission grants, fixtures and Flutter VM service connection.
    target = ('integration_test/gigaam_microphone_test.dart' if recognition_only
              else 'integration_test/android_suite.dart')
    flags = [f'--target={target}']
    if not recognition_only:
        pins = json.loads((ROOT / 'upstream/engines.lock.json').read_text(encoding='utf-8'))
        flags.append(f"--dart-define=DJVU_PIN={pins['engines']['djvu-rs']['commit']}")
        flags.append(f"--dart-define=EBOOK_PIN={pins['engines']['ebook-rs']['commit']}")
    directory = output / 'screenshots'
    if directory.exists():
        shutil.rmtree(directory)
    apk = ROOT / 'build/app/outputs/flutter-apk/app-debug.apk'
    run(['flutter', 'build', 'apk', '--debug', '--no-pub',
         '--target-platform=android-x64', *flags],
        output / 'integration-build.log')
    run([*adb, 'install', '-g', '-r', apk], output / 'integration-install.log')
    package = 'ai.artofficecraft.artofficecraft_mobile'
    capture([*adb, 'shell', 'run-as', package, 'mkdir', '-p', 'files/workspace'])
    scan_fixture = ROOT / 'test/fixtures/ocr-android.png'
    document_fixtures = [
        STRUCTURED_OCR_BUILD / 'test-fixtures' / fixture.name for fixture in TEST_FIXTURES
    ]
    for path in [scan_fixture, *document_fixtures]:
        with path.open('rb') as image:
            subprocess.run([*adb, 'shell', '-T',
                            f"run-as {package} sh -c 'cat > files/workspace/{path.name}'"],
                           stdin=image, check=True, timeout=30)
    # ADB forwarding is available with both device network radios disabled.
    with offline_radios(adb):
        run(['flutter', 'drive', '--debug', '--no-pub', '--disable-dds',
             '--driver=test_driver/ci_integration.dart', *flags,
             f'--use-application-binary={apk}', '-d', device],
            output / ('gigaam-microphone.log' if recognition_only else 'editors.log'),
            env={**os.environ, 'AOC_SCREENSHOTS': str(directory)},
            timeout=900 if recognition_only else 1800)
    return directory


def release_structured_ocr_check(adb, sdk, output):
    """Exercise JNI after R8 with the same private service and QA app identity."""
    package = 'ai.artofficecraft.artofficecraft_mobile.qa7'
    activity = 'ai.artofficecraft.artofficecraft_mobile.MainActivity'
    target = 'integration_test/structured_ocr_release_probe.dart'
    source = ROOT / 'build/app/outputs/flutter-apk/app-release.apk'
    build_tools = sdk / 'build-tools/36.0.0'
    fixtures = ROOT / 'assets/ocr/models'
    staged = []
    try:
        for fixture in RELEASE_OCR_FIXTURES:
            path = fixtures / fixture.name
            with path.open('xb') as dst:
                staged.append(path)
                with (STRUCTURED_OCR_BUILD / 'test-fixtures' / fixture.name).open('rb') as src:
                    shutil.copyfileobj(src, dst)
        with emulator_onnx_runtime('release'):
            # Regenerate the release registrant after the debug integration run.
            run(['flutter', 'build', 'apk', '--release',
                 '--target-platform=android-x64', f'--target={target}'],
                output / 'release-ocr-build.log', env={**os.environ, 'OMNI_DEVICE_QA': '1'})
    finally:
        for path in staged:
            path.unlink()

    with TemporaryDirectory(prefix='release-ocr-') as private:
        apk = Path(private) / 'probe.apk'
        key = Path(private) / 'probe.p12'
        run(['keytool', '-genkeypair', '-storetype', 'PKCS12', '-keystore', key,
             '-storepass', 'android', '-alias', 'qa', '-keyalg', 'RSA',
             '-keysize', '2048', '-validity', '2', '-dname', 'CN=Release OCR QA'],
            output / 'release-ocr-key.log')
        run([build_tools / 'apksigner', 'sign', '--ks', key,
             '--ks-key-alias', 'qa', '--ks-pass', 'pass:android',
             '--out', apk, source], output / 'release-ocr-sign.log')
        run([build_tools / 'apksigner', 'verify', '--verbose', apk],
            output / 'release-ocr-signature.log')
        run([*adb, 'install', '-g', '-r', apk], output / 'release-ocr-install.log')

    for radio in ('wifi', 'data'):
        capture([*adb, 'shell', 'svc', radio, 'disable'])
    try:
        capture([*adb, 'logcat', '-c'])
        run([*adb, 'shell', 'am', 'start', '-W', '-n', f'{package}/{activity}'],
            output / 'release-ocr-launch.log')
        deadline = time.monotonic() + 210
        while time.monotonic() < deadline:
            logs = capture([*adb, 'logcat', '-d', '-s', 'flutter:I', 'AndroidRuntime:E'])
            (output / 'release-ocr-results.log').write_text(logs, encoding='utf-8')
            if 'OMNI_RELEASE_OCR_PASS' in logs:
                print('\n'.join(line for line in logs.splitlines() if 'OMNI_RELEASE_OCR' in line))
                return
            if 'OMNI_RELEASE_OCR_FAIL' in logs:
                break
            time.sleep(2)
        raise RuntimeError(f'Release OCR failed; see {output / "release-ocr-results.log"}')
    finally:
        for radio in ('wifi', 'data'):
            capture([*adb, 'shell', 'svc', radio, 'enable'])



def update_fixture_apk(source, target, build_tools, log):
    """Keep the real app and its native libraries in a smaller, test-only APK."""
    weights = (
        'assets/flutter_assets/assets/dictation/',
        'assets/flutter_assets/assets/ocr/',
        'assets/structured-ocr/document_processing/models/',
    )
    unaligned = target.with_suffix('.unaligned.apk')
    removed = 0
    with ZipFile(source) as original, ZipFile(unaligned, 'w') as fixture:
        for entry in original.infolist():
            if entry.filename.startswith(weights) and entry.filename.endswith('.onnx'):
                removed += 1
            else:
                with original.open(entry) as src, fixture.open(copy(entry), 'w') as dst:
                    shutil.copyfileobj(src, dst)
    if removed == 0:
        raise RuntimeError('No bundled ONNX weights found in the APK fixture')
    run([build_tools / 'zipalign', '-f', '-P', '16', '4', unaligned, target], log)
    unaligned.unlink()
    print(f'Update fixture {target.name}: {target.stat().st_size} bytes, {removed} weights omitted',
          flush=True)


def prepare_update(apks, private, key, build_tools, output):
    """Build both installer fixtures without touching the running emulator."""
    staging = ROOT / 'build/update-fixture'
    evidence = ROOT / 'build/app-update-qa'
    staging.mkdir(parents=True, exist_ok=True)
    evidence.mkdir(parents=True, exist_ok=True)
    (evidence / 'mode.txt').write_text('valid')
    for name in ('requests.jsonl', 'downloads.jsonl', 'result.json'):
        (evidence / name).unlink(missing_ok=True)
    match = re.search(r'^version: ([0-9]+)\.([0-9]+)\.([0-9]+)\+([0-9]+)$',
                      (ROOT / 'pubspec.yaml').read_text(), re.M)
    major, minor, patch, number = map(int, match.groups())
    current_version = f'{major}.{minor}.{patch}'
    next_version = f'{major}.{minor + 1}.0'
    run(['flutter', 'build', 'apk', '--release', '--target=lib/main.dart',
         '--target-platform=android-x64', '--split-per-abi',
         f'--build-name={next_version}', f'--build-number={number + 1}'],
        output / 'update-future-build.log')
    unsigned = private / 'future-unsigned.apk'
    update_fixture_apk(apks / 'app-x86_64-release.apk', unsigned,
                       build_tools, output / 'update-future-align.log')
    other_key = private / 'wrong-key.p12'
    run(['keytool', '-genkeypair', '-storetype', 'PKCS12', '-keystore', other_key,
         '-storepass', 'android', '-alias', 'qa', '-keyalg', 'RSA', '-keysize', '2048',
         '-validity', '2', '-dname', 'CN=Wrong Update QA'], output / 'update-wrong-key.log')
    for signing_key, filename in ((key, 'valid.apk'), (other_key, 'wrong-key.apk')):
        run([build_tools / 'apksigner', 'sign', '--ks', signing_key,
             '--ks-key-alias', 'qa', '--ks-pass', 'pass:android',
             '--out', staging / filename, unsigned], output / f'update-sign-{filename}.log')
    run(['flutter', 'build', 'apk', '--release', '--target=test_driver/update_qa_main.dart',
         '--target-platform=android-x64', '--split-per-abi',
         f'--build-name={current_version}', f'--build-number={number}'],
        output / 'update-qa-app-build.log')
    qa_app = staging / 'old.apk'
    old_unsigned = private / 'old-unsigned.apk'
    update_fixture_apk(apks / 'app-x86_64-release.apk', old_unsigned,
                       build_tools, output / 'update-old-align.log')
    run([build_tools / 'apksigner', 'sign', '--ks', key,
         '--ks-key-alias', 'qa', '--ks-pass', 'pass:android', '--out', qa_app,
         old_unsigned], output / 'update-sign-qa-app.log')
    badging = capture([build_tools / 'aapt', 'dump', 'badging', staging / 'valid.apk'])
    next_code = int(re.search(r"versionCode='([0-9]+)'", badging)[1])
    fixture = {'currentVersion': current_version, 'nextVersion': next_version, 'nextCode': next_code}
    (staging / 'fixture.json').write_text(json.dumps(fixture))
    (evidence / 'fixture.json').write_text(json.dumps(fixture))
    return staging, evidence, qa_app


def update_checks(device, adb, private, output, prepared):
    """Run the installer after the tests that leave a draft on the device."""
    staging, evidence, qa_app = prepared
    certificate, tls_key = private / 'tls.crt', private / 'tls.key'
    run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes',
         '-keyout', tls_key, '-out', certificate, '-days', '1',
         '-subj', '/CN=aoc-update-fixture'], output / 'update-tls.log')
    with (output / 'update-server.log').open('wb') as stream:
        server = subprocess.Popen([sys.executable, 'tools/serve_update_fixture.py',
                                   str(staging), str(evidence), str(certificate), str(tls_key)],
                                  cwd=ROOT, stdout=stream, stderr=subprocess.STDOUT)
        try:
            deadline = time.monotonic() + 20
            while True:
                try:
                    with urllib.request.urlopen('https://127.0.0.1:8765/health', timeout=1,
                                                context=ssl._create_unverified_context()) as response:
                        assert json.load(response)['ready']
                    break
                except Exception:
                    if time.monotonic() > deadline or server.poll() is not None:
                        raise RuntimeError('Update fixture server failed to start') from None
                    time.sleep(0.2)
            # Serve the full APKs over the ADB transport instead of the
            # emulator's virtual network. The client still downloads over HTTPS.
            port = 'tcp:8765'
            capture([*adb, 'reverse', '--no-rebind', port, port])
            try:
                run(['node', 'tools/test_app_updates.js', device, qa_app, staging / 'fixture.json'],
                    output / 'test_app_updates.log', timeout=900)
            finally:
                capture([*adb, 'reverse', '--remove', port])
        finally:
            server.terminate()
            try:
                server.wait(timeout=10)
            except subprocess.TimeoutExpired:
                server.kill()
                server.wait()


def prepare_arm64(private, key, build_tools, output, token):
    """Validate and sign private inputs while the installer owns the device."""
    stage = private / 'arm64'
    stage.mkdir()
    run(['gh', 'run', 'download', os.environ['GITHUB_RUN_ID'], '--repo', os.environ['GITHUB_REPOSITORY'],
         '--name', 'apk-candidate', '--dir', stage], output / 'arm64-download.log',
        env={**os.environ, 'GH_TOKEN': token}, timeout=360)
    info = json.loads((stage / 'build-info.json').read_text())
    previous_version, previous_code, previous_sha256 = (
        '0.97.0', 2107,
        '76dad336ae0d964d9b2c1eb6286a923f239ecb0db6344d0e115af385bb5edb56',
    )
    if info['sourceCommit'] != os.environ['GITHUB_SHA'] or info['versionCode'] <= previous_code:
        raise ValueError('Unexpected ARM64 candidate')
    baseline = stage / 'previous.apk'
    url = ('https://github.com/111nndel/Omnialldoc/releases/download/'
           f'v{previous_version}-alpha.1/Omnialldoc-{previous_version}-arm64-preview.apk')
    run(['curl', '--fail', '--location', '--retry', '3', '--output', baseline, url],
        output / 'arm64-baseline.log', timeout=300)
    packages = []
    for source, digest, code in [
        (baseline, previous_sha256, previous_code),
        (stage / 'app-arm64-v8a-release.apk', info['sha256BeforeSigning'], info['versionCode']),
    ]:
        with source.open('rb') as stream:
            if hashlib.file_digest(stream, 'sha256').hexdigest() != digest:
                raise ValueError(f'ARM64 input checksum mismatch: {source.name}')
        target = stage / f'install-{code}.apk'
        run([build_tools / 'apksigner', 'sign', '--ks', key, '--ks-key-alias', 'qa',
             '--ks-pass', 'pass:android', '--out', target, source], output / f'sign-arm64-{code}.log')
        source.unlink()
        packages.append((target, code))
    return packages


def arm64_upgrade(adb, output, packages):
    """Install both full ARM64 builds in order on the same emulator."""
    package = 'ai.artofficecraft.artofficecraft_mobile'
    abis = capture([*adb, 'shell', 'getprop', 'ro.product.cpu.abilist']).split(',')
    if 'arm64-v8a' not in abis:
        raise RuntimeError(f'ARM64 installation needs a native bridge, available ABIs: {abis}')
    if package in capture([*adb, 'shell', 'pm', 'list', 'packages', package]):
        run([*adb, 'uninstall', package], output / 'remove-x64-qa.log')
    installed = []
    for target, code in packages:
        run([*adb, 'install', '-r', target], output / f'install-arm64-{code}.log', timeout=240)
        target.unlink()
        state = capture([*adb, 'shell', 'dumpsys', 'package', package])
        if f'versionCode={code} ' not in state or 'primaryCpuAbi=arm64-v8a' not in state:
            raise RuntimeError(f'Android did not confirm ARM64 version code {code}')
        installed.append(code)
        print(f'Android confirmed ARM64 versionCode={code}', flush=True)
    return installed


def checks(device, output, *, recognition_only=False, release_ocr_only=False, suite='all'):
    if suite not in ('all', 'editors', 'app') or (
            suite != 'all' and (recognition_only or release_ocr_only)):
        raise ValueError('Invalid Android QA suite')
    if not re.fullmatch(r'emulator-\d+', device):
        raise ValueError('Use a disposable QA emulator')
    artifact_token = os.environ.pop('QA_ARTIFACT_TOKEN', None)
    sdk = Path(os.environ['ANDROID_HOME'])
    adb = [str(sdk / 'platform-tools/adb'), '-s', device]
    api = int(capture([*adb, 'shell', 'getprop', 'ro.build.version.sdk']))
    abi = capture([*adb, 'shell', 'getprop', 'ro.product.cpu.abi'])
    if api < 36 or abi != 'x86_64':
        raise ValueError('Use Android 16+ x86_64 with the matching native library')
    page_size = int(capture([*adb, 'shell', 'getconf', 'PAGE_SIZE']))
    expected_api = os.environ.get('EXPECTED_ANDROID_API')
    if expected_api and api != int(expected_api):
        raise ValueError(f'Expected Android API {expected_api}, got {api}')
    output.mkdir(parents=True, exist_ok=True)
    report = {'device': device, 'api': api, 'abi': abi, 'pageSize': page_size, 'passed': False,
              'source': os.environ.get('GITHUB_SHA'), 'suite': suite, 'suites': []}
    logcat = None
    log_stream = None
    try:
        log_stream = (output / 'logcat.txt').open('wb')
        logcat = subprocess.Popen([*adb, 'logcat', '-v', 'threadtime'],
                                 stdout=log_stream,
                                 stderr=subprocess.STDOUT)
        if release_ocr_only:
            release_structured_ocr_check(adb, sdk, output)
            report['structuredOcrReleaseOffline'] = True
            report['passed'] = True
            return
        if suite != 'app':
            manifest = ROOT / 'android/app/src/debug/AndroidManifest.xml'
            with test_manifest(manifest), emulator_onnx_runtime():
                start = time.monotonic()
                directory = integration_check(device, adb, output, recognition_only=recognition_only)
                report['integrationSeconds'] = round(time.monotonic() - start, 1)
                report['gigaamMicrophone'] = True
                report['structuredOcrOffline'] = True
                report['offlineModelPreparation'] = True
                report['paddleV6Offline'] = True
                if recognition_only:
                    release_structured_ocr_check(adb, sdk, output)
                    report['structuredOcrReleaseOffline'] = True
                    report['passed'] = True
                    return
                screenshots = screenshot_names(directory)
                for group in SUITES:
                    captures = [name for name in screenshots if name.startswith(group + '-')]
                    if not captures:
                        raise RuntimeError(f'Missing editor screenshots for {group}')
                    report['suites'].append({'name': group, 'passed': True, 'screenshots': captures})
                print(f"Editor checks: {len(SUITES)} groups, {len(screenshots)} screenshots, "
                      f"{report['integrationSeconds']} seconds including offline recognition", flush=True)
        if suite == 'editors':
            report['passed'] = True
            return
        # Rebuild from the real application after manifest restoration. This
        # ordinary APK is used only for QA, not for signed release publication.
        # Flutter drive may retain test app data, unlike flutter test. Start the
        # ordinary phase clean; the Node scenarios then test persistence within it.
        with (output / 'remove-integration-app.log').open('wb') as stream:
            subprocess.run([*adb, 'uninstall', 'ai.artofficecraft.artofficecraft_mobile'],
                           stdout=stream, stderr=subprocess.STDOUT,
                           timeout=30, check=False)
        # Let Flutter regenerate the plugin registrant for each build mode.
        # --no-pub would reuse the integration-test registrant in release mode.
        run(['flutter', 'build', 'apk', '--release', '--target=lib/main.dart',
             '--target-platform=android-x64', '--split-per-abi'],
            output / 'ordinary-build.log')
        apks = ROOT / 'build/app/outputs/flutter-apk'
        apk = apks / 'app-x86_64-release.apk'
        run([sys.executable, 'tools/verify_android_apk.py', apk],
            output / 'package-verification.json')
        verify_structured_ocr(apk, 'x86_64')
        build_tools = sdk / 'build-tools/36.0.0'
        permissions = capture([build_tools / 'aapt', 'dump', 'permissions', apk])
        (output / 'permissions.txt').write_text(permissions + '\n')
        verify_update_permissions(permissions)
        badging = capture([build_tools / 'aapt', 'dump', 'badging', apk])
        verify_release_manifest(badging)
        (output / 'badging.txt').write_text(badging + '\n')
        # Recreate the previous profile build identity with the same application
        # code. The full ARM64 upgrade is checked separately on this device.
        run(['flutter', 'build', 'apk', '--profile', '--target=lib/main.dart',
             '--target-platform=android-x64', '--split-per-abi',
             '--build-name=0.33.0', '--build-number=39'],
            output / 'upgrade-baseline-build.log')
        baseline = apks / 'app-x86_64-profile.apk'
        baseline_badging = capture([build_tools / 'aapt', 'dump', 'badging', baseline])
        if "versionName='0.33.0'" not in baseline_badging or 'application-debuggable' not in baseline_badging.splitlines():
            raise RuntimeError('Expected the 0.33.0 debuggable profile baseline')
        with TemporaryDirectory(prefix='aoc-android-qa-') as directory:
            private = Path(directory)
            key = private / 'qa.p12'
            run(['keytool', '-genkeypair', '-storetype', 'PKCS12', '-keystore', key,
                 '-storepass', 'android', '-alias', 'qa', '-keyalg', 'RSA',
                 '-keysize', '2048', '-validity', '2', '-dname', 'CN=Android QA'],
                output / 'qa-key.log')
            signed = private / 'release.apk'
            signed_baseline = private / 'profile.apk'
            for source, target in ((baseline, signed_baseline), (apk, signed)):
                run([build_tools / 'apksigner', 'sign', '--ks', key, '--ks-key-alias', 'qa',
                     '--ks-pass', 'pass:android', '--out', target, source],
                    output / f'qa-sign-{target.stem}.log')
            run([build_tools / 'apksigner', 'verify', signed], output / 'signature.txt')
            run([build_tools / 'zipalign', '-c', '-P', '16', '4', signed],
                output / 'zipalign.txt')
            # The signed inputs are immutable copies in the private directory.
            # Gradle can now reuse its output tree while one device runs both UI tests.
            with ThreadPoolExecutor(max_workers=1) as builder:
                prepared = builder.submit(prepare_update, apks, private, key, build_tools, output)
                run(['node', 'tools/test_recent_imports.js', device, signed_baseline, signed],
                    output / 'test_recent_imports.log', timeout=600)
                print((ROOT / 'build/recents-021/result.json').read_text(), flush=True)
                run(['node', 'tools/test_grid_touch_import.js', device, signed],
                    output / 'test_grid_touch_import.log', timeout=420)
                print((ROOT / 'build/grid-touch-import-018/result.json').read_text(), flush=True)
                fixtures = prepared.result()
                signed.unlink()
                signed_baseline.unlink()
                arm64 = None
                if os.environ.get('GITHUB_REF', '').startswith(('refs/tags/', 'refs/heads/checks/full/')):
                    if not artifact_token:
                        raise RuntimeError('Missing access to the ARM64 build artifact')
                    arm64 = builder.submit(prepare_arm64, private, key, build_tools, output, artifact_token)
                update_checks(device, adb, private, output, fixtures)
                if arm64 is not None:
                    report['arm64Upgrade'] = arm64_upgrade(adb, output, arm64.result())
        report['ordinaryApp'] = {'documentsLocal': True, 'updatePermissionsVerified': True, 'native16KiBAligned': True,
                                 'nonDebuggable': True, 'profileToReleaseUpgrade': True,
                                 'systemPickerAndTouchResize': True, 'externalViewAndShare': True,
                                 'recentCopiesAfterForceStop': True, 'recentHistoryCleanup': True,
                                 'updateModesAndInstaller': True}
        report['passed'] = True
    except Exception as error:
        report['error'] = str(error)
        raise
    finally:
        if logcat is not None:
            logcat.terminate()
            try:
                logcat.wait(timeout=10)
            except subprocess.TimeoutExpired:
                logcat.kill()
                logcat.wait()
        if log_stream is not None:
            log_stream.close()
        (output / 'summary.json').write_text(json.dumps(report, indent=2) + '\n')
        summary = os.environ.get('GITHUB_STEP_SUMMARY')
        if summary:
            coverage = ('Ordinary application, import and upgrade checks. ' if suite == 'app' else
                        'Signed release OCR exercise. ' if release_ocr_only else
                        'Camera, OCR and dictation exercise. ' if recognition_only
                        else f"Completed suites: {len(report['suites'])}/{len(SUITES)}. ")
            with open(summary, 'a') as stream:
                stream.write(f"### Android {api} emulator checks\n\n"
                             f"Result: **{'passed' if report['passed'] else 'failed'}**. "
                             f"{coverage}Logs and summary.json are in the Android QA artifact.\n")


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--device', default='emulator-5554')
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument('--recognition-only', action='store_true')
    modes.add_argument('--release-ocr-only', action='store_true')
    modes.add_argument('--suite', choices=('all', 'editors', 'app'), default='all')
    args = parser.parse_args()
    checks(args.device, ROOT / 'build/android-qa', recognition_only=args.recognition_only,
           release_ocr_only=args.release_ocr_only, suite=args.suite)
