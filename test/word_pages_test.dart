import 'dart:async';
import 'dart:convert';

import 'package:artofficecraft_mobile/native/native_word_screen.dart';
import 'package:artofficecraft_mobile/native/word_pages.dart';
import 'package:artofficecraft_mobile/ui/pdf_viewport.dart';
import 'package:artofficecraft_mobile/workspace/editor_launch.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'loaded_editors_test.dart' show setup;
import 'office_features_backend.dart';
import 'office_features_test.dart' show tool, press;

class _Pages extends FeaturesBackend implements WordPageDocuments {
  _Pages({this.table = false})
    : super({
        'blocks': [
          if (table)
            {
              'block': 0,
              'text': '',
              'editable': false,
              'tableEditable': true,
              'rows': 1,
              'columns': 2,
              'cells': [
                ['Left', 'Right'],
              ],
            },
          for (final i in [if (!table) 0, 1, 2])
            {'block': i, 'editable': true, 'text': 'Text $i'},
        ],
        'tables': 0,
      });

  final bool table;
  int closed = 0;
  bool reject = false;
  final drafts = <String>[];
  Completer<void>? hold;

  @override
  Future<WordPage> wordPage(
    Uint8List bytes, {
    required int page,
    int? block,
    int? cursor,
    String? draft,
  }) async {
    if (reject) throw const FormatException('Unsupported layout');
    if (draft != null) drafts.add(draft);
    final gate = hold;
    hold = null;
    await gate?.future;
    return WordPage(
      number: draft == 'many' ? 3 : block ?? page,
      count: draft == 'many' ? 4 : 3,
      first: block ?? page,
      start: 0,
      width: 600,
      height: 800,
      image: base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      ),
    );
  }

  @override
  Future<WordPageHit?> wordHit(int page, double x, double y) async =>
      (block: page, cursor: 2, cell: table ? (row: 0, column: 1) : null);

  @override
  Future<void> closeWordPages() async {
    closed++;
  }

  @override
  Future<Uint8List> edit(Uint8List bytes, Map<String, dynamic> request) async {
    final data = decode(bytes);
    requests.add(request);
    data['blocks'][request['block']]['text'] = request['text'];
    return encode(data);
  }
}

Future<_Pages> _openPages(
  WidgetTester tester, {
  bool reject = false,
  bool table = false,
}) async {
  final backend = _Pages(table: table)..reject = reject;
  await setup(
    tester,
    const Size(393, 873),
    1,
    NativeWordScreen(
      backend: backend,
      launch: EditorLaunch(bytes: await backend.create()),
    ),
  );
  await tool(tester, 'Вид', 'Страница / чтение');
  await press(tester, 'Страницы');
  return backend;
}

void main() {
  testWidgets('A printed cell edits in place without leaving Pages view', (
    tester,
  ) async {
    final backend = await _openPages(tester, table: true);
    await tester.tap(find.byKey(const Key('pdf-page-canvas')));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.text('Right'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField).last, 'Revised');
    await tester.pumpAndSettle();
    await press(tester, 'Готово');
    expect(backend.requests.single, {
      'action': 'table',
      'operation': 'text',
      'block': 0,
      'row': 0,
      'column': 1,
      'text': 'Revised',
    });
    expect(find.byKey(const Key('pdf-page-canvas')), findsOneWidget);
  });

  testWidgets(
    'Page navigation and zoom stay local and return to the same block',
    (tester) async {
      final backend = await _openPages(tester);
      expect(find.text('Страница 1 из 3'), findsOneWidget);
      await tester.tap(find.byKey(const Key('word-page-next')));
      await tester.pumpAndSettle();
      expect(find.text('Страница 2 из 3'), findsOneWidget);
      await tester.tap(find.byKey(const Key('word-page-number')));
      await tester.pumpAndSettle();
      await press(tester, 'Перейти в конец');
      expect(find.text('Страница 3 из 3'), findsOneWidget);
      await tool(tester, 'Вид', 'Масштаб');
      await press(tester, '150%');
      expect(find.text('Страница 3 из 3'), findsOneWidget);
      await tool(tester, 'Вид', 'Страница / чтение');
      await press(tester, 'Без страниц');
      expect(find.byKey(const ValueKey(('word-paragraph', 2))), findsOneWidget);
      expect(backend.closed, 1);
      expect(backend.requests, isEmpty);
    },
  );

  testWidgets(
    'Tap maps to the native cursor and a stale page cannot replace newer typing',
    (tester) async {
      final backend = await _openPages(tester);
      await tester.tap(find.byKey(const Key('pdf-page-canvas')));
      // Allow the viewport's double-tap gesture to release the single tap.
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      final input = find.byKey(const Key('word-inline-input'));
      expect(
        tester.widget<TextField>(input).controller!.selection.extentOffset,
        2,
      );
      final gate = Completer<void>();
      backend.hold = gate;
      await tester.enterText(input, 'many');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(backend.drafts, ['many']);
      await tester.enterText(input, 'short');
      await tester.pump();
      gate.complete();
      await tester.pump();
      expect(find.text('Страница 4 из 4'), findsNothing);
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle();
      expect(backend.drafts.last, 'short');
      expect(backend.requests, isEmpty);
      await tester.enterText(input, 'many');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle();
      expect(find.text('Страница 4 из 4'), findsOneWidget);
      await tester.tap(find.byKey(const Key('word-page-done')));
      await tester.pumpAndSettle();
      expect(backend.requests.single['text'], 'many');
      expect(input, findsNothing);
    },
  );

  testWidgets('Cursor movement and keyboard preserve zoom on the same page', (
    tester,
  ) async {
    final page = await _Pages().wordPage(Uint8List(0), page: 0);
    final image = Future.value(page.image);
    Future<void> show(double x, double y, double height) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Align(
            child: SizedBox(
              width: 360,
              height: height,
              child: PdfViewport(
                image: image,
                pageWidth: 600,
                pageHeight: 800,
                pageIdentity: 0,
                followCaret: true,
                highlight: Rect.fromLTWH(x, y, .002, .02),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await show(.25, .2, 520);
    final state = tester.state<PdfViewportState>(find.byType(PdfViewport));
    final matrix = Matrix4.identity()..setTranslationRaw(-40, -20, 0);
    state.transform.value = matrix;
    await show(.3, .3, 520);
    expect(state.transform.value, same(matrix));
    await show(.9, .55, 520);
    expect(
      state.transform.value.storage[12] + .9 * 600,
      inInclusiveRange(0, 360),
    );
    await show(.9, .55, 220);
    expect(
      state.transform.value.storage[13] + .55 * 800,
      inInclusiveRange(0, 220),
    );
    expect(state.transform.value.getMaxScaleOnAxis(), 1);
  });

  testWidgets('Unavailable pagination leaves the editable text available', (
    tester,
  ) async {
    final backend = await _openPages(tester, reject: true);
    await press(tester, 'К тексту');
    expect(find.byKey(const ValueKey(('word-paragraph', 0))), findsOneWidget);
    expect(backend.closed, 1);
    expect(backend.requests, isEmpty);
  });
}
