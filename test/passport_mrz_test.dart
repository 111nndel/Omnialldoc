import 'dart:convert';

import 'package:artofficecraft_mobile/capture/capture_screen.dart';
import 'package:artofficecraft_mobile/platform/application_storage.dart';
import 'package:material_ui/material_ui.dart';
import 'package:artofficecraft_mobile/capture/capture_data.dart';
import 'package:artofficecraft_mobile/capture/passport_mrz.dart';
import 'package:flutter_test/flutter_test.dart';

String digit(String value) {
  const weights = [7, 3, 1];
  var sum = 0;
  for (final (i, char) in value.split('').indexed) {
    final numeric =
        int.tryParse(char) ?? (char == '<' ? 0 : char.codeUnitAt(0) - 55);
    sum += numeric * weights[i % 3];
  }
  return '${sum % 10}';
}

void main() {
  final heading = 'PNRUSTESTOV<<IVAN<TESTOVI3'.padRight(44, '<');
  const number = '001000123', born = '010405', extra = '7230412111002<';
  final a = number + digit(number);
  final b = born + digit(born);
  final c = '<' * 7 + extra + digit(extra);
  final line = '${a}RUS${b}M$c${digit(a + b + c)}';

  testWidgets(
    'Validated foreign passport keeps corrected fields without a domestic scan',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(410, 1150));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final photo = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      );
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CaptureScreen(
              storage: const AndroidApplicationStorage(),
              openFile: (_, _, _) async {},
              recoveredPhoto: photo,
              recognizePhoto: (_) async {
                calls++;
                return 'P<UTOERIKSSON<<ANNA<MARIA<<<<<<<<<<<<<<<<<<<\nL898902C36UTO7408122F1204159ZE184226B<<<<<10';
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('ERIKSSON ANNA MARIA'), findsOneWidget);
      expect(find.text('Дополнить поля'), findsNothing);
      expect(find.textContaining('Поля не найдены'), findsNothing);
      await tester.enterText(
        find.byType(TextFormField).first,
        'ANNA MARIA ERIKSSON',
      );
      await tester.tap(find.text('Текст'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Поля документа'));
      await tester.pumpAndSettle();
      expect(find.text('ANNA MARIA ERIKSSON'), findsOneWidget);
      expect(calls, 1);
    },
  );

  test('validated domestic passport becomes separate literal-valued fields', () {
    final fields = parseRussianPassportMrz('$heading\n$line');
    expect(
      {for (final field in fields) field.label: field.value},
      {
        'ФИО': 'ТЕСТОВ ИВАН ТЕСТОВИЧ',
        'Серия': '0017',
        'Номер': '000123',
        'Дата рождения': '05.04.01',
        'Дата выдачи': '12.04.23',
        'Код подразделения': '111-002',
      },
    );
    expect(fields.first.needsReview, isTrue);
    final collapsedFillers =
        '${line.substring(0, 21)}<<<<${line.substring(28, 41)}${line.substring(42)}';
    expect(
      parseRussianPassportMrz('$heading\n$collapsedFillers')
          .map((f) => f.value),
      fields.map((f) => f.value),
    );
  });

  test(
    'visual fields complete a passport without replacing the MRZ number',
    () {
      final mrz = parseRussianPassportMrz('$heading\n$line');
      final fields = completePassportFields(mrz, const [
        CaptureField('Номер документа', '0017 000128', id: 'Licence_number'),
        CaptureField('Место рождения', 'ТЕСТОВЫЙ ГОРОД', id: 'Birth_place_ru'),
        CaptureField(
          'Кем выдан',
          'ТЕСТОВОЕ УПРАВЛЕНИЕ',
          id: 'Issue_organization_ru',
        ),
      ]);
      final data = CaptureData(fields: fields);
      expect(data.rows(fieldColumn: 'Поле', valueColumn: 'Значение'), [
        ['Поле', 'Значение'],
        ['ФИО', 'ТЕСТОВ ИВАН ТЕСТОВИЧ'],
        ['Серия', '0017'],
        ['Номер', '000123'],
        ['Дата рождения', '05.04.01'],
        ['Дата выдачи', '12.04.23'],
        ['Код подразделения', '111-002'],
        ['Место рождения', 'ТЕСТОВЫЙ ГОРОД'],
        ['Кем выдан', 'ТЕСТОВОЕ УПРАВЛЕНИЕ'],
      ]);
      expect(data.documentText, contains('Кем выдан: ТЕСТОВОЕ УПРАВЛЕНИЕ'));
    },
  );

  test(
    'mixed alphabet noise and altered control digits do not export a passport',
    () {
      expect(looksLikeRussianPassport('PNRUS\nTESTOV<<<<'), isTrue);
      for (final position in [0, 9, 19, 29, 42, 43]) {
        final corrupt = line.replaceRange(
          position,
          position + 1,
          line[position] == '0' ? '1' : '0',
        );
        expect(parseRussianPassportMrz('$heading\n$corrupt'), isEmpty);
      }
      expect(parseRussianPassportMrz(line.substring(0, 41)), isEmpty);
      expect(parseRussianPassportMrz('$heading\n$line').length, 6);
    },
  );

  test('ICAO passports expose checked fields and keep names reviewable', () {
    final header = 'P<GBRSMITH<<ALICE'.padRight(44, '<');
    final number = 'AB1000123';
    final birth = '930417';
    final expiry = '321014';
    final empty = '<' * 14;
    final document = number + digit(number);
    final birthChecked = birth + digit(birth);
    final expiresChecked = expiry + digit(expiry);
    final finalDigit = digit('$document$birthChecked$expiresChecked${empty}0');
    final data =
        '${document}GBR${birthChecked}M$expiresChecked${empty}0$finalDigit';
    final lines = '$header\n$data';
    expect(looksLikePassport(lines), isTrue);
    final fields = parsePassportMrz(lines);
    const caption = 'PASSPORT UNITED STATES OF AMERICA';
    expect(parsePassportMrz('$caption\n$data'), isEmpty);
    expect(parsePassportMrz('$caption\n$lines').first.value, 'SMITH ALICE');
    expect(parsePassportMrz('P<GBRDOE<<ALICE\n$lines'), isEmpty);
    expect(
      {for (final field in fields) field.label: field.value},
      {
        'ФИО': 'SMITH ALICE',
        'Номер': number,
        'Дата рождения': '17.04.93',
        'Действителен до': '14.10.32',
        'Государство выдачи': 'GBR',
      },
    );
    expect(fields.first.needsReview, isTrue);
    expect(
      fields.singleWhere((field) => field.label == 'Номер').needsReview,
      isTrue,
    );
    final mergedFillers = data.replaceFirst(empty, '<<');
    expect(
      parsePassportMrz('$header\n$mergedFillers').map((field) => field.value),
      fields.map((field) => field.value),
    );
    for (final index in [0, 9, 19, 27, 42, 43]) {
      final replacement = index == 0 ? 'B' : (data[index] == '0' ? '1' : '0');
      final damaged = data.replaceRange(index, index + 1, replacement);
      expect(parsePassportMrz('$header\n$damaged'), isEmpty);
    }
  });
}
