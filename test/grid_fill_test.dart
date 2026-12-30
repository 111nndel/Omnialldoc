import 'package:artofficecraft_mobile/ui/editor_tools.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'grid_merge_test.dart' show MergeBackend, open, select, formula;
import 'office_features_test.dart' show tool, press;

void main() {
  testWidgets('Range math accepts decimal commas and rejects division by zero', (tester) async {
    final backend = MergeBackend();
    await open(tester, backend);
    await select(tester, 'A1:B3');
    await tester.enterText(formula, '12');
    await tool(tester, 'Формулы', 'Операции с числами');
    final input = find.byKey(const Key('grid-operand'));
    await tester.enterText(input, '0');
    await tester.pumpAndSettle();
    await press(tester, 'Разделить');
    expect(backend.requests, isEmpty);
    await tester.enterText(input, '2,5');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await press(tester, 'Умножить');
    final request = backend.requests.single;
    expect(request['action'], 'range_math');
    expect(request['mode'], 'multiply');
    expect(request['operand'], 2.5);
    expect(request['value'], '12');
    expect(request['range'], 'A1:B3');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Join columns sends one request for the selection', (tester) async {
    final backend = MergeBackend();
    await open(tester, backend);
    await select(tester, 'A1:B3');
    await tool(tester, 'Данные', 'Собрать текст по строкам');
    await press(tester, 'Пробел');
    expect(backend.requests.single['action'], 'join_columns');
    expect(backend.requests.single['mode'], 'space');
    expect(backend.requests.single['range'], 'A1:B3');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Column splitting, filling gaps and replacement send bounded edits', (tester) async {
    final backend = MergeBackend();
    await open(tester, backend);
    await select(tester, 'A1:A4');
    await tester.enterText(formula, 'А;001');
    await tool(tester, 'Данные', 'Текст по столбцам');
    await press(tester, 'Точка с запятой');
    expect(backend.requests.single['action'], 'split_columns');
    expect(backend.requests.single['value'], 'А;001');
    expect(backend.requests.single['mode'], 'semicolon');
    await tool(tester, 'Главная', 'Заполнить диапазон');
    await press(tester, 'Заполнить пропуски сверху');
    expect(backend.requests.last['action'], 'fill_blanks');
    expect(backend.requests.last['direction'], 'down');
    await tool(tester, 'Данные', 'Найти и заменить');
    await tester.enterText(find.byKey(const Key('batch-find')), 'А');
    await tester.enterText(find.byKey(const Key('batch-replace')), 'Б');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await press(tester, 'Только целые слова');
    await press(tester, 'Заменить в диапазоне');
    expect(backend.requests.last['wholeWords'], isTrue);
    expect(backend.requests.last['action'], 'replace_text');
    expect(backend.requests.last['find'], 'А');
    expect(backend.requests.last['replacement'], 'Б');
    expect(backend.requests.map((r) => r['range']), ['A1:A4', 'A1:A4', 'A1:A4']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Range text edits include pending input in a single request', (tester) async {
    final backend = MergeBackend();
    await open(tester, backend);
    await select(tester, 'A1:B3');
    await tester.enterText(formula, '   Имя   Отчество  ');
    await tool(tester, 'Данные', 'Текст в ячейках');
    await press(tester, 'Убрать лишние пробелы');
    final request = backend.requests.single;
    expect(request['action'], 'transform_text');
    expect(request['mode'], 'spaces');
    expect(request['range'], 'A1:B3');
    expect(request['value'], '   Имя   Отчество  ');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Number series keeps the draft and selection in one operation', (tester) async {
    final backend = MergeBackend();
    await open(tester, backend);
    await select(tester, 'A1:A4');
    await tester.enterText(formula, '12');
    await tool(tester, 'Главная', 'Заполнить диапазон');
    await press(tester, 'Продолжить числовой ряд');
    final request = backend.requests.single;
    expect(request['action'], 'number_series');
    expect(request['range'], 'A1:A4');
    expect(request['value'], '12');
    expect(request.containsKey('direction'), isFalse);
  });

  testWidgets('Range totals submit the entire selection and pending input once', (tester) async {
    final backend = MergeBackend();
    await open(tester, backend);
    await select(tester, 'A1:B4');
    await tester.enterText(formula, '15');
    await tool(tester, 'Формулы', 'Итоги диапазона');
    await press(tester, 'Под каждым столбцом');
    await press(tester, 'Сумма');
    final request = backend.requests.single;
    expect(request['action'], 'range_totals');
    expect(request['axis'], 'columns');
    expect(request['function'], 'SUM');
    expect(request['range'], 'A1:B4');
    expect(request['value'], '15');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Reverse fills use the selected range and correct axis', (tester) async {
    final backend = MergeBackend();
    await open(tester, backend);
    for (final (address, label, direction) in const [
      ('A1:A3', 'Заполнить вверх', 'up'),
      ('A1:C1', 'Заполнить влево', 'left'),
    ]) {
      await select(tester, address);
      await tool(tester, 'Главная', 'Заполнить диапазон');
      await press(tester, label);
      expect(backend.requests.last, containsPair('range', address));
      expect(backend.requests.last, containsPair('direction', direction));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('Deduplication includes a pending edit and preserves the header choice', (tester) async {
    final backend = MergeBackend();
    await open(tester, backend);
    await select(tester, 'A1:B4');
    await tester.enterText(formula, 'Name');
    await tool(tester, 'Данные', 'Удалить дубликаты');
    await press(tester, 'Удалить повторы под заголовком');
    final request = backend.requests.single;
    expect(request['action'], 'remove_duplicates');
    expect(request['header'], true);
    expect(request['range'], 'A1:B4');
    expect(request['value'], 'Name');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Rejected fill keeps pending input and can be retried without a separate commit',
    (tester) async {
      final backend = MergeBackend()..failEdit = true;
      await open(tester, backend);
      await select(tester, 'A1:A3');
      await tester.enterText(formula, 'retry draft');
      await tool(tester, 'Главная', 'Заполнить диапазон');
      await press(tester, 'Заполнить вниз');
      expect(tester.widget<TextField>(formula).controller!.text, 'retry draft');
      expect(backend.requests.single, containsPair('action', 'fill_range'));
      expect(backend.requests.single, containsPair('value', 'retry draft'));
      expect(backend.requests.single, containsPair('range', 'A1:A3'));
      await press(tester, 'Заполнить вниз');
      expect(backend.requests, hasLength(2));
      expect(backend.requests.every((r) => r['action'] == 'fill_range'), true);
      expect(tester.widget<TextField>(formula).controller!.text, 'retry draft');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Fill explains unavailable ranges and offers translated controls',
    (tester) async {
      final backend = MergeBackend(table: true);
      await open(tester, backend, english: true);
      await select(tester, 'A1:B2', english: true);
      await tool(tester, 'Главная', 'Заполнить диапазон');
      expect(find.text('Fill down'), findsOneWidget);
      expect(find.text('Fill right'), findsOneWidget);
      expect(find.text('Fill left'), findsOneWidget);
      expect(find.text('Fill up'), findsOneWidget);
      expect(
        find.text(
          'Select a range without merged cells or formatted tables',
        ),
        findsOneWidget,
      );
      final buttons = tester.widgetList<FilledButton>(
        find.byType(FilledButton),
      );
      expect(buttons, isNotEmpty);
      expect(buttons.every((b) => b.onPressed == null), true);
      final panel = tester.widget<EditorToolPanel>(
        find.byType(EditorToolPanel),
      );
      expect(panel.undo, isNull);
      expect(backend.requests, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}
