import 'dart:convert';
import 'dart:typed_data';

import 'package:artofficecraft_mobile/native/imported_filename.dart';
import 'package:artofficecraft_mobile/native/native_pdf_screen.dart';
import 'package:artofficecraft_mobile/native/office_import.dart';
import 'package:artofficecraft_mobile/native/pdf_page_renderer.dart';
import 'package:artofficecraft_mobile/native/pdf_text_export_dialog.dart';
import 'package:artofficecraft_mobile/platform/incoming_documents.dart';
import 'package:artofficecraft_mobile/ui/editor_tools.dart';
import 'package:artofficecraft_mobile/workspace/editor_kind.dart';
import 'package:artofficecraft_mobile/workspace/editor_launch.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'document_picker_test.dart' show RecordingDocumentFiles;
import 'pdf_session_lifetime_test.dart' show MemoryPdfRenderer;

class _Book extends MemoryPdfRenderer
    implements PdfInspectingPageRenderer, PdfReadingPageRenderer {
  @override
  Future<({int session, Map<String, dynamic>? summary})> openInspected(
    Uint8List pdf,
  ) async => (
    session: ++opened,
    summary: {
      'canCopy': true,
      'title': 'Пример',
      'author': 'Автор книги',
      'pages': [
        for (var i = 0; i < 3; i++) {'width': 600, 'height': 850, 'dpi': 300},
      ],
      'bookmarks': [
        {'title': 'End', 'page': 2, 'depth': 0},
      ],
    },
  );

  @override
  Future<PdfReadingText> readText(int session, int page) async =>
      (text: page == 2 ? 'КНИГА' : '', truncated: false);
}

