import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:artofficecraft_mobile/native/native_deck_screen.dart';
import 'package:artofficecraft_mobile/native/native_pdf_screen.dart';
import 'package:artofficecraft_mobile/native/native_word_screen.dart';
import 'package:artofficecraft_mobile/native/native_grid_screen.dart';
import 'package:artofficecraft_mobile/native/pdf_page_renderer.dart';
import 'package:artofficecraft_mobile/ui/editor_tools.dart';
import 'package:artofficecraft_mobile/ui/editor_file_title.dart';
import 'package:artofficecraft_mobile/ui/office_theme.dart';
import 'package:artofficecraft_mobile/ui/open_files.dart';
import 'package:artofficecraft_mobile/ui/sheet_viewport.dart';
import 'package:artofficecraft_mobile/workspace/bookmarks.dart';
import 'package:artofficecraft_mobile/ui/page_reading.dart';
import 'package:artofficecraft_mobile/platform/application_storage.dart';
import 'package:artofficecraft_mobile/workspace/draft_store.dart';
import 'package:artofficecraft_mobile/workspace/live_document.dart';
import 'package:artofficecraft_mobile/workspace/editor_launch.dart';
import 'package:artofficecraft_mobile/workspace/editor_kind.dart';
import 'package:artofficecraft_mobile/workspace/workspace_store.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'office_features_backend.dart';
import 'pdf_session_lifetime_test.dart' show MemoryPdfRenderer;
import 'draft_test_io.dart';

class _CountingBackend extends FeaturesBackend {
  _CountingBackend(super.initial);
  int reads = 0;

  @override
  Future<Map<String, dynamic>> inspect(Uint8List bytes) {
    reads++;
    return super.inspect(bytes);
  }
}

class _BookRenderer extends MemoryPdfRenderer
    implements PdfInspectingPageRenderer {
  final FeaturesBackend backend;
  _BookRenderer(this.backend);
  @override
  Future<({int session, Map<String, dynamic>? summary})> openInspected(
    Uint8List pdf,
  ) async => (session: await open(pdf), summary: await backend.inspect(pdf));
}

class _Storage implements ApplicationStorage {
  @override
  Future<Directory> workspaceDirectory() async => throw UnimplementedError();
  @override
  Future<String?> readReadingMode(String format) async => 'continuous';
  @override
  Future<void> writeReadingMode(String format, String mode) async {}
}

Future<void> waitForLabel(
  WidgetTester tester,
  String label, {
  bool present = true,
}) async {
  for (
    var i = 0;
    i < 100 && find.text(label).evaluate().isNotEmpty != present;
    i++
  ) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 30));
  }
  await tester.pumpAndSettle();
  expect(find.text(label), present ? findsOneWidget : findsNothing);
}

Future<void> openBookmarks(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Меню файла'));
  await tester.pumpAndSettle();
  expect(find.text('Новый файл'), findsNothing);
  expect(find.text('Извлечь текст'), findsNothing);
  expect(find.byIcon(Icons.folder_open_outlined), findsNothing);
  expect(find.text('Закладки'), findsOneWidget);
  await tester.tap(find.text('Закладки'));
  await tester.pumpAndSettle();
  await waitForLabel(tester, 'Проверка');
  expect(find.text('Закладки'), findsNothing);
  expect(find.text('Мои закладки'), findsNothing);
}

