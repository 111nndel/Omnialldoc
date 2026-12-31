import 'dart:typed_data';

import 'package:artofficecraft_mobile/native/document_backend.dart';
import 'package:artofficecraft_mobile/native/office_format_export.dart';
import 'package:artofficecraft_mobile/platform/document_files.dart';
import 'package:artofficecraft_mobile/workspace/editor_kind.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Export implements FormatExportDocuments, DocumentFiles {
  final before = Uint8List.fromList([1, 2]);
  final after = Uint8List.fromList([3, 4]);
  final notices = <String>[];
  Map<String, dynamic>? request;
  String? saved;
  Uint8List? received, written;
  bool empty = false;
  @override
  Future<Uint8List> exportFormat(
    Uint8List bytes,
    Map<String, dynamic> options,
  ) async {
    received = bytes;
    request = options;
    return empty ? Uint8List(0) : after;
  }

  @override
  Future<String?> open(EditorKind kind) =>
      throw UnsupportedError('Unexpected open');
  @override
  Future<String?> save({
    required EditorKind kind,
    required Uint8List bytes,
    required String name,
  }) async {
    written = bytes;
    saved = name;
    return name;
  }
}

void main() {
  for (final (kind, source, format, mime) in [
    (
      EditorKind.word,
      'report.ODT',
      'odt',
      'application/vnd.oasis.opendocument.text',
    ),
    (EditorKind.word, 'report.markdown', 'md', 'text/markdown'),
    (EditorKind.excel, 'report.tsv', 'tsv', 'text/tab-separated-values'),
    (EditorKind.excel, 'report.csv', 'csv', 'text/csv'),
    (EditorKind.excel, 'report.htm', 'html', 'text/html'),
    (EditorKind.excel, 'report.txt', 'tsv', 'text/tab-separated-values'),
    (
      EditorKind.slides,
      'report.ppt',
      'deckcraft',
      'application/vnd.storyteller.deckcraft+zip',
    ),
    (EditorKind.slides, 'report.rtf', 'rtf', 'application/rtf'),
  ]) {
    testWidgets('Export a separate $format copy after opening $source', (
      tester,
    ) async {
      final fake = _Export();
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      final done = exportOfficeFormat(
        tester.element(find.byType(Scaffold)),
        backend: fake,
        kind: kind,
        bytes: fake.before,
        name: 'report.2.${kind.extension}',
        sourceExtension: source.split('.').last,
        files: fake,
        sheet: 3,
        notify: fake.notices.add,
      );
      await tester.pumpAndSettle();
      if (format == 'csv') {
        await tester.tap(find.text('Запятая'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Точка с запятой').last);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('Сохранить копию'));
      await tester.pumpAndSettle();
      await done;
      expect(fake.request, {
        'format': format,
        if (kind == EditorKind.excel) 'sheet': 3,
        if (format == 'csv') 'separator': ';',
      });
      expect(fake.saved, 'report.2.$format');
      expect(kind.mimeForSave(fake.saved!), mime);
      expect(fake.notices, ['Копия сохранена']);
      expect(fake.before, [1, 2]);
      expect(fake.received, same(fake.before));
      expect(fake.written, same(fake.after));
    });
  }
  for (final separator in [';', '\t', ',']) {
    testWidgets('CSV reuses the known delimiter (${separator.codeUnitAt(0)})', (
      tester,
    ) async {
      final fake = _Export();
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      final done = exportOfficeFormat(
        tester.element(find.byType(Scaffold)),
        backend: fake,
        kind: EditorKind.excel,
        bytes: fake.before,
        name: 'report.xlsx',
        sourceExtension: 'csv',
        csvSeparator: separator,
        files: fake,
        notify: fake.notices.add,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Сохранить копию'));
      await tester.pumpAndSettle();
      await done;
      expect(fake.request?['separator'], separator);
      expect(fake.saved, 'report.csv');
    });
  }

  for (final kind in [EditorKind.word, EditorKind.slides]) {
    testWidgets('TXT extra content is opt-in and specific to $kind', (
      tester,
    ) async {
      final fake = _Export();
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      final done = exportOfficeFormat(
        tester.element(find.byType(Scaffold)),
        backend: fake,
        kind: kind,
        bytes: fake.before,
        name: 'draft.${kind.extension}',
        sourceExtension: 'txt',
        files: fake,
        notify: fake.notices.add,
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isFalse,
      );
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Сохранить копию'));
      await tester.pumpAndSettle();
      await done;
      expect(fake.request, {
        'format': 'txt',
        if (kind == EditorKind.word) 'comments': true,
        if (kind == EditorKind.slides) ...{
          'notes': true,
          'notesLabel': 'Заметки докладчика',
        },
      });
    });
  }

  for (final cancel in [true, false]) {
    testWidgets(
      'No file picker for a cancelled or empty conversion ($cancel)',
      (tester) async {
        final fake = _Export()..empty = true;
        await tester.pumpWidget(const MaterialApp(home: Scaffold()));
        final done = exportOfficeFormat(
          tester.element(find.byType(Scaffold)),
          backend: fake,
          kind: EditorKind.word,
          bytes: fake.before,
          name: 'A.docx',
          sourceExtension: 'doc',
          files: fake,
          notify: fake.notices.add,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(cancel ? 'Отмена' : 'Сохранить копию'));
        await tester.pumpAndSettle();
        await done;
        expect(fake.request, cancel ? null : {'format': 'odt'});
        expect(fake.saved, isNull);
        expect(fake.notices, cancel ? isEmpty : ['Нет данных для экспорта.']);
      },
    );
  }
}
