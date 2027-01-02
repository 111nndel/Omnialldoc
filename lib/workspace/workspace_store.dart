import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'bookmarks.dart';
import 'editor_kind.dart';
import 'editor_launch.dart';
import '../platform/application_storage.dart';

class WorkspaceFile {
  const WorkspaceFile({
    required this.id,
    required this.name,
    required this.kind,
    required this.modified,
    this.favorite = false,
    this.recent = true,
    this.open = false,
    this.source,
    this.digest,
    this.position = const {},
  });
  final String id, name;
  final EditorKind kind;
  final DateTime modified;
  final bool favorite;
  final bool recent, open;
  // A digest is present only for a writable, non-converted source.
  final String? source, digest;
  final Map<String, dynamic> position;
  WorkspaceFile copyWith({
    String? name,
    DateTime? modified,
    bool? favorite,
    bool? recent,
    bool? open,
    Map<String, dynamic>? position,
    String? source,
    String? digest,
    bool relink = false,
  }) => WorkspaceFile(
    id: id,
    name: name ?? this.name,
    kind: kind,
    modified: modified ?? this.modified,
    favorite: favorite ?? this.favorite,
    recent: recent ?? this.recent,
    open: open ?? this.open,
    source: relink ? source : this.source,
    digest: relink ? digest : this.digest,
    position: position ?? this.position,
  );
  Map<String, Object> toJson() => {
    'id': id,
    'name': name,
    'kind': kind.name,
    'modified': modified.toIso8601String(),
    'favorite': favorite,
    'recent': recent,
    if (open) 'open': true,
    'source': ?source,
    'digest': ?digest,
    if (position.isNotEmpty) 'position': position,
  };
  factory WorkspaceFile.fromJson(Map<String, dynamic> json) {
    final id = json['id'] as String;
    if (!RegExp(r'^f[0-9]+$').hasMatch(id)) {
      throw const FormatException('Invalid file id');
    }
    return WorkspaceFile(
      id: id,
      name: json['name'] as String,
      kind: EditorKind.values.byName(json['kind'] as String),
      modified: DateTime.parse(json['modified'] as String),
      favorite: json['favorite'] == true,
      // Existing installations retain their recent list on the first upgrade.
      recent: json['recent'] != false,
      open: json['open'] == true,
      source: json['source'] as String?,
      digest: json['digest'] as String?,
      position: json['position'] as Map<String, dynamic>? ?? const {},
    );
  }
}

/// Durable working copies. Inactive tabs retain no renderer or editor workers.
class WorkspaceStore extends ChangeNotifier {
  WorkspaceStore({
    this._directory,
    this.storage = const AndroidApplicationStorage(),
  });
  final ApplicationStorage storage;
  Directory? _directory;
  List<WorkspaceFile> _files = const [];
  List<WorkspaceFile> get files => _files;
  bool loaded = false;
  String? error;
  Future<void> _queue = Future.value();

  Future<Directory> _root() async {
    if (_directory != null) return _directory!;
    return _directory = await storage.workspaceDirectory();
  }

  Future<void> load() => _serialize(() async {
    try {
      final root = await _root();
      final index = File('${root.path}/index.json');
      if (await index.exists()) {
        final raw = jsonDecode(await index.readAsString()) as List;
        // For a large index a single directory listing avoids a stat per copy.
        final existing = raw.length >= 32
            ? await root
                  .list()
                  .where((file) => file is File)
                  .map((file) => file.uri.pathSegments.last)
                  .toSet()
            : null;
        final next = <WorkspaceFile>[];
        for (final item in raw) {
          final entry = WorkspaceFile.fromJson(
            Map<String, dynamic>.from(item as Map),
          );
          final name = '${entry.id}.${entry.kind.suffixFor(entry.name)}';
          if (existing?.contains(name) ??
              await File('${root.path}/$name').exists()) {
            next.add(entry);
          }
        }
        next.sort(_newestFirst);
        _files = List.unmodifiable(next);
      } else {
        _files = const [];
      }
      error = null;
    } on MissingPluginException {
      error = 'История файлов доступна в Android-приложении.';
    } catch (_) {
      // Keep a failed index intact rather than silently overwriting it later.
      error = 'Не удалось прочитать историю. Исходные файлы не изменены.';
    }
    loaded = true;
    notifyListeners();
  });

  static int _newestFirst(WorkspaceFile a, WorkspaceFile b) =>
      b.modified.compareTo(a.modified);

  void _requireWritable() {
    if (!loaded || error != null) {
      throw StateError(error ?? 'История ещё загружается');
    }
  }

  Future<void> _writeIndex(Directory root, List<WorkspaceFile> values) async {
    final target = File('${root.path}/index.json');
    final temporary = File('${target.path}.tmp');
    await temporary.writeAsString(
      jsonEncode(values.map((f) => f.toJson()).toList()),
      flush: true,
    );
    await temporary.rename(target.path);
  }

