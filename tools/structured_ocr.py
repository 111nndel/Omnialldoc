"""Build the offline RussianDocsOCR Android inputs from pinned upstream code."""

import argparse
import hashlib
import json
import os
import platform
import re
import shutil
import subprocess
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from zipfile import ZipFile

from offline_models import fetch, matches

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / 'android/app/build/structured-ocr'
ORT_SOURCE = 'https://github.com/csukuangfj/onnxruntime.git'
ORT_COMMIT = '33ca9628233dc8f002435e868d4c2e9f82766ca1'
ORT_VERSION = '1.28.2'
ORT_ARCHIVE = {
    'url': 'https://github.com/csukuangfj/onnxruntime-libs/releases/download/v1.28.2/onnxruntime-android-1.28.2.zip',
    'size': 33765715,
    'sha256': '01518867f78241138b6aa25925802e843a4fa9085af8d303d49e35bbb52aff4d',
}
RDOCS_PORT = 'https://github.com/protei300/RussianDocsOCR-ports.git'
RDOCS_PORT_COMMIT = '4da1bd85107320176c4bf61814ae42ba07c2cefc'
RDOCS_REFERENCE = 'https://github.com/protei300/RussianDocsOCR.git'
RDOCS_REFERENCE_COMMIT = 'aaf5eb9169f8be116f16cc5576f099b45a196e6e'
DESUGAR_SOURCE = 'https://raw.githubusercontent.com/google/desugar_jdk_libs/73170c345e6a762fc6a1f0301bb15218850023ef'
LICENSES = {
    'Desugar-JDK-LICENSE.txt': {
        'url': f'{DESUGAR_SOURCE}/LICENSE',
        'size': 19274, 'sha256': '4b9abebc4338048a7c2dc184e9f800deb349366bdf28eb23c2677a77b4c87726',
    },
    'Desugar-JDK-ADDITIONAL-LICENSE-INFO.txt': {
        'url': f'{DESUGAR_SOURCE}/ADDITIONAL_LICENSE_INFO',
        'size': 2114, 'sha256': 'a69bce275ba7a3570af6579cb0f55682cd75fedfcd49e0e8e9022270c447c916',
    },
    'Desugar-JDK-ASSEMBLY-EXCEPTION.txt': {
        'url': f'{DESUGAR_SOURCE}/ASSEMBLY_EXCEPTION',
        'size': 1522, 'sha256': 'a44eb7b5caf5534c6ef536b21edb40b4d6babf91bf97d9d45596868618b2c6fb',
    },
    'OpenCV-LICENSE.txt': {
        'url': 'https://raw.githubusercontent.com/opencv/opencv/4.13.0/LICENSE',
        'size': 11358, 'sha256': 'cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30',
    },
    'Kotlinx-Serialization-LICENSE.txt': {
        'url': 'https://raw.githubusercontent.com/Kotlin/kotlinx.serialization/v1.11.0/LICENSE.txt',
        'size': 11356, 'sha256': 'c5accbbd8546e94c34aed24afe689a617627d18eed5a6c48277e48db57c23851',
    },
}
NDK_VERSION = '28.2.13676358'
TARGETS = {'arm64-v8a': 'aarch64-linux-android', 'x86_64': 'x86_64-linux-android'}
ORT_PATHS = (
    'java/src/main', 'include/onnxruntime/core/session', 'include/onnxruntime/core/providers',
)
TEMPLATES = Path('document_processing/pipeline_modules/page_registration/templates')
MODEL_LOCK = Path('document_processing/models.lock.json')
TEST_FIXTURES = (
    Path('conformance/material/INN_2017/synth_01_INN_2017.jpg'),
    Path('conformance/material/VISARUS_ALL/synth_01_VISARUS_ALL.jpg'),
    Path('samples/BIRTHCERT_1998/2_SYN_BIRTHCERT_2010.jpg'),
    Path('samples/BIRTHCERT_2018/1_SYN_BIRTHCERT_2020.jpg'),
    Path('conformance/material/INTPASSPORTADDR_ALL/synth_01_INTPASSPORTADDR_ALL.jpg'),
    Path('conformance/material/MIGRATIONCARD_ALL/synth_01_MIGRATIONCARD_ALL.jpg'),
    Path('conformance/material/SNILS_1996/synth_01_SNILS_1996.jpg'),
    Path('conformance/material/STS_1996/synth_01_STS_1996.jpg'),
    Path('conformance/material/STS_2019/synth_01_STS_2019.jpg'),
    Path('conformance/material/STSBACK_1996/synth_01_STSBACK_1996.jpg'),
    Path('conformance/material/STSBACK_2019/synth_01_STSBACK_2019.jpg'),
)
RELEASE_OCR_FIXTURES = (
    Path('samples/INTPASSPORT_2011/6_CR_INTPASSPORT_2011.jpg'),
    Path('conformance/material/SNILS_1996/synth_01_SNILS_1996.jpg'),
)
UNUSED_MODELS = ('OCR/cyrillic_fast/', 'OCR/latin_fast/', 'OCR/stamp_v4/',
                 'RegistrationRefs/', 'StampFields/')


