import 'dart:typed_data';

import 'package:artofficecraft_mobile/native/document_backend.dart';
import 'package:artofficecraft_mobile/native/office_pdf_export.dart';
import 'package:artofficecraft_mobile/platform/document_files.dart';
import 'package:artofficecraft_mobile/workspace/editor_kind.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Print implements PdfExportDocuments, DocumentFiles {
  final input = Uint8List.fromList([1, 2]);
  final output = Uint8List.fromList([3, 4]);
  Map<String, dynamic>? request;
  String? saved;
  String? toast;
  @override
  Future<Uint8List> exportPdf(
    Uint8List bytes,
    Map<String, dynamic> options,
  ) async {
    expect(bytes, same(input));
    request = options;
    return output;
  }

  @override
  Future<String?> open(EditorKind kind) => throw StateError('Unexpected open');
  @override
  Future<String?> save({
    required EditorKind kind,
    required Uint8List bytes,
    required String name,
  }) async {
    expect(bytes, same(output));
    expect(kind, EditorKind.pdf);
    saved = name;
    return name;
  }
}

void main() {
  for (final (kind, choice, option) in [
    (NativeDocumentKind.word, 'Включить комментарии', {'comments': true}),
    (
      NativeDocumentKind.grid,
      'Все видимые листы',
      {'all': true, 'sheet': 2, 'fit': false, 'name': 'Отчёт.2.xlsx'},
    ),
    (
      NativeDocumentKind.deck,
      'Четыре слайда на странице',
      {'layout': 'handouts'},
    ),
    (NativeDocumentKind.deck, 'Слайды с заметками', {'layout': 'notes'}),
    (NativeDocumentKind.word, 'Отмена', null),
  ]) {
    testWidgets('Export a separate PDF · $choice', (tester) async {
      final fake = _Print();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => exportOfficePdf(
                  context,
                  backend: fake,
                  kind: kind,
                  bytes: fake.input,
                  name: 'Отчёт.2.xlsx',
                  sheet: 2,
                  files: fake,
                  notify: (s) => fake.toast = s,
                ),
                child: const Text('Print'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Print'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(choice));
      await tester.pumpAndSettle();
      if (option != null) {
        await tester.tap(find.text('Сохранить PDF'));
        await tester.pumpAndSettle();
      }
      expect(fake.request, option);
      expect(fake.saved, option == null ? null : 'Отчёт.2.pdf');
      expect(fake.toast, option == null ? null : 'PDF сохранён');
      expect(fake.input, [1, 2]);
    });
  }
}
