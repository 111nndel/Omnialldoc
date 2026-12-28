import 'package:artofficecraft_mobile/native/word_document_index.dart';
import 'package:artofficecraft_mobile/native/word_navigation_panel.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Jump to tables by number, including omitted and edge tables', (
    tester,
  ) async {
    final jumps = <int>[];
    final blocks = [
      {'block': 3, 'cells': [['First']]},
      {'block': 7, 'text': 'Body'},
      {'block': 8, 'cells': null},
    ];
    Future<void> show(Iterable<Map> source) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: WordNavigationPanel(
              index: WordDocumentIndex(source),
              enabled: true,
              onJump: jumps.add,
            ),
          ),
        ),
      ),
    );

    await show(blocks);
    await tester.tap(find.byKey(const Key('word-jump-start')));
    await tester.tap(find.byKey(const Key('word-jump-end')));
    expect(jumps, [0, 2]);
    await tester.tap(find.text('Таблицы (2)'));
    await tester.pumpAndSettle();
    final number = find.byKey(const Key('word-jump-number'));
    await tester.enterText(number, '3');
    await tester.tap(find.byTooltip('Перейти к таблице'));
    await tester.pump();
    expect(find.text('Введите номер от 1 до 2'), findsOneWidget);
    await tester.enterText(number, '2');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Перейти к таблице'));
    expect(jumps, [0, 2, 2]);
    await tester.tap(find.text('Абзац'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(number).controller!.text, isEmpty);
    await show(blocks.take(1));
    await tester.enterText(number, '1');
    await tester.tap(find.byTooltip('Перейти к таблице'));
    expect(jumps, [0, 2, 2, 0]);
  });

  testWidgets(
    'Heading navigation stays lazy, filters titles and validates paragraph numbers',
    (tester) async {
      tester.view.physicalSize = const Size(393, 873);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final jumps = <int>[];
      final index = WordDocumentIndex(
        List<Map<String, dynamic>>.generate(
          2000,
          (i) => {
            'block': i * 2,
            'text': 'Раздел $i — ${'длинный заголовок ' * 6}',
            'outlineLevel': i % 9,
          },
        )..insert(11, {
          'block': 21,
          'text': '',
          'cells': [['Table content is outside body navigation']],
        }),
      );
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.6)),
            child: child!,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: WordNavigationPanel(
                index: index,
                enabled: true,
                onJump: jumps.add,
              ),
            ),
          ),
        ),
      );
      expect(find.text('Слов в основном тексте: 28000'), findsOneWidget);
      expect(find.byType(ListTile).evaluate().length, lessThan(20));
      await tester.enterText(find.byKey(const Key('word-jump-number')), '0');
      await tester.ensureVisible(find.byTooltip('Перейти к абзацу'));
      await tester.tap(find.byTooltip('Перейти к абзацу'));
      await tester.pump();
      expect(jumps, isEmpty);
      expect(find.text('Введите номер от 1 до 2000'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('word-jump-number')), '2000');
      await tester.ensureVisible(find.byTooltip('Перейти к абзацу'));
      await tester.tap(find.byTooltip('Перейти к абзацу'));
      expect(jumps, [2000]);
      await tester.enterText(
        find.byKey(const Key('word-heading-filter')),
        'РАЗДЕЛ 1999',
      );
      await tester.pump();
      await tester.ensureVisible(
        find.byKey(const ValueKey(('word-heading', 2000))),
      );
      await tester.tap(find.byKey(const ValueKey(('word-heading', 2000))));
      expect(jumps, [2000, 2000]);
      expect(
        tester.getSize(find.byKey(const Key('word-heading-list'))).height,
        lessThan(140),
      );
      await tester.ensureVisible(find.byTooltip('Очистить поиск'));
      await tester.tap(find.byTooltip('Очистить поиск'));
      await tester.pump();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('word-heading-filter')))
            .controller!
            .text,
        isEmpty,
      );
      expect(find.byType(ListTile).evaluate().length, lessThan(20));

      expect(tester.takeException(), isNull);
    },
  );
}