void main() {
  test(
    'Legacy names, MIME-only shares and DjVu aliases agree with the picker',
    () {
      for (final (kind, ext, mime) in [
        (EditorKind.word, 'doc', 'application/msword'),
        (EditorKind.word, 'odt', 'application/vnd.oasis.opendocument.text'),
        (EditorKind.word, 'txt', 'text/plain'),
        (EditorKind.word, 'md', 'text/markdown'),
        (EditorKind.slides, 'ppt', 'application/vnd.ms-powerpoint'),
        (EditorKind.excel, 'xls', 'application/vnd.ms-excel'),
        (
          EditorKind.excel,
          'xlsb',
          'application/vnd.ms-excel.sheet.binary.macroEnabled.12',
        ),
        (
          EditorKind.excel,
          'ods',
          'application/vnd.oasis.opendocument.spreadsheet',
        ),
        (EditorKind.excel, 'csv', 'text/csv'),
        (EditorKind.djvu, 'djvu', 'image/x-djvu'),
      ]) {
        final name = 'Отчёт.1.${ext.toUpperCase()}';
        expect(pickedFilename(name, kind), name);
        expect(
          AndroidIncomingDocuments.identify(name, 'application/octet-stream'),
          (kind, name),
        );
        expect(
          AndroidIncomingDocuments.identify('Report', '$mime; charset=UTF-8'),
          (kind, 'Report.$ext'),
        );
        expect(kind.openMimeTypes, contains(mime.toLowerCase()));
      }
      expect(
        AndroidIncomingDocuments.identify('book.scjson', 'application/json'),
        (EditorKind.excel, 'book.scjson'),
      );
      expect(AndroidIncomingDocuments.identify('a.DJV', 'image/vnd.djvu'), (
        EditorKind.djvu,
        'a.DJV',
      ));
      expect(
        () => AndroidIncomingDocuments.identify('a.PPT', 'image/vnd.djvu'),
        throwsFormatException,
      );
      expect(pdfTextFilename('Книга.DjV', page: 2), 'Книга-page-3.txt');
      expect(editableKinds, isNot(contains(EditorKind.djvu)));
    },
  );

  test(
    'Shared JSON uses the root document type and rejects unrelated objects',
    () async {
      Future<EditorKind> route(String json) =>
          AndroidIncomingDocuments.identifyJson(utf8.encode(json));
      expect(await route('{"body":[]}'), EditorKind.word);
      expect(await route('{"sheets":[]}'), EditorKind.excel);
      await expectLater(route('{"note":"sheets"}'), throwsFormatException);
      await expectLater(
        route('{"body":[], "sheets":[]}'),
        throwsFormatException,
      );
    },
  );

  test('Existing packages keep the same bytes and name, unknown input fails closed', () async {
    final bytes = Uint8List.fromList([80, 75, 3, 4]);
    final result = await prepareOfficeCopy(EditorKind.excel, bytes, 'A.XLSX');
    expect(result.bytes, same(bytes));
    expect(result.name, 'A.XLSX');
    expect(result.converted, isFalse);
    await expectLater(
      prepareOfficeCopy(EditorKind.excel, bytes, 'A.exe'),
      throwsFormatException,
    );
  });

  testWidgets(
    'DjVu uses the shared viewer without PDF editing or draft controls',
    (tester) async {
      final renderer = _Book();
      final files = RecordingDocumentFiles();
      final source = Uint8List.fromList([1, 2, 3]);
      String? remembered;
      await tester.pumpWidget(
        MaterialApp(
          home: NativePdfScreen(
            djvu: true,
            files: files,
            renderer: renderer,
            launch: EditorLaunch(bytes: source, name: 'Книга.djvu'),
            onRemember: (data, name) async {
              expect(data, source);
              remembered = name;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(remembered, 'Книга.djvu');
      expect(renderer.opened, 1);
      expect(find.text('Страница 1 из 3'), findsOneWidget);
      final menu = tester.widget<EditorFileMenu>(find.byType(EditorFileMenu));
      expect(menu.copyLabel, 'Сохранить копию');
      await tester.tap(find.byTooltip('Меню файла'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Сохранить копию'));
      await tester.pumpAndSettle();
      expect(files.kind, EditorKind.djvu);
      expect(files.name, 'Книга.djvu');
      expect(files.bytes, source);
      await tester.tap(find.byTooltip('Меню файла'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Сведения о файле'));
      await tester.pumpAndSettle();
      expect(find.text('Автор книги'), findsOneWidget);
      expect(find.text('600 × 850 пикс.'), findsOneWidget);
      expect(find.text('300 dpi'), findsOneWidget);
      expect(find.text('Текст для поиска на странице'), findsOneWidget);
      expect(find.text('Нет'), findsOneWidget);
      expect(find.text('Шифрование'), findsNothing);
      expect(renderer.opened, 1);
      await tester.tap(find.text('Закрыть'));
      await tester.pumpAndSettle();
      final panel = tester.widget<EditorToolPanel>(
        find.byType(EditorToolPanel),
      );
      expect(panel.readOnly, isTrue);
      expect(panel.sections.map((s) => s.label), ['Чтение', 'Экспорт']);
      expect(panel.sections.last.tools.map((tool) => tool.label), [
        'Извлечь текст',
        'Скан и OCR',
        'Конвертация',
      ]);
      expect(
        panel.sections.expand((s) => s.tools).where((tool) => tool.pending),
        isEmpty,
      );
      await tester.tap(find.byKey(const Key('tool-section-caption')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Экспорт').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Извлечь текст'));
      await tester.pumpAndSettle();
      expect(find.text('Извлечь текст из DjVu'), findsOneWidget);
      await tester.tap(find.text('Закрыть'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Свернуть инструменты'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Скрыть панели'));
      await tester.pumpAndSettle();
      expect(find.byType(AppBar), findsNothing);
      expect(find.byType(EditorToolPanel), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(EditorToolPanel), findsOneWidget);
      expect(renderer.opened, 1);
      await tester.tap(find.byKey(const Key('tool-section-caption')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Чтение').last);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Поиск').last);
      await tester.tap(find.text('Поиск').last);
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('pdf-find-input')), 'книга');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Найти страницы в DjVu'));
      await tester.pumpAndSettle();
      expect(find.text('Страница 3 из 3'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(renderer.closed, [1]);
      expect(tester.takeException(), isNull);
    },
  );
}
