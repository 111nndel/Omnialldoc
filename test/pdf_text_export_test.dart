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
}
