import 'dart:typed_data';

import 'package:artofficecraft_mobile/native/deck_text_format.dart';
import 'package:artofficecraft_mobile/native/djvu_photos.dart';
import 'package:artofficecraft_mobile/native/grid_layout.dart';
import 'package:artofficecraft_mobile/native/grid_review.dart';
import 'package:artofficecraft_mobile/native/page_ocr_batch.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('Selected style resolves only overlapping UTF-16 runs', () {
    final style = {
      'runs': [
        [
          1,
          {'bold': false},
        ],
        [
          3,
          {'bold': true},
        ],
        [
          7,
          {'bold': false},
        ],
      ],
    };
    expect(selectedDeckStyle(style, const TextRange(start: 1, end: 3)), {
      'bold': true,
    });
    expect(
      selectedDeckStyle(style, const TextRange(start: 1, end: 4)),
      isEmpty,
    );
  });
  test('List choices are only offered within the matching range', () {
    final layout = GridLayout.fromJson({
      'integerRules': {
        'A2:B3': {
          'kind': 'list',
          'dropdown': true,
          'items': ['Low', 'High'],
        },
      },
    });
    expect(layout.optionsAt('A1'), isNull);
    expect(layout.optionsAt('B3'), ['Low', 'High']);
    expect(layout.optionsAt('C3'), isNull);
  });
  testWidgets('Dropdown rules reject formulas and preserve line order', (
    tester,
  ) async {
    Map? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: GridReview(
              address: 'A1:A2',
              rule: const {
                'kind': 'list',
                'items': ['Red', 'Green'],
              },
              onApply: (v) => result = v,
            ),
          ),
        ),
      ),
    );
    final input = find.byKey(const Key('validation-list'));
    final button = find.byKey(const Key('review-apply'));
    await tester.enterText(input, 'Red\n=1+1');
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(button).onPressed, isNull);
    await tester.enterText(input, 'Red\nBlue');
    await tester.pumpAndSettle();
    await tester.tap(button);
    expect(result?['items'], ['Red', 'Blue']);
  });
  testWidgets(
    'Batch OCR skips searchable pages and empty results before confirmation',
    (tester) async {
      final calls = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          home: PageOcrBatch(
            page: 0,
            count: 3,
            djvu: false,
            read: (i) async =>
                (text: i == 0 ? 'Existing' : '', truncated: false),
            recognize: (i) async {
              calls.add(i);
              return (
                text: i == 2 ? 'New' : '',
                words: [
                  if (i == 2) (text: 'New', rect: <double>[.1, .1, .4, .4]),
                ],
              );
            },
          ),
        ),
      );
      await tester.tap(find.text('Распознать'));
      await tester.pumpAndSettle();
      expect(calls, [1, 2]);
      expect(find.text('3'), findsOneWidget);
      expect(find.text('Применить'), findsOneWidget);
    },
  );
  testWidgets(
    'DjVu creation keeps compressed pages and can remove a mistaken pick',
    (tester) async {
      var picked = 0;
      final encoded = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          home: DjvuPhotos(
            pick: () async => Uint8List.fromList([++picked]),
            encode: (images, {bool bundle = false}) async {
              encoded.add(images.single.first);
              return images.single;
            },
          ),
        ),
      );
      for (var i = 0; i < 2; i++) {
        await tester.tap(find.text('Добавить фото'));
        await tester.pumpAndSettle();
      }
      expect(encoded, [1, 2]);
      expect(find.text('2 / 32'), findsOneWidget);
      await tester.tap(find.text('Убрать последнюю страницу'));
      await tester.pumpAndSettle();
      expect(find.text('1 / 32'), findsOneWidget);
    },
  );
}
