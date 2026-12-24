"""Build, exercise and archive a self-contained desktop preview."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
from urllib.parse import urlparse
from urllib.request import url2pathname

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from offline_models import load_lock, matches
from structured_ocr import (
    RDOCS_PORT, RDOCS_PORT_COMMIT, RDOCS_REFERENCE, RDOCS_REFERENCE_COMMIT,
    RELEASE_OCR_FIXTURES, TEST_FIXTURES, TEMPLATES, source_checkout,
    stage_document_assets, patch_upstream, verified_file,
)

ROOT = Path(__file__).resolve().parents[2]
WINDOWS = os.name == 'nt'
PLATFORM = 'windows' if WINDOWS else 'linux'
EXE = '.exe' if WINDOWS else ''
RUNTIME = 'win-x64' if WINDOWS else 'linux-x64'
RUST_TARGET = 'x86_64-pc-windows-msvc' if WINDOWS else 'x86_64-unknown-linux-gnu'
CORE_MANIFEST = 'native/artoffice_core/Cargo.toml'


def run(*arguments, **kwargs):
    args = [str(arg) for arg in arguments]
    print('Running: ' + ' '.join(args), flush=True)
    executable = shutil.which(args[0])
    if executable is None:
        raise FileNotFoundError(args[0])
    return subprocess.run([executable, *args[1:]], cwd=kwargs.pop('cwd', ROOT),
                          check=True, **kwargs)


def nuget_notices(project, fields):
    """Include the notices provided with the runtime and referenced packages."""
    assets = json.loads((project / 'obj/project.assets.json').read_bytes())
    packages = [item.lower() for item in assets['libraries']
                if assets['libraries'][item]['type'] == 'package']
    packages.append(f'microsoft.netcore.app.runtime.{RUNTIME}/8.0.34')
    notices = fields / 'licenses'
    for package in packages:
        for root in assets['packageFolders']:
            path = Path(root) / package
            if not path.is_dir():
                continue
            for entry in path.iterdir():
                if entry.is_file() and entry.name.lower().startswith(
                    ('license', 'thirdpartynotices', 'third-party-notices', 'notice')
                ) and entry.suffix.lower() in ('.txt', '.md', ''):
                    name = entry.name if entry.suffix else f'{entry.name}.txt'
                    shutil.copy(entry, notices / f'{path.parent.name}-{name}')
            break


def structured_fields(bundle, work):
    address = next(photo for photo in TEST_FIXTURES if photo.parent.name == 'INTPASSPORTADDR_ALL')
    fixtures = (*RELEASE_OCR_FIXTURES, address,
                *(photo for photo in TEST_FIXTURES if photo.parent.name in {'INN_2017', 'VISARUS_ALL'}))
    reference = source_checkout(
        work, 'reference', RDOCS_REFERENCE, RDOCS_REFERENCE_COMMIT,
        ['document_processing/config', TEMPLATES.as_posix(),
         *(path.parent.as_posix() for path in fixtures)],
    )
    port = source_checkout(work, 'ports', RDOCS_PORT, RDOCS_PORT_COMMIT, ['dotnet'])
    dotnet = work / 'dotnet'
    shutil.copytree(port / 'dotnet', dotnet)
    library = dotnet / 'src/RussianDocs.DocumentProcessing/RussianDocs.DocumentProcessing.csproj'
    # One CPU runtime per process. The GPU package also carries unused CUDA binaries.
    patch_upstream(library, 'Include="Microsoft.ML.OnnxRuntime.Gpu"',
                   'Include="Microsoft.ML.OnnxRuntime"')
    for compound in ('OpenCvSharp4.runtime.win', 'OpenCvSharp4.official.runtime.linux-x64'):
        patch_upstream(library, f'Include="{compound}"', f'Include="{compound}.slim"')
        patch_upstream(dotnet / 'Directory.Packages.props',
                       f'Include="{compound}"', f'Include="{compound}.slim"')
    project = dotnet / 'src/Omnialldoc.Fields'
    shutil.copytree(ROOT / 'native/desktop_document_fields', project)
    fields = bundle / 'lib/fields'
    run('dotnet', 'publish', project / 'Omnialldoc.Fields.csproj',
        '-c', 'Release', '-r', RUNTIME, '--self-contained', 'true',
        '-p:RuntimeFrameworkVersion=8.0.34', '-p:DebugType=None',
        '-p:DebugSymbols=false', '-o', fields)
    files, version = stage_document_assets(fields, reference, None)
    print(f'RussianDocsOCR {version}: {len(files)} verified model inputs', flush=True)
    notices = fields / 'licenses'
    notices.mkdir(exist_ok=True)
    for component, source in [('RussianDocsOCR', reference), ('RussianDocsOCR-dotnet', port)]:
        for name in ('LICENSE', 'NOTICE'):
            shutil.copy(source / name, notices / f'{component}-{name}.txt')
    verified_file(notices / 'OpenCvSharp-LICENSE.txt', {
        'url': 'https://raw.githubusercontent.com/shimat/opencvsharp/b161e7e012f5101f6d5dc68a835c59db6cc88b18/LICENSE',
        'size': 11336,
        'sha256': '93a73400a67ba64071d073386c96b21da8d8265574de0c71520061f741b0d645',
    })
    for name in ('OpenCV-Core.txt', 'OpenCV-Codecs.txt', 'OpenCV-Intel-x86.txt'):
        shutil.copy(ROOT / 'licenses/third-party/opencv-4.13.0' / name, notices)
    nuget_notices(project, fields)
    for fixture in fixtures:
        expected = fixture.parent.name
        photo = (reference / fixture).read_bytes()
        probe = run(fields / f'omnialldoc-fields{EXE}', len(photo), input=photo,
                    capture_output=True, timeout=180)
        result = json.loads(probe.stdout)
        if result is None or result['type'] != expected:
            raise ValueError(f'Desktop classification failed for {expected}')
        if fixture == address:
            if not any(f['id'] == 'Address' and f['value'] and f['needsReview'] for f in result['fields']):
                raise ValueError('Missing registration address or review flag')
        elif len(result['fields']) < 4:
            raise ValueError(f'Desktop fields failed for {expected}')
        print(f'{expected}: {len(result["fields"])} fields over stdin', flush=True)


def verify_text_assets(bundle):
    assets = bundle / 'data/flutter_assets'
    for name, entry in load_lock(ROOT).items():
        with (assets / name).open('rb') as stream:
            if not matches(stream, entry['size'], entry['sha256']):
                raise ValueError(f'Invalid bundled model or notice {name}')


def fill_runtime(bundle):
    runtime_dir = bundle if WINDOWS else bundle / 'lib'
    runtime = runtime_dir / ('onnxruntime.dll' if WINDOWS else 'libonnxruntime.so')
    if not runtime.is_file():
        config = json.loads((ROOT / '.dart_tool/package_config.json').read_bytes())
        uri = next(item['rootUri'] for item in config['packages']
                   if item['name'] == f'sherpa_onnx_{PLATFORM}')
        path = Path(url2pathname(urlparse(uri).path))
        candidates = [file for file in path.rglob(runtime.name)
                      if not any('arm' in part.lower() for part in file.parts)]
        if len(candidates) != 1:
            raise ValueError(f'Expected one x64 ONNX Runtime in {path}, got {candidates}')
        shutil.copy(candidates[0], runtime)
    if WINDOWS:
        for name in ('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll'):
            if not (runtime_dir / name).exists():
                raise ValueError(f'Missing app-local Microsoft runtime: {name}')
    return runtime


def run_core_checks(bundle, runtime, work):
    tools = ('smoke_native_workers', 'smoke_image_ocr')
    for tool in tools:
        probe = bundle / (tool + EXE)
        try:
            run('dart', 'compile', 'exe', f'tools/{tool}.dart', '-o', probe)
            flags = [] if tool == tools[0] else [runtime, bundle / 'data/flutter_assets/assets/ocr/models']
            run(probe, *flags, cwd=work, timeout=240)
        finally:
            probe.unlink(missing_ok=True)
            probe.with_suffix('.exe.pdb').unlink(missing_ok=True)


if __name__ == '__main__':
    destination = ROOT / 'build/desktop'
    destination.mkdir(parents=True, exist_ok=True)
    run('python', 'tools/engine_updater.py', 'stage')
    run('python', 'tools/sync_native_pins.py')
    metadata = destination / 'core-licenses-metadata.json'
    with metadata.open('wb') as output:
        run('cargo', '+1.99.1', 'metadata', '--locked',
            '--format-version', '1', '--filter-platform', RUST_TARGET,
            '--manifest-path', CORE_MANIFEST, stdout=output)
    run('python', 'tools/collect_rust_licenses.py', '--metadata', metadata)
    run('flutter', 'build', PLATFORM, '--release', '--no-pub')
    relative = 'windows/x64/runner/Release' if WINDOWS else 'linux/x64/release/bundle'
    bundle = destination / f'Omnialldoc-{PLATFORM}-x64'
    shutil.copytree(ROOT / 'build' / relative, bundle)
    if WINDOWS:
        core = 'artoffice_core.dll'
        target = bundle / core
    else:
        core = 'libartoffice_core.so'
        target = bundle / 'lib' / core
    for name in ('LICENSE', 'THIRD_PARTY_NOTICES.md'):
        shutil.copy(ROOT / name, bundle)
    shutil.copy(ROOT / 'docs/desktop-portable.txt', bundle / 'Readme.txt')
    verify_text_assets(bundle)
    onnx = fill_runtime(bundle)
    with TemporaryDirectory(prefix='omni-desktop-') as work:
        work = Path(work)
        structured_fields(bundle, work)
        run('cargo', '+1.99.1', 'build', '--release', '--locked', '--manifest-path',
            CORE_MANIFEST)
        shutil.copyfile(ROOT / 'native/artoffice_core/target/release' / core, target)
        run_core_checks(bundle, onnx, work)
