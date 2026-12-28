import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

const documentChannel = MethodChannel('artofficecraft/incoming_documents');

/// Android may disambiguate a duplicate name or return an opaque document ID.
/// Failing to read metadata must not turn a successful write into an error.
Future<String> savedDocumentName(String location, String fallback) async {
  try {
    final name = location.startsWith('content://')
        ? await documentChannel.invokeMethod<String>('displayName', {
            'uri': location,
          })
        : File(location).uri.pathSegments.last;
    if (name != null &&
        name.trim().isNotEmpty &&
        !name.contains(RegExp(r'[\/\\\x00-\x1f]'))) {
      final dot = fallback.lastIndexOf('.');
      if (dot == -1 ||
          name.toLowerCase().endsWith(fallback.substring(dot).toLowerCase())) {
        return name;
      }
    }
  } on Exception {
    // Metadata is optional for write-only providers.
  }
  return fallback;
}

Future<String> byteDigest(Uint8List bytes) async {
  final data = TransferableTypedData.fromList([bytes]);
  return Isolate.run(
    () => sha256.convert(data.materialize().asUint8List()).toString(),
  );
}

/// Compare against the bytes we actually opened, including across restarts.
/// Android providers own their streams. Desktop files can be atomically renamed.
Future<void> writeDocument(
  String location,
  File staged,
  String? expected,
) async {
  if (location.startsWith('content://')) {
    await documentChannel.invokeMethod<void>('replaceUri', {
      'uri': location,
      'path': staged.path,
      'expected': expected,
    });
    return;
  }
  if (Platform.isAndroid || expected == null) throw const FileSystemException();
  final target = File(location);
  final dir = await target.parent.createTemp('.save-');
  try {
    final pending = await staged.copy('${dir.path}/document');
    if (await FileSystemEntity.type(location, followLinks: false) !=
            FileSystemEntityType.file ||
        await target.length() > 64 * 1024 * 1024 ||
        (await sha256.bind(target.openRead()).first).toString() != expected) {
      throw const FileSystemException('Original changed');
    }
    await pending.rename(location);
  } finally {
    await dir.delete(recursive: true);
  }
}
