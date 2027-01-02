import subprocess
import tempfile
import unittest
from unittest.mock import patch
from pathlib import Path
import engine_updater as m

class UpdaterTests(unittest.TestCase):
    def test_model_changes_follow_content_and_paired_source_pins(self):
        import offline_models
        import structured_ocr as ocr

        port = {'sha': '2' * 40,
                'tree': [{'path': 'reference', 'type': 'commit', 'sha': ocr.RDOCS_REFERENCE_COMMIT}]}
        lock = {'models_version': 'v22', 'files': []}
        catalogs = {}
        assets = []
        for item in offline_models.load_lock().values():
            url = item.get('url', '')
            if '/resolve/' in url and url.startswith('https://huggingface.co/'):
                repo, asset = url.split('/resolve/')
                repo = repo.removeprefix('https://huggingface.co/')
                api = f'https://huggingface.co/api/models/{repo}?blobs=true'
                catalogs.setdefault(api, {'siblings': []})['siblings'].append({
                    'rfilename': asset.split('/', 1)[1], 'lfs': {'sha256': item['sha256']},
                })
            if '/releases/download/models-' in url:
                assets.append({'name': url.rsplit('/', 1)[1], 'size': item['size'],
                               'digest': 'sha256:' + item['sha256']})

        def fixture(url):
            if url.endswith('/git/ref/heads/main'):
                return {'object': {'sha': ocr.RDOCS_PORT_COMMIT}}
            if url.endswith('/git/trees/' + ocr.RDOCS_PORT_COMMIT):
                return port
            if url.endswith('/releases/tags/models-v4'):
                return {'assets': assets}
            if url.endswith('/models.lock.json'):
                return lock
            return catalogs[url]

        with patch.object(m, '_metadata', side_effect=fixture):
            states = m.model_updates()
            self.assertEqual(len(states), 9)
            self.assertTrue(all(item['state'] == 'CURRENT' for item in states.values()))
            port['tree'][0]['sha'] = '1' * 40
            lock['files'].append({'asset': assets[0]['name'], 'sha256': '0' * 64})
            next(iter(catalogs.values()))['siblings'].clear()
            changed = m.model_updates()
            self.assertEqual(changed['RussianDocsOCR']['state'], 'REVIEW')
            self.assertGreaterEqual(sum(item['state'] == 'REVIEW' for item in changed.values()), 3)

    def test_metadata_auth_only_on_direct_github_api_requests(self):
        import io
        with patch.dict(m.os.environ, GH_TOKEN='test-only'), patch.object(
            m.urllib.request, 'urlopen', side_effect=lambda *a, **kw: io.BytesIO(b'{}')
        ) as get:
            for url, auth in [
                ('https://api.github.com/repos/owner/project', 'Bearer test-only'),
                ('https://api.github.com.example.org/', None),
                ('https://raw.githubusercontent.com/owner/project/main/lock', None),
                ('https://huggingface.co/api/models/example', None),
                ('http://api.github.com/', None),
            ]:
                self.assertEqual(m._metadata(url), {})
                req = get.call_args.args[0]
                self.assertEqual(req.get_header('Authorization'), auth)
                self.assertNotIn('Authorization', req.headers)

    def test_retry_only_transient_metadata_failures(self):
        import io
        url = 'https://example.org/models'
        def error(code):
            return m.HTTPError(url, code, 'test', {}, io.BytesIO())
        with patch.object(m.time, 'sleep') as delay, patch.object(
            m.urllib.request, 'urlopen', side_effect=[
                error(503), io.BytesIO(b'{"ok":true}'), error(404),
                error(502), error(503), TimeoutError(),
            ]
        ) as get:
            self.assertEqual(m._metadata(url), {'ok': True})
            self.assertEqual(get.call_count, 2)
            with self.assertRaises(m.HTTPError):
                m._metadata(url)
            self.assertEqual(get.call_count, 3)
            with self.assertRaises(TimeoutError):
                m._metadata(url)
            self.assertEqual(get.call_count, 6)
            self.assertEqual(delay.call_count, 3)

    def test_versions(self):
        self.assertLess(m.version('v0.14.0'), m.version('v0.15.0'))
        for t in ('main', 'v0.14.0-rc', '../x', 'v0.01.0'):
            with self.assertRaises(ValueError):
                m.version(t)

    def test_ebook_root_is_pinned_to_its_own_stable_release(self):
        item = m.config()['engines'][m.EBOOK]
        self.assertEqual(item['repo'], 'https://github.com/SV-stark/ebook-rs.git')
        with patch.object(m, '_metadata', return_value={'tag_name': item['tag']}) as read:
            self.assertEqual(m.latest(m.EBOOK), item['tag'])
            read.assert_called_once_with('https://api.github.com/repos/SV-stark/ebook-rs/releases/latest')
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            (folder/'Cargo.toml').write_text('[package]\nname = "ebook-rs"\nversion = "0.24.0"\n')
            m.cargo_valid(folder, 'v0.24.0', m.EBOOK)
            with self.assertRaisesRegex(RuntimeError,'Unexpected'):
                m.cargo_valid(folder, 'v0.24.0', m.DJVU)

    def test_djvu_latest_uses_official_stable_release(self):
        with patch.object(m, '_metadata', return_value={'tag_name': 'v1.0.0'}) as read:
            self.assertEqual(m.latest(m.DJVU), 'v1.0.0')
            read.assert_called_once_with('https://api.github.com/repos/matyushkin/djvu-rs/releases/latest')
            for invalid in ({'tag_name':'main'}, {'tag_name':'v1.0.1-rc.1'},
                            {'tag_name':'v1.0.1','prerelease':True}, {'tag_name':'v1.0.1','draft':True}):
                read.return_value = invalid
                with self.assertRaises((ValueError,RuntimeError)):
                    m.latest(m.DJVU)

    def test_djvu_staging_refuses_moved_tags_and_branches(self):
        current = m.config()['engines'][m.DJVU]
        m.version(current['tag'])
        with patch.object(m,'git',return_value='0'*40 + ' refs/tags/' + current['tag']) as git:
            with self.assertRaisesRegex(RuntimeError,'Pinned tag moved'):
                m.stage_one(m.DJVU,current['tag'])
            with self.assertRaises(ValueError):
                m.stage_one(m.DJVU,'main')
            self.assertEqual(git.call_count,1)
            self.assertEqual(git.call_args.args[:3],('ls-remote','--tags',m.DJVU_REPO))

    def test_djvu_root_package_must_match_tag(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            manifest = folder/'Cargo.toml'
            manifest.write_text('[package]\nname = "djvu-rs"\nversion = "1.0.0"\n')
            m.cargo_valid(folder,'v1.0.0',m.DJVU)
            with self.assertRaisesRegex(RuntimeError,'version'):
                m.cargo_valid(folder,'v1.0.1',m.DJVU)
            manifest.write_text('[package]\nname = "other"\nversion = "1.0.0"\n')
            with self.assertRaisesRegex(RuntimeError,'Unexpected djvu-rs package'):
                m.cargo_valid(folder,'v1.0.0',m.DJVU)

    def test_pins(self):
        x=m.config()
        self.assertEqual(set(x['engines']),set(m.ENGINES))
        for n,c in x['engines'].items():
            self.assertTrue(c['repo'].endswith('/'+n+'.git'))
            self.assertEqual(40,len(c['commit']))

    def test_reject_untracked_compiler_input(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder=Path(tmp)
            subprocess.run(['git','init','--quiet',str(folder)],check=True)
            self.assertTrue(m.clean_source(folder))
            (folder/'ARTOFFICECRAFT_SOURCE_ATTESTATION.json').write_text('{}')
            self.assertTrue(m.clean_source(folder))
            (folder/'build.rs').write_text('fn main() {}')
            self.assertFalse(m.clean_source(folder))

    def test_interrupted_clone_retries_only_that_engine_in_a_clean_directory(self):
        pin = m.config()['engines']['wordcraft']
        attempts = []
        def run(cmd, **kwargs):
            if cmd[1] == 'ls-remote':
                return subprocess.CompletedProcess(cmd, 0, pin['commit'] + ' refs/tags/' + pin['tag'], '')
            if cmd[1] == 'rev-parse':
                return subprocess.CompletedProcess(cmd, 0, pin['commit'], '')
            self.assertEqual(cmd[1], 'clone')
            folder = Path(cmd[-1])
            self.assertFalse(any(folder.iterdir()))
            attempts.append(folder)
            if len(attempts) == 1:
                (folder / 'partial').touch()
                return subprocess.CompletedProcess(cmd, 128, '', 'fatal: Empty reply from server')
            (folder / 'Cargo.toml').write_text(f'[workspace.package]\nversion = "{pin["tag"][1:]}"\n')
            return subprocess.CompletedProcess(cmd, 0, '', '')
        with tempfile.TemporaryDirectory() as tmp, patch.object(m, 'STAGED', Path(tmp)), \
                patch.object(m.subprocess, 'run', side_effect=run), patch.object(m.time, 'sleep') as sleep:
            m.stage_one('wordcraft', pin['tag'])
            sleep.assert_called_once_with(3)
            self.assertEqual(len(attempts), 2)
            self.assertFalse(attempts[0].exists())
            self.assertEqual(len(list((Path(tmp) / 'wordcraft').iterdir())), 1)

    def test_retry_is_bounded_and_never_retries_changed_pins(self):
        pin = m.config()['engines']['wordcraft']
        with patch.object(m, 'remote_commit', side_effect=ConnectionError('offline')) as remote, \
                patch.object(m.time, 'sleep') as sleep:
            with self.assertRaises(ConnectionError):
                m.stage_one('wordcraft', pin['tag'])
            self.assertEqual(remote.call_count, 3)
            self.assertEqual(sleep.call_count, 2)
        with patch.object(m, 'remote_commit', return_value='0' * 40) as remote:
            with self.assertRaisesRegex(RuntimeError, 'Pinned tag moved'):
                m.stage_one('wordcraft', pin['tag'])
            self.assertEqual(remote.call_count, 1)

    def test_cargo_version(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder=Path(tmp)
            (folder/'Cargo.toml').write_text('[workspace.package]\\nversion = "0.15.0"\\n'.replace('\\n','\n'),encoding='utf-8')
            m.cargo_valid(folder,'v0.15.0')
            with self.assertRaises(RuntimeError):m.cargo_valid(folder,'v0.14.0')

if __name__=='__main__':
    unittest.main()