  Future<T> _serialize<T>(Future<T> Function() work) {
    final next = _queue.then((_) => work());
    _queue = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<WorkspaceFile> remember(
    EditorKind kind,
    Uint8List bytes,
    String name, {
    String? id,
    bool? open,
    String? source,
    String? digest,
    Map<String, dynamic>? position,
    bool replaceSource = false,
  }) => _remember(
    kind,
    name,
    (file) async {
      if (bytes.isEmpty || bytes.length > 128 * 1024 * 1024) {
        throw const FormatException('Размер файла вне допустимых границ');
      }
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(file.path);
    },
    id: id,
    open: open,
    source: source,
    digest: digest,
    position: position,
    replaceSource: replaceSource,
  );

  Future<WorkspaceFile> rememberDjvu(
    DjvuSnapshot snapshot,
    String name, {
    String? id,
    String? source,
    Map<String, dynamic>? position,
  }) => _remember(
    EditorKind.djvu,
    name,
    snapshot.moveTo,
    id: id,
    open: true,
    source: source,
    position: position,
    replaceSource: true,
  );

  Future<WorkspaceFile> _remember(
    EditorKind kind,
    String name,
    Future<void> Function(File) write, {
    String? id,
    bool? open,
    String? source,
    String? digest,
    Map<String, dynamic>? position,
    bool replaceSource = false,
  }) => _serialize(() async {
    _requireWritable();
    final root = await _root();
    final oldIndex = id == null
        ? -1
        : _files.indexWhere((f) => f.id == id && f.kind == kind);
    final old = oldIndex < 0 ? null : _files[oldIndex];
    final entry = WorkspaceFile(
      id: old?.id ?? 'f${DateTime.now().microsecondsSinceEpoch}',
      name: name,
      kind: kind,
      modified: DateTime.now(),
      favorite: old?.favorite ?? false,
      open: open ?? old?.open ?? false,
      source: replaceSource ? source : old?.source ?? source,
      digest: replaceSource ? digest : old?.digest ?? digest,
      position: position ?? old?.position ?? const {},
    );
    final file = File('${root.path}/${entry.id}.${kind.suffixFor(name)}');
    await write(file);
    await _saveRecent(root, entry);
    return entry;
  });

  WorkspaceFile? find(String? id) =>
      _files.where((f) => f.id == id).firstOrNull;
  WorkspaceFile? bySource(String? source, EditorKind kind) => source == null
      ? null
      : _files.where((f) => f.kind == kind && f.source == source).firstOrNull;

  Future<BookmarkStore> bookmarksFor(String id) async {
    final entry = find(id);
    if (entry == null) throw StateError('Unknown workspace file');
    return BookmarkStore(
      File('${(await _root()).path}/${entry.id}.bookmarks.json'),
      entry.kind,
      _serialize,
    );
  }

  Future<File> copyOf(WorkspaceFile entry) async =>
      File('${(await _root()).path}/${entry.id}.${entry.kind.suffixFor(entry.name)}');

  Future<void> link(String id, String? source, String? digest) =>
      _serialize(() async {
        _requireWritable();
        final index = _files.indexWhere((f) => f.id == id);
        if (index < 0) return;
        final next = [..._files]
          ..[index] = _files[index].copyWith(
            source: source,
            digest: digest,
            relink: true,
          );
        await _writeIndex(await _root(), next);
        _files = List.unmodifiable(next);
      });

  Future<void> setTab(
    String id, {
    bool? open,
    Map<String, dynamic>? position,
  }) => _serialize(() async {
    _requireWritable();
    final index = _files.indexWhere((f) => f.id == id);
    if (index < 0) return;
    final current = _files[index];
    if ((open == null || open == current.open) &&
        (position == null || mapEquals(position, current.position))) {
      return;
    }
    final next = [..._files]
      ..[index] = current.copyWith(open: open, position: position);
    await _writeIndex(await _root(), next);
    _files = List.unmodifiable(next);
    if (open != null && open != current.open) notifyListeners();
  });

  /// The editor has validated a copy read from this workspace. Update its
  /// position in Recents without rewriting the document.
  Future<void> markOpened(WorkspaceFile file, {bool? open}) =>
      _serialize(() async {
        _requireWritable();
        final current = _files
            .where((entry) => entry.id == file.id && entry.kind == file.kind)
            .firstOrNull;
        if (current == null) {
          throw StateError('Workspace copy has no index entry');
        }
        await _saveRecent(
          await _root(),
          current.copyWith(modified: DateTime.now(), recent: true, open: open),
        );
      });

  Future<void> _saveRecent(Directory root, WorkspaceFile entry) async {
    final next = [..._files.where((f) => f.id != entry.id), entry]
      ..sort(_newestFirst);
    await _writeIndex(root, next);
    _files = List.unmodifiable(next);
    notifyListeners();
  }

  Future<void> toggleFavorite(WorkspaceFile file) => _serialize(() async {
    _requireWritable();
    final index = _files.indexWhere((entry) => entry.id == file.id);
    if (index == -1) return;
    final current = _files[index];
    final next = [..._files]
      ..[index] = current.copyWith(favorite: !current.favorite);
    await _writeIndex(await _root(), next);
    _files = List.unmodifiable(next);
    notifyListeners();
  });

  /// Hide or restore history entries without changing documents or favorites.
  /// Snapshot IDs before queueing so later selection changes cannot affect work.
  Future<Set<String>> setRecent(Iterable<String> ids, bool value) {
    final targets = Set<String>.of(ids);
    return _serialize(() async {
      _requireWritable();
      final changed = _files
          .where((f) => targets.contains(f.id) && f.recent != value)
          .map((f) => f.id)
          .toSet();
      if (changed.isEmpty) return <String>{};
      final next = _files
          .map((f) => changed.contains(f.id) ? f.copyWith(recent: value) : f)
          .toList();
      await _writeIndex(await _root(), next);
      _files = List.unmodifiable(next);
      notifyListeners();
      return Set<String>.unmodifiable(changed);
    });
  }

  Future<Uint8List> read(WorkspaceFile entry) async {
    final file = File(
      '${(await _root()).path}/${entry.id}.${entry.kind.suffixFor(entry.name)}',
    );
    if (await file.length() > 128 * 1024 * 1024) {
      throw const FormatException('Файл слишком большой');
    }
    return file.readAsBytes();
  }
}
