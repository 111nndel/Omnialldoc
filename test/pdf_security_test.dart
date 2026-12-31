import 'dart:async';

import 'package:artofficecraft_mobile/native/native_pdf_screen.dart';
import 'package:artofficecraft_mobile/native/pdf_page_renderer.dart';
import 'package:artofficecraft_mobile/native/pdf_security.dart';
import 'package:artofficecraft_mobile/ui/editor_tools.dart';
import 'package:artofficecraft_mobile/workspace/editor_launch.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'document_picker_test.dart' show RecordingDocumentFiles;
import 'loaded_editors_test.dart' show setup;
import 'office_features_backend.dart';
import 'office_features_test.dart' show tool;
import 'pdf_session_lifetime_test.dart' show MemoryPdfRenderer;

class _Reader extends MemoryPdfRenderer implements PdfReadingPageRenderer {
  final reads = <int>[];
  @override
  Future<PdfReadingText> readText(int session, int page) async {
    reads.add(page);
    return (text: 'Страница ${page + 1}', truncated: false);
  }
}

Future<(FeaturesBackend, RecordingDocumentFiles)> _open(
  WidgetTester tester, {
  bool encrypted = false,
  bool signed = false,
  bool copy = true,
}) async {
  final backend = FeaturesBackend({
    'pages': [
      for (var i = 0; i < 2; i++) {'index': i, 'width': 595, 'height': 842},
    ],
    'canCopy': copy,
    'signed': signed,
    'encrypted': encrypted,
  });
  final files = RecordingDocumentFiles();
  await setup(
    tester,
    const Size(393, 873),
    1,
    NativePdfScreen(
      backend: backend,
      renderer: _Reader(),
      files: files,
      launch: EditorLaunch(bytes: await backend.create(), name: 'Source.PDF'),
    ),
  );
  return (backend, files);
}

EditorToolPanel _panel(WidgetTester tester) =>
    tester.widget<EditorToolPanel>(find.byType(EditorToolPanel));

Future<void> _tap(WidgetTester tester, String name) async {
  _panel(tester).sections
      .expand((s) => s.tools)
      .singleWhere((t) => t.label == name)
      .onPressed!();
  await tester.pumpAndSettle();
}

void main() {
  for (final copy in [true, false]) {
    testWidgets('Page information respects PDF copy permission ($copy)', (tester) async {
      await _open(tester, copy: copy);
      final reader = tester.widget<NativePdfScreen>(find.byType(NativePdfScreen)).renderer as _Reader;
      await tester.tap(find.byTooltip('Меню файла'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Сведения о файле'));
      await tester.pumpAndSettle();
      expect(reader.reads, copy ? [0] : isEmpty);
      expect(find.text('Текст для поиска на странице'), copy ? findsOneWidget : findsNothing);
      expect(find.text('Копирование разрешено'), findsOneWidget);
      expect(find.text('Страница 1'), findsNothing);
      await tester.tap(find.text('Закрыть'));
      await tester.pumpAndSettle();
    });
  }

  test('signature date uses UTC', () {
    expect(
      pdfDate(DateTime.parse('2026-06-02T01:02:03+03:00')),
      'D:20260601220203Z',
    );
  });
  testWidgets(
    'password confirmation and cancelled export preserve the open document',
    (tester) async {
      final (backend, files) = await _open(tester);
      final original = backend.viewed;
      await _tap(tester, 'Пароль и шифрование');
      final fields = find.descendant(
        of: find.byType(PdfPasswordDialog),
        matching: find.byType(TextField),
      );
      final ok = find.byKey(const Key('pdf-password-ok'));
      for (final field in tester.widgetList<TextField>(fields)) {
        expect(field.obscureText, true);
      }
      await tester.enterText(fields.first, 'Секрет');
      await tester.enterText(fields.last, 'Секре');
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(ok).onPressed, isNull);
      await tester.enterText(fields.last, 'Секрет');
      await tester.pumpAndSettle();
      await tester.tap(ok);
      await tester.pumpAndSettle();
      expect(backend.requests.single, {
        'action': 'encrypt_pdf',
        'password': 'Секрет',
        'page': 0,
      });
      expect(files.name, 'Source-encrypted.pdf');
      expect(backend.viewed, same(original));
      expect(_panel(tester).undo, isNull);
    },
  );
  testWidgets('backward drag submits a normalized box as a copy, not ink', (
    tester,
  ) async {
    final (backend, files) = await _open(tester);
    await _tap(tester, 'Редакция данных');
    final canvas = find.byKey(const Key('pdf-drawing-canvas'));
    await tester.drag(canvas, const Offset(-75, -40));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pdf-drawing-apply')));
    await tester.pumpAndSettle();
    final request = backend.requests.single;
    expect(request['action'], 'redact_pdf');
    final rect = (request['rects'] as List).single as List;
    expect(rect[0], lessThan(rect[2] as double));
    expect(rect[1], lessThan(rect[3] as double));
    expect(rect[2], closeTo(.5, .001));
    expect(files.name, 'Source-redacted.pdf');
    expect(_panel(tester).undo, isNull);
  });
  testWidgets('locked view honors extraction restrictions', (tester) async {
    await _open(tester, encrypted: true, copy: false);
    final panel = _panel(tester);
    expect(panel.readOnly, true);
    expect(panel.sections.single.label, 'Чтение');
    expect(
      panel.sections.single.tools.map((t) => t.label),
      isNot(contains('Читать вслух')),
    );
  });
  testWidgets('already signed PDF offers only reading and export', (
    tester,
  ) async {
    await _open(tester, signed: true);
    expect(_panel(tester).sections.map((s) => s.label), ['Чтение', 'Экспорт']);
  });
  testWidgets('changing page stops Android speech without a file edit', (
    tester,
  ) async {
    final (backend, _) = await _open(tester);
    final calls = <MethodCall>[];
    final done = Completer<bool?>();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(pdfPlatform, (call) async {
      calls.add(call);
      if (call.method == 'read') return done.future;
      done.complete(null);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(pdfPlatform, null));
    await tool(tester, 'Чтение', 'Читать вслух');
    await tester.tap(find.text('Русский'));
    await tester.pumpAndSettle();
    expect(calls.single.arguments, {'language': 'ru', 'text': 'Страница 1'});
    await _tap(tester, 'Следующая');
    expect(calls.last.method, 'stop');
    expect(backend.requests, isEmpty);
  });
}
