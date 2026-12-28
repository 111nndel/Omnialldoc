import 'dart:convert';

import 'package:artofficecraft_mobile/ui/open_files.dart';
import 'package:artofficecraft_mobile/workspace/live_document.dart';
import 'package:artofficecraft_mobile/workspace/workspace_store.dart';

import 'draft_test_io.dart';

import 'dart:io';

import 'package:artofficecraft_mobile/native/document_backend.dart';
import 'package:artofficecraft_mobile/native/native_word_screen.dart';
import 'package:artofficecraft_mobile/native/native_grid_screen.dart';
import 'package:artofficecraft_mobile/native/native_deck_screen.dart';
import 'package:artofficecraft_mobile/workspace/draft_store.dart';
import 'package:artofficecraft_mobile/workspace/editor_kind.dart';
import 'package:artofficecraft_mobile/workspace/editor_launch.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'loaded_editors_test.dart' show FakeDocumentBackend, setup;
import 'grid_editing_test.dart' show MemoryGrid;

void main() {
  for (final kind in [EditorKind.word, EditorKind.excel, EditorKind.slides]) {
    testWidgets('$kind autosaves unapplied text from an active editor', (
      tester,
    ) async {
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('aoc-editor-recovery-'),
      ))!;
      addTearDown(() => dir.delete(recursive: true));
      final store = DraftStore(directory: dir);

      final workspace = WorkspaceStore(directory: dir);
      await waitDraftIO(tester, workspace.load);
      final live = LiveDocument(workspace, kind);
      final session = DraftSession(
        store,
        kind,
        live: live,
        delay: const Duration(milliseconds: 180),
      );
      final DocumentBackend backend = kind == EditorKind.excel
          ? MemoryGrid()
          : FakeDocumentBackend(
              kind == EditorKind.word
                  ? NativeDocumentKind.word
                  : NativeDocumentKind.deck,
            );
      Widget screen(EditorLaunch launch, DraftSession draft) => switch (kind) {
        EditorKind.word => NativeWordScreen(
          backend: backend,
          launch: launch,
          draft: draft,
        ),
        EditorKind.excel => NativeGridScreen(
          backend: backend,
          launch: launch,
          draft: draft,
        ),
        _ => NativeDeckScreen(backend: backend, launch: launch, draft: draft),
      };

      await setup(
        tester,
        const Size(360, 780),
        1,
        EditorWorkspace(
          store: workspace,
          draft: session,
          pick: () {},
          pickAny: () {},
          create: () {},
          switchFile: (_) {},
          closeFile: () {},
          child: screen(const EditorLaunch(create: true), session),
        ),
      );
      await waitDraftIO(tester, session.flush);
      expect(live.id, isNotNull);
      if (kind == EditorKind.word) {
        await tester.tap(find.text('Проверяемый абзац'));
        await tester.pumpAndSettle();
      }
      if (kind == EditorKind.slides) {
        await tester.tap(find.text('Проверяемый абзац').first);
        await tester.pumpAndSettle();
      }
      final input = kind == EditorKind.word
          ? find.byKey(const Key('word-inline-input'))
          : kind == EditorKind.slides
          ? find.byKey(const Key('deck-text-input'))
          : find.byType(TextField);
      await tester.enterText(input, 'Не применено 😀');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 181));
      await tester.pump(const Duration(milliseconds: 95));
      await waitDraftIO(tester, session.flush);

      final doc = await tester.runAsync(
        () => workspace.read(workspace.files.single),
      );
      expect(utf8.decode(doc!), contains('Не применено 😀'));
      expect(workspace.files.single.open, isTrue);
      expect(workspace.files.single.name, isNot(contains('Omnialldoc')));
      if (find.byTooltip('Свернуть инструменты').evaluate().isNotEmpty) {
        await tester.tap(find.byTooltip('Свернуть инструменты'));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byTooltip('Открытые файлы').hitTestable());
      await tester.pumpAndSettle();
      expect(find.text('Открытые файлы'), findsOneWidget);
      expect(find.byTooltip('Закрыть вкладку'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await waitDraftIO(tester, session.close);
      expect(tester.takeException(), isNull);
    });
  }
}
