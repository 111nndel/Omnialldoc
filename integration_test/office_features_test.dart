import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;
import 'dart:ui' as ui;

import 'package:artofficecraft_mobile/capture/capture_screen.dart';
import 'package:artofficecraft_mobile/native/document_backend.dart';
import 'package:artofficecraft_mobile/native/grid_window.dart';
import 'package:artofficecraft_mobile/native/gridcraft_bridge.dart';
import 'package:artofficecraft_mobile/native/native_word_screen.dart';
import 'package:artofficecraft_mobile/native/native_grid_screen.dart';
import 'package:artofficecraft_mobile/native/native_deck_screen.dart';
import 'package:artofficecraft_mobile/native/native_pdf_screen.dart';
import 'package:artofficecraft_mobile/native/native_pdf_page_renderer.dart';
import 'package:artofficecraft_mobile/platform/bundled_pdf_image_ocr.dart';
import 'package:artofficecraft_mobile/platform/application_storage.dart';
import 'package:artofficecraft_mobile/ui/editor_tools.dart';
import 'package:artofficecraft_mobile/ui/office_theme.dart';
import 'package:artofficecraft_mobile/ui/page_reading.dart';
import 'package:artofficecraft_mobile/ui/pdf_viewport.dart';
import 'package:artofficecraft_mobile/ui/sheet_viewport.dart';
import 'package:artofficecraft_mobile/workspace/editor_launch.dart';
import 'package:artofficecraft_mobile/workspace/editor_kind.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'document_dialogs.dart';
import 'editor_actions.dart';

import 'grid_layout_fixture.dart';
import 'worker_media_fixture.dart';
import 'word_navigation_fixture.dart';

class CountingGrid implements DocumentBackend, GridDocuments {
  CountingGrid(this.native);
  final NativeDocumentBackend native;
  int reads = 0;
  @override
  Future<Uint8List> create([String text = '']) => native.create(text);
  @override
  Future<Map<String, dynamic>> inspect(Uint8List bytes) =>
      native.inspect(bytes);
  @override
  Future<Uint8List> edit(Uint8List bytes, Map<String, dynamic> request) =>
      native.edit(bytes, request);
  @override
  Future<Map<String, dynamic>> gridView(
    Uint8List bytes,
    GridWindow window,
    String selected, {
    bool reuseLayout = false,
  }) {
    reads++;
    return native.gridView(bytes, window, selected, reuseLayout: reuseLayout);
  }

  @override
  Future<DocumentSnapshot> editGridView(
    Uint8List bytes,
    Map<String, dynamic> edit,
    GridWindow window,
    String selected,
  ) => native.editGridView(bytes, edit, window, selected);
}

Uint8List pdfTextFixture({int secondPageHeight = 842}) {
  const stream =
      'BT /F1 18 Tf 40 760 Td (Original title for this page) Tj ET\n'
      'BT /F1 12 Tf 40 650 Td (Keep this line) Tj ET\n';
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 /MediaBox [0 0 595 842] >>',
    '<< /Type /Page /Parent 2 0 R /Resources << /Font << /F1 5 0 R >> >> /Contents 6 0 R >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 $secondPageHeight] >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>',
    '<< /Length ${stream.length} >>\nstream\n${stream}endstream',
  ];
  return pdfObjects(objects.map(ascii.encode).toList());
}

