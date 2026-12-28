import importlib.util
from pathlib import Path
import re
import tempfile
import unittest

spec = importlib.util.spec_from_file_location('candidate', Path(__file__).parent / 'ci/package_candidate.py')
candidate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(candidate)

from rewrite_release_metadata import notes_for, prepare, render


class ReleaseIdentityTests(unittest.TestCase):
    def test_current_candidate_has_valid_english_notes(self):
        manifest = (Path(__file__).resolve().parents[1] / 'pubspec.yaml').read_text(encoding='utf-8')
        version = re.search(r'^version: ([0-9]+[.][0-9]+[.][0-9]+)[+]', manifest, re.M)
        self.assertIsNotNone(version)
        name, _ = notes_for(f'v{version[1]}-alpha.1')
        self.assertEqual(name, f'release-{version[1]}-alpha.1.md')

    def test_compact_notes_use_uploaded_assets_and_preserve_provenance(self):
        tag = 'v0.83.0-alpha.2'
        old = 'ArtOfficeCraft-Mobile-0.83.0-arm64-preview.apk'
        apk = 'Omnialldoc-0.83.0-arm64-preview.apk'
        repo = '111nndel/Omnialldoc'
        base = f'https://github.com/{repo}/releases/download/{tag}/'
        assets = [old, apk, 'SHA256SUMS.txt', 'Omnialldoc-Windows-x64.zip']
        release = dict(id=1, tag_name=tag, draft=False,
                       body='Source commit: `' + 'a' * 40 + '` /actions/runs/123',
                       assets=[dict(name=name, state='uploaded', browser_download_url=base + name)
                               for name in assets])
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory)
            [(name, rid, body)] = prepare(repo, [release], output)
            self.assertEqual((name, rid), (tag, 1))
            self.assertEqual((output / f'{tag}.original.md').read_text(), release['body'])
            self.assertIn(apk, body)
            self.assertNotIn(old, body)
            self.assertIn('Windows x64', body)
            self.assertNotIn('Linux x64', body)
            self.assertIn('/commit/' + 'a' * 40, body)
            self.assertIn('/actions/runs/123', body)
            self.assertEqual(prepare(repo, [dict(release, body=body)], output), [])
            with self.assertRaisesRegex(ValueError, 'asset URL'):
                prepare('owner/other', [release], output)
        self.assertIn(old, render(repo, tag, [old, 'SHA256SUMS.txt']))
        for invalid in ([apk], ['other.apk', 'SHA256SUMS.txt'], ['SHA256SUMS.txt']):
            with self.assertRaises(ValueError):
                render(repo, tag, invalid)

    def test_only_tags_identify_a_release(self):
        self.assertEqual(candidate.release_tag('refs/tags/v0.24.0-alpha.2', '0.24.0'), 'v0.24.0-alpha.2')
        for prefix in ('refs/heads/codex/release-', 'refs/heads/release-request/'):
            self.assertEqual(candidate.release_tag(prefix + 'v0.24.0-alpha.2', '0.24.0'), '')
        self.assertEqual(candidate.release_tag('refs/heads/codex/editor-fix', '0.24.0'), '')
        self.assertEqual(candidate.release_tag('refs/pull/2/merge', '0.24.0'), '')

    def test_only_explicit_multiplatform_releases_link_desktop_builds(self):
        repo = '111nndel/Omnialldoc'
        tag = 'v0.90.0-alpha.1'
        for ref, requested, desktop in [
                ('refs/heads/checks/full/qa', False, False),
                ('refs/heads/main', True, False),
                ('refs/tags/' + tag, False, False),
                ('refs/tags/' + tag, True, True)]:
            with self.subTest(ref=ref, requested=requested):
                actual_tag = candidate.release_tag(ref, '0.90.0')
                assets = candidate.release_assets(repo, '0.90.0', actual_tag, include_desktop=requested)
                notes = render(repo, actual_tag or tag, assets)
                self.assertIn('Omnialldoc-0.90.0-arm64-preview.apk', notes)
                self.assertIn('SHA256SUMS.txt', notes)
                for archive in ('Omnialldoc-Windows-x64.zip', 'Omnialldoc-Linux-x64.tar.gz'):
                    self.assertEqual(archive in notes, desktop)

    def test_mismatched_or_malformed_release_request_fails_closed(self):
        for suffix in ('v0.23.0-alpha.1', 'v0.24.0', 'v0.24.0-alpha.1/x', 'v0.24.0-alpha.1\n'):
            with self.assertRaises(ValueError):
                candidate.release_tag('refs/tags/' + suffix, '0.24.0')

    def test_release_cannot_inherit_nearby_devices_from_internet(self):
        for badging in ["", "targetSdkVersion:'36'", "targetSdkVersion:'REL'"]:
            with self.assertRaisesRegex(ValueError, 'implicit local network'):
                candidate.verify_release_manifest(badging)
        self.assertEqual(candidate.verify_release_manifest("targetSdkVersion:'37'\n"), 37)

    def test_manifest_verification_rejects_the_android_debuggable_marker(self):
        badging = "targetSdkVersion:'37'\napplication: label='Omnialldoc'\n"
        candidate.verify_release_manifest(badging)
        with self.assertRaisesRegex(ValueError, 'allows Android debugging'):
            candidate.verify_release_manifest(badging + 'application-debuggable\n')

if __name__ == '__main__':
    unittest.main()
