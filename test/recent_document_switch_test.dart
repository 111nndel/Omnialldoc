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
import 'package:artofficecraft_mobile/workspace/workspace_store.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'draft_test_io.dart';
import 'loaded_editors_test.dart' show FakeDocumentBackend;

void main() {
  testWidgets(
    'A failed initial read shows the error and releases the welcome screen',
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
      expect(find.byType(EditorWelcome), findsNothing);
      await tester.pumpAndSettle();
      expect(find.textContaining('missing source'), findsOneWidget);
      expect(find.byType(EditorWelcome), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(calls, 1);
      await tester.tap(find.text('Новый DOCX'));
      await tester.pumpAndSettle();
      expect(find.text('Новый документ.docx'), findsOneWidget);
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
    expect(find.byType(EditorWelcome), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('Новый документ.docx'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  for (final kind in editableKinds) {
    testWidgets(
      '${kind.name}: successful file replacement creates a distinct recent record',
      (tester) async {
        final directory = await tester.runAsync(
          () => Directory.systemTemp.createTemp('aoc-editor-switch-'),
        );
        addTearDown(() => directory!.delete(recursive: true));
        final store = WorkspaceStore(directory: directory);
        await tester.runAsync(store.load);
        final session = WorkspaceDocumentSession(store, kind);
        final nativeKind = switch (kind) {
          EditorKind.word => NativeDocumentKind.word,
          EditorKind.excel => NativeDocumentKind.grid,
          EditorKind.slides => NativeDocumentKind.deck,
          EditorKind.djvu => throw StateError('Read only'),
          EditorKind.pdf => NativeDocumentKind.pdf,
        };
        final backend = FakeDocumentBackend(nativeKind);
        final second = File(
          '${directory!.path}${Platform.pathSeparator}second.${kind.extension}',
        );
        await tester.runAsync(() => second.writeAsBytes(backend.bytes()));
        const files = MethodChannel('flutter_file_dialog');
        final calls = <String>[];
        final initialRemember = Completer<void>();
        String? pick = second.path;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(files, (call) async => pick);
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(files, null);
        });
        void changed() {
          calls.add('replace');
          session.startDocument();
        }

        Future<void> remember(Uint8List bytes, String name) async {
          calls.add('remember');
          await session.remember(bytes, name);
          if (!initialRemember.isCompleted) initialRemember.complete();
        }

        final read = Completer<Uint8List>();
        final launch = EditorLaunch.file(
          read: () => read.future,
          name: 'first.${kind.extension}',
        );
        final screen = switch (kind) {
          EditorKind.word => NativeWordScreen(
            backend: backend,
            launch: launch,
            onDocumentChanged: changed,
            onRemember: remember,
          ),
          EditorKind.excel => NativeGridScreen(
            backend: backend,
            launch: launch,
            onDocumentChanged: changed,
            onRemember: remember,
          ),
          EditorKind.slides => NativeDeckScreen(
            backend: backend,
            launch: launch,
            onDocumentChanged: changed,
            onRemember: remember,
          ),
          EditorKind.djvu => throw StateError('Read only'),
          EditorKind.pdf => NativePdfScreen(
            backend: backend,
            renderer: MemoryPdfRenderer(),
            launch: launch,
            onDocumentChanged: changed,
            onRemember: remember,
          ),
        };
        tester.view.physicalSize = const Size(393, 873);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(MaterialApp(home: screen));
        expect(find.byType(EditorWelcome), findsNothing);
        expect(find.text('first.${kind.extension}'), findsOneWidget);
        expect(find.text('Открытие файла…'), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 150));
        expect(find.byType(CircularProgressIndicator), findsNothing);
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byType(EditorWelcome), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(calls, isEmpty);
        read.complete(backend.bytes());
        await waitDraftIO(tester, () => initialRemember.future);
        await tester.pumpAndSettle();
        expect(store.files, hasLength(1));
        expect(calls, ['remember']);
        final firstId = session.id;
        Future<void> open() async {
          final menu = tester.widget<EditorFileMenu>(
            find.byType(EditorFileMenu),
          );
          final dynamic command = menu.commands
              .firstWhere((c) => c.label.startsWith('Открыть'))
              .onPressed!;
          await waitDraftIO(tester, () => command() as Future<void>);
          await tester.pumpAndSettle();
        }

        await open();
        expect(calls, ['remember', 'replace', 'remember']);
        expect(session.id, isNot(firstId));
        expect(store.files, hasLength(2));
        pick = null;
        await open();
        expect(calls, [
          'remember',
          'replace',
          'remember',
        ], reason: 'Cancelled picker must retain identity');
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