Uint8List pdfObjects(List<List<int>> objects) {
  final pdf = BytesBuilder();
  void append(String text) => pdf.add(ascii.encode(text));
  append('%PDF-1.4\n');
  final offsets = <int>[];
  for (final (index, object) in objects.indexed) {
    offsets.add(pdf.length);
    append('${index + 1} 0 obj\n');
    pdf.add(object);
    append('\nendobj\n');
  }
  final xref = pdf.length;
  append('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets) {
    append('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  append(
    'trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\n'
    'startxref\n$xref\n%%EOF\n',
  );
  return pdf.takeBytes();
}

Future<ui.Image> drawScanFixture() async {
  const width = 1000, height = 440;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)..drawColor(Colors.white, BlendMode.src);
  final painter = TextPainter(
    text: const TextSpan(
      text: 'ПРОВЕРКА ТЕКСТА\nOFFLINE TEST',
      style: TextStyle(fontFamily: 'Roboto', fontSize: 64, color: Colors.black),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  painter.paint(canvas, const Offset(60, 100));
  painter.dispose();
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  return image;
}

Future<Uint8List> scanFixture() async {
  final image = await drawScanFixture();
  final width = image.width, height = image.height;
  final data = (await image.toByteData())!;
  final pixels = data.buffer.asUint8List(
    data.offsetInBytes,
    data.lengthInBytes,
  );
  image.dispose();
  final rgb = Uint8List(width * height * 3);
  for (var i = 0, j = 0; i < pixels.length; i += 4, j += 3) {
    rgb[j] = pixels[i];
    rgb[j + 1] = pixels[i + 1];
    rgb[j + 2] = pixels[i + 2];
  }
  final compressed = zlib.encode(rgb);
  const commands = 'q 600 0 0 264 0 0 cm /Scan Do Q\n';
  return pdfObjects([
    ascii.encode('<< /Type /Catalog /Pages 2 0 R >>'),
    ascii.encode('<< /Type /Pages /Kids [3 0 R] /Count 1 >>'),
    ascii.encode(
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 264] '
      '/Resources << /XObject << /Scan 4 0 R >> >> /Contents 5 0 R >>',
    ),
    [
      ...ascii.encode(
        '<< /Type /XObject /Subtype /Image /Width $width /Height $height '
        '/ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode '
        '/Length ${compressed.length} >>\nstream\n',
      ),
      ...compressed,
      ...ascii.encode('\nendstream'),
    ],
    ascii.encode(
      '<< /Length ${commands.length} >>\nstream\n${commands}endstream',
    ),
  ]);
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  var screenshotSurfaceReady = false;
  setUp(() => screenshotSurfaceReady = false);
  Future<void> until(
    WidgetTester tester,
    bool Function() done,
    String label,
  ) async {
    for (var i = 0; i < 240; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (done()) return;
    }
    throw StateError('Timed out: $label');
  }

  // Native inference is independent of frames. Stop on completion and verify
  // the actual result separately so an empty or incorrect scan fails immediately.
  Future<void> waitForOcr(WidgetTester tester, String status, String source) async {
    final elapsed = Stopwatch()..start();
    await tester.pump();
    final progress = find.text(status);
    while (progress.evaluate().isNotEmpty) {
      if (elapsed.elapsed >= const Duration(minutes: 1)) {
        fail('$source OCR still running after ${elapsed.elapsed}');
      }
      await tester.pump(const Duration(milliseconds: 100));
    }
    debugPrint('$source OCR: ${elapsed.elapsedMilliseconds} ms');
  }

  Future<void> present(WidgetTester tester, Widget screen) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(
      MaterialApp(theme: OfficeTheme.build(Brightness.light), home: screen),
    );
    await waitForEditor(tester);
  }

  Future<void> press(WidgetTester tester, String label) async {
    await tester.ensureVisible(find.text(label).last);
    await tester.tap(find.text(label).last);
    await tester.pump();
  }

  Future<void> history(WidgetTester tester, bool undo) async {
    await collapse(tester);
    await tester.tap(find.byTooltip(undo ? 'Отменить' : 'Повторить'));
    await until(
      tester,
      () => (undo ? panel(tester).redo : panel(tester).undo) != null,
      'history restore',
    );
    await tester.pumpAndSettle();
  }

  Future<Uint8List> save(
    WidgetTester tester,
    String label, {
    bool fromFileMenu = true,
  }) async {
    Uint8List? output;
    captureExports((data) { output = data; });
    try {
      if (fromFileMenu) {
        await collapse(tester);
        await tester.tap(find.byTooltip('Меню файла'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
      } else {
        await press(tester, label);
      }
      await until(tester, () => output != null, 'exported document');
      await tester.pumpAndSettle();
      return output!;
    } finally {
      captureExports(null);
    }
  }

  Future<void> capture(WidgetTester tester, String name) async {
    // The integration binding restores the surface at the end of each test.
    if (!screenshotSurfaceReady) {
      await binding.convertFlutterSurfaceToImage();
      screenshotSurfaceReady = true;
    }
    await tester.pumpAndSettle();
    await binding.takeScreenshot('office_features-$name');
  }

  Future<void> readingMode(
    WidgetTester tester,
    String section,
    String mode,
  ) async {
    await tool(tester, section, 'Режим чтения');
    await press(tester, mode);
    await collapse(tester);
  }

  testWidgets(
    'XLSX reader reuses snapshots, replaces edits and frees worker sessions',
    (tester) async {
      final backend = NativeDocumentBackend(NativeDocumentKind.grid);
      addTearDown(backend.close);
      final original = immutableDocumentBytes(gridLayoutFixture());
      const window = GridWindow(0, 0, 0, rows: 6, columns: 6);
      final before = await backend.inspectGrid(original, window, 'A1');
      for (var i = 0; i < 4; i++) {
        expect(await backend.inspectGrid(original, window, 'A1'), before);
      }
      expect(backend.inputTransfers, 1);
      final changed = await backend.editAndInspectGrid(
        original,
        {'sheet': 0, 'address': 'A1', 'value': 'New snapshot'},
        window,
        'A1',
      );
      expect(changed.preview['selection']['input'], 'New snapshot');
      expect(
        (await backend.inspectGrid(
          changed.bytes,
          window,
          'A1',
        ))['selection']['input'],
        'New snapshot',
      );
      expect(
        (await backend.inspectGrid(
          original,
          window,
          'A1',
        ))['selection']['input'],
        before['selection']['input'],
      );
      await backend.close();
      // Two low-level readers fit only if the worker released its model on close.
      final bridge = GridCraftBridge.tryOpen()!;
      final first = bridge.openReader(original)!;
      addTearDown(() => bridge.closeReader(first));
      final second = bridge.openReader(original)!;
      addTearDown(() => bridge.closeReader(second));
      final fallback = NativeDocumentBackend(NativeDocumentKind.grid);
      addTearDown(fallback.close);
      expect(await fallback.inspectGrid(original, window, 'A1'), before);
      await fallback.close();
      bridge.closeReader(first);
      bridge.closeReader(second);
      final reopened = NativeDocumentBackend(NativeDocumentKind.grid);
      addTearDown(reopened.close);
      expect(await reopened.inspectGrid(original, window, 'A1'), before);
      await reopened.close();
    },
  );

  testWidgets(
    'XLSX loaded cell taps stay fixed and return trips paint without native reloads',
    (tester) async {
      final native = NativeDocumentBackend(NativeDocumentKind.grid);
      addTearDown(native.close);
      final backend = CountingGrid(native);
      final bytes = await native.edit(await native.create(), {
        'action': 'paste_text',
        'sheet': 0,
        'address': 'A1',
        'text': List.generate(
          100,
          (r) => List.generate(
            32,
            (c) => r == 1 && c == 1 ? '' : 'R${r}C$c',
          ).join('\t'),
        ).join('\n'),
      });
      await present(
        tester,
        NativeGridScreen(
          backend: backend,
          launch: EditorLaunch(bytes: bytes, name: 'Scroll stability.xlsx'),
        ),
      );
      List<Rect> positions() => [
        tester.getRect(find.byKey(const Key('grid-formula-bar'))),
        tester.getRect(find.byKey(const Key('grid-sheet-tabs'))),
        tester.getRect(find.byType(EditorToolPanel)),
        tester.getRect(find.byType(SheetViewport)),
      ];
      final fixed = positions(), initialReads = backend.reads;
      for (final address in ['B2', 'C1', 'D3', 'A1']) {
        await tester.tap(find.byKey(ValueKey('grid-cell-$address')));
        await tester.pump();
        expect(positions(), fixed);
        expect(backend.reads, initialReads);
      }
      final viewport = tester.state<SheetViewportState>(
        find.byType(SheetViewport),
      );
      Finder value(int row, int col) => find.descendant(
        of: find.byKey(ValueKey('grid-cell-${gridColumnName(col)}${row + 1}')),
        matching: find.text('R${row}C$col'),
      );
      for (final at in [(70, 20), (0, 20), (70, 0)]) {
        viewport.goToCell(at.$1, at.$2);
        await until(
          tester,
          () => value(at.$1, at.$2).evaluate().isNotEmpty,
          'first visit to $at',
        );
        await tester.pumpAndSettle();
      }
      final reads = backend.reads;
      for (final at in [(0, 0), (70, 20), (0, 20), (70, 0), (0, 0)]) {
        viewport.goToCell(at.$1, at.$2);
        await tester.pump();
        expect(value(at.$1, at.$2), findsOneWidget);
        if (at == (0, 0)) {
          expect(
            find.descendant(
              of: find.byKey(const ValueKey('grid-cell-B2')),
              matching: find.text('…'),
            ),
            findsNothing,
          );
        }
        await tester.pump(const Duration(milliseconds: 80));
        expect(backend.reads, reads);
        expect(positions(), fixed);
      }
      debugPrint(
        'GRID_SCROLL_STABILITY panelDelta=0 returnReads=${backend.reads - reads}',
      );
      await capture(tester, 'grid-scroll-return-046');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Word inserts around the current paragraph and round-trips save undo redo',
    (tester) async {
      final backend = NativeDocumentBackend(NativeDocumentKind.word);
      addTearDown(backend.close);
      var bytes = await backend.create('First');
      for (final text in ['Middle', 'Last']) {
        bytes = await backend.edit(bytes, {'action': 'append', 'text': text});
      }
      await present(
        tester,
        NativeWordScreen(
          backend: backend,
          launch: EditorLaunch(bytes: bytes, name: 'Paragraph insert.docx'),
        ),
      );
      await tester.tap(find.text('Middle'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('word-inline-input')),
        'Middle draft 😀',
      );
      await tool(tester, 'Вставка', 'Новый абзац');
      await press(tester, 'Перед текущим абзацем');
      await until(
        tester,
        () =>
            find.byKey(const Key('word-inline-input')).evaluate().isNotEmpty &&
            tester
                .widget<TextField>(find.byKey(const Key('word-inline-input')))
                .controller!
                .text
                .isEmpty &&
            !tester
                .widget<TextField>(find.byKey(const Key('word-inline-input')))
                .readOnly,
        'inserted blank paragraph',
      );
      await history(tester, true);
      expect(
        (await backend.inspect(
          await save(tester, 'Сохранить как DOCX'),
        ))['paragraphs'],
        ['First', 'Middle draft 😀', 'Last'],
      );
      await history(tester, false);
      expect(
        (await backend.inspect(
          await save(tester, 'Сохранить как DOCX'),
        ))['paragraphs'],
        ['First', '', 'Middle draft 😀', 'Last'],
      );
      await tester.tap(find.byKey(const ValueKey(('word-paragraph', 1))));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('word-inline-input')),
        'Inserted before',
      );
      await save(tester, 'Сохранить как DOCX');
      await tester.tap(find.text('Middle draft 😀'));
      await tester.pumpAndSettle();
      await tool(tester, 'Вставка', 'Новый абзац');
      await press(tester, 'После текущего абзаца');
      await until(
        tester,
        () =>
            find.byKey(const Key('word-inline-input')).evaluate().isNotEmpty &&
            tester
                .widget<TextField>(find.byKey(const Key('word-inline-input')))
                .controller!
                .text
                .isEmpty &&
            !tester
                .widget<TextField>(find.byKey(const Key('word-inline-input')))
                .readOnly,
        'second blank paragraph',
      );
      await tester.enterText(
        find.byKey(const Key('word-inline-input')),
        'Inserted after',
      );
      final saved = await save(tester, 'Сохранить как DOCX');
      expect((await backend.inspect(saved))['paragraphs'], [
        'First',
        'Inserted before',
        'Middle draft 😀',
        'Inserted after',
        'Last',
      ]);
      expect((await backend.inspect(bytes))['paragraphs'], [
        'First',
        'Middle',
        'Last',
      ]);
      await tool(tester, 'Вставка', 'Новый абзац');
      await capture(tester, 'word-paragraph-insert-051');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Word applies list numbering and restores it after export and undo',
    (tester) async {
      final backend = NativeDocumentBackend(NativeDocumentKind.word);
      addTearDown(backend.close);
      var bytes = await backend.create('First');
      for (final text in ['Middle', 'Last']) {
        bytes = await backend.edit(bytes, {'action': 'append', 'text': text});
      }
      await present(
        tester,
        NativeWordScreen(
          backend: backend,
          launch: EditorLaunch(bytes: bytes, name: 'Numbering.docx'),
        ),
      );
      await tester.tap(find.text('First'));
      await tester.pumpAndSettle();
      await tool(tester, 'Главная', 'Список');
      await press(tester, 'Нумерованный список');
      await until(
        tester,
        () => find.text('1.').evaluate().isNotEmpty,
        'numbered list visible',
      );
      await collapse(tester);
      await tester.tap(find.text('Middle'));
      await tester.pumpAndSettle();
      await tool(tester, 'Главная', 'Список');
      await press(tester, 'Нумерованный список');
      await until(
        tester,
        () => find.text('2.').evaluate().isNotEmpty,
        'adjacent numbering continued',
      );
      await capture(tester, 'word-numbered-list');
      final list = await backend.inspect(
        await save(tester, 'Сохранить как DOCX'),
      );
      expect(list['paragraphs'], ['First', 'Middle', 'Last']);
      expect((list['blocks'] as List).map((b) => b['listMarker']), [
        '1.',
        '2.',
        null,
      ]);
      await history(tester, true);
      final undoneList = await backend.inspect(
        await save(tester, 'Сохранить как DOCX'),
      );
      expect((undoneList['blocks'] as List).map((b) => b['listMarker']), [
        '1.',
        null,
        null,
      ]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Android PDF and presentation reading modes persist in Dart storage',
    (tester) async {
      final storage = AndroidApplicationStorage();
      await Future.wait([
        storage.writeReadingMode('pdf', 'vertical'),
        AndroidApplicationStorage().writeReadingMode('deck', 'horizontal'),
      ]);
      final reopened = AndroidApplicationStorage();
      expect(await reopened.readReadingMode('pdf'), 'vertical');
      expect(await reopened.readReadingMode('deck'), 'horizontal');
      final root = await storage.workspaceDirectory();
      expect(
        jsonDecode(await File('${root.path}/reading-pdf.json').readAsString()),
        {'mode': 'vertical'},
      );
    },
  );

  testWidgets(
    'Word long-document navigation keeps drafts and follows imported headings',
    (tester) async {
      final backend = NativeDocumentBackend(NativeDocumentKind.word);
      addTearDown(backend.close);
      final original = wordNavigationFixture();
      final imported = await backend.inspect(original);
      final blocks = imported['blocks'] as List;
      expect(imported['paragraphs'], hasLength(2000));
      expect(blocks, hasLength(2001));
      expect(imported['tables'], 1);
      expect(blocks[11]['cells'], [
        ['Table content is outside body navigation'],
      ]);
      expect(blocks[11]['tableEditable'], isTrue);
      expect(
        blocks
            .where((b) => b['outlineLevel'] != null)
            .map((b) => b['outlineLevel']),
        [0, 1, 2],
      );
      expect(
        blocks.last['block'],
        2000,
      ); // A table is not a body-text paragraph.
      await present(
        tester,
        NativeWordScreen(
          backend: backend,
          launch: EditorLaunch(bytes: original, name: 'Long.docx'),
        ),
      );
      await tester.tap(find.text('Первый раздел'));
      await tester.pump();
      await tester.enterText(
        find.byKey(const Key('word-inline-input')),
        'Первый раздел изменён',
      );
      await tool(tester, 'Вид', 'Навигация');
      expect(find.textContaining('Слов в основном тексте:'), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('word-heading-filter')),
        'последний',
      );
      await tester.pump();
      await tester.ensureVisible(find.text('Последний раздел 😀'));
      await tester.tap(find.text('Последний раздел 😀'));
      await until(
        tester,
        () =>
            panel(tester).undo != null &&
            find
                .byKey(const ValueKey(('word-paragraph', 2000)))
                .evaluate()
                .isNotEmpty,
        'far heading and draft commit',
      );
      expect(find.byKey(const Key('word-inline-input')), findsNothing);
      expect(
        find
            .byWidgetPredicate(
              (w) =>
                  w.key is ValueKey &&
                  switch ((w.key as ValueKey).value) {
                    ('word-paragraph', int _) => true,
                    _ => false,
                  },
            )
            .evaluate()
            .length,
        lessThan(20),
      );
      final exported = await save(tester, 'Сохранить как DOCX');
      final reopened = await backend.inspect(exported);
      expect((reopened['paragraphs'] as List).first, 'Первый раздел изменён');
      expect((reopened['paragraphs'] as List).last, 'Последний раздел 😀');
      expect(reopened['blocks'][11]['cells'], blocks[11]['cells']);
      await tool(tester, 'Вид', 'Навигация');
      await tester.enterText(find.byKey(const Key('word-jump-number')), '1000');
      await tester.ensureVisible(find.byTooltip('Перейти к абзацу'));
      await tester.tap(find.byTooltip('Перейти к абзацу'));
      await until(
        tester,
        () => find
            .byKey(const ValueKey(('word-paragraph', 1000)))
            .evaluate()
            .isNotEmpty,
        'paragraph navigation across table block',
      );
      expect(find.text('Средний раздел'), findsOneWidget);
      await tool(tester, 'Вид', 'Навигация');
      await capture(tester, 'word-long-navigation-045');
      await tester.ensureVisible(find.byKey(const Key('word-heading-list')));
      await capture(tester, 'word-heading-list-045');
      await tester.ensureVisible(find.byTooltip('Очистить поиск'));
      await tester.tap(find.byTooltip('Очистить поиск'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey(('word-heading', 0))), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('word-heading-list')));
      await capture(tester, 'word-heading-cleared-045');
      await press(tester, 'В начало документа');
      await until(
        tester,
        () => find.text('Первый раздел изменён').evaluate().isNotEmpty,
        'start',
      );
      await history(tester, true);
      expect(
        (await backend.inspect(
          await save(tester, 'Сохранить как DOCX'),
        ))['paragraphs'],
        contains('Первый раздел'),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Word exact Unicode replacement is saved, undoable and reopened through Rust',
    (tester) async {
      final backend = NativeDocumentBackend(NativeDocumentKind.word);
      addTearDown(backend.close);
      final original = await backend.create('До cat 😀 cat catalog');
      await present(
        tester,
        NativeWordScreen(
          backend: backend,
          launch: EditorLaunch(bytes: original, name: 'Find.docx'),
        ),
      );
      await tool(tester, 'Рецензирование', 'Найти и заменить');
      await tester.enterText(find.byKey(const Key('word-find-input')), 'cat');
      await tester.enterText(
        find.byKey(const Key('word-replace-input')),
        'кот',
      );
      await press(tester, 'Только целые слова');
      await press(tester, 'Заменить все');
      await until(
        tester,
        () => panel(tester).undo != null,
        'native replacement',
      );
      final replaced = await save(tester, 'Сохранить как DOCX');
      expect(
        (await backend.inspect(replaced))['paragraphs'],
        contains('До кот 😀 кот catalog'),
      );
      await history(tester, true);
      final undone = await save(tester, 'Сохранить как DOCX');
      expect(
        (await backend.inspect(undone))['paragraphs'],
        contains('До cat 😀 cat catalog'),
      );
      await history(tester, false);
      expect(
        (await backend.inspect(
          await save(tester, 'Сохранить как DOCX'),
        ))['paragraphs'],
        contains('До кот 😀 кот catalog'),
      );
      expect(
        (await backend.inspect(original))['paragraphs'],
        contains('До cat 😀 cat catalog'),
      );
      await tool(tester, 'Рецензирование', 'Найти и заменить');
      await capture(tester, 'word-find-replace-022');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'New XLSX tab and pending input share one undo step; saved active tab reopens',
    (tester) async {
      final backend = NativeDocumentBackend(NativeDocumentKind.grid);
      addTearDown(backend.close);
      final original = gridLayoutFixture();
      await present(
        tester,
        NativeGridScreen(
          backend: backend,
          launch: EditorLaunch(bytes: original, name: 'Sheets.xlsx'),
        ),
      );
      Finder formula() => find.descendant(
        of: find.byKey(const Key('formula-input')),
        matching: find.byType(TextField),
      );
      await tester.enterText(formula(), 'Native pending input');
      await tool(tester, 'Вставка', 'Новый лист');
      await tester.enterText(
        find.byKey(const Key('new-sheet-name')),
        'Расчёт 😀',
      );
      await press(tester, 'Создать лист');
      await until(tester, () => panel(tester).undo != null, 'native new sheet');
      final added = await save(tester, 'Сохранить копию');
      final oldTab = await backend.inspectGrid(
        added,
        const GridWindow(0, 0, 0),
        'A1',
      );
      expect(oldTab['sheets'], hasLength(2));
      expect(oldTab['selection']['input'], 'Native pending input');
      expect(oldTab['activeSheet'], 1);
      await history(tester, true);
      final undone = await save(tester, 'Сохранить копию');
      expect(
        (await backend.inspectGrid(
          undone,
          const GridWindow(0, 0, 0),
          'A1',
        ))['sheets'],
        hasLength(1),
      );
      expect(
        tester.widget<TextField>(formula()).controller!.text,
        'Imported merged title',
      );
      await history(tester, false);
      await present(
        tester,
        NativeGridScreen(
          backend: backend,
          launch: EditorLaunch(bytes: added, name: 'Reopened.xlsx'),
        ),
      );
      expect(tester.widget<TextField>(formula()).controller!.text, '');
      final input = await backend.inspectGrid(
        original,
        const GridWindow(0, 0, 0),
        'A1',
      );
      expect(input['sheets'], hasLength(1));
      expect(input['selection']['input'], 'Imported merged title');
      await capture(tester, 'new-sheet-reopened-022');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('Conditional limits survive Android export and undo', (tester) async {
    final backend = NativeDocumentBackend(NativeDocumentKind.grid);
    addTearDown(backend.close);
    final original = await backend.edit(await backend.create(), {
      'sheet': 0, 'address': 'A1', 'value': '=SUM(3,5)',
    });
    await present(tester, NativeGridScreen(
      backend: backend, launch: EditorLaunch(bytes: original, name: 'Limits.xlsx'),
    ));
    await tool(tester, 'Данные', 'Условный формат');
    await press(tester, 'В диапазоне');
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('threshold')), '-2,5');
    await tester.enterText(find.byKey(const Key('upper')), '8');
    await tester.pumpAndSettle();
    await press(tester, 'Применить');
    await until(tester, () => panel(tester).undo != null, 'conditional fill');
    final saved = await save(tester, 'Сохранить копию');
    const window = GridWindow(0, 0, 0);
    final view = await backend.inspectGrid(saved, window, 'A1');
    expect(view['selection']['conditionalFill'], '#C6EFCE');
    expect(view['selection']['display'], '8');
    expect(view['layout']['conditional']['A1:A1'], ['between', -2.5, '#C6EFCE', 8]);
    await capture(tester, 'conditional-limits');
    await history(tester, true);
    final undone = await save(tester, 'Сохранить копию');
    final before = await backend.inspectGrid(undone, window, 'A1');
    expect(before['selection']['conditionalFill'], isNull);
    expect(before['selection']['input'], '=SUM(3,5)');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Slide formatting without retyping survives export and undo', (tester) async {
    final backend = NativeDocumentBackend(NativeDocumentKind.deck);
    addTearDown(backend.close);
    const title = 'План проекта';
    final original = await backend.edit(await backend.create(), {
      'action': 'add_text', 'slide': 0, 'text': title, 'format': {'size': 36},
    });
    await present(tester, NativeDeckScreen(
      backend: backend, launch: EditorLaunch(bytes: original, name: 'Style.pptx'),
    ));
    await tool(tester, 'Главная', 'Текстовые объекты');
    await press(tester, title);
    await tester.pumpAndSettle();
    await press(tester, 'Оформление всего блока');
    await tester.pumpAndSettle();
    for (final key in ['deck-format-bold', 'deck-format-center', 'deck-color-#3565CA']) {
      final control = find.byKey(Key(key));
      await tester.ensureVisible(control);
      await tester.tap(control);
      await tester.pumpAndSettle();
    }
    await capture(tester, 'text-format-controls');
    await press(tester, 'Применить');
    await until(tester, () => find.byKey(const Key('deck-text-input')).evaluate().isEmpty &&
        panel(tester).undo != null, 'slide text formatting');
    final saved = await save(tester, 'Сохранить копию PPTX');
    final report = await backend.inspect(saved);
    final shape = (report['slides'][0]['shapes'] as List).last;
    expect(shape['text'], title);
    expect(shape['textStyle']['color'], '#3565CA');
    expect(shape['textStyle']['bold'], isTrue);
    expect(shape['textStyle']['align'], 'center');
    expect(shape['textStyle']['size'], 36);
    await capture(tester, 'formatted-slide');
    await history(tester, true);
    final reverted = await backend.inspect(await save(tester, 'Сохранить копию PPTX'));
    final before = await backend.inspect(original);
    expect(reverted['slides'][0]['shapes'].last['textStyle'],
        before['slides'][0]['shapes'].last['textStyle']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'PPTX ordering and undo preserve embedded image bytes after export',
    (tester) async {
      final backend = NativeDocumentBackend(NativeDocumentKind.deck);
      addTearDown(backend.close);
      final original = workerMediaDeck;
      await present(
        tester,
        NativeDeckScreen(
          backend: backend,
          launch: EditorLaunch(bytes: original, name: 'Order.pptx'),
        ),
      );
      await tool(tester, 'Вид', 'Порядок слайдов');
      await press(tester, 'В конец');
      await until(
        tester,
        () => panel(tester).undo != null,
        'native slide reorder',
      );
      final moved = await save(tester, 'Сохранить копию PPTX');
      final preview = await backend.inspect(moved);
      final picture = (preview['slides'][0]['shapes'] as List).firstWhere(
        (s) => s['imageId'] != null,
      );
      expect(
        await backend.image(moved, 0, picture['imageId'] as int),
        workerMediaPng,
      );
      await history(tester, true);
      final undone = await save(tester, 'Сохранить копию PPTX');
      final before = await backend.inspect(undone);
      final restored = (before['slides'][1]['shapes'] as List).firstWhere(
        (s) => s['imageId'] != null,
      );
      expect(
        await backend.image(undone, 1, restored['imageId'] as int),
        workerMediaPng,
      );
      await history(tester, false);
      await capture(tester, 'slide-order-redone-022');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'PPTX moves, resizes and reorders objects while preserving the exported picture',
    (tester) async {
      final backend = NativeDocumentBackend(NativeDocumentKind.deck);
      addTearDown(backend.close);
      final original = workerMediaDeck;
      final initial = await backend.inspect(original);
      Map shape(Map summary, int slide, bool picture) =>
          (summary['slides'][slide]['shapes'] as List).cast<Map>().firstWhere(
            (s) => picture ? s['imageId'] != null : s['editableText'] == true,
          );
      final text = shape(initial, 1, false);
      final picture = shape(initial, 1, true);
      await present(
        tester,
        NativeDeckScreen(
          backend: backend,
          launch: EditorLaunch(bytes: original, name: 'Touch.pptx'),
        ),
      );
      await readingMode(tester, 'Вид', 'По одной, горизонтально');
      await tool(tester, 'Вид', 'Перейти к слайду');
      await tester.enterText(find.byKey(const Key('reader-jump-number')), '2');
      await press(tester, 'Перейти к слайду');
      await collapse(tester);
      await tester.tap(find.byKey(const Key('deck-object-editing')));
      await tester.pumpAndSettle();
      await tester.drag(
        find.byKey(ValueKey("deck-object-1-${text['id']}")),
        const Offset(40, 36),
      );
      await until(tester, () => panel(tester).undo != null, 'text moved');
      final moved = await save(tester, 'Сохранить копию PPTX');
      final movedText = shape(await backend.inspect(moved), 1, false);
      expect(movedText['rect']['x'] as num, greaterThan(text['rect']['x']));
      expect(movedText['rect']['y'] as num, greaterThan(text['rect']['y']));
      expect(movedText['text'], text['text']);
      final pictureView = find.byKey(
        ValueKey("deck-object-1-${picture['id']}"),
      );
      await tester.drag(pictureView, const Offset(-44, 0));
      await tester.pumpAndSettle();
      final movedPicture = shape(
        await backend.inspect(await save(tester, 'Сохранить копию PPTX')),
        1,
        true,
      );
      expect(movedPicture['rect']['x'] as num, lessThan(picture['rect']['x']));
      final handle = find.byKey(const Key('deck-object-resize'));
      expect(handle, findsOneWidget);
      await capture(tester, 'deck-object-030');
      await tester.drag(handle, const Offset(32, 26));
      await tester.pumpAndSettle();
      final resized = await save(tester, 'Сохранить копию PPTX');
      final after = shape(await backend.inspect(resized), 1, true);
      expect(after['rect']['w'] as num, greaterThan(picture['rect']['w']));
      expect(
        await backend.image(resized, 1, after['imageId'] as int),
        workerMediaPng,
      );
      await history(tester, true);
      final undo = await save(tester, 'Сохранить копию PPTX');
      final restored = await backend.inspect(undo);
      expect(shape(restored, 1, true)['rect'], movedPicture['rect']);
      List<int> order(Map report) => [
        for (final object in report['slides'][1]['shapes']) object['id'] as int,
      ];
      final originalOrder = order(restored);
      final id = picture['id'] as int;
      final toFront = originalOrder.last != id;
      final reordered = originalOrder.where((other) => other != id).toList();
      reordered.insert(toFront ? reordered.length : 0, id);
      await tester.tap(find.byKey(const Key('deck-object-order')));
      await tester.pumpAndSettle();
      await press(tester, toFront ? 'На передний план' : 'На задний план');
      await until(tester, () => panel(tester).redo == null, 'object reordered');
      final reorderedBytes = await save(tester, 'Сохранить копию PPTX');
      final reloaded = await backend.inspect(reorderedBytes);
      expect(order(reloaded), reordered);
      final reloadedPicture = shape(reloaded, 1, true);
      expect(reloadedPicture['rect'], movedPicture['rect']);
      expect(
        await backend.image(reorderedBytes, 1, reloadedPicture['imageId'] as int),
        workerMediaPng,
      );
      await history(tester, true);
      final undone = await backend.inspect(
        await save(tester, 'Сохранить копию PPTX'),
      );
      expect(order(undone), originalOrder);
      await history(tester, false);
      final redone = await backend.inspect(
        await save(tester, 'Сохранить копию PPTX'),
      );
      expect(order(redone), reordered);
    },
  );

  testWidgets(
    'PowerPoint edits notes and duplicates a slide with its embedded media',
    (tester) async {
      final backend = NativeDocumentBackend(NativeDocumentKind.deck);
      addTearDown(backend.close);
      final original = await backend.edit(workerMediaDeck, {
        'action': 'edit_notes',
        'slide': 1,
        'text': 'Первая заметка.\nSecond line.',
      });
      await present(
        tester,
        NativeDeckScreen(
          backend: backend,
          launch: EditorLaunch(bytes: original, name: 'Notes.pptx'),
        ),
      );
      await tool(tester, 'Вид', 'Перейти к слайду');
      await tester.enterText(find.byKey(const Key('reader-jump-number')), '2');
      await press(tester, 'Перейти к слайду');
      await tester.pumpAndSettle();
      final tools = tester.state<EditorToolPanelState>(
        find.byType(EditorToolPanel),
      );
      final show = panel(tester).sections.indexWhere((s) => s.label == 'Показ');
      tools.openTool(show, []);
      await tester.pumpAndSettle();
      await press(tester, 'Заметки');
      await tester.pumpAndSettle();
      final input = find.byKey(const Key('deck-text-input'));
      expect(
        tester.widget<TextField>(input).controller!.text,
        'Первая заметка.\nSecond line.',
      );
      await tester.enterText(input, 'Первая заметка.\nНовая строка.');
      await press(tester, 'Применить');
      await until(
        tester,
        () => panel(tester).undo != null,
        'speaker notes edited',
      );

      final saved = await save(tester, 'Сохранить копию PPTX');
      final report = await backend.inspect(saved);
      expect(report['slides'][1]['notes'], 'Первая заметка.\nНовая строка.');
      final picture = (report['slides'][1]['shapes'] as List).firstWhere(
        (s) => s['imageId'] != null,
      );
      expect(
        await backend.image(saved, 1, picture['imageId'] as int),
        workerMediaPng,
      );
      await history(tester, true);
      final undone = await backend.inspect(
        await save(tester, 'Сохранить копию PPTX'),
      );
      expect(undone['slides'][1]['notes'], 'Первая заметка.\nSecond line.');

      final count = (undone['slides'] as List).length;
      final home = panel(tester).sections
          .indexWhere((s) => s.label == 'Главная');
      tools.openTool(home, []);
      await tester.pumpAndSettle();
      await press(tester, 'Дублировать слайд');
      await until(
        tester,
        () => find.text('Слайд 3 из ${count + 1}').evaluate().isNotEmpty,
        'duplicated slide selected',
      );
      final copyBytes = await save(tester, 'Сохранить копию PPTX');
      final copied = (await backend.inspect(copyBytes))['slides'] as List;
      expect(copied, hasLength(count + 1));
      expect(copied[2]['notes'], copied[1]['notes']);
      final copiedImage = (copied[2]['shapes'] as List).firstWhere(
        (shape) => shape['imageId'] != null,
      );
      expect(
        await backend.image(copyBytes, 2, copiedImage['imageId'] as int),
        workerMediaPng,
      );
      await history(tester, true);
      expect(find.text('Слайд 2 из $count'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('A photo is recognized and exports TXT, XLSX and DOCX', (
    tester,
  ) async {
    final image = await drawScanFixture();
    final encoded = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    image.dispose();
    final output = <EditorKind, Uint8List>{};
    String? exportedText;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: CaptureScreen(
          recoveredPhoto: encoded.buffer.asUint8List(
            encoded.offsetInBytes,
            encoded.lengthInBytes,
          ),
          storage: const AndroidApplicationStorage(),
          openFile: (kind, bytes, _) async => output[kind] = bytes,
          saveData: ({required bytes, required name, required mimeType}) async {
            expectSync(name, endsWith('.txt'));
            expectSync(mimeType, 'text/plain');
            exportedText = utf8.decode(bytes);
            return name;
          },
        )),
      ),
    );
    final text = find.byKey(const Key('capture-reviewed-text'));
    await waitForOcr(tester, 'Распознаём фото…', 'Photo');
    expect(text, findsOneWidget, reason: 'Local photo OCR has no editable result');
    final recognized = tester.widget<TextField>(text).controller!.text;
    expect(recognized, contains('OFFLINE TEST'));
    expect(recognized, contains('ПРОВЕРКА ТЕКСТА'));
    await tester.enterText(text, '001234\n=1+2');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final scanScroll = find
        .descendant(
          of: find.byType(CaptureScreen),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.text('Сохранить TXT'),
      180,
      scrollable: scanScroll,
    );
    await press(tester, 'Сохранить TXT');
    await until(tester, () => exportedText != null, 'photo TXT export');
    expect(exportedText, '001234\n=1+2');
    await tester.pumpAndSettle();
    expect(find.text('TXT сохранён'), findsOneWidget);
    for (final (kind, label) in [
      (EditorKind.excel, 'В таблицу'),
      (EditorKind.word, 'В документ'),
    ]) {
      await tester.scrollUntilVisible(
        find.text(label),
        180,
        scrollable: scanScroll,
      );
      await tester.pumpAndSettle();
      expect(find.text(label).hitTestable(), findsOneWidget);
      await press(tester, label);
      await until(tester, () => output.containsKey(kind), 'export $label');
      await tester.pumpAndSettle();
    }
    final grid = NativeDocumentBackend(NativeDocumentKind.grid);
    final word = NativeDocumentBackend(NativeDocumentKind.word);
    addTearDown(grid.close);
    addTearDown(word.close);
    final book = await grid.inspect(output[EditorKind.excel]!);
    final cells = book['sheets'][0]['cells'] as Map;
    expect(cells['A1']['display'], '001234');
    expect(cells['A2']['display'], '=1+2');
    expect(cells['A2']['formula'], false);
    final document = await word.inspect(output[EditorKind.word]!);
    final paragraphs = (document['paragraphs'] as List).join('\n');
    expect(paragraphs, contains('001234\n=1+2'));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('PDF notes can be edited, deleted and restored after saving', (
    tester,
  ) async {
    final backend = NativeDocumentBackend(NativeDocumentKind.pdf);
    addTearDown(backend.close);
    await present(
      tester,
      NativePdfScreen(
        backend: backend,
        launch: EditorLaunch(bytes: await backend.create(), name: 'Notes.pdf'),
      ),
    );
    await tool(tester, 'Комментарии', 'Комментарий');
    const note = 'Заметка для проверки ✓';
    await tester.enterText(find.byKey(const Key('pdf-note-text')), note);
    await tester.pumpAndSettle();
    await press(tester, 'Добавить заметку');
    await until(tester, () => panel(tester).undo != null, 'note added');
    final saved = await save(tester, 'Сохранить PDF');
    final originalNotes = (await backend.inspect(saved))['notes'] as List;
    expect(originalNotes, hasLength(1));
    expect(originalNotes.single['page'], 0);
    expect(originalNotes.single['text'], note);
    await history(tester, true);
    expect(
      (await backend.inspect(await save(tester, 'Сохранить PDF')))['notes'],
      isEmpty,
    );
    await history(tester, false);
    await tool(tester, 'Комментарии', 'Все комментарии');
    expect(find.text(note), findsOneWidget);
    await capture(tester, 'pdf-note-030');
    await tester.tap(find.byTooltip('Действия с заметкой'));
    await tester.pumpAndSettle();
    await press(tester, 'Изменить заметку');
    const edited = 'Исправленная заметка ✓';
    await tester.enterText(find.byKey(const Key('pdf-edit-note-text')), edited);
    await tester.pumpAndSettle();
    await press(tester, 'Применить');
    await until(
      tester,
      () => find.text(edited).evaluate().isNotEmpty,
      'note edited',
    );
    final revised = await backend.inspect(await save(tester, 'Сохранить PDF'));
    expect((revised['notes'] as List).single['text'], edited);

    await tool(tester, 'Комментарии', 'Все комментарии');
    await tester.tap(find.byTooltip('Действия с заметкой'));
    await tester.pumpAndSettle();
    await press(tester, 'Удалить заметку');
    await press(tester, 'Удалить');
    await until(
      tester,
      () => find.text('В этом PDF нет текстовых заметок').evaluate().isNotEmpty,
      'note deleted',
    );
    expect(
      (await backend.inspect(await save(tester, 'Сохранить PDF')))['notes'],
      isEmpty,
    );
    await history(tester, true);
    final restored = await backend.inspect(await save(tester, 'Сохранить PDF'));
    expect((restored['notes'] as List).single['text'], edited);
  });

  testWidgets('PDF page text is rewritten, preserved on export and undoable', (
    tester,
  ) async {
    final backend = NativeDocumentBackend(NativeDocumentKind.pdf);
    addTearDown(backend.close);
    final original = pdfTextFixture();
    const title = 'Original title for this page';
    const keep = 'Keep this line';
    const replacement = 'Новый заголовок';
    final firstPage = await backend.pdfTextBlocks(original, 0);
    expect(firstPage.blocks.map((block) => block.text), [title, keep]);
    // Exercise both copy-only transformations on Android before editing the source.
    final redacted = await backend.edit(original, {
      'action': 'redact_pdf', 'page': 0,
      'rects': [[0.02, 0.04, 0.9, 0.15]],
    });
    expect((await backend.pdfTextBlocks(redacted, 0)).blocks.map((b) => b.text), [keep]);
    final locked = await backend.edit(redacted, {
      'action': 'encrypt_pdf', 'page': 0, 'password': 'Тест 42',
    });
    final protectedRenderer = NativePdfPageRenderer();
    await expectLater(protectedRenderer.open(locked), throwsFormatException);
    final protected = await protectedRenderer.openProtected(locked, 'Тест 42');
    try {
      expect(protected.summary?['encrypted'], isTrue);
      final read = await protectedRenderer.readText(protected.session, 0);
      expect(read.text, contains(keep));
      expect(read.text, isNot(contains(title)));
    } finally {
      await protectedRenderer.close(protected.session);
    }
    expect((await backend.pdfTextBlocks(original, 1)).blocks, isEmpty);
    await expectLater(
      backend.edit(original, {
        'action': 'replace_text_block',
        'page': 0,
        'block': firstPage.blocks.first.id,
        'original': 'Stale text',
        'text': replacement,
      }),
      throwsA(anything),
    );
    await present(
      tester,
      NativePdfScreen(
        backend: backend,
        launch: EditorLaunch(bytes: original, name: 'Page text.pdf'),
      ),
    );
    await tool(tester, 'Изменить', 'Текст PDF');
    await until(tester, () => find.text(title).evaluate().isNotEmpty, 'blocks');
    await press(tester, title);
    final input = find.byKey(const Key('pdf-page-text-input'));
    expect(tester.widget<TextField>(input).controller!.text, title);
    await tester.enterText(input, replacement);
    await tester.pumpAndSettle();
    await press(tester, 'Применить правку текста');
    await until(tester, () => panel(tester).undo != null, 'PDF text edited');
    final saved = await save(tester, 'Сохранить PDF');
    final editedBlocks = (await backend.pdfTextBlocks(saved, 0)).blocks;
    expect(editedBlocks.map((block) => block.text), [replacement, keep]);
    expect((await backend.inspect(saved))['pageCount'], 2);
    await history(tester, true);
    final undo = await save(tester, 'Сохранить PDF');
    expect((await backend.pdfTextBlocks(undo, 0)).blocks, firstPage.blocks);
    await history(tester, false);
    await tool(tester, 'Изменить', 'Текст PDF');
    await until(
      tester,
      () => find.text(replacement).evaluate().isNotEmpty,
      'updated blocks',
    );
    await capture(tester, 'pdf-page-text-031');
  });

  testWidgets('PDF page labels survive export and undo without changing the cover', (tester) async {
    final backend = NativeDocumentBackend(NativeDocumentKind.pdf);
    addTearDown(backend.close);
    await present(tester, NativePdfScreen(
      backend: backend,
      launch: EditorLaunch(bytes: pdfTextFixture(), name: 'Labels.pdf'),
    ));
    Future<void> type(String key, String value) async {
      final field = find.byKey(Key(key));
      await tester.ensureVisible(field);
      await tester.enterText(field, value);
      await tester.pumpAndSettle();
    }
    await tool(tester, 'Страницы', 'Нумерация страниц');
    await type('pdf-range-first', '2');
    await type('pdf-label-start', '1');
    await press(tester, 'Сверху');
    await tester.pumpAndSettle();
    await press(tester, 'Справа');
    await tester.pumpAndSettle();
    await press(tester, 'Добавить номера');
    await until(tester, () => panel(tester).undo != null, 'numbering');
    final numbered = await save(tester, 'Сохранить PDF');
    expect((await backend.pdfTextBlocks(numbered, 1)).blocks.single.text, '1');
    await tool(tester, 'Страницы', 'Водяной знак');
    await type('pdf-range-first', '2');
    await type('pdf-watermark-text', 'КОПИЯ 42');
    await press(tester, 'По диагонали');
    await tester.pumpAndSettle();
    await press(tester, 'Добавить водяной знак');
    await until(tester, () => panel(tester).undo != null, 'watermark');
    final marked = await save(tester, 'Сохранить PDF');
    expect((await backend.pdfTextBlocks(marked, 0)).blocks.map((b) => b.text),
        ['Original title for this page', 'Keep this line']);
    expect((await backend.pdfTextBlocks(marked, 1)).blocks.map((b) => b.text),
        containsAll(['1', 'КОПИЯ 42']));
    await capture(tester, 'pdf-page-labels');
    await history(tester, true);
    final reverted = await save(tester, 'Сохранить PDF');
    expect((await backend.pdfTextBlocks(reverted, 1)).blocks.single.text, '1');
    await history(tester, true);
    final original = await save(tester, 'Сохранить PDF');
    expect((await backend.pdfTextBlocks(original, 1)).blocks, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('PDF touch inserts searchable text on a zoomed rotated page', (
    tester,
  ) async {
    final backend = NativeDocumentBackend(NativeDocumentKind.pdf);
    addTearDown(backend.close);
    final original = await backend.edit(pdfTextFixture(), {
      'action': 'rotate_cw',
      'page': 0,
    });
    await present(
      tester,
      NativePdfScreen(
        backend: backend,
        launch: EditorLaunch(bytes: original, name: 'Insert text.pdf'),
      ),
    );
    await readingMode(tester, 'Чтение', 'По одной, горизонтально');
    await tool(tester, 'Изменить', 'Вставить текст');
    const text = 'Текст в выбранном месте';
    final input = find.byKey(const Key('pdf-insert-text-input'));
    final canvas = find.byKey(const Key('pdf-page-canvas'));
    await tester.enterText(input, text);
    await tester.pumpAndSettle();
    await press(tester, 'Выбрать место');
    await tester.pumpAndSettle();
    expect(
      find.text('Коснитесь страницы, чтобы вставить текст'),
      findsOneWidget,
    );
    final initial = tester.getRect(canvas);
    await tester.tapAt(Offset(initial.right - .5, initial.center.dy));
    await until(
      tester,
      () => input.evaluate().isNotEmpty,
      'placement rejected',
    );
    expect(tester.widget<TextField>(input).controller!.text, text);
    expect(panel(tester).undo, isNull);

    await press(tester, 'Выбрать место');
    await tester.pumpAndSettle();
    final center = tester.getCenter(canvas);
    final viewport = tester.state<PdfViewportState>(find.byType(PdfViewport));
    final initialScale = viewport.transform.value.getMaxScaleOnAxis();
    final a = await tester.createGesture(pointer: 1);
    final b = await tester.createGesture(pointer: 2);
    await a.down(center - const Offset(24, 0));
    await b.down(center + const Offset(24, 0));
    await tester.pump();
    for (var step = 1; step <= 4; step++) {
      final distance = 24.0 + step * 8;
      await a.moveTo(center - Offset(distance, 0));
      await b.moveTo(center + Offset(distance, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await a.up();
    await b.up();
    await tester.pumpAndSettle();
    final zoom = viewport.transform.value.getMaxScaleOnAxis();
    expect(zoom, greaterThan(initialScale));
    expect(panel(tester).undo, isNull);

    final page = tester.getRect(canvas);
    await tester.tapAt(
      page.topLeft + Offset(page.width * .4, page.height * .55),
    );
    await until(tester, () => panel(tester).undo != null, 'text inserted');
    final saved = await save(tester, 'Сохранить PDF');
    final blocks = (await backend.pdfTextBlocks(saved, 0)).blocks;
    expect(
      blocks.map((block) => block.text),
      containsAll([text, 'Original title for this page', 'Keep this line']),
    );
    expect((await backend.inspect(saved))['pages'][0]['rotation'], 90);
    expect(viewport.transform.value.getMaxScaleOnAxis(), closeTo(zoom, .001));
    await capture(tester, 'pdf-insert-text-032');
    await history(tester, true);
    final undo = await save(tester, 'Сохранить PDF');
    expect(
      (await backend.pdfTextBlocks(undo, 0)).blocks.map((block) => block.text),
      isNot(contains(text)),
    );
    await history(tester, false);
    final redo = await save(tester, 'Сохранить PDF');
    expect(
      (await backend.pdfTextBlocks(redo, 0)).blocks.map((block) => block.text),
      contains(text),
    );
  });

  testWidgets('PDF search highlights matches and follows both reading modes', (
    tester,
  ) async {
    final backend = NativeDocumentBackend(NativeDocumentKind.pdf);
    addTearDown(backend.close);
    final rotated = await backend.edit(pdfTextFixture(secondPageHeight: 1800), {
      'action': 'rotate_cw',
      'page': 0,
    });
    final original = await backend.edit(rotated, {
      'action': 'insert_text',
      'page': 1,
      'text': 'This is on page two',
      'x': .15,
      'y': .82,
      'size': 18,
    });
    await present(
      tester,
      NativePdfScreen(
        backend: backend,
        launch: EditorLaunch(bytes: original, name: 'Search.pdf'),
      ),
    );
    await readingMode(tester, 'Чтение', 'По одной, горизонтально');
    await tool(tester, 'Чтение', 'Поиск');
    await tester.enterText(find.byKey(const Key('pdf-find-input')), 'THIS');
    await tester.pumpAndSettle();
    await press(tester, 'Найти в PDF');
    final highlight = find.byKey(const Key('pdf-search-highlight'));
    await until(
      tester,
      () => highlight.evaluate().isNotEmpty,
      'first PDF match',
    );
    expect(find.text('Результат 1 из 3'), findsOneWidget);
    expect(
      tester.widget<PdfViewport>(find.byType(PdfViewport)).highlight,
      isNotNull,
    );

    await tester.tap(find.byTooltip('Предыдущее совпадение'));
    await until(tester, () => highlight.evaluate().isNotEmpty, 'wrapped match');
    expect(find.text('Результат 3 из 3'), findsOneWidget);
    expect(find.text('Страница 2 из 2'), findsOneWidget);
    final view = tester.state<PdfViewportState>(find.byType(PdfViewport));
    expect(view.transform.value.getTranslation().y, lessThan(0));

    await readingMode(tester, 'Чтение', 'Непрерывно вниз');
    await collapse(tester);
    await until(tester, () => highlight.evaluate().isNotEmpty, 'strip match');
    expect(
      tester.widget<ContinuousPages>(find.byType(ContinuousPages)).page,
      1,
    );
    await tester.tap(find.byTooltip('Следующее совпадение'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<ContinuousPages>(find.byType(ContinuousPages)).page,
      0,
    );
    expect(find.text('Результат 1 из 3'), findsOneWidget);
    await capture(tester, 'pdf-find-036');
    await tester.tap(find.byTooltip('Закрыть поиск'));
    await tester.pumpAndSettle();
    expect(highlight, findsNothing);
    expect(panel(tester).undo, isNull);
  });

  testWidgets(
    'Rust image OCR rejects unsafe images and recognizes a blank page',
    (tester) async {
      final ocr = bundledPdfImageOcr(const AndroidApplicationStorage());
      // Valid IHDR checksum: reject its width before allocating the raster.
      final huge = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgABhqAAAAABCAQAAAD3d95eAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      );
      for (final png in [
        Uint8List(24),
        huge,
        Uint8List(24 * 1024 * 1024 + 1),
      ]) {
        await expectLater(ocr.recognize(png), throwsFormatException);
      }
      final backend = NativeDocumentBackend(NativeDocumentKind.pdf);
      addTearDown(backend.close);
      final renderer = NativePdfPageRenderer(recognizeImage: ocr.recognize);
      final session = await renderer.open(await backend.create());
      try {
        final empty = await renderer.recognize(session, 0);
        expect(empty.text, isEmpty);
        expect(empty.words, isEmpty);
      } finally {
        await renderer.close(session);
      }
    },
  );

  testWidgets(
    'Rust-only page OCR copies and saves searchable text over the same image',
    (tester) async {
      final backend = NativeDocumentBackend(NativeDocumentKind.pdf);
      addTearDown(backend.close);
      final bytes = await scanFixture();
      // No Android PDF fallback: both viewing and OCR must use real Rust rasters.
      final renderer = NativePdfPageRenderer(
        recognizeImage: bundledPdfImageOcr(const AndroidApplicationStorage())
            .recognize,
      );
      expect((await backend.pdfTextBlocks(bytes, 0)).blocks, isEmpty);
      await present(
        tester,
        NativePdfScreen(
          backend: backend,
          launch: EditorLaunch(bytes: bytes, name: 'Scan.pdf'),
          renderer: renderer,
        ),
      );
      await readingMode(tester, 'Чтение', 'По одной, горизонтально');
      final raster = find.descendant(
        of: find.byKey(const Key('pdf-page-canvas')),
        // The high-resolution detail is a second Image; compare the stable
        // full-page preview before/after adding the invisible OCR text layer.
        matching: find.byWidgetPredicate((widget) => widget is Image &&
            widget.key != const Key('pdf-page-detail')),
      );
      await until(
        tester,
        () => raster.evaluate().isNotEmpty,
        'original raster',
      );
      final originalImage =
          (tester.widget<Image>(raster).image as MemoryImage).bytes;
      await tool(tester, 'Экспорт', 'Скан и OCR');
      await press(tester, 'Распознать страницу');
      await waitForOcr(tester, 'Распознаём текст…', 'PDF');
      expect(find.text('Не удалось распознать страницу'), findsNothing,
          reason: 'PDF OCR failed');
      expect(find.text('На странице не распознан текст'), findsNothing,
          reason: 'PDF OCR returned no text');
      final output = find.byKey(const Key('pdf-ocr-result'));
      expect(output, findsOneWidget);
      final text = tester.widget<SelectableText>(output).data!;
      expect(text, contains('ПРОВЕРКА ТЕКСТА'));
      expect(text, contains('OFFLINE TEST'));
      expect(renderer.nativeRenders, greaterThanOrEqualTo(2));
      expect(panel(tester).undo, isNull);
      await capture(tester, 'pdf-ocr-033');
      await press(tester, 'Скопировать распознанный текст');
      expect((await Clipboard.getData(Clipboard.kTextPlain))?.text, text);
      await press(tester, 'Добавить текстовый слой');
      await until(
        tester,
        () => panel(tester).undo != null,
        'OCR layer applied',
      );
      await until(
        tester,
        () => raster.evaluate().isNotEmpty,
        'raster with OCR',
      );
      final after = (tester.widget<Image>(raster).image as MemoryImage).bytes;
      expect(after, originalImage);
      await collapse(tester);
      await tester.tap(find.byKey(const Key('tool-section-caption')));
      await tester.pumpAndSettle();
      await press(tester, 'Экспорт');
      await tester.pumpAndSettle();
      await press(tester, 'Извлечь текст');
      await tester.pumpAndSettle();
      await press(tester, 'Получить текст');
      final plainText = find.byKey(const Key('pdf-plain-text'));
      await until(tester, () => plainText.evaluate().isNotEmpty, 'PDF text export');
      expect(tester.widget<SelectableText>(plainText).data, contains('OFFLINE TEST'));
      await press(tester, 'Закрыть');
      await tester.pumpAndSettle();
      final saved = await save(tester, 'Сохранить PDF');
      expect(saved, isNot(equals(bytes)));
      expect((await backend.pdfTextBlocks(saved, 0)).blocks, isEmpty);
      for (final query in ['проверка текста', 'offline test']) {
        final found = await backend.pdfFind(saved, query, 0, 512);
        expect(found.hits.single.page, 0);
        expect(found.incomplete, isFalse);
      }

      await expectLater(
        backend.edit(saved, {
          'action': 'add_ocr_layer',
          'page': 0,
          'words': [
            {
              'text': 'Duplicate',
              'rect': [.1, .1, .2, .2],
            },
          ],
        }),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'This PDF page already contains searchable text',
          ),
        ),
      );
      await history(tester, true);
      expect(await save(tester, 'Сохранить PDF'), bytes);
      await history(tester, false);
      expect(await save(tester, 'Сохранить PDF'), saved);
    },
  );

  testWidgets(
    'PDF rotation, reorder, undo and page-range export preserve page geometry',
    (tester) async {
      final backend = NativeDocumentBackend(NativeDocumentKind.pdf);
      addTearDown(backend.close);
      var original = await backend.create();
      original = await backend.edit(original, {
        'action': 'insert_blank',
        'page': 0,
      });
      original = await backend.edit(original, {
        'action': 'insert_blank',
        'page': 1,
      });
      await present(
        tester,
        NativePdfScreen(
          backend: backend,
          launch: EditorLaunch(bytes: original, name: 'Pages.pdf'),
        ),
      );
      await tool(tester, 'Страницы', 'Повернуть');
      await press(tester, 'Повернуть вправо');
      await until(
        tester,
        () => panel(tester).undo != null,
        'native page rotation',
      );
      var viewport = tester.widget<PdfViewport>(find.byType(PdfViewport));
      expect(viewport.pageWidth, greaterThan(viewport.pageHeight));
      await tool(tester, 'Страницы', 'Порядок страниц',
          child: 'Переместить страницу или диапазон');
      await tester.enterText(find.byKey(const Key('pdf-target-page')), '3');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await press(tester, 'Переместить страницы');
      await until(tester, () => panel(tester).undo != null, 'native page move');
      final moved = await save(tester, 'Сохранить PDF');
      final pages = (await backend.inspect(moved))['pages'] as List;
      expect(pages[2]['rotation'], 90);
      expect(pages[0]['rotation'], 0);
      await history(tester, true);
      final undone =
          (await backend.inspect(await save(tester, 'Сохранить PDF')))['pages']
              as List;
      expect(undone[0]['rotation'], 90);
      viewport = tester.widget<PdfViewport>(find.byType(PdfViewport));
      expect(viewport.pageWidth, greaterThan(viewport.pageHeight));
      await history(tester, false);
      await capture(tester, 'pdf-page-order-022');
      await tool(tester, 'Страницы', 'Повернуть', child: 'Повернуть диапазон');
      await tester.enterText(find.byKey(const Key('pdf-range-first')), '1');
      await tester.enterText(find.byKey(const Key('pdf-range-last')), '2');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Повернуть влево'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Повернуть влево').hitTestable());
      await tester.pumpAndSettle();
      final rotated =
          (await backend.inspect(await save(tester, 'Сохранить PDF')))['pages']
              as List;
      expect(rotated.map((page) => page['rotation']), [270, 270, 90]);
      await history(tester, true);
      final restored =
          (await backend.inspect(await save(tester, 'Сохранить PDF')))['pages']
              as List;
      expect(restored.map((page) => page['rotation']), [0, 0, 90]);

      await tool(tester, 'Страницы', 'Сохранить диапазон страниц');
      await tester.enterText(find.byKey(const Key('pdf-range-first')), '2');
      await tester.enterText(find.byKey(const Key('pdf-range-last')), '3');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      final extracted = await save(
        tester,
        'Сохранить отдельный PDF',
        fromFileMenu: false,
      );
      final extractedPages = (await backend.inspect(extracted))['pages'] as List;
      expect(extractedPages.map((page) => page['rotation']), [0, 90]);
      final unchanged = await backend.inspect(
        await save(tester, 'Сохранить PDF'),
      );
      expect((unchanged['pages'] as List).map((page) => page['rotation']), [
        0,
        0,
        90,
      ]);
      await tool(tester, 'Страницы', 'Порядок страниц', child: 'Обратный порядок страниц');
      await press(tester, 'Изменить порядок на обратный');
      await until(tester, () => panel(tester).undo != null, 'reverse pages');
      final reversed = await backend.inspect(await save(tester, 'Сохранить PDF'));
      expect((reversed['pages'] as List).map((p) => p['rotation']), [90, 0, 0]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('PDF merge saves both files in order and leaves the editor open', (
    tester,
  ) async {
    final backend = NativeDocumentBackend(NativeDocumentKind.pdf);
    addTearDown(backend.close);
    final first = await backend.create();
    final second = await backend.edit(first, {'action': 'rotate_cw', 'page': 0});
    final temporary = await Directory.systemTemp.createTemp('aoc-pdf-merge-');
    addTearDown(() => temporary.delete(recursive: true));
    final file = await File('${temporary.path}/Second.pdf').writeAsBytes(second);
    await present(
      tester,
      NativePdfScreen(
        backend: backend,
        launch: EditorLaunch(bytes: first, name: 'First.pdf'),
      ),
    );
    Uint8List? output;
    captureExports((data) { output = data; }, pick: file.path);
    addTearDown(() => captureExports(null));
    final panelState = tester.state<EditorToolPanelState>(
      find.byType(EditorToolPanel),
    );
    final pagesIndex = panel(tester).sections.indexWhere(
      (section) => section.label == 'Страницы',
    );
    panelState.openTool(pagesIndex, []);
    await tester.pumpAndSettle();
    await press(tester, 'Объединить PDF');
    await until(tester, () => output != null, 'merged PDF export');
    await tester.pumpAndSettle();
    final combined = await backend.inspect(output!);
    expect((combined['pages'] as List).map((p) => p['rotation']), [0, 90]);
    expect((combined['bookmarks'] as List).map((mark) => mark['title']), [
      'First',
      'Second',
    ]);
    expect(panel(tester).undo, isNull);
    expect(await save(tester, 'Сохранить PDF'), first);
    expect(await file.readAsBytes(), second);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'Android PDF swipes on both axes, scrolls a lazy strip, and remembers its mode',
    (tester) async {
      final backend = NativeDocumentBackend(NativeDocumentKind.pdf);
      addTearDown(backend.close);
      var bytes = await backend.create();
      for (var i = 0; i < 4; i++) {
        bytes = await backend.edit(bytes, {
          'action': 'insert_blank',
          'page': i,
        });
      }
      Widget pdf() => NativePdfScreen(
        backend: backend,
        launch: EditorLaunch(bytes: bytes, name: 'Reading.pdf'),
      );
      await present(tester, pdf());
      await readingMode(tester, 'Чтение', 'По одной, горизонтально');
      final canvas = find.byKey(const Key('pdf-viewport'));
      await tester.drag(canvas, const Offset(-170, 0));
      await tester.pumpAndSettle();
      expect(find.text('Страница 2 из 5'), findsOneWidget);

      await readingMode(tester, 'Чтение', 'По одной, вертикально');
      await tool(tester, 'Чтение', 'Масштаб');
      await press(tester, 'Вся страница');
      await collapse(tester);
      await tester.drag(canvas, const Offset(0, -190));
      await tester.pumpAndSettle();
      expect(find.text('Страница 3 из 5'), findsOneWidget);

      await readingMode(tester, 'Чтение', 'Непрерывно вниз');
      final strip = find.byKey(const Key('continuous-pages'));
      expect(find.text('Страница 3 из 5'), findsOneWidget);
      expect(
        find.byType(PdfPageImage).evaluate().length,
        greaterThanOrEqualTo(2),
      );
      await capture(tester, 'pdf-continuous-026');
      for (var i = 0; i < 2; i++) {
        await tester.drag(strip, const Offset(0, -320));
        await tester.pumpAndSettle();
      }
      expect(find.text('Страница 3 из 5'), findsNothing);
      await present(tester, pdf());
      await until(tester, () => strip.evaluate().isNotEmpty, 'saved PDF mode');
      expect(find.text('Страница 1 из 5'), findsOneWidget);
      await readingMode(tester, 'Чтение', 'По одной, горизонтально');
      await tool(tester, 'Чтение', 'Перейти к странице');
      await press(tester, 'Перейти в начало');
      await tester.pumpAndSettle();
      expect(find.text('Страница 1 из 5'), findsOneWidget);
      await tool(tester, 'Чтение', 'Перейти к странице');
      await press(tester, 'Перейти в конец');
      await tester.pumpAndSettle();
      expect(find.text('Страница 5 из 5'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Android PPTX canvas swipes slides horizontally, vertically and in a continuous strip',
    (tester) async {
      final backend = NativeDocumentBackend(NativeDocumentKind.deck);
      addTearDown(backend.close);
      var bytes = await backend.create();
      for (var i = 2; i <= 5; i++) {
        bytes = await backend.edit(bytes, {
          'action': 'add_slide',
          'text': 'Slide $i',
        });
      }
      await present(
        tester,
        NativeDeckScreen(
          backend: backend,
          launch: EditorLaunch(bytes: bytes, name: 'Reading.pptx'),
        ),
      );
      await readingMode(tester, 'Вид', 'По одной, горизонтально');
      final canvas = find.byKey(const Key('deck-viewport'));
      await tester.drag(canvas, const Offset(-170, 0));
      await tester.pumpAndSettle();
      expect(find.text('Слайд 2 из 5'), findsOneWidget);
      await readingMode(tester, 'Вид', 'По одной, вертикально');
      await tester.drag(canvas, const Offset(0, -170));
      await tester.pumpAndSettle();
      expect(find.text('Слайд 3 из 5'), findsOneWidget);
      await tool(tester, 'Вид', 'Режим чтения');
      await capture(tester, 'deck-reader-modes-026');
      await press(tester, 'Непрерывно вниз');
      await collapse(tester);
      final strip = find.byKey(const Key('continuous-pages'));
      expect(find.text('Слайд 3 из 5'), findsOneWidget);
      expect(
        find
            .descendant(of: strip, matching: find.byType(AspectRatio))
            .evaluate()
            .length,
        greaterThanOrEqualTo(2),
      );
      await tester.drag(strip, const Offset(0, -290));
      await tester.pumpAndSettle();
      expect(find.text('Слайд 3 из 5'), findsNothing);
      await capture(tester, 'deck-continuous-026');
      await readingMode(tester, 'Вид', 'По одной, горизонтально');
      expect(tester.takeException(), isNull);
      await tool(tester, 'Вид', 'Перейти к слайду');
      await press(tester, 'Перейти в начало');
      await tester.pumpAndSettle();
      expect(find.text('Слайд 1 из 5'), findsOneWidget);
      await tool(tester, 'Вид', 'Прокрутка по слайдам');
      final pageSlider = find.byKey(const Key('reader-jump-slider'));
      await tester.ensureVisible(pageSlider);
      await tester.tap(pageSlider);
      await tester.pumpAndSettle();
      expect(find.text('Слайд 3 из 5'), findsOneWidget);
      await tool(tester, 'Вид', 'Поиск по слайдам');
      await tester.enterText(find.byKey(const Key('deck-search')), 'SLIDE 4');
      await tester.pumpAndSettle();
      final result = find.byKey(const ValueKey(('slide-match', 3)));
      await tester.ensureVisible(result);
      await tester.tap(result);
      await tester.pumpAndSettle();
      expect(find.text('Слайд 4 из 5'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
