import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:artofficecraft_mobile/workspace/draft_store.dart';
import 'package:artofficecraft_mobile/workspace/editor_kind.dart';
import 'package:artofficecraft_mobile/workspace/live_document.dart';
import 'package:artofficecraft_mobile/workspace/workspace_store.dart';
import 'package:flutter_test/flutter_test.dart';

class _RejectDestination extends LiveDocument {
  _RejectDestination(WorkspaceStore store) : super(store, EditorKind.word);
  bool reject = true;

  @override
  Future<void> savedAs(String path, Uint8List bytes, String name) async {
    if (reject) throw StateError('Destination unavailable');
    await super.savedAs(path, bytes, name);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late WorkspaceStore store;
  late DraftStore drafts;
  late File original;
  final initial = Uint8List.fromList([1, 2, 3]);
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('autosave-');
    original = await File('${dir.path}/План.docx').writeAsBytes(initial);
    store = WorkspaceStore(directory: dir);
    await store.load();
    drafts = DraftStore(directory: Directory('${dir.path}/drafts'));
    await drafts.load();
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });

  test('Only a successful change of destination clears recovery', () async {
    final live = _RejectDestination(store);
    await live.start(initial, 'План.docx');
    final draft = DraftSession(drafts, EditorKind.word, live: live);
    draft.update(
      bytes: initial, name: 'План.docx', dirty: true,
      editor: const {'text': 'unsaved'}, pending: const {'value': 'unsaved'},
      apply: (_) async => throw const FormatException(),
    );
    await draft.flush();
    final other = await File('${dir.path}/Копия.docx').writeAsBytes(initial);
    await expectLater(draft.savedAs(other.path, initial, 'План.docx'), throwsStateError);
    expect((await drafts.read(draft.id)).editor['text'], 'unsaved');
    live.reject = false;
    expect(await draft.savedAs(other.path, initial, 'План.docx'), 'Копия.docx');
    expect(drafts.items, isEmpty);
    await draft.close();
  });

  test('Coalesced typing, committed changes and undo write the same file, including on exit', () async {
    final live = LiveDocument(
      store,
      EditorKind.word,
      source: original.path,
      writable: true,
    );
    await live.start(initial, 'План.docx');
    final draft = DraftSession(drafts, EditorKind.word, live: live);
    var calls = 0;
    for (final n in [4, 5, 6]) {
      draft.update(
        bytes: initial,
        name: 'План.docx',
        editor: {'cursor': n},
        dirty: true,
        pending: {'value': n},
        apply: (cmd) async {
          calls++;
          return Uint8List.fromList([cmd['value'] as int]);
        },
      );
    }
    expect(await draft.beforeExit(), isTrue);
    expect(calls, 1);
    expect(await original.readAsBytes(), [6]);
    final edited = Uint8List.fromList([8, 9]);
    draft.update(
      bytes: edited,
      name: 'План.docx',
      editor: const {},
      dirty: true,
    );
    await draft.flush();
    expect(await original.readAsBytes(), edited);
    draft.update(
      bytes: initial,
      name: 'План.docx',
      editor: const {},
      dirty: true,
    );
    await draft.close();
    expect(await original.readAsBytes(), initial);
    expect(store.files.single.name, 'План.docx');
    expect(store.files.single.source, original.path);
    expect(drafts.items, isEmpty);
    expect(
      dir.listSync().where((e) => e.path.contains('-Omnialldoc')),
      isEmpty,
    );
  });

  test(
    'A slow older edit cannot overwrite newer text or a new destination',
    () async {
      final live = LiveDocument(
        store,
        EditorKind.word,
        source: original.path,
        writable: true,
      );
      await live.start(initial, 'План.docx');
      final draft = DraftSession(drafts, EditorKind.word, live: live);
      final gate = Completer<Uint8List>();
      draft.update(
        bytes: initial,
        name: 'План.docx',
        editor: const {},
        dirty: true,
        pending: {'value': 'A'},
        apply: (_) => gate.future,
      );
      final first = draft.flush();
      await Future<void>.delayed(Duration.zero);
      final next = Uint8List.fromList([7]);
      draft.update(
        bytes: next,
        name: 'План.docx',
        editor: const {},
        dirty: true,
      );
      gate.complete(Uint8List.fromList([3]));
      await first;
      expect(await draft.beforeExit(), isTrue);
      expect(await original.readAsBytes(), next);
      final other = await File('${dir.path}/Другой.docx').writeAsBytes(next);
      final selected = await draft.savedAs(other.path, next, 'План.docx');
      expect(selected, 'Другой.docx');
      expect(store.files.single.name, selected);
      draft.update(
        bytes: initial,
        name: 'Другой.docx',
        editor: const {},
        dirty: true,
      );
      await draft.close();
      expect(await other.readAsBytes(), initial);
      expect(await original.readAsBytes(), next);
    },
  );

  test(
    'Changed original is preserved and the local version survives restart',
    () async {
      var warnings = 0;
      final live = LiveDocument(
        store,
        EditorKind.word,
        source: original.path,
        writable: true,
        onDetached: () => warnings++,
      );
      await live.start(initial, 'План.docx');
      await original.writeAsBytes([33]);
      await live.save(Uint8List.fromList([40]), 'План.docx');
      await live.save(Uint8List.fromList([41]), 'План.docx');
      expect(warnings, 1);
      expect(live.detached, isTrue);
      final restored = WorkspaceStore(directory: dir);
      await restored.load();
      expect(restored.files.single.source, isNull);
      expect(await restored.read(restored.files.single), [41]);
      expect(await original.readAsBytes(), [33]);
    },
  );

  test('A refused native edit keeps a recovery checkpoint and blocks automatic exit', () async {
    final live = LiveDocument(
      store,
      EditorKind.word,
      source: original.path,
      writable: true,
    );
    await live.start(initial, 'План.docx');
    final draft = DraftSession(
      drafts,
      EditorKind.word,
      live: live,
      workspaceId: live.id,
    );
    draft.update(
      bytes: initial,
      name: 'План.docx',
      editor: const {'text': 'draft'},
      dirty: true,
      pending: {'value': 'draft'},
      apply: (_) async => throw const FormatException(),
    );
    expect(await draft.beforeExit(), isFalse);
    expect(await original.readAsBytes(), initial);
    final saved = await drafts.read(draft.id);
    expect(saved.editor['text'], 'draft');
    await draft.close();
  });

  test(
    '15 tabs restore independently by path, even with matching names',
    () async {
      final kinds = [
        ...List.filled(5, EditorKind.pdf),
        EditorKind.excel,
        ...List.filled(2, EditorKind.word),
        ...List.filled(7, EditorKind.djvu),
      ];
      for (var i = 0; i < kinds.length; i++) {
        final kind = kinds[i];
        final source = 'content://provider/$i/book.${kind.extension}';
        final live = LiveDocument(store, kind, source: source);
        await live.start(Uint8List.fromList([i]), 'book.${kind.extension}');
        live.move({'page': i, 'fraction': 0.35});
        await live.flushPosition();
      }
      final fresh = WorkspaceStore(directory: dir);
      await fresh.load();
      expect(fresh.files.where((f) => f.open), hasLength(15));
      for (var i = 0; i < kinds.length; i++) {
        final kind = kinds[i];
        final file = fresh.bySource(
          'content://provider/$i/book.${kind.extension}',
          kind,
        )!;
        expect(file.position, {'page': i, 'fraction': 0.35});
        expect(await fresh.read(file), [i]);
      }
      await fresh.setTab(fresh.files.first.id, open: false);
      await store.load();
      expect(store.files.where((f) => f.open), hasLength(14));
      expect(store.files, hasLength(15));
    },
  );
}
