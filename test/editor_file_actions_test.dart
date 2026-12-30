import 'dart:typed_data';

import 'package:artofficecraft_mobile/native/document_backend.dart';
import 'package:artofficecraft_mobile/native/editor_file_actions.dart';
import 'package:artofficecraft_mobile/native/native_pdf_screen.dart';
import 'package:artofficecraft_mobile/native/pdf_export.dart';
import 'package:artofficecraft_mobile/platform/document_files.dart';
import 'package:artofficecraft_mobile/ui/editor_tools.dart';
import 'package:artofficecraft_mobile/workspace/editor_kind.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'loaded_editors_test.dart' show FakeDocumentBackend;
import 'pdf_session_lifetime_test.dart' show MemoryPdfRenderer;

class _Files implements DocumentFiles {
  _Files([this.result = 'copy.pdf']);
  final String? result;
  final names = <String>[];
  Uint8List? stored;

  @override
  Future<String?> open(EditorKind kind) =>
      throw UnsupportedError('Unexpected open');

  @override
  Future<String?> save({
    required EditorKind kind,
    required Uint8List bytes,
    required String name,
  }) async {
    names.add(name);
    if (result == 'fail') throw StateError('Storage offline');
    stored = bytes;
    return result;
  }
}

void main() {
  for (final result in [null, '', 'fail', 'ok', 'history']) {
    test(
      'Save as separates cancellation, file errors and history errors ($result)',
      () async {
        final files = _Files(result);
        final changes = <String>[];
        final bytes = Uint8List.fromList([7]);
        await saveEditorAs(
          files: files,
          kind: EditorKind.word,
          bytes: bytes,
          name: 'A.docx',
          draft: null,
          remember: (data, name) async {
            expect(data, same(bytes));
            if (result == 'history') throw StateError('Recent list full');
            changes.add('history');
          },
          notify: changes.add,
          onSaved: changes.add,
        );
        expect(files.names, ['A.docx']);
        expect(changes, switch (result) {
          'ok' => ['A.docx', 'history', 'Файл сохранён'],
          'history' => ['A.docx', 'Файл сохранён, но не добавлен в недавние.'],
          'fail' => [startsWith('Не удалось записать файл.')],
          _ => isEmpty,
        });
      },
    );
  }

  testWidgets('Background progress neither moves nor intercepts the editor', (
    tester,
  ) async {
    final loading = ValueNotifier(false);
    addTearDown(loading.dispose);
    var tapped = false;
    const key = Key('page');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EditorSurface(
            busy: false,
            loading: loading,
            child: GestureDetector(
              key: key,
              behavior: HitTestBehavior.opaque,
              onTap: () => tapped = true,
            ),
          ),
        ),
      ),
    );
    final rect = tester.getRect(find.byKey(key));
    loading.value = true;
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(tester.getRect(find.byKey(key)), rect);
    await tester.tapAt(rect.topLeft + const Offset(5, 2));
    expect(tapped, isTrue);
    loading.value = false;
    await tester.pumpAndSettle();
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('DjVu page selection at 160 percent on a narrow phone', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 600),
            textScaler: TextScaler.linear(1.6),
          ),
          child: child!,
        ),
        home: const Scaffold(),
      ),
    );
    final context = tester.element(find.byType(Scaffold));
    Future<void> tap(String label) async {
      await tester.ensureVisible(find.text(label));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    final one = chooseDjvuPdf(context, 3, 10);
    await tester.pumpAndSettle();
    await tap('Только текущая страница (4)');
    await tap('Предпросмотр');
    expect(await one, (destination: PdfDestination.preview, first: 3, last: 3));
    final all = chooseDjvuPdf(context, 3, 10);
    await tester.pumpAndSettle();
    await tap('Сохранить PDF');
    expect(await all, (destination: PdfDestination.save, first: 0, last: 9));
    final cancel = chooseDjvuPdf(context, 0, 1);
    await tester.pumpAndSettle();
    await tap('Отмена');
    expect(await cancel, isNull);
    expect(pdfOutputName('A.2.djvu', first: 3, last: 3), 'A.2-4.pdf');
    expect(pdfOutputName('A.2.djvu', first: 3, last: 9), 'A.2-4-10.pdf');
    expect(pdfOutputName('A.2.djvu'), 'A.2.pdf');
  });

  testWidgets('A failed print does not open a picker or preview', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final files = _Files();
    final notices = <String>[];
    await exportPdfSnapshot(
      tester.element(find.byType(Scaffold)),
      destination: PdfDestination.save,
      generate: () async => throw const FormatException('No visible slides'),
      name: 'A.pdf',
      files: files,
      notify: notices.add,
      preview: (_, _) => throw StateError('Unexpected preview'),
    );
    expect(files.names, isEmpty);
    expect(notices, ['Для экспорта нужен хотя бы один видимый слайд.']);
  });

  testWidgets('Preview only writes a separate PDF after an explicit save', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final files = _Files();
    final backend = FakeDocumentBackend(NativeDocumentKind.pdf);
    final output = await backend.create();
    final preview = exportPdfSnapshot(
      tester.element(find.byType(Scaffold)),
      destination: PdfDestination.preview,
      generate: () async => output,
      name: 'A-4.pdf',
      files: files,
      notify: fail,
      preview: (launch, files) => NativePdfScreen(
        previewOnly: true,
        launch: launch,
        files: files,
        backend: backend,
        renderer: MemoryPdfRenderer(),
      ),
    );
    await tester.pumpAndSettle();
    expect(files.names, isEmpty);
    await tester.tap(find.byTooltip('Меню файла'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сохранить PDF'));
    await tester.pumpAndSettle();
    expect(files.names, ['A-4.pdf']);
    expect(files.stored, output);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await preview;
  });
}
