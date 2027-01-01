import 'dart:async';

import 'package:flutter/foundation.dart';

import '../platform/document_origin.dart';
import 'editor_kind.dart';
import 'workspace_store.dart';
import 'editor_launch.dart';

/// One active editor. Closed renderers can be reopened from these working
/// copies, even when the file provider is no longer mounted.
class LiveDocument {
  LiveDocument(
    this.store,
    this.kind, {
    this.id,
    this.source,
    this.writable = false,
    this.onDetached,
  });
  final WorkspaceStore store;
  final EditorKind kind;
  final VoidCallback? onDetached;
  String? id, source;
  bool writable;
  String? _expected;
  bool ready = false, failed = false, detached = false;
  Map<String, dynamic> position = const {};
  // The working file has a new suffix. Keep just the import hint (no
  // original filename or document content) with the local tab's state.
  String? get importedExtension {
    final ext = position['importedExtension'];
    return ext is String && kind.extensions.contains(ext) ? ext : null;
  }

  String? get csvSeparator => importedExtension == 'csv'
      ? switch (position['csvSeparator']) {
          ';' => ';',
          '\t' => '\t',
          _ => ',',
        }
      : null;

  void rememberImport(String extension, {String? separator}) {
    writable = false;
    position = {
      ...position,
      'importedExtension': extension,
      'csvSeparator': extension == 'csv' ? separator : null,
    };
  }

  Uint8List? _lastBytes;
  Map<String, dynamic>? _lastEdit;
  Timer? _timer;
  bool get local => _expected == null;
  bool get canWrite => source != null && writable && kind != EditorKind.djvu;

  Future<void> startDjvu(DjvuSnapshot snapshot, String name) async {
    if (kind != EditorKind.djvu) throw StateError('Expected DjVu');
    writable = false;
    final existing = store.find(id);
    if (existing != null &&
        (await store.copyOf(existing)).path == snapshot.file.path) {
      await store.markOpened(existing, open: true);
    } else {
      final entry = await store.rememberDjvu(
        snapshot,
        name,
        id: id,
        source: source,
        position: position,
      );
      id = entry.id;
    }
    ready = true;
  }

  Future<void> start(
    Uint8List bytes,
    String name, {
    WorkspaceFile? existing,
    String? sourceDigest,
  }) async {
    if (existing != null) {
      id = existing.id;
      source = existing.source;
      _expected = existing.digest;
      writable = _expected != null;
      position = existing.position;
      await store.markOpened(existing, open: true);
    } else {
      // Android hashes the original while copying its stream. Avoid a second
      // full buffer transfer for unchanged, writable documents.
      _expected = canWrite ? sourceDigest ?? await byteDigest(bytes) : null;
      final file = await store.remember(
        kind,
        bytes,
        name,
        id: id,
        open: true,
        source: source,
        digest: _expected,
        replaceSource: true,
        position: position,
      );
      id = file.id;
    }
    _lastBytes = bytes;
    ready = true;
  }

  void move(Map<String, dynamic> value) {
    if (!ready) return;
    final next = position.containsKey('importedExtension')
        ? {
            ...value,
            'importedExtension': position['importedExtension'],
            'csvSeparator': position['csvSeparator'],
          }
        : value;
    if (mapEquals(position, next)) return;
    position = next;
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 220), () {
      unawaited(flushPosition().catchError((Object _) {}));
    });
  }

  Future<void> flushPosition() async {
    _timer?.cancel();
    if (id != null && ready) await store.setTab(id!, position: position);
  }

  bool changed(Uint8List bytes, Map<String, dynamic>? pending, bool dirty) {
    if (!ready && !dirty) return false;
    if (identical(_lastBytes, bytes) && mapEquals(_lastEdit, pending)) {
      return false;
    }
    // Loading, scrolling, focus and selection must never rewrite an original.
    final save = dirty || _lastEdit != null;
    _lastBytes = bytes;
    _lastEdit = pending;
    return save;
  }

  Future<void> save(Uint8List bytes, String name) async {
    final path = source;
    final expected = _expected;
    final current = await store.remember(
      kind,
      bytes,
      name,
      id: id,
      open: true,
      source: expected == null ? null : path,
      digest: expected,
      replaceSource: true,
      position: position,
    );
    id = current.id;
    ready = true;
    if (path == null || expected == null) return;
    try {
      final next = await byteDigest(bytes);
      if (next == expected) return;
      await writeDocument(path, await store.copyOf(current), expected);
      _expected = next;
      await store.link(current.id, path, next);
    } catch (_) {
      // Detach after a conflict. The saved local copy stays independently
      // addressable and future edits cannot overwrite the other version.
      _expected = null;
      detached = true;
      source = null;
      await store.link(current.id, null, null);
      onDetached?.call();
    }
  }

  Future<void> savedAs(String path, Uint8List bytes, String name) async {
    if (path.isEmpty) return;
    final digest = await byteDigest(bytes);
    final file = await store.remember(
      kind,
      bytes,
      name,
      id: id,
      open: true,
      source: path,
      digest: digest,
      replaceSource: true,
      position: position,
    );
    id = file.id;
    source = path;
    writable = true;
    ready = true;
    detached = false;
    failed = false;
    _expected = digest;
    _lastBytes = bytes;
    _lastEdit = null;
  }
}