void main() {
  test('Bookmarks distinguish printed pages within one paragraph and keep old positions', () async {
    final dir = await Directory.systemTemp.createTemp('bookmarks-');
    addTearDown(() => dir.delete(recursive: true));
    final store = BookmarkStore(
      File('${dir.path}/marks.json'), EditorKind.word, <T>(action) => action(),
    );
    final items = [
      (name: 'Continuous', place: documentPlace(4, offset: 12)),
      (name: 'First', place: documentPlace(4, wordCursor: 0, printedPage: 2)),
      (name: 'Next', place: documentPlace(4, wordCursor: 3050, printedPage: 3)),
    ];
    await store.write(items);
    expect(await store.read(), items);
  });

  testWidgets('Removed sheet falls back to the active visible sheet', (
    tester,
  ) async {
    final backend = FeaturesBackend({
      'activeSheet': 1,
      'sheets': [
        {'name': 'Hidden', 'cells': {}, 'visible': false},
        {
          'name': 'Remaining',
          'cells': {
            'A1': {'input': 'retained', 'display': 'retained'},
          },
        },
      ],
    });
    final kind = EditorKind.excel;
    final live = LiveDocument(WorkspaceStore(), kind)
      ..position = {'sheet': 2, 'selected': 'F25'};
    final draft = DraftSession(DraftStore(), kind, live: live);
    await tester.pumpWidget(
      MaterialApp(
        home: NativeGridScreen(
          backend: backend,
          draft: draft,
          launch: EditorLaunch(
            bytes: await backend.create(),
            name: 'replaced.xlsx',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('retained'), findsWidgets);
    expect(find.text('A1'), findsWidgets);
    expect(find.text('F25'), findsNothing);
    expect(backend.requests, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await draft.close();
  });

  // The reflowing reader has paragraph-based restart coverage in book_reader_test.
  for (final kind in [...editableKinds, EditorKind.djvu]) {
    testWidgets(
      'Restores the saved position in the ${kind.name} editor after a restart',
      (tester) async {
        final pos = switch (kind) {
          EditorKind.word => {'anchor': 50, 'offset': 100.0, 'block': 50},
          EditorKind.excel => {
            'sheet': 1,
            'selected': 'F25',
            'zoom': 1.2,
            'x': -380.0,
            'y': -920.0,
          },
          EditorKind.slides => {'slide': 7},
          _ => {'page': 13, 'fraction': 0.35},
        };
        final backend = _CountingBackend(switch (kind) {
          EditorKind.word => {
            'paragraphs': [for (var i = 0; i < 100; i++) 'line $i'],
            'tables': 0,
            'blocks': [
              for (var i = 0; i < 100; i++)
                {
                  'text': 'line $i',
                  'block': i,
                  'editable': true,
                  'align': 'left',
                  'runs': [
                    {'text': 'line $i'},
                  ],
                },
            ],
          },
          EditorKind.excel => {
            'sheets': [
              {'name': 'Sheet A', 'cells': {}},
              {
                'name': 'Sheet B',
                'cells': {
                  'F25': {'input': 'hello', 'display': 'hello'},
                },
              },
            ],
          },
          EditorKind.slides => {
            'width': 960,
            'height': 540,
            'slides': [
              for (var i = 0; i < 12; i++)
                {
                  'id': i,
                  'shapes': [
                    {
                      'id': i + 1,
                      'text': 'Slide $i',
                      'rect': {'x': 40, 'y': 40, 'w': 700, 'h': 130},
                    },
                  ],
                },
            ],
          },
          _ => {
            'pages': [
              for (var i = 0; i < 40; i++)
                {'width': 595, 'height': 842, 'rotation': 0},
            ],
          },
        });
        final bytes = await backend.create();
        final dir = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('test-resume-'),
        ))!;
        addTearDown(() => dir.delete(recursive: true));
        final name = 'file.${kind.extension}';
        final store = WorkspaceStore(directory: dir);
        await waitDraftIO(tester, () async {
          final old = WorkspaceStore(directory: dir);
          await old.load();
          final file = await old.remember(
            kind,
            bytes,
            name,
            open: true,
            position: pos,
          );
          final place = switch (kind) {
            EditorKind.word => documentPlace(4, offset: 12),
            EditorKind.excel => documentPlace(0, sheet: 'Sheet A', cell: 'B8'),
            EditorKind.slides => documentPlace(2),
            _ => documentPlace(3, offset: .6),
          };
          final marks = await old.bookmarksFor(file.id);
          await marks.write([(name: 'Проверка', place: place)]);
          await store.load();
        });
        final entry = store.files.single;
        final live = LiveDocument(store, kind, id: entry.id)
          ..position = entry.position;
        final draft = DraftSession(
          DraftStore(directory: dir),
          kind,
          live: live,
        );
        final read = Completer<Uint8List>();
        final launch = EditorLaunch.file(name: name, read: () => read.future);
        final loaded = Completer<void>();
        Future<void> remember(Uint8List b, String n) async {
          await live.start(b, n, existing: entry);
          loaded.complete();
        }

        final screen = switch (kind) {
          EditorKind.word => NativeWordScreen(
            backend: backend,
            draft: draft,
            launch: launch,
            onRemember: remember,
          ),
          EditorKind.excel => NativeGridScreen(
            backend: backend,
            draft: draft,
            launch: launch,
            onRemember: remember,
          ),
          EditorKind.slides => NativeDeckScreen(
            backend: backend,
            draft: draft,
            launch: launch,
            onRemember: remember,
          ),
          _ => NativePdfScreen(
            djvu: kind == EditorKind.djvu,
            backend: backend,
            draft: draft,
            renderer: _BookRenderer(backend),
            storage: _Storage(),
            launch: launch,
            onRemember: remember,
          ),
        };
        tester.view.physicalSize = const Size(393, 873);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        await tester.pumpWidget(
          MaterialApp(
            theme: OfficeTheme.build(Brightness.dark),
            home: EditorWorkspace(
              store: store,
              draft: draft,
              switchFile: (_) {},
              closeFile: () {},
              child: screen,
            ),
          ),
        );
        expect(find.text(name), findsOneWidget);
        final title = find.byType(EditorFileTitle);
        final firstRect = tester.getRect(title);
        expect(find.byType(EditorLoadError), findsNothing);
        expect(find.text('Открыть DjVu'), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        await tester.pump(const Duration(milliseconds: 230));
        expect(find.byType(EditorLoadError), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        read.complete(bytes);
        await waitDraftIO(tester, () => loaded.future);
        await tester.pumpAndSettle();
        expect(live.ready, true);
        expect(
          tester.getRect(title),
          firstRect,
          reason: 'Keep space for toolbar actions',
        );
        if (kind == EditorKind.word) {
          final v = tester
              .widgetList<CustomScrollView>(find.byType(CustomScrollView))
              .firstWhere((v) => v.center != null);
          expect(v.controller!.offset, closeTo(100, 1));
          expect(find.text('line 60'), findsOneWidget);
        } else if (kind == EditorKind.excel) {
          expect(
            backend.reads,
            1,
            reason: 'Open the saved cell without loading A1 first',
          );
          expect(find.text('F25'), findsWidgets);
          final view = tester.state<SheetViewportState>(
            find.byType(SheetViewport),
          );
          expect(view.zoom, closeTo(1.2, 0.01));
          expect(view.transform.value.storage[13], closeTo(-920, 1));
        } else if (kind == EditorKind.slides) {
          expect(find.text('Слайд 8 из 12'), findsOneWidget);
        } else {
          expect(find.text('Страница 14 из 40'), findsOneWidget);
          final state = tester.state<ContinuousPagesState>(
            find.byType(ContinuousPages),
          );
          // The reader starts 35% down the fourteenth page, after 13 page gaps.
          final width = tester.getSize(find.byType(ContinuousPages)).width - 16;
          expect(
            -state.transform.value.storage[13],
            closeTo(13.35 * width * 842 / 595 + 13 * 12, 1),
          );
          expect(live.position['fraction'], closeTo(.35, .01));
        }
        await openBookmarks(tester);
        await tester.tap(find.byKey(const Key('bookmark-add')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('bookmark-name')),
          'Возврат',
        );
        await tester.tap(find.widgetWithText(FilledButton, 'Готово'));
        await tester.pumpAndSettle();
        await waitForLabel(tester, 'Возврат');
        expect(find.byKey(const Key('bookmark-add')), findsNothing);
        expect(find.byIcon(Icons.bookmark), findsOneWidget);
        await tester.tap(find.text('Проверка'));
        await tester.pumpAndSettle();
        switch (kind) {
          case EditorKind.book:
            throw StateError('Uses book_reader_test');
          case EditorKind.word:
            expect(find.text('line 4'), findsOneWidget);
          case EditorKind.excel:
            expect(find.text('B8'), findsWidgets);
          case EditorKind.slides:
            expect(find.text('Слайд 3 из 12'), findsOneWidget);
          case EditorKind.pdf:
          case EditorKind.djvu:
            expect(find.text('Страница 4 из 40'), findsOneWidget);
            expect(live.position['fraction'], closeTo(.6, .01));
        }
        await openBookmarks(tester);
        await tester.tap(find.text('Возврат'));
        await tester.pumpAndSettle();
        switch (kind) {
          case EditorKind.book:
            throw StateError('Uses book_reader_test');
          case EditorKind.word:
            expect(find.text('line 60'), findsOneWidget);
          case EditorKind.excel:
            expect(find.text('F25'), findsWidgets);
          case EditorKind.slides:
            expect(find.text('Слайд 8 из 12'), findsOneWidget);
          case EditorKind.pdf:
          case EditorKind.djvu:
            expect(find.text('Страница 14 из 40'), findsOneWidget);
            expect(live.position['fraction'], closeTo(.35, .01));
        }
        if (kind == EditorKind.pdf || kind == EditorKind.djvu) {
          // A bookmark on the current page must still scroll to its position.
          final strip = tester.state<ContinuousPagesState>(
            find.byType(ContinuousPages),
          );
          strip.fitWidth(topFraction: .1);
          await tester.pumpAndSettle();
          expect(live.position['fraction'], closeTo(.1, .01));
          await openBookmarks(tester);
          await tester.tap(find.text('Возврат'));
          await tester.pumpAndSettle();
          expect(live.position['fraction'], closeTo(.35, .01));
        }
        if (kind == EditorKind.slides) {
          await openBookmarks(tester);
          await tester.tap(find.byTooltip('Изменить закладку').last);
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(const Key('bookmark-name')),
            'Введение',
          );
          await tester.tap(find.widgetWithText(FilledButton, 'Готово'));
          await tester.pumpAndSettle();
          await waitForLabel(tester, 'Введение');
          expect(find.text('Проверка'), findsNothing);
          await tester.tap(find.byTooltip('Изменить закладку').last);
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(TextButton, 'Удалить'));
          await tester.pumpAndSettle();
          await waitForLabel(tester, 'Введение', present: false);
          expect(find.text('Возврат'), findsOneWidget);
        }
        expect(backend.requests, isEmpty);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await waitDraftIO(tester, draft.close);
        await tester.runAsync(() async {
          final reopened = WorkspaceStore(directory: dir);
          await reopened.load();
          final marks = await reopened.bookmarksFor(entry.id);
          expect((await marks.read()).map((b) => b.name), [
            'Возврат',
            if (kind != EditorKind.slides) 'Проверка',
          ]);
          expect(await reopened.read(entry), bytes);
        });
      },
    );
  }
}
