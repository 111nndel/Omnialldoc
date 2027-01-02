import 'package:artofficecraft_mobile/native/book_screen.dart';
import 'package:artofficecraft_mobile/platform/document_files.dart';
import 'package:artofficecraft_mobile/workspace/editor_launch.dart';
import 'package:artofficecraft_mobile/workspace/workspace_store.dart';
import 'package:artofficecraft_mobile/workspace/draft_store.dart';
import 'package:artofficecraft_mobile/ui/home_screen.dart';
import 'package:artofficecraft_mobile/workspace/editor_kind.dart';
import 'package:artofficecraft_mobile/native/document_backend.dart';
import 'package:artofficecraft_mobile/native/native_grid_screen.dart';
import 'package:artofficecraft_mobile/native/native_word_screen.dart';
import 'package:artofficecraft_mobile/native/native_deck_screen.dart';
import 'package:artofficecraft_mobile/native/native_pdf_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'loaded_editors_test.dart' show FakeDocumentBackend, setup;
import 'pdf_session_lifetime_test.dart' show MemoryPdfRenderer;

void main() {
  const channel = MethodChannel('flutter_file_dialog');
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null),
  );
  testWidgets('Only Home offers the device picker in a uniform six-card grid', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(393, 873);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final workspace = WorkspaceStore()..loaded = true;
    final drafts = DraftStore()..loaded = true;
    addTearDown(workspace.dispose);
    addTearDown(drafts.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: HomeScreen(workspace: workspace, drafts: drafts),
      ),
    );
    await tester.pumpAndSettle();
    final cards = [
      for (final name in [...EditorKind.values.map((kind) => kind.name)])
        find.byKey(ValueKey('quick-$name')),
    ];
    expect(cards.map(tester.getSize).toSet(), hasLength(1));
    final rects = cards.map(tester.getRect).toList();
    expect(rects.map((rect) => rect.left).toSet(), hasLength(2));
    expect(rects.map((rect) => rect.top).toSet(), hasLength(3));
    expect(rects[4].left, rects[0].left);
    expect(rects[4].top, rects[5].top);
    expect(find.byIcon(Icons.menu_book_rounded), findsOneWidget);
    final open = tester.getRect(find.byKey(const ValueKey('quick-open')));
    expect(open.width, greaterThan(rects[0].width));
    expect(open.top, greaterThan(rects.last.bottom));
    final picker = find.bySemanticsLabel('Открыть файл с устройства');
    expect(picker, findsOneWidget);
    for (final label in ['Файлы', 'Избранное']) {
      await tester.tap(find.byTooltip(label));
      await tester.pumpAndSettle();
      expect(picker, findsNothing);
      expect(find.byKey(const ValueKey('quick-open')), findsNothing);
    }
    await tester.tap(find.byTooltip('Главная'));
    await tester.pumpAndSettle();
    expect(picker, findsOneWidget);
  });

  for (final kind in EditorKind.values) {
    testWidgets(
      'Home restricts the ${kind.name} picker and the editor cannot reopen it',
      (tester) async {
        final requests = <Map>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              if (call.method == 'pickFile') {
                requests.add(call.arguments as Map);
              }
              return null; // User cancels: the current screen/document must remain.
            });
        tester.view.physicalSize = const Size(393, 873);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final workspace = WorkspaceStore()..loaded = true;
        final drafts = DraftStore()..loaded = true;
        addTearDown(workspace.dispose);
        addTearDown(drafts.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: HomeScreen(workspace: workspace, drafts: drafts),
          ),
        );
        await tester.pumpAndSettle();
        final extensions = [
          ...kind.extensions,
          if (kind == EditorKind.book) 'zip',
        ];
        if (kind.reader) {
          final book = find.byKey(ValueKey('quick-${kind.name}'));
          expect(book, findsOneWidget);
          await tester.ensureVisible(book);
          await tester.pumpAndSettle();
          await tester.tap(book);
          await tester.pumpAndSettle();
          expect(requests.single['fileExtensionsFilter'], extensions);
          expect(find.byType(BottomSheet), findsNothing);
          requests.clear();
        }
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('quick-open')),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await Scrollable.ensureVisible(
          tester.element(find.byKey(const ValueKey('quick-open'))),
          alignment: .4,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('quick-open')));
        await tester.pumpAndSettle();
        await tester.tap(
          find
              .descendant(
                of: find.byType(BottomSheet),
                matching: find.widgetWithText(ListTile, kind.label),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(requests, hasLength(1));
        expect(find.byType(HomeScreen), findsOneWidget);
        final backend = FakeDocumentBackend(switch (kind) {
          EditorKind.word => NativeDocumentKind.word,
          EditorKind.excel => NativeDocumentKind.grid,
          EditorKind.slides => NativeDocumentKind.deck,
          EditorKind.pdf ||
          EditorKind.djvu ||
          EditorKind.book => NativeDocumentKind.pdf,
        });
        final screen = switch (kind) {
          EditorKind.word => NativeWordScreen(backend: backend),
          EditorKind.excel => NativeGridScreen(backend: backend),
          EditorKind.slides => NativeDeckScreen(backend: backend),
          EditorKind.pdf => NativePdfScreen(backend: backend),
          EditorKind.book => const BookScreen(),
          EditorKind.djvu => const NativePdfScreen(djvu: true),
        };
        await tester.pumpWidget(MaterialApp(home: screen));
        await tester.pumpAndSettle();
        expect(find.text(kind.openLabel), findsNothing);
        expect(find.text('Новый файл'), findsNothing);
        expect(find.byIcon(Icons.folder_open_outlined), findsNothing);
        expect(requests, hasLength(1));
        for (final request in requests) {
          expect(request['mimeTypesFilter'], [
            ...kind.openMimeTypes,
            if (kind == EditorKind.book) ...[
              'application/zip',
              'application/xml',
              'text/xml',
            ],
            if (kind != EditorKind.pdf) 'application/octet-stream',
          ]);
          expect(request['fileExtensionsFilter'], extensions);
          expect(request['copyFileToCacheDir'], isTrue);
          expect(request['mimeTypesFilter'], isNot(contains('*/*')));
        }
        expect(tester.takeException(), isNull);
      },
    );
  }
  for (final kind in editableKinds) {
    testWidgets('${kind.name} exports through an injected file service', (
      tester,
    ) async {
      final files = RecordingDocumentFiles();
      final backend = FakeDocumentBackend(switch (kind) {
        EditorKind.word => NativeDocumentKind.word,
        EditorKind.excel => NativeDocumentKind.grid,
        EditorKind.slides => NativeDocumentKind.deck,
        EditorKind.djvu || EditorKind.book => throw StateError("Read only"),
        EditorKind.pdf => NativeDocumentKind.pdf,
      });
      const launch = EditorLaunch(create: true);
      final screen = switch (kind) {
        EditorKind.word => NativeWordScreen(
          backend: backend,
          files: files,
          launch: launch,
        ),
        EditorKind.excel => NativeGridScreen(
          backend: backend,
          files: files,
          launch: launch,
        ),
        EditorKind.slides => NativeDeckScreen(
          backend: backend,
          files: files,
          launch: launch,
        ),
        EditorKind.djvu || EditorKind.book => throw StateError("Read only"),
        EditorKind.pdf => NativePdfScreen(
          backend: backend,
          files: files,
          launch: launch,
          renderer: MemoryPdfRenderer(),
        ),
      };
      await setup(tester, const Size(393, 873), 1, screen);
      await tester.tap(find.byTooltip('Меню файла'));
      await tester.pumpAndSettle();
      final saveLabel = switch (kind) {
        EditorKind.word => 'Сохранить как DOCX',
        EditorKind.excel => 'Сохранить копию',
        EditorKind.slides => 'Сохранить копию PPTX',
        EditorKind.djvu || EditorKind.book => throw StateError("Read only"),
        EditorKind.pdf => 'Сохранить PDF',
      };
      await tester.tap(find.text(saveLabel));
      await tester.pumpAndSettle();
      expect(files.kind, kind);
      expect(files.bytes, isNotEmpty);
      expect(files.name, endsWith('.${kind.extension}'));
      expect(tester.takeException(), isNull);
    });
  }
}

class RecordingDocumentFiles implements DocumentFiles {
  EditorKind? kind;
  Uint8List? bytes;
  String? name;

  @override
  Future<String?> open(EditorKind kind) async => null;

  @override
  Future<String?> save({
    required EditorKind kind,
    required Uint8List bytes,
    required String name,
  }) async {
    this.kind = kind;
    this.bytes = bytes;
    this.name = name;
    return null; // Cancellation still uses the editor's existing save guard.
  }
}
