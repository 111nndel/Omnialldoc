import 'package:artofficecraft_mobile/native/native_pdf_screen.dart';
import 'package:artofficecraft_mobile/workspace/editor_launch.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'loaded_editors_test.dart' show setup;
import 'office_features_backend.dart';
import 'office_features_test.dart' show tool, press, historyAction;
import 'pdf_session_lifetime_test.dart' show MemoryPdfRenderer;

Future<FeaturesBackend> _open(
  WidgetTester tester,
  String command, {
  bool allowed = true,
}) async {
  final backend = FeaturesBackend({
    'canModify': allowed,
    'pages': [
      for (var i = 0; i < 3; i++)
        {'index': i, 'width': 595, 'height': 842, 'rotation': 0},
    ],
  });
  await setup(
    tester,
    const Size(360, 780),
    1.3,
    NativePdfScreen(
      backend: backend,
      renderer: MemoryPdfRenderer(),
      launch: EditorLaunch(bytes: await backend.create(), name: 'Labels.pdf'),
    ),
  );
  await tool(tester, 'Страницы', command);
  return backend;
}

Future<void> _type(WidgetTester tester, String key, String input) async {
  final field = find.byKey(Key(key));
  await tester.ensureVisible(field);
  await tester.enterText(field, input);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'Numbering keeps the default position and physical page numbers',
    (tester) async {
      final backend = await _open(tester, 'Нумерация страниц');
      await _type(tester, 'pdf-range-first', '2');
      await press(tester, 'Добавить номера');
      expect(backend.requests.single, {
        'action': 'number_pages',
        'page': 1,
        'through': 2,
        'position': 'bottomCenter',
        'size': 10,
      });
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'Numbering validates the first number and sends one edit for the range',
    (tester) async {
      final backend = await _open(tester, 'Нумерация страниц');
      await _type(tester, 'pdf-range-first', '2');
      await _type(tester, 'pdf-label-start', '0');
      await press(tester, 'Добавить номера');
      expect(backend.requests, isEmpty);
      await _type(tester, 'pdf-label-start', '1');
      await press(tester, 'Сверху');
      await press(tester, 'Справа');
      await press(tester, 'Добавить номера');
      expect(backend.requests.single, {
        'action': 'number_pages',
        'page': 1,
        'through': 2,
        'position': 'topRight',
        'size': 10,
        'startNumber': 1,
      });
      await historyAction(tester, true);
      expect(backend.requests, hasLength(1));
    },
  );
  testWidgets(
    'Blank watermark is refused and text can be placed horizontally',
    (tester) async {
      final backend = await _open(tester, 'Водяной знак');
      await _type(tester, 'pdf-watermark-text', '  ');
      await press(tester, 'Добавить водяной знак');
      expect(backend.requests, isEmpty);
      await _type(tester, 'pdf-watermark-text', ' КОПИЯ ');
      await press(tester, 'По диагонали');
      await press(tester, 'Добавить водяной знак');
      expect(backend.requests.single, {
        'action': 'watermark',
        'page': 0,
        'through': 2,
        'text': 'КОПИЯ',
        'opacity': 25,
        'diagonal': false,
      });
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('PDF modify restrictions disable both tools', (tester) async {
    final backend = await _open(tester, 'Водяной знак', allowed: false);
    expect(
      tester
          .widget<TextFormField>(find.byKey(const Key('pdf-watermark-text')))
          .enabled,
      isFalse,
    );
    await tool(tester, 'Страницы', 'Нумерация страниц');
    expect(
      tester
          .widget<TextFormField>(find.byKey(const Key('pdf-label-start')))
          .enabled,
      isFalse,
    );
    expect(backend.requests, isEmpty);
  });
}
