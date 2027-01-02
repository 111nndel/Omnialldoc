import 'dart:async';
import 'dart:io';

import 'package:artofficecraft_mobile/native/native_word_screen.dart';
import 'package:artofficecraft_mobile/native/native_grid_screen.dart';
import 'package:artofficecraft_mobile/native/native_deck_screen.dart';
import 'package:artofficecraft_mobile/native/native_pdf_screen.dart';
import 'package:artofficecraft_mobile/native/document_backend.dart';

import 'pdf_session_lifetime_test.dart' show MemoryPdfRenderer;

import 'package:artofficecraft_mobile/ui/editor_tools.dart';
import 'package:artofficecraft_mobile/workspace/editor_kind.dart';
import 'package:artofficecraft_mobile/workspace/editor_launch.dart';
import 'package:artofficecraft_mobile/workspace/live_document.dart';
import 'package:artofficecraft_mobile/workspace/workspace_store.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'draft_test_io.dart';
import 'loaded_editors_test.dart' show FakeDocumentBackend;

void main() {
  testWidgets(
    'A failed read shows an error without offering another picker',
    (tester) async {
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: NativeWordScreen(
            backend: FakeDocumentBackend(NativeDocumentKind.word),
            launch: EditorLaunch.file(
              name: 'gone.docx',
              read: () async {
                calls++;
                throw StateError('missing source');
              },
            ),
          ),
        ),
      );
      expect(find.text('gone.docx'), findsOneWidget);
      expect(find.byType(EditorLoadError), findsNothing);
      await tester.pumpAndSettle();
      expect(find.textContaining('missing source'), findsOneWidget);
      expect(find.byType(EditorLoadError), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(calls, 1);
      expect(find.text('Новый DOCX'), findsNothing);
      expect(find.text('Открыть документ'), findsNothing);
    },
  );

  testWidgets('Creating from Home bypasses the file picker screen', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: NativeWordScreen(
          backend: FakeDocumentBackend(NativeDocumentKind.word),
          launch: const EditorLaunch(create: true),
        ),
      ),
    );
    expect(find.text('Создание файла…'), findsOneWidget);
    expect(find.byType(EditorLoadError), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('Новый документ.docx'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  for (final kind in editableKinds) {
    testWidgets(
      '${kind.name}: each Home launch creates a distinct recent record',
      (tester) async {
        final directory = await tester.runAsync(
          () => Directory.systemTemp.createTemp('aoc-editor-switch-'),
        );
        addTearDown(() => directory!.delete(recursive: true));
        final store = WorkspaceStore(directory: directory);
        await tester.runAsync(store.load);
        var session = LiveDocument(store, kind);
        final nativeKind = switch (kind) {
          EditorKind.word => NativeDocumentKind.word,
          EditorKind.excel => NativeDocumentKind.grid,
          EditorKind.slides => NativeDocumentKind.deck,
          EditorKind.djvu || EditorKind.book => throw StateError('Read only'),
          EditorKind.pdf => NativeDocumentKind.pdf,
        };
        final backend = FakeDocumentBackend(nativeKind);
        final calls = <String>[];
        var initialRemember = Completer<void>();
        Future<void> remember(Uint8List bytes, String name) async {
          calls.add('remember');
          await session.start(bytes, name);
          if (!initialRemember.isCompleted) initialRemember.complete();
        }

        final read = Completer<Uint8List>();
        final launch = EditorLaunch.file(
          read: () => read.future,
          name: 'first.${kind.extension}',
        );
        Widget screen(EditorLaunch launch) => switch (kind) {
          EditorKind.word => NativeWordScreen(
            backend: backend,
            launch: launch,
            onRemember: remember,
          ),
          EditorKind.excel => NativeGridScreen(
            backend: backend,
            launch: launch,
            onRemember: remember,
          ),
          EditorKind.slides => NativeDeckScreen(
            backend: backend,
            launch: launch,
            onRemember: remember,
          ),
          EditorKind.djvu || EditorKind.book => throw StateError('Read only'),
          EditorKind.pdf => NativePdfScreen(
            backend: backend,
            renderer: MemoryPdfRenderer(),
            launch: launch,
            onRemember: remember,
          ),
        };
        tester.view.physicalSize = const Size(393, 873);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(MaterialApp(home: screen(launch)));
        expect(find.byType(EditorLoadError), findsNothing);
        expect(find.text('first.${kind.extension}'), findsOneWidget);
        expect(find.text('Открытие файла…'), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 150));
        expect(find.byType(CircularProgressIndicator), findsNothing);
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byType(EditorLoadError), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(calls, isEmpty);
        read.complete(backend.bytes());
        await waitDraftIO(tester, () => initialRemember.future);
        await tester.pumpAndSettle();
        expect(store.files, hasLength(1));
        expect(calls, ['remember']);
        final firstId = session.id;
        await tester.tap(find.byTooltip('Меню файла'));
        await tester.pumpAndSettle();
        expect(find.text(kind.openLabel), findsNothing);
        expect(find.text('Новый файл'), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        session = LiveDocument(store, kind);
        initialRemember = Completer<void>();
        final second = EditorLaunch(bytes: backend.bytes(), name: 'second.${kind.extension}');
        await tester.pumpWidget(MaterialApp(home: screen(second)));
        await waitDraftIO(tester, () => initialRemember.future);
        await tester.pumpAndSettle();
        expect(calls, ['remember', 'remember']);
        expect(session.id, isNot(firstId));
        expect(store.files, hasLength(2));
        final restored = WorkspaceStore(directory: directory);
        await tester.runAsync(restored.load);
        expect(restored.files.map((f) => f.name).toSet(), {
          'first.${kind.extension}',
          'second.${kind.extension}',
        });
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }
}
