import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:artofficecraft_mobile/platform/document_origin.dart';
import 'package:flutter_test/flutter_test.dart';

import '../integration_test/document_dialogs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Android Save As is captured when delivered during a frame', () async {
    final directory = Directory.systemTemp.createTempSync('export-callback-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final staged = File('${directory.path}/book.xlsx')
      ..writeAsBytesSync([5, 6, 7]);
    Uint8List? output;
    captureExports((bytes) => output = bytes);
    addTearDown(() => captureExports(null));
    // The live binding delivers plugin calls in the test zone while a guarded
    // pump or tap is pending. Exercise that ordering on desktop CI as well.
    final callbackZone = Zone.current;
    await TestAsyncUtils.guard(() async {
      final uri = await callbackZone.run(
        () => documentChannel.invokeMethod<String>('createUri', {
          'name': 'book.xlsx',
          'mime': 'application/octet-stream',
        }),
      );
      await callbackZone.run(() => writeDocument(uri!, staged, null));
    });
    expect(output, [5, 6, 7]);
  });
}
