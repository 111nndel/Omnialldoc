import 'dart:convert';
import 'dart:typed_data';

import 'package:artofficecraft_mobile/l10n/app_strings.dart';
import 'package:artofficecraft_mobile/native/document_backend.dart';
import 'package:artofficecraft_mobile/native/file_information.dart';
import 'package:artofficecraft_mobile/native/native_deck_screen.dart';
import 'package:artofficecraft_mobile/native/native_grid_screen.dart';
import 'package:artofficecraft_mobile/native/native_pdf_screen.dart';
import 'package:artofficecraft_mobile/native/native_word_screen.dart';
import 'package:artofficecraft_mobile/workspace/editor_launch.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'loaded_editors_test.dart' show FakeDocumentBackend, setup;
import 'pdf_session_lifetime_test.dart' show MemoryPdfRenderer;

class _Counts extends FakeDocumentBackend implements DocumentStatistics {
  _Counts(super.kind);

  String? countedText;
  int? countedSheet;
  @override
  Future<Map<String, dynamic>> statistics(
    Uint8List bytes, {
    int sheet = 0,
  }) async {
    if (kind == NativeDocumentKind.grid) {
      countedSheet = sheet;
      return {
        'sheets': 2,
        'sheet': 'Лист 1',
        'cells': 12,
        'formulas': 2,
        'range': 'B4:J8',
      };
    }
    countedText = jsonDecode(utf8.decode(bytes))['text'] as String;
    return {'words': 2, 'characters': 12, 'withoutSpaces': 11, 'paragraphs': 1};
  }
}

Future<void> _open(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Меню файла'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Сведения о файле'));
  await tester.pumpAndSettle();
  expect(find.byType(AlertDialog), findsOneWidget);
}

void main() {
  testWidgets('Document information uses the committed inline draft', (
    tester,
  ) async {
    final backend = _Counts(NativeDocumentKind.word);
    await setup(
      tester,
      const Size(393, 820),
      1,
      NativeWordScreen(
        backend: backend,
        launch: const EditorLaunch(create: true),
      ),
    );
    await tester.tap(find.text('Проверяемый абзац'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('word-inline-input')),
      'Свежие слова',
    );
    await tester.pump();
    expect(backend.countedText, isNull);
    await _open(tester);
    expect(backend.countedText, 'Свежие слова');
    expect(find.text('Слов'), findsOneWidget);
    await tester.tap(find.text('Закрыть'));
    await tester.pumpAndSettle();
    expect(find.text('Свежие слова'), findsOneWidget);
  });

  testWidgets(
    'Sheet information opens on demand and leaves the workbook alone',
    (tester) async {
      final backend = _Counts(NativeDocumentKind.grid);
      await setup(
        tester,
        const Size(360, 720),
        1.4,
        NativeGridScreen(
          backend: backend,
          launch: const EditorLaunch(create: true),
        ),
      );
      expect(backend.countedSheet, isNull);
      await _open(tester);
      expect(backend.countedSheet, 0);
      expect(find.text('B4:J8'), findsOneWidget);
      expect(backend.lastEdit, isNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Slide counts include hidden slides and large speaker notes', (
    tester,
  ) async {
    final backend = FakeDocumentBackend(NativeDocumentKind.deck);
    await setup(
      tester,
      const Size(360, 720),
      1,
      NativeDeckScreen(
        backend: backend,
        launch: const EditorLaunch(create: true),
      ),
    );
    await _open(tester);
    expect(find.text('Слайдов с заметками'), findsOneWidget);
    expect(
      slideDetails([
        {},
        {'hidden': true, 'hasNotes': true, 'notes': null},
      ]),
      {'Слайдов': 2, 'Скрытых слайдов': 1, 'Слайдов с заметками': 1},
    );
    expect(backend.lastEdit, isNull);
  });

  testWidgets(
    'PDF reports the displayed page in millimetres without opening a second session',
    (tester) async {
      final backend = FakeDocumentBackend(NativeDocumentKind.pdf);
      final renderer = MemoryPdfRenderer();
      await setup(
        tester,
        const Size(393, 820),
        1,
        NativePdfScreen(
          backend: backend,
          renderer: renderer,
          launch: EditorLaunch(
            bytes: await backend.create(),
            name: 'Report.pdf',
          ),
        ),
      );
      await _open(tester);
      expect(find.text('210 × 297 мм'), findsOneWidget);
      expect(find.text('Есть цифровая подпись'), findsOneWidget);
      expect(renderer.opened, 1);
      expect(backend.lastEdit, isNull);
    },
  );

  testWidgets('English labels keep the original sheet name with large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [AppStrings.delegate],
        locale: const Locale('en'),
        builder: (context, child) => MediaQuery.withClampedTextScaling(
          minScaleFactor: 1.8,
          maxScaleFactor: 1.8,
          child: child!,
        ),
        home: const Scaffold(),
      ),
    );
    final done = showFileInformation(
      tester.element(find.byType(Scaffold)),
      name: 'Длинное имя документа, которое не умещается в шапке.xlsx',
      bytes: 1234567,
      importedExtension: 'csv',
      details: sheetDetails({
        'sheet': 'Закрыть',
        'sheets': 1,
        'cells': 0,
        'formulas': 0,
      }),
    );
    await tester.pumpAndSettle();
    expect(find.text('File information'), findsOneWidget);
    expect(find.text('Original format'), findsOneWidget);
    expect(find.text('CSV'), findsOneWidget);
    expect(find.text('Закрыть'), findsOneWidget);
    expect(find.text('1\u202f234\u202f567'), findsOneWidget);
    expect(find.text('Data range'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await done;
  });
}
