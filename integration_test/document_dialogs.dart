import 'dart:async';
import 'dart:io';

import 'package:artofficecraft_mobile/platform/document_origin.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Simulate the system picker only. For Android Save As, inspect the actual
/// staged file before the app deletes it. Plain exports still use the plugin.
void captureExports(
  FutureOr<void> Function(Uint8List)? capture, {
  String? pick,
}) {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const dialog = MethodChannel('flutter_file_dialog');
  if (capture == null) {
    messenger.setMockMethodCallHandler(dialog, null);
    messenger.setMockMethodCallHandler(documentChannel, null);
    return;
  }
  // A platform callback can run in the live test zone during a guarded pump.
  // expectSync still validates the payload without starting another test API.
  messenger.setMockMethodCallHandler(dialog, (call) async {
    if (call.method == 'pickFile' && pick != null) return pick;
    expectSync(call.method, 'saveFile');
    await capture((call.arguments as Map)['data'] as Uint8List);
    return '/test/export';
  });
  const uri = 'content://test.documents/exports/1';
  messenger.setMockMethodCallHandler(documentChannel, (call) async {
    if (call.method == 'createUri') {
      expectSync((call.arguments as Map)['name'], isNotEmpty);
      expectSync((call.arguments as Map)['mime'], isNotEmpty);
      return uri;
    }
    expectSync(call.method, 'replaceUri');
    expectSync((call.arguments as Map)['uri'], uri);
    expectSync((call.arguments as Map)['expected'], isNull);
    await capture(
      await File((call.arguments as Map)['path'] as String).readAsBytes(),
    );
    return null;
  });
}
