from pathlib import Path
import unittest
import re
import xml.etree.ElementTree as ET


class AndroidIntentTests(unittest.TestCase):
    def test_only_supported_mime_types_are_advertised_as_default_view_and_share_handlers(self):
        root = ET.parse(Path(__file__).resolve().parents[1] / 'android/app/src/main/AndroidManifest.xml').getroot()
        key = '{http://schemas.android.com/apk/res/android}'
        activity = root.find('application/activity')
        self.assertEqual(activity.get(key + 'launchMode'), 'singleTop')
        route_flag = next(m for m in activity.findall('meta-data')
                          if m.get(key + 'name') == 'flutter_deeplinking_enabled')
        self.assertEqual(route_flag.get(key + 'value'), 'false')
        # Derive the exact list from the same catalog as the device picker.
        # E-mail containers are picker-only, generic binary handlers never register.
        catalog = (Path(__file__).resolve().parents[1] / 'lib/workspace/editor_kind.dart').read_text(encoding='utf-8')
        expected = set(re.findall(r"'((?:application|image|text)/[a-z0-9.+-]+)'", catalog))
        self.assertTrue({'application/pdf', 'application/msword', 'application/vnd.ms-powerpoint',
                         'application/vnd.ms-excel', 'image/vnd.djvu', 'text/csv',
                         'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
                         'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
                         'application/vnd.openxmlformats-officedocument.presentationml.presentation'} <= expected)
        self.assertNotIn('application/octet-stream', expected)
        self.assertNotIn('application/zip', expected)
        self.assertTrue({'application/epub+zip', 'application/x-fictionbook+xml',
                         'application/x-mobipocket-ebook', 'application/vnd.comicbook+zip'} <= expected)
        for action in ('VIEW', 'SEND'):
            filters = [f for f in activity.findall('intent-filter')
                       if any(a.get(key + 'name') == 'android.intent.action.' + action for a in f.findall('action'))]
            self.assertEqual(len(filters), 1)
            self.assertEqual({d.get(key + 'mimeType') for d in filters[0].findall('data')}, expected)
            self.assertEqual([c.get(key + 'name') for c in filters[0].findall('category')], ['android.intent.category.DEFAULT'])
        self.assertEqual({p.get(key + 'name') for p in root.findall('uses-permission')},
                         {'android.permission.CAMERA', 'android.permission.INTERNET', 'android.permission.RECORD_AUDIO', 'android.permission.REQUEST_INSTALL_PACKAGES'})
        service = root.find("application/service")
        self.assertEqual(service.get(key + 'name'), '.StructuredOcrService')
        self.assertEqual(service.get(key + 'process'), ':structured_ocr')
        self.assertEqual(service.get(key + 'exported'), 'false')
        providers = {p.get(key + 'name'): p for p in root.findall('application/provider')}
        provider = providers['.AppUpdateFileProvider']
        self.assertEqual(provider.get(key + 'exported'), 'false')
        paths = ET.parse(Path(__file__).resolve().parents[1] / 'android/app/src/main/res/xml/update_paths.xml').getroot()
        self.assertEqual([(p.tag, p.get('path')) for p in paths], [('cache-path', 'updates/')])
        share = providers['.SharedDocumentProvider']
        self.assertEqual(share.get(key + 'authorities'), '${applicationId}.documents')
        self.assertEqual(share.get(key + 'exported'), 'false')
        self.assertEqual(share.get(key + 'grantUriPermissions'), 'true')
        self.assertEqual(share.find('meta-data').get(key + 'resource'), '@xml/shared_document_paths')
        paths = ET.parse(Path(__file__).resolve().parents[1] / 'android/app/src/main/res/xml/shared_document_paths.xml').getroot()
        self.assertEqual([(p.tag, p.get('path')) for p in paths], [('cache-path', 'outgoing-documents/')])


if __name__ == '__main__':
    unittest.main()