def output(command, **kwargs):
    return subprocess.check_output(command, text=True, **kwargs).strip()


def source_checkout(parent, name, origin, commit, directories, existing=None):
    directory = existing or parent / name
    if existing is None and not directory.exists():
        with tempfile.TemporaryDirectory(dir=parent) as temporary:
            checkout = Path(temporary) / name
            subprocess.run(['git', 'init', '-q', checkout], check=True)
            subprocess.run(['git', 'remote', 'add', 'origin', origin], cwd=checkout, check=True)
            subprocess.run(['git', 'sparse-checkout', 'set', *directories], cwd=checkout, check=True)
            subprocess.run(['git', 'fetch', '--depth=1', '--filter=blob:none', 'origin', commit],
                           cwd=checkout, check=True)
            subprocess.run(['git', 'checkout', '--detach', 'FETCH_HEAD'], cwd=checkout, check=True)
            checkout.rename(directory)
    if output(['git', 'rev-parse', 'HEAD'], cwd=directory) != commit:
        raise ValueError(f'{name} source revision mismatch')
    if origin == RDOCS_PORT and output(['git', 'rev-parse', 'HEAD:reference'], cwd=directory) != RDOCS_REFERENCE_COMMIT:
        raise ValueError('RussianDocsOCR port and reference revisions do not match')
    if output(['git', 'status', '--porcelain', '--untracked-files=no'], cwd=directory):
        raise ValueError(f'{name} source contains tracked modifications')
    return directory


def verified_file(path, spec):
    if path.is_file():
        with path.open('rb') as stream:
            if matches(stream, spec['size'], spec['sha256']):
                return path
    fetch(path, spec)
    return path


