import 'dart:typed_data';

import 'package:artofficecraft_mobile/native/picture_panel.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Picture size, cancelled picker and PDF image edits', (
    tester,
  ) async {
    Uint8List? bytes;
    final edits = <Map<String, dynamic>>[];
    var loads = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PicturePanel(
            apply: (request) async => edits.add(request),
            pick: () async => bytes,
            listImages: () async {
              loads++;
              return {
                'images': [
                  {'id': 2, 'width': 50, 'height': 70},
                ],
              };
            },
          ),
        ),
      ),
    );
    final insert = find.byKey(const Key('choose-picture'));
    await tester.tap(insert);
    await tester.pumpAndSettle();
    expect(edits, isEmpty);
    bytes = Uint8List.fromList([1, 2, 3]);
    await tester.tap(find.text('75%'));
    await tester.pumpAndSettle();
    await tester.tap(insert);
    await tester.pumpAndSettle();
    expect(edits.single, {
      'action': 'insert_picture',
      'png': bytes,
      'widthPercent': 75,
    });
    expect(loads, 0);
    await tester.tap(find.text('Изображения на странице'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Повернуть на 90°'));
    await tester.pumpAndSettle();
    expect(loads, 1);
    expect(edits.last, {
      'action': 'edit_picture',
      'image': 2,
      'operation': 'turn',
    });
    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Удалить'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(edits, hasLength(2));
  });
}
