import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';

import '../native/imported_filename.dart';
import '../native/document_backend.dart' show readDocumentSnapshot;
import '../workspace/editor_kind.dart';
import 'document_origin.dart';

class IncomingDocument {
  const IncomingDocument(
    this.kind,
    this.name,
    this.bytes, {
    this.source,
    this.digest,
    this.writable = false,
  });
  final String? source, digest;
  final bool writable;
  final EditorKind kind;
  final String name;
  final Uint8List bytes;
}

abstract interface class IncomingDocuments {
  void start(
    Future<void> Function(IncomingDocument) receive,
    void Function(Object) error,
  );
  void dispose();
}

/// Android supplies a bounded, app-private temporary copy, never a raw URI path.
/// All routing and names are shared Dart logic; native engines validate content.
class AndroidIncomingDocuments implements IncomingDocuments {
  AndroidIncomingDocuments({MethodChannel? channel})
    : channel = channel ?? documentChannel;
  final MethodChannel channel;
  bool _closed = false, _reading = false, _requested = false;
  late Future<void> Function(IncomingDocument) _receive;
  late void Function(Object) _error;

  static (EditorKind, String) identify(String name, String? mime) {
    name = name
        .split(RegExp(r'[/\\]'))
        .last
        .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '')
        .trim();
    if (name.length > 255) name = name.substring(0, 255);
    final extension = name.contains('.')
        ? name.split('.').last.toLowerCase()
        : '';
    final byName = EditorKind.values
        .where((k) => k.extensions.contains(extension))
        .firstOrNull;
    final type = mime?.split(';').first.trim().toLowerCase();
    final byType = EditorKind.values
        .where((k) => k.extensionForMime(type) != null)
        .firstOrNull;
    if (byName != null &&
        byType != null &&
        byName != byType &&
        !(type == 'application/json' && extension == 'scjson') &&
        !(type == 'text/plain' &&
            const {'csv', 'tab', 'tsv', 'slk', 'scjson'}.contains(extension))) {
      throw const FormatException('Conflicting document type');
    }
    final kind = byName ?? byType;
    if (kind == null) throw const FormatException('Unsupported document type');
    if (name.isEmpty) name = 'Document';
    if (byName == null) name = '$name.${kind.extensionForMime(type)!}';
    return (kind, name);
  }

  // Both native formats use .json. The picker has an explicit editor, but
  // a share from a file manager needs the root object to disambiguate them.
  static Future<EditorKind> identifyJson(Uint8List bytes) async {
    if (bytes.length > 4 * 1024 * 1024) {
      throw const FormatException('Text import exceeds 4 MiB');
    }
    final data = TransferableTypedData.fromList([bytes]);
    return Isolate.run(() {
      final value = jsonDecode(utf8.decode(data.materialize().asUint8List()));
      if (value is Map) {
        final grid = value['sheets'] is List;
        final word = value['body'] is List;
        if (grid != word) return grid ? EditorKind.excel : EditorKind.word;
      }
      throw const FormatException('Unsupported JSON document');
    });
  }

  @override
  void start(
    Future<void> Function(IncomingDocument) receive,
    void Function(Object) error,
  ) {
    _receive = receive;
    _error = error;
    channel.setMethodCallHandler((call) async {
      if (call.method == 'available') _request();
      if (call.method == 'error' && !_closed) {
        _error(StateError('Incoming file queue is full'));
      }
    });
    _request();
  }

  void _request() {
    if (_closed) return;
    _requested = true;
    if (!_reading) unawaited(_drain());
  }

  /// Read and release the Android staging file before an editor takes over.
  /// A picker supplies the editor explicitly, while shares require type detection.
  static Future<IncomingDocument> readCopy(
    Map item, {
    EditorKind? selected,
    MethodChannel channel = documentChannel,
  }) async {
    final path = item['path'] as String;
    try {
      final raw = item['name'] as String? ?? '';
      final (kind, name) = selected == null
          ? identify(raw, item['mime'] as String?)
          : (selected, pickedFilename(raw, selected));
      final file = File(path);
      final length = await file.length();
      if (length == 0 || length > 64 * 1024 * 1024) {
        throw const FormatException('Document size is outside limits');
      }
      final bytes = await readDocumentSnapshot(file);
      if (bytes.length != length) {
        throw const FormatException('Incomplete document copy');
      }
      final editor = selected == null && name.toLowerCase().endsWith('.json')
          ? await identifyJson(bytes)
          : kind;
      final digest = item['digest'];
      return IncomingDocument(
        editor,
        name,
        bytes,
        source: item['uri'] as String?,
        writable: item['writable'] == true && raw == name,
        digest: digest is String && RegExp(r'^[0-9a-f]{64}$').hasMatch(digest)
            ? digest
            : null,
      );
    } finally {
      await channel.invokeMethod<void>('release', {'path': path});
    }
  }

  static Future<IncomingDocument?> pickUri(String uri, EditorKind kind) async {
    final item = await documentChannel.invokeMapMethod<String, dynamic>(
      'openUri',
      {'uri': uri},
    );
    return item == null ? null : readCopy(item, selected: kind);
  }

  Future<void> _drain() async {
    _reading = true;
    try {
      while (_requested && !_closed) {
        _requested = false;
        while (!_closed) {
          try {
            final item = await channel.invokeMapMethod('take');
            if (item == null) break;
            final document = await readCopy(item, channel: channel);
            if (!_closed) await _receive(document);
          } on MissingPluginException {
            return;
          } catch (error) {
            if (!_closed) _error(error);
          }
        }
      }
    } finally {
      _reading = false;
    }
  }

  @override
  void dispose() {
    _closed = true;
    channel.setMethodCallHandler(null);
  }
}
