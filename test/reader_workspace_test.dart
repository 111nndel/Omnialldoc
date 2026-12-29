import 'dart:io';
import 'dart:typed_data';

import 'package:artofficecraft_mobile/native/pdf_page_previews.dart';
import 'package:artofficecraft_mobile/ui/open_files.dart';
import 'package:artofficecraft_mobile/workspace/editor_kind.dart';
import 'package:artofficecraft_mobile/workspace/workspace_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'draft_test_io.dart';
import 'pdf_session_lifetime_test.dart' show MemoryPdfRenderer;

void main() {
  testWidgets(
    'Tabs switch existing files without a picker or heading and support search',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final directory = Directory.systemTemp.createTempSync('reader-tabs-');
      final store = WorkspaceStore(directory: directory);
      addTearDown(() {
        store.dispose();
        directory.deleteSync(recursive: true);
      });
      await tester.runAsync(() async {
        await store.load();
        for (var i = 0; i < 7; i++) {
          await store.remember(
            EditorKind.djvu,
            Uint8List.fromList([i]),
            'Книга $i.djvu',
            open: true,
          );
        }
      });
      WorkspaceFile? opened;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            appBar: AppBar(
              actions: [
                OpenFilesButton(store: store, onOpen: (file) => opened = file),
              ],
            ),
          ),
        ),
      );
      final count = find.text('7');
      final scheme = Theme.of(tester.element(count)).colorScheme;
      expect(tester.widget<Text>(count).style!.color, scheme.onSurfaceVariant);
      expect(find.byType(Badge), findsNothing);
      await tester.tap(find.byTooltip('Открытые файлы'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.create_new_folder_outlined), findsNothing);
      expect(find.text('Открыть файл с устройства'), findsNothing);
      expect(find.text('Открытые файлы'), findsNothing);
      expect(find.byIcon(Icons.folder_open_outlined), findsNothing);
      await tester.enterText(find.byType(TextField), ' кНИга 3 ');
      await tester.pumpAndSettle();
      expect(find.text('Книга 4.djvu'), findsNothing);
      await tester.tap(find.text('Книга 3.djvu'));
      await tester.pumpAndSettle();
      expect(opened?.name, 'Книга 3.djvu');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Starring and closing the last tab leaves its copy on disk', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync('reader-last-');
    final store = WorkspaceStore(directory: directory);
    addTearDown(() {
      store.dispose();
      directory.deleteSync(recursive: true);
    });
    await tester.runAsync(() async {
      await store.load();
      await store.remember(
        EditorKind.djvu,
        Uint8List.fromList([42]),
        'Справочник.DJV',
        open: true,
      );
    });
    final id = store.files.single.id;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: AppBar(
            actions: [
              OpenFilesButton(
                store: store,
                onOpen: (_) => fail('Unexpected navigation'),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('Открытые файлы'));
    await tester.pumpAndSettle();
    expect(find.text('Справочник.DJV'), findsOneWidget);
    expect(find.text('DjVu'), findsNothing);
    await tester.tap(find.byTooltip('В избранное'));
    await waitDraftIO(tester, () => store.setTab(id));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Убрать из избранного'), findsOneWidget);
    await tester.tap(find.byTooltip('Закрыть вкладку'));
    await waitDraftIO(tester, () => store.setTab(id));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(store.files.single.open, isFalse);
    expect(store.files.single.favorite, isTrue);
    expect(await tester.runAsync(() => store.read(store.files.single)), [42]);
  });

  testWidgets('A page and its queued thumbnail share one render', (tester) async {
    final calls = <int>[];
    final cache = PdfPagePreviews(MemoryPdfRenderer(onRender: calls.add), 1);
    var completed = 0;
    await tester.pumpWidget(Column(
      children: [
        for (final thumbnail in [true, false])
          PdfPreviewBuilder(
            previews: cache,
            page: 2,
            thumbnail: thumbnail,
            builder: (image) {
              image.then((bytes) {
                expect(bytes, isNotEmpty);
                completed++;
              });
              return const SizedBox.shrink();
            },
          ),
      ],
    ));
    await tester.pumpAndSettle();
    expect(calls, [2]);
    expect(completed, 2);
    await tester.pumpWidget(const SizedBox.shrink());
    cache.close();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Only the last settled neighbor is warmed. Reuse it for thumbnails and cancel on close',
    (tester) async {
      final calls = <int>[];
      final cache = PdfPagePreviews(MemoryPdfRenderer(onRender: calls.add), 1);
      cache.scheduleAhead(1, 5);
      await tester.pump(const Duration(milliseconds: 100));
      cache.scheduleAhead(3, 5);
      await tester.pump(const Duration(milliseconds: 100));
      expect(calls, isEmpty);
      await tester.pump(const Duration(milliseconds: 70));
      expect(calls, [3]);
      for (final thumbnail in [true, false]) {
        await tester.pumpWidget(
          PdfPreviewBuilder(
            previews: cache,
            page: 3,
            thumbnail: thumbnail,
            builder: (_) => const SizedBox.shrink(),
          ),
        );
      }
      cache.scheduleAhead(4, 5);
      cache.close();
      await tester.pump(const Duration(milliseconds: 170));
      expect(calls, [3]);
    },
  );
}
