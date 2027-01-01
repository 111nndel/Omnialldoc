import 'dart:async';
import 'dart:convert';

import 'package:artofficecraft_mobile/native/native_word_screen.dart';
import 'package:artofficecraft_mobile/native/word_pages.dart';
import 'package:artofficecraft_mobile/workspace/editor_launch.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'loaded_editors_test.dart' show setup;
import 'office_features_backend.dart';
import 'office_features_test.dart' show tool, press;

class _Pages extends FeaturesBackend implements WordPageDocuments {
  _Pages()
    : super({
        'blocks': [
          for (final i in [0, 1, 2])
            {'block': i, 'editable': true, 'text': 'Text $i'},
        ],
        'tables': 0,
      });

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
      (block: page, cursor: 2);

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

Future<_Pages> _openPages(WidgetTester tester, {bool reject = false}) async {
  final backend = _Pages()..reject = reject;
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
