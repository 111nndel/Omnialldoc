from contextlib import nullcontext
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import MagicMock, patch

spec = importlib.util.spec_from_file_location(
    'android_checks', Path(__file__).parent / 'ci/run_android_checks.py')
qa = importlib.util.module_from_spec(spec)
spec.loader.exec_module(qa)


class AndroidChecksTests(unittest.TestCase):
    def run_phase(self, suite, output):
        with patch.dict(os.environ, {'ANDROID_HOME': str(output), 'EXPECTED_ANDROID_API': '36',
                                      'GITHUB_STEP_SUMMARY': ''}), \
                patch.object(qa, 'capture', side_effect=['36', 'x86_64', '4096']), \
                patch.object(qa.subprocess, 'Popen'), patch.object(qa.subprocess, 'run'), \
                patch.object(qa, 'test_manifest', return_value=nullcontext()), \
                patch.object(qa, 'emulator_onnx_runtime', return_value=nullcontext()):
            qa.checks('emulator-5554', output, suite=suite)

    def test_editors_validate_screenshots_and_stop_before_ordinary_build(self):
        names = [name + '-1.png' for name in qa.SUITES]
        with tempfile.TemporaryDirectory() as tmp, patch.object(qa, 'integration_check') as drive, \
                patch.object(qa, 'screenshot_names', return_value=names), patch.object(qa, 'run') as run:
            self.run_phase('editors', Path(tmp))
            drive.assert_called_once()
            run.assert_not_called()
            result = json.loads((Path(tmp) / 'summary.json').read_text())
            self.assertTrue(result['passed'])
            self.assertEqual([item['name'] for item in result['suites']], list(qa.SUITES))

    def test_app_starts_with_ordinary_build(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(qa, 'integration_check') as drive, \
                patch.object(qa, 'run', side_effect=RuntimeError('build stopped')) as run:
            with self.assertRaisesRegex(RuntimeError, 'build stopped'):
                self.run_phase('app', Path(tmp))
            drive.assert_not_called()
            self.assertIn('--target=lib/main.dart', run.call_args.args[0])
            self.assertFalse(json.loads((Path(tmp) / 'summary.json').read_text())['passed'])

    def test_offline_cleanup_preserves_the_original_failure(self):
        adb = ['adb', '-s', 'emulator-5554']
        disconnected = subprocess.CalledProcessError(1, adb)
        with patch.object(qa, 'capture', side_effect=[None, None, disconnected, disconnected]) as capture:
            with self.assertRaisesRegex(RuntimeError, 'OCR check failed') as error:
                with qa.offline_radios(adb):
                    raise RuntimeError('OCR check failed')
        self.assertEqual(capture.call_count, 4)
        self.assertEqual([call.args[0][-2:] for call in capture.call_args_list],
                         [['wifi', 'disable'], ['data', 'disable'],
                          ['wifi', 'enable'], ['data', 'enable']])
        self.assertEqual(len(error.exception.__notes__), 2)

    def test_manifest_is_restored_byte_for_byte_when_a_suite_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            manifest = root / 'android/app/src/debug/AndroidManifest.xml'
            manifest.parent.mkdir(parents=True)
            original = b'<manifest><!-- offline -->\r\n</manifest>\r\n'
            manifest.write_bytes(original)
            with self.assertRaisesRegex(RuntimeError, 'test failure'):
                with qa.test_manifest(manifest):
                    self.assertIn('android.permission.INTERNET', manifest.read_text())
                    raise RuntimeError('test failure')
            self.assertEqual(manifest.read_bytes(), original)

    @staticmethod
    def write_test_pin(root):
        (root / 'upstream').mkdir()
        (root / 'upstream/engines.lock.json').write_text(json.dumps({
            'engines': {'djvu-rs': {'commit': 'test-djvu-pin'},
                        'ebook-rs': {'commit': 'test-ebook-pin'}},
        }))

    def test_offline_integration_builds_and_drives_one_apk(self):
        for recognition_only in (False, True):
            with self.subTest(recognition_only=recognition_only), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                self.write_test_pin(root)
                (root / 'test/fixtures').mkdir(parents=True)
                (root / 'test/fixtures/ocr-android.png').write_bytes(qa.PNG)
                output = root / 'proof'
                (output / 'screenshots').mkdir(parents=True)
                (output / 'screenshots/stale.png').write_bytes(qa.PNG)
                adb = ['adb', '-s', 'emulator-5554']
                with patch.object(qa, 'ROOT', root), patch.object(qa, 'TEST_FIXTURES', []), \
                        patch.object(qa, 'capture') as capture, patch.object(qa, 'run') as run, \
                        patch.object(qa.subprocess, 'run'):
                    directory = qa.integration_check('emulator-5554', adb, output,
                                                     recognition_only=recognition_only)
                self.assertFalse((directory / 'stale.png').exists())
                build, install, drive = run.call_args_list
                self.assertEqual(build.args[0][:3], ['flutter', 'build', 'apk'])
                self.assertEqual(install.args[0][:4], [*adb, 'install'])
                self.assertEqual(drive.args[0][:2], ['flutter', 'drive'])
                self.assertIn(f'--use-application-binary={install.args[0][-1]}', drive.args[0])
                self.assertEqual(drive.kwargs['env']['AOC_SCREENSHOTS'], str(directory))
                target = 'gigaam_microphone_test' if recognition_only else 'android_suite'
                for command in [build, drive]:
                    self.assertIn(f'--target=integration_test/{target}.dart', command.args[0])
                    self.assertEqual('--dart-define=DJVU_PIN=test-djvu-pin' in command.args[0],
                                     not recognition_only)
                    self.assertEqual('--dart-define=EBOOK_PIN=test-ebook-pin' in command.args[0],
                                     not recognition_only)
                self.assertEqual([call.args[0][-2:] for call in capture.call_args_list[-4:]],
                                 [['wifi', 'disable'], ['data', 'disable'],
                                  ['wifi', 'enable'], ['data', 'enable']])

    def test_failed_suite_stops_before_building_or_installing_ordinary_app(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            manifest = root / 'android/app/src/debug/AndroidManifest.xml'
            manifest.parent.mkdir(parents=True)
            manifest.write_text('<manifest/>')
            self.write_test_pin(root)
            logcat = MagicMock()
            with patch.object(qa, 'ROOT', root), \
                    patch.dict(os.environ, {'ANDROID_HOME': tmp, 'GITHUB_STEP_SUMMARY': '',
                                            'EXPECTED_ANDROID_API': '37'}), \
                    patch.object(qa, 'emulator_onnx_runtime', return_value=nullcontext()), \
                    patch.object(qa, 'capture', side_effect=['37', 'x86_64', '16384']), \
                    patch.object(qa.subprocess, 'Popen', return_value=logcat), \
                    patch.object(qa, 'run', side_effect=RuntimeError('native edit failed')) as run:
                with self.assertRaisesRegex(RuntimeError, 'native edit failed'):
                    qa.checks('emulator-5554', root / 'proof')
            self.assertEqual(run.call_count, 1)
            self.assertEqual(manifest.read_text(), '<manifest/>')
            report = json.loads((root / 'proof/summary.json').read_text())
            self.assertFalse(report['passed'])
            self.assertEqual((report['api'], report['pageSize']), (37, 16384))
            self.assertEqual(report['suites'], [])
            self.assertIn('native edit failed', report['error'])
            logcat.terminate.assert_called_once()

    def test_bad_permissions_and_fake_images_cannot_be_reported_as_verified(self):
        allowed = "uses-permission: name='android.permission.CAMERA'\nuses-permission: name='android.permission.INTERNET'\nuses-permission: name='android.permission.RECORD_AUDIO'\nuses-permission: name='android.permission.REQUEST_INSTALL_PACKAGES'\n"
        for name in ['ACCESS_WIFI_STATE', 'ACCESS_NETWORK_STATE', 'MANAGE_EXTERNAL_STORAGE',
                     'ACCESS_LOCAL_NETWORK', 'NEARBY_WIFI_DEVICES', 'BLUETOOTH_CONNECT',
                     'BLUETOOTH_SCAN', 'BLUETOOTH_ADVERTISE', 'UWB_RANGING']:
            with self.assertRaises(ValueError):
                qa.verify_update_permissions(allowed + f"uses-permission: name='android.permission.{name}'")
        for missing in ['CAMERA', 'INTERNET', 'RECORD_AUDIO', 'REQUEST_INSTALL_PACKAGES']:
            with self.assertRaises(ValueError):
                qa.verify_update_permissions(f"uses-permission: name='android.permission.{missing}'")
        qa.verify_update_permissions(allowed + "uses-permission: name='app.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION'")
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            with self.assertRaises(RuntimeError):
                qa.screenshot_names(directory)
            (directory / 'capture.png').write_text('run-as: permission denied')
            with self.assertRaises(RuntimeError):
                qa.screenshot_names(directory)

    def test_arm64_upgrade_requires_both_versions_in_order(self):
        adb = ['adb', '-s', 'emulator-5554']
        states = ['x86_64,arm64-v8a', '', 'versionCode=10 installed primaryCpuAbi=arm64-v8a',
                  'versionCode=11 installed primaryCpuAbi=arm64-v8a']
        with tempfile.TemporaryDirectory() as tmp, patch.object(qa, 'run') as run, \
                patch.object(qa, 'capture', side_effect=states):
            root = Path(tmp)
            packages = [(root / f'{code}.apk', code) for code in (10, 11)]
            for path, _ in packages:
                path.touch()
            self.assertEqual(qa.arm64_upgrade(adb, root, packages), [10, 11])
            self.assertEqual([c.args[0] for c in run.call_args_list],
                             [[*adb, 'install', '-r', path] for path, _ in packages])
            self.assertFalse(any(root.iterdir()))

    def test_physical_devices_are_rejected_before_any_process_is_started(self):
        with patch.object(qa, 'capture') as capture:
            with self.assertRaises(ValueError):
                qa.checks('physical-phone', Path('unused'))
            capture.assert_not_called()


if __name__ == '__main__':
    unittest.main()
