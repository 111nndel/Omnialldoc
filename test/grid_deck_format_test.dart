import 'package:artofficecraft_mobile/native/native_grid_screen.dart';
import 'package:artofficecraft_mobile/native/native_deck_screen.dart';
import 'package:artofficecraft_mobile/workspace/editor_launch.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'loaded_editors_test.dart' show setup;
import 'office_features_backend.dart';
import 'office_features_test.dart' show historyAction, press, tool;

Future<void> _tap(WidgetTester tester, String key) async {
  final target = find.byKey(Key(key));
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<FeaturesBackend> _grid(WidgetTester tester) async {
  final backend = FeaturesBackend({
    'sheets': [
      {'name': 'Sheet1', 'cells': <String, dynamic>{}},
    ],
  });
  await setup(
    tester,
    const Size(360, 780),
    1,
    NativeGridScreen(
      backend: backend,
      launch: EditorLaunch(bytes: await backend.create()),
    ),
  );
  await tool(tester, 'Данные', 'Условный формат');
  return backend;
}

Future<FeaturesBackend> _deck(WidgetTester tester) async {
  final backend = FeaturesBackend({
    'slides': [
      {
        'id': 0,
        'shapes': [
          {
            'id': 7,
            'text': 'План 😀',
            'editableText': true,
            'textStyle': {
              'align': 'left',
              'bold': false,
              'size': 18.0,
              'color': '#202938',
            },
            'rect': {'x': 40, 'y': 80, 'w': 670, 'h': 180},
          },
        ],
      },
    ],
  });
  await setup(
    tester,
    const Size(360, 780),
    1,
    NativeDeckScreen(
      backend: backend,
      launch: EditorLaunch(bytes: await backend.create()),
    ),
  );
  await tool(tester, 'Главная', 'Текстовые объекты');
  await press(tester, 'План 😀');
  await press(tester, 'Оформление всего блока');
  return backend;
}

void main() {
  testWidgets(
    'Both limits are required, decimal commas survive editing and undo',
    (tester) async {
      final backend = await _grid(tester);
      await _tap(tester, 'condition-between');
      await tester.enterText(find.byKey(const Key('threshold')), '-2,5');
      await tester.enterText(find.byKey(const Key('upper')), '-4');
      await tester.pumpAndSettle();
      expect(find.text('Верхняя граница меньше нижней.'), findsOneWidget);
      await press(tester, 'Применить');
      expect(backend.requests, isEmpty);
      await tester.enterText(find.byKey(const Key('upper')), '3,75');
      await tester.pumpAndSettle();
      await press(tester, 'Применить');
      expect(backend.requests.single, containsPair('threshold', -2.5));
      expect(backend.requests.single, containsPair('upper', 3.75));
      await tool(tester, 'Данные', 'Условный формат');
      expect(find.text('3.75'), findsOneWidget);
      await _tap(tester, 'condition-outside');
      await press(tester, 'Применить');
      expect(backend.requests.last['operator'], 'outside');
      await historyAction(tester, true);
      await tool(tester, 'Данные', 'Условный формат');
      expect(
        tester
            .widget<ChoiceChip>(find.byKey(const Key('condition-between')))
            .selected,
        isTrue,
      );
    },
  );

  testWidgets(
    'Switching rule type excludes stale inputs and supports deletion',
    (tester) async {
      final backend = await _grid(tester);
      await _tap(tester, 'condition-group-contains');
      await _tap(tester, 'condition-starts');
      await tester.enterText(find.byKey(const Key('condition-text')), 'Проект');
      await tester.pumpAndSettle();
      await press(tester, 'Применить');
      expect(backend.requests.single['text'], 'Проект');
      expect(backend.requests.single.containsKey('threshold'), isFalse);
      await tool(tester, 'Данные', 'Условный формат');
      expect(find.text('Проект'), findsOneWidget);
      await _tap(tester, 'condition-group-error');
      expect(find.byKey(const Key('condition-text')), findsNothing);
      await press(tester, 'Применить');
      expect(backend.requests.last['operator'], 'error');
      expect(backend.requests.last.containsKey('text'), isFalse);
      await tool(tester, 'Данные', 'Условный формат');
      await press(tester, 'Удалить правило для диапазона');
      expect(backend.requests.last['remove'], isTrue);
    },
  );

  testWidgets(
    'Slide formatting alone previews immediately, commits once and supports undo',
    (tester) async {
      final backend = await _deck(tester);
      await _tap(tester, 'deck-format-bold');
      await _tap(tester, 'deck-format-center');
      await _tap(tester, 'deck-color-#3565CA');
      expect(backend.requests, isEmpty);
      final text = tester
          .widgetList<Text>(find.text('План 😀'))
          .firstWhere((w) => w.style?.fontWeight == FontWeight.bold);
      expect(text.textAlign, TextAlign.center);
      expect(text.style?.color, const Color(0xff3565ca));
      await press(tester, 'Применить');
      expect(backend.requests.single['format'], {
        'bold': true,
        'align': 'center',
        'color': '#3565CA',
      });
      expect(backend.requests.single['text'], 'План 😀');
      await historyAction(tester, true);
      final style = backend.viewed!['slides'][0]['shapes'][0]['textStyle'];
      expect(style['bold'], false);
      expect(style['align'], 'left');
    },
  );

  testWidgets(
    'Keep the selected UTF-16 range while formatting slide text',
    (tester) async {
      final backend = await _deck(tester);
      final input = find.byKey(const Key('deck-text-input'));
      final controller = tester.widget<TextField>(input).controller!;
      controller.selection = const TextSelection(baseOffset: 7, extentOffset: 5);
      await tester.pumpAndSettle();
      expect(find.text('Оформление выделения'), findsOneWidget);
      await _tap(tester, 'deck-format-italic');
      expect(tester.widget<TextField>(input).readOnly, isTrue);
      controller.selection = const TextSelection.collapsed(offset: 0);
      await tester.pumpAndSettle();
      await _tap(tester, 'deck-format-bold');
      await press(tester, 'Применить');
      final change = backend.requests.single;
      expect(change['selection'], [5, 7]);
      expect(change['format'], {'italic': true, 'bold': true});
      expect(change['text'], 'План 😀');
    },
  );

  testWidgets(
    'Reset affects only pending formatting and cancel leaves the slide alone',
    (tester) async {
      final backend = await _deck(tester);
      await _tap(tester, 'deck-format-italic');
      await _tap(tester, 'deck-format-underline');
      await press(tester, 'Отменить оформление');
      expect(find.text('Отменить оформление'), findsNothing);
      await _tap(tester, 'deck-format-right');
      await press(tester, 'Отмена');
      expect(backend.requests, isEmpty);
      expect(find.text('План 😀'), findsWidgets);
    },
  );
}