def digest_file(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def copy_verified(source, target, spec=None):
    target.parent.mkdir(parents=True, exist_ok=True)
    if target.is_file() and target.stat().st_size == source.stat().st_size:
        expected = spec['sha256'] if spec else digest_file(source)
        if digest_file(target) == expected:
            return
    with tempfile.NamedTemporaryFile(dir=target.parent, delete=False) as temporary:
        pending = Path(temporary.name)
        try:
            with source.open('rb') as stream:
                shutil.copyfileobj(stream, temporary)
        except BaseException:
            # Windows does not allow deleting a still-open temporary file.
            temporary.close()
            pending.unlink(missing_ok=True)
            raise
    try:
        pending.replace(target)
    finally:
        pending.unlink(missing_ok=True)


def stage_document_assets(assets, reference, local_model_dir):
    assets.mkdir(parents=True, exist_ok=True)
    lock = json.loads((reference / MODEL_LOCK).read_bytes())
    base = 'https://github.com/protei300/RussianDocsOCR/releases/download'
    model_metadata = {}
    for entry in lock['files']:
        if entry['path'].startswith(UNUSED_MODELS):
            continue
        path = (Path('document_processing/models') / entry['path']).as_posix()
        release, asset = entry['release'], entry['asset']
        if not (re.fullmatch(r'models-v[0-9]+', release)
                and re.fullmatch(r'[A-Za-z0-9_.-]+', asset)
                and all(re.fullmatch(r'[A-Za-z0-9_.-]+', part) and part not in {'.', '..'}
                        for part in path.split('/'))):
            raise ValueError(f'Unsafe structured model path: {path}')
        model_metadata[path] = {
            'size': entry['size'], 'sha256': entry['sha256'], 'url': f'{base}/{release}/{asset}',
        }

    def stage_weight(item):
        path, spec = item
        destination = assets / path
        destination.parent.mkdir(parents=True, exist_ok=True)
        if local_model_dir is not None:
            local = local_model_dir / Path(path).relative_to('document_processing/models')
            if local.is_file():
                with local.open('rb') as stream:
                    if matches(stream, spec['size'], spec['sha256']):
                        copy_verified(local, destination, spec)
                        return
        verified_file(destination, spec)

    with ThreadPoolExecutor(max_workers=6) as pool:
        list(pool.map(stage_weight, model_metadata.items()))

    configuration = Path('document_processing/config')
    supplements = [
        configuration / 'models_path.yaml',
        configuration / 'ocr_alphabets.json',
        *(path.relative_to(reference) for path in (reference / TEMPLATES).iterdir()
          if path.is_file() and path.suffix in {'.json', '.png', '.jpg'}),
    ]
    files = [
        {'path': path, 'size': spec['size'], 'sha256': spec['sha256']}
        for path, spec in sorted(model_metadata.items())
    ]
    for path in sorted(supplements):
        source = reference / path
        copy_verified(source, assets / path)
        files.append({'path': path.as_posix(), 'size': source.stat().st_size,
                      'sha256': digest_file(source)})
    return files, lock['models_version']


def stage_document_models(build, reference, port, local_model_dir):
    assets = build / 'assets/structured-ocr'
    files, version = stage_document_assets(assets, reference, local_model_dir)
    notices = (
        ('RussianDocsOCR-LICENSE.txt', reference / 'LICENSE'),
        ('RussianDocsOCR-NOTICE.txt', reference / 'NOTICE'),
        ('RussianDocsOCR-JVM-LICENSE.txt', port / 'LICENSE'),
        ('RussianDocsOCR-JVM-NOTICE.txt', port / 'NOTICE'),
        *((name, ROOT / 'licenses/third-party/opencv-4.13.0' / name) for name in (
            'OpenCV-ARM-and-libcxx.txt', 'OpenCV-Codecs.txt',
            'OpenCV-Core.txt', 'OpenCV-Intel-x86.txt',
        )),
    )
    for name, source in notices:
        copy_verified(source, assets / 'licenses' / name)
    for name, spec in LICENSES.items():
        verified_file(assets / 'licenses' / name, spec)

    current = {assets / item['path'] for item in files}
    current.update(assets / 'licenses' / name for name, _ in notices)
    current.update(assets / 'licenses' / name for name in LICENSES)
    index = assets / 'index.json'
    for path in assets.rglob('*'):
        if path.is_file() and path != index and path not in current:
            path.unlink()

    # The upstream CLI probes its working directory; Android supplies its private model root.
    kotlin = build / 'kotlin'
    if kotlin.exists():
        shutil.rmtree(kotlin)
    shutil.copytree(port / 'java/docproc/src/main/kotlin', kotlin,
                    ignore=shutil.ignore_patterns('NativeLibraries.kt'))
    source_root = kotlin / 'net/russiandocs/docproc'
    patch_upstream(
        source_root / 'config/ModelPaths.kt',
        'val configured = System.getenv("RDOCS_MODELS_ROOT")',
        'val configured = System.getProperty("omnialldoc.russiandocs.root") ?: System.getenv("RDOCS_MODELS_ROOT")',
    )
    # Several sessions share the mobile heap. Release temporary CPU buffers after each model runs.
    patch_upstream(
        source_root / 'inference/Session.kt',
        'val options = OrtSession.SessionOptions()',
        'val options = OrtSession.SessionOptions()\n        if (device == Device.CPU) options.setCPUArenaAllocator(false)',
    )
    index.write_text(json.dumps(files, separators=(',', ':')), encoding='utf-8')
    print(f'RussianDocsOCR {version}: {len(files)} verified Android model inputs')


def patch_upstream(path, original, replacement, *, expected_occurrences=1):
    text = path.read_text(encoding='utf-8')
    if text.count(original) != expected_occurrences:
        raise ValueError(f'Update the Android compatibility patch for {path.name}')
    path.write_text(text.replace(original, replacement), encoding='utf-8')


def ndk_tools(ndk):
    revision = (ndk / 'source.properties').read_text()
    if not re.search(rf'^Pkg.Revision\s*=\s*{re.escape(NDK_VERSION)}$', revision, re.M):
        raise ValueError(f'Expected Android NDK {NDK_VERSION}')
    host = {'Linux': 'linux-x86_64', 'Darwin': 'darwin-x86_64',
            'Windows': 'windows-x86_64'}[platform.system()]
    return ndk / 'toolchains/llvm/prebuilt' / host


def tool(binaries, name):
    return binaries / (name + '.exe' if platform.system() == 'Windows' else name)


def build_jni(build, ndk, archive, ort, abis):
    llvm = ndk_tools(ndk)
    java = ort / 'java/src/main'
    jni = java / 'native'
    with tempfile.TemporaryDirectory(dir=build) as temporary:
        work = Path(temporary)
        headers = work / 'headers'
        classes = work / 'classes'
        headers.mkdir()
        classes.mkdir()
        (headers / 'onnxruntime_config.h').write_text(
            f'#pragma once\n#define ORT_VERSION "{ORT_VERSION}"\n', encoding='ascii',
        )
        sources = sorted([*(java / 'java').rglob('*.java'), *(java / 'android').rglob('*.java')])
        # An argument file also keeps Windows builds below the command length limit.
        args = work / 'javac.args'
        args.write_text('\n'.join(f'"{path.as_posix()}"' for path in sources), encoding='utf-8')
        # Use upstream's Java 8 API signatures, including Buffer.rewind() on Android.
        subprocess.run([
            'java', '-m', 'jdk.compiler/com.sun.tools.javac.Main',
            '--release', '8', '-g:none', '-h', headers, '-d', classes, '@' + str(args),
        ], check=True)
        library = build / 'onnxruntime-java.jar'
        subprocess.run(['java', '-m', 'jdk.jartool/sun.tools.jar.Main', '--create',
                        '--file', work / library.name, '-C', classes, '.'], check=True)
        native = [path for path in sorted(jni.glob('*.c')) if 'OrtTrainingSession' not in path.name]
        with ZipFile(archive) as package:
            for abi in abis:
                bundled = work / abi / 'libonnxruntime.so'
                bundled.parent.mkdir()
                with package.open(f'jni/{abi}/{bundled.name}') as source, bundled.open('wb') as target:
                    shutil.copyfileobj(source, target)
                bridge = work / abi / 'libonnxruntime4j_jni.so'
                subprocess.run([
                    tool(llvm / 'bin', 'clang'), '--target=' + TARGETS[abi] + '24',
                    '--sysroot=' + str(llvm / 'sysroot'), '-std=c11', '-D_GNU_SOURCE',
                    '-fPIC', '-O2', '-shared', '-fvisibility=hidden',
                    '-I', ort / 'include', '-I', ort / 'include/onnxruntime/core/session',
                    '-I', headers,
                    '-Wl,--no-undefined,-z,max-page-size=16384',
                    *native, bundled, '-ldl', '-lm', '-o', bridge,
                ], check=True)
                elf = output([tool(llvm / 'bin', 'llvm-readelf'), '--dyn-syms', '--wide', bridge])
                if f'OrtGetApiBase@VERS_{ORT_VERSION}' not in elf:
                    raise ValueError(f'{abi} JNI resolved an unexpected ONNX Runtime ABI')
                dependencies = output([tool(llvm / 'bin', 'llvm-readelf'), '--dynamic', bridge])
                if '(NEEDED)' not in dependencies or '[libonnxruntime.so]' not in dependencies:
                    raise ValueError(f'{abi} JNI must use the shared application runtime')
                destination = build / 'jniLibs' / abi / bridge.name
                destination.parent.mkdir(parents=True, exist_ok=True)
                bridge.replace(destination)
                print(f'{abi}: Java JNI linked to ONNX Runtime {ORT_VERSION}')
        (work / library.name).replace(library)


def verify_apk(apk, abi):
    root = 'assets/structured-ocr/'
    index = (BUILD / root / 'index.json').read_bytes()
    with ZipFile(apk) as package:
        if package.read(root + 'index.json') != index:
            raise ValueError('Structured OCR index does not match the staged build')
        for item in json.loads(index):
            with package.open(root + item['path']) as stream:
                if not matches(stream, item['size'], item['sha256']):
                    raise ValueError(f"Invalid structured OCR asset: {item['path']}")
        for name in ('libonnxruntime.so', 'libonnxruntime4j_jni.so', 'libopencv_java4.so'):
            if package.namelist().count(f'lib/{abi}/{name}') != 1:
                raise ValueError(f'Expected one {name} for {abi}')
        for path in (BUILD / root / 'licenses').iterdir():
            if package.read(root + 'licenses/' + path.name) != path.read_bytes():
                raise ValueError(f'Missing or changed OCR license: {path.name}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--ndk', type=Path)
    parser.add_argument('--abi', action='append', choices=TARGETS)
    parser.add_argument('--ort-source', type=Path)
    parser.add_argument('--ort-archive', type=Path)
    parser.add_argument('--port-source', type=Path)
    parser.add_argument('--reference-source', type=Path)
    parser.add_argument('--model-cache', type=Path)
    parser.add_argument('--test-fixtures', action='store_true')
    parser.add_argument('--jni-only', action='store_true')
    args = parser.parse_args()
    if args.ndk is None:
        sdk = os.environ.get('ANDROID_HOME') or os.environ.get('ANDROID_SDK_ROOT')
        if not sdk:
            parser.error('Pass --ndk or set ANDROID_HOME to the Android SDK')
        args.ndk = Path(sdk) / 'ndk' / NDK_VERSION

    BUILD.mkdir(parents=True, exist_ok=True)
    ort = source_checkout(BUILD, 'onnxruntime', ORT_SOURCE, ORT_COMMIT, ORT_PATHS, args.ort_source)
    archive = verified_file(args.ort_archive or BUILD / 'onnxruntime-android.zip', ORT_ARCHIVE)
    build_jni(BUILD, args.ndk, archive, ort, args.abi or list(TARGETS))
    if not args.jni_only:
        port = source_checkout(BUILD, 'russian-docs-ports', RDOCS_PORT, RDOCS_PORT_COMMIT,
                               ['java/docproc/src/main/kotlin'], args.port_source)
        reference_paths = ['document_processing/config', TEMPLATES.as_posix()]
        fixtures = tuple(dict.fromkeys((*TEST_FIXTURES, *RELEASE_OCR_FIXTURES)))
        if args.test_fixtures:
            reference_paths.extend(path.parent.as_posix() for path in fixtures)
        reference = source_checkout(
            BUILD, 'russian-docs-reference', RDOCS_REFERENCE, RDOCS_REFERENCE_COMMIT,
            reference_paths, args.reference_source,
        )
        stage_document_models(BUILD, reference, port, args.model_cache)
        if args.test_fixtures:
            if args.reference_source is None and not all((reference / path).is_file() for path in fixtures):
                subprocess.run(['git', 'sparse-checkout', 'add', *reference_paths],
                               cwd=reference, check=True)
            for path in fixtures:
                copy_verified(reference / path, BUILD / 'test-fixtures' / path.name)


if __name__ == '__main__':
    main()
