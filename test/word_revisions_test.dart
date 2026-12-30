import 'package:artofficecraft_mobile/native/native_word_screen.dart';
import 'package:artofficecraft_mobile/native/word_revisions.dart';
import 'package:artofficecraft_mobile/workspace/editor_launch.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'office_features_test.dart' show historyAction, press, tool;
import 'loaded_editors_test.dart' show setup;
import 'office_features_backend.dart';

void main() {
  testWidgets('review decision and tracking switch use document history', (
    tester,
  ) async {
    final backend = FeaturesBackend({
      'blocks': [
        {
          'block': 0,
          'text': 'draft',
          'revised': true,
          'canResolve': true,
          'runs': [
            {'text': 'draft', 'inserted': true},
          ],
        },
      ],
      'tables': 0,
      'review': {'canReview': true, 'tracking': false},
    });
    await setup(
      tester,
      const Size(360, 720),
      1,
      NativeWordScreen(
        backend: backend,
        launch: EditorLaunch(bytes: await backend.create()),
      ),
    );
    await tool(tester, 'Рецензирование', 'Исправления');
    await press(tester, 'Отклонить');
    expect(backend.requests.last['accept'], false);
    expect(backend.viewed!['blocks'][0]['revised'], false);
    await historyAction(tester, true);
    expect(backend.viewed!['blocks'][0]['revised'], true);
    await tool(tester, 'Рецензирование', 'Исправления');
    await press(tester, 'Записывать исправления');
    expect(backend.viewed!['review']['tracking'], true);
    await historyAction(tester, true);
    expect(backend.viewed!['review']['tracking'], false);
  });

  testWidgets(
    'comparison proposes only explicitly chosen text and refuses structural mismatches',
    (tester) async {
      Map? request;
      Map<String, dynamic> block(int i, String s) => {
        'block': i,
        'text': s,
        'trackable': true,
      };
      List<Map>? next;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: WordComparison(
                current: [block(0, 'А'), block(1, 'Б')],
                pick: () async => next,
                apply: (v) => request = v,
              ),
            ),
          ),
        ),
      );
      await press(tester, 'Выбрать вторую версию');
      expect(request, isNull);
      next = [block(0, 'В')];
      await press(tester, 'Выбрать вторую версию');
      expect(find.textContaining('Структура документов'), findsOneWidget);
      next = [block(0, 'В'), block(1, 'Г')];
      await press(tester, 'Выбрать вторую версию');
      await tester.tap(find.byType(Checkbox).last);
      await tester.pumpAndSettle();
      await press(tester, 'Внести выбранное как исправления');
      expect(request!['changes'], [
        {'block': 1, 'before': 'Б', 'text': 'Г'},
      ]);
    },
  );
}
