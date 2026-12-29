import 'dart:convert';

import 'package:artofficecraft_mobile/native/pdf_page_renderer.dart';
import 'package:artofficecraft_mobile/native/pdf_text_export_dialog.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('PDF export reads text first and OCRs only a scanned page', (
    tester,
  ) async {
    final extractCalls = <int>[];
    final ocrCalls = <int>[];
    ({String text, String name, String mimeType})? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PdfTextExportDialog(
            page: 1,
            pageCount: 3,
            filename: 'Report.PDF',
            readPage: (page) async {
              extractCalls.add(page);
              return (
                text: switch (page) {
                  0 => 'Слой PDF\nEnglish',
                  2 => 'Конец',
                  _ => '',
                },
                truncated: false,
              );
            },
            recognizePage: (page) async {
              ocrCalls.add(page);
              return (text: 'Текст со скана', words: const <PdfOcrWord>[]);
            },
            saveData:
                ({required bytes, required name, required mimeType}) async {
                  saved = (
                    text: utf8.decode(bytes),
                    name: name,
                    mimeType: mimeType,
                  );
                  return name;
                },
          ),
        ),
      ),
    );
    await tester.tap(find.text('Весь PDF'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Получить текст'));
    await tester.pumpAndSettle();
    expect(extractCalls, [0, 1, 2]);
    expect(ocrCalls, [1]);
    await tester.tap(find.text('Сохранить TXT'));
    await tester.pumpAndSettle();
    expect(find.text('TXT сохранён'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    await tester.pump(const Duration(seconds: 4));
    expect(find.text('TXT сохранён'), findsNothing);
    expect(saved, (
      text: 'Слой PDF\nEnglish\n\nТекст со скана\n\nКонец',
      name: 'Report.txt',
      mimeType: 'text/plain',
    ));
  });

  for (final djvu in [true, false]) {
    testWidgets('Page list keeps order and reuses OCR (djvu=$djvu)', (
      tester,
    ) async {
      final reads = <int>[], ocr = <int>[];
      String? output, filename;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PdfTextExportDialog(
              djvu: djvu,
              page: 2,
              pageCount: 6,
              filename: djvu ? 'Book.DJV' : 'Book.pdf',
              readPage: (page) async {
                reads.add(page);
                if (page == 5) throw const FormatException('Damaged page');
                return (text: page == 2 ? '' : 'P$page', truncated: false);
              },
              recognizePage: (page) async {
                ocr.add(page);
                return (text: 'scan$page', words: const <PdfOcrWord>[]);
              },
              saveData:
                  ({required bytes, required name, required mimeType}) async {
                    output = utf8.decode(bytes);
                    filename = name;
                    return name;
                  },
            ),
          ),
        ),
      );
      Future<void> tap(String label) async {
        await tester.ensureVisible(find.text(label));
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await tap('Получить текст');
      await tap('Страницы по списку');
      final field = find.byKey(const Key('pdf-export-list'));
      await tester.enterText(field, '4, 4');
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Получить текст'),
            )
            .onPressed,
        isNull,
      );
      await tester.enterText(field, '1, 5–3');
      await tester.pumpAndSettle();
      await tap('Получить текст');
      await tap('Сохранить TXT');
      expect(output, 'P0\n\nP4\n\nP3\n\nscan2');
      expect(filename, 'Book-pages.txt');
      expect(ocr, [2]);
      expect(reads, [2, 0, 4, 3]);
      await tester.enterText(field, '3, 6');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('pdf-plain-text')), findsNothing);
      await tap('Получить текст');
      expect(
        find.text('Не удалось извлечь текст со страницы 6.'),
        findsOneWidget,
      );
      expect(ocr, [2]);
      expect(reads, [2, 0, 4, 3, 5]);
    });
  }
}
