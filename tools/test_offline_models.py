import hashlib
import io
import json
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from zipfile import ZipFile

import offline_models as models


class OfflineModelTest(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory()
        self.addCleanup(workspace.cleanup)
        self.root = Path(workspace.name)
        self.lock = self.root / models.LOCK
        self.lock.parent.mkdir()
        self.data = json.loads((models.ROOT / models.LOCK).read_bytes())
        self.contents = {}
        for pack in [*self.data['packs'].values(), self.data['onnxRuntime']]:
            for entry in pack.get('files', []) + pack['notices']:
                name = entry['path']
                content = name.encode()
                self.contents[name] = content
                entry.update(size=len(content), sha256=hashlib.sha256(content).hexdigest())
                path = self.root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(content)
        self.write_lock()

    def write_lock(self):
        self.lock.write_text(json.dumps(self.data), encoding='utf-8')

    def package(self, *, extra=None, change=None):
        apk = self.root / 'app.apk'
        with ZipFile(apk, 'w') as archive:
            archive.write(self.lock, models.APK_PREFIX + models.LOCK)
            for path, contents in self.contents.items():
                archive.writestr(models.APK_PREFIX + path, b'corrupt' if path == change else contents)
            if extra:
                archive.writestr(extra, b'unexpected')
        return apk

    def test_reuses_verified_file_and_repairs_same_length_corruption(self):
        name = 'assets/ocr/models/det.onnx'
        path = self.root / name
        with patch.object(models, 'fetch', side_effect=lambda path, _: path.write_bytes(self.contents[name])) as fetch:
            models.stage(self.root)
            fetch.assert_not_called()
            path.write_bytes(b'x' * len(self.contents[name]))
            models.stage(self.root)
            fetch.assert_called_once()
        self.assertEqual(path.read_bytes(), self.contents[name])

    def test_saturated_host_is_retried_without_changing_the_pinned_model(self):
        name = 'assets/ocr/models/det.onnx'
        path = self.root / name
        original = self.contents[name]
        entry = models.load_lock(self.root)[name]
        def unavailable():
            return models.urllib.error.HTTPError(entry['url'], 503, 'busy', {'Retry-After': '3'}, None)
        responses = [unavailable() for _ in range(4)] + [io.BytesIO(original)]
        with patch.object(models.urllib.request, 'urlopen', side_effect=responses), \
                patch.object(models.time, 'sleep') as sleep:
            models.fetch(path, entry)
            self.assertEqual([call.args[0] for call in sleep.call_args_list], [3, 3, 4, 8])
        self.assertEqual(path.read_bytes(), original)
        with patch.object(models.urllib.request, 'urlopen', side_effect=lambda *a, **k: io.BytesIO(b'bad')), \
                patch.object(models.time, 'sleep'), self.assertRaises(ValueError):
            models.fetch(path, entry)
        self.assertEqual(path.read_bytes(), original)

    def test_notice_preparation_does_not_fetch_inference_assets(self):
        weights = self.root / 'assets/ocr/models/det.onnx'
        notice = self.root / 'assets/legal/onnxruntime-notices.txt'
        weights.unlink()
        notice.unlink()

        def fetch(path, _):
            path.write_bytes(self.contents[path.relative_to(self.root).as_posix()])

        with patch.object(models, 'fetch', side_effect=fetch) as download:
            models.stage(self.root, notices_only=True)
        self.assertEqual([call.args[0] for call in download.call_args_list], [notice])
        self.assertFalse(weights.exists())
        self.assertEqual(notice.read_bytes(), self.contents[notice.relative_to(self.root).as_posix()])

    def test_correct_apk_and_model_notice_are_verified(self):
        models.verify_apk(self.package(), self.root)
        with self.assertRaisesRegex(ValueError, 'RussianDocsOCR-NOTICE'):
            models.verify_apk(self.package(change='assets/ocr/models/RussianDocsOCR-NOTICE.txt'), self.root)

    def test_legacy_and_undeclared_assets_are_rejected(self):
        for name, error in [
            ('lib/arm64-v8a/libtesseract.so', 'legacy'),
            ('lib/arm64-v8a/libsherpa-onnx-cxx-api.so', 'unused Sherpa'),
            (models.APK_PREFIX + 'assets/ocr/models/obsolete.onnx', 'undeclared'),
        ]:
            with self.subTest(name=name):
                with self.assertRaisesRegex(ValueError, error):
                    models.verify_apk(self.package(extra=name), self.root)

    def test_pack_requires_a_compatible_adapter_and_attribution(self):
        pack = self.data['packs']['dictation']
        pack['format'] = 'different-asr'
        self.write_lock()
        with self.assertRaisesRegex(ValueError, 'Incompatible'):
            models.load_lock(self.root)
        pack['format'] = 'sherpa-nemo-ctc-16k-64'
        pack['notices'] = []
        self.write_lock()
        with self.assertRaisesRegex(ValueError, 'license'):
            models.load_lock(self.root)

    def test_exports_each_model_with_its_contract_and_notices(self):
        destination = self.root / 'packs'
        models.export_packs(destination, self.root)
        for key, pack in self.data['packs'].items():
            with ZipFile(destination / f'Omnialldoc-{key}-model.zip') as archive:
                descriptor = json.loads(archive.read('model-pack.json'))
                self.assertEqual(descriptor, {'schema': 1, 'id': key, 'pack': pack})
                for group, items in [('files', pack['files']), ('licenses', pack['notices'])]:
                    for item in items:
                        path = item['path']
                        self.assertEqual(archive.read(f'{group}/{Path(path).name}'), self.contents[path])

    @unittest.skipUnless(shutil.which('keytool') and shutil.which('jarsigner'), 'JDK signing tools are unavailable')
    def test_signing_accepts_an_intact_pack_and_rejects_a_changed_asset(self):
        destination = self.root / 'packs'
        models.export_packs(destination, self.root)
        pack = destination / 'Omnialldoc-paddle-model.zip'
        key = self.root / 'test.p12'
        signing_key = ['-keystore', str(key), '-storepass', 'android']
        subprocess.run([
            'keytool', '-genkeypair', *signing_key, '-alias', 'test', '-keyalg', 'RSA',
            '-keysize', '2048', '-validity', '365', '-dname', 'CN=Temporary test key',
        ], check=True, capture_output=True)
        subprocess.run([
            'jarsigner', *signing_key, '-sigalg', 'SHA256withRSA', '-digestalg', 'SHA-256', str(pack), 'test',
        ], check=True, capture_output=True)
        check = ['jarsigner', '-verify', '-strict', *signing_key]
        subprocess.run([*check, str(pack), 'test'], check=True, capture_output=True)
        damaged = destination / 'changed.zip'
        with ZipFile(pack) as signed, ZipFile(damaged, 'w') as copy:
            for entry in signed.namelist():
                copy.writestr(entry, b'changed' if entry == 'files/det.onnx' else signed.read(entry))
        result = subprocess.run([*check, str(damaged), 'test'], capture_output=True)
        self.assertNotEqual(result.returncode, 0)
