import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'capture_data.dart';

final _heading = RegExp(r'[PР][NHН][RК][UVУ][S5](?=[A-ZА-ЯЁ0-9<])');
final _numberLine = RegExp(
  r'^(\d{10}RUS\d{7}[MF])<{2,10}(\d{13})<{0,2}(\d{2})$',
);
final _letters = RegExp(r'^[' + _cler + r'<]+$');
final _separator = RegExp(r'<+');
final _td3Header = RegExp(r'^P[A-Z<][A-Z]{3}([A-Z<]{3,39})$');
final _td3Data = RegExp(
  r'^([A-Z0-9<]{9})([0-9])([A-Z]{3})([0-9]{6})([0-9])[MFX<]'
  r'([0-9]{6})([0-9])([A-Z0-9<]{14})([0-9<])([0-9])$',
);
const _cler = 'ABVGDE2JZIQKLMNOPRSTUFHC34WXY9678';
const _cyrillic = 'АБВГДЕЁЖЗИЙКЛМНОПРСТУФХЦЧШЩЪЫЬЭЮЯ';

bool looksLikeRussianPassport(String text) {
  final compact = text.toUpperCase().replaceAll(RegExp(r'\s+'), '');
  if (!compact.contains('<<')) return false;
  return _heading.hasMatch(compact) ||
      (RegExp(r'<{4,}').hasMatch(compact) &&
          RegExp(r'\d{8,}').hasMatch(compact));
}

bool looksLikePassport(String text) =>
    looksLikeRussianPassport(text) ||
    RegExp(r'[PР]<[A-ZА-Я]{3}[A-ZА-Я]{2,}<<')
        .hasMatch(text.toUpperCase().replaceAll(RegExp(r'\s+'), ''));

List<CaptureField> parsePassportMrz(String text) {
  final russian = parseRussianPassportMrz(text);
  if (russian.isNotEmpty) return russian;

  final lines = text
      .toUpperCase()
      .split('\n')
      .map((line) => line.replaceAll(RegExp(r'\s+'), ''));
  // The full photo can also contain an all-letter heading such as
  // "PASSPORT UNITED STATES OF AMERICA". Require an MRZ separator so it
  // cannot become the name or make a valid header look ambiguous.
  final headers = lines
      .where((line) => line.contains('<') && _td3Header.hasMatch(line))
      .toSet();
  if (headers.length != 1) return const [];
  final header = _td3Header.firstMatch(headers.single)!;
  final name = header[1]!.split(_separator).where((part) => part.isNotEmpty);
  if (name.isEmpty) return const [];
  final data = lines
      .map((line) {
        // Consecutive empty personal-number characters can merge during OCR.
        final emptyTail = RegExp(r'^(.{28})(<{1,14})([0<][0-9])$')
            .firstMatch(line);
        return emptyTail == null
            ? line
            : '${emptyTail[1]}${'<' * 14}${emptyTail[3]}';
      })
      .map(_td3Data.firstMatch)
      .nonNulls
      .where((row) {
        final optional = row[8]!;
        return _check(row[1]!, row[2]!) &&
            _check(row[4]!, row[5]!) &&
            _check(row[6]!, row[7]!) &&
            (row[9] == '<'
                ? optional == '<' * 14
                : _check(optional, row[9]!)) &&
            _check(
              '${row[1]}${row[2]}${row[4]}${row[5]}${row[6]}${row[7]}${row[8]}${row[9]}',
              row[10]!,
            );
      })
      .map((row) => row.group(0)!)
      .toSet();
  if (data.length != 1) return const [];
  final row = _td3Data.firstMatch(data.single)!;
  final birth = _date(row[4]!);
  final expires = _date(row[6]!);
  final number = row[1]!.replaceAll('<', '');
  if (birth == null || expires == null || number.isEmpty) return const [];
  return [
    CaptureField('ФИО', name.join(' '), needsReview: true),
    CaptureField(
      'Номер',
      number,
      id: 'Licence_number',
      needsReview: RegExp(r'[A-Z]').hasMatch(number),
    ),
    CaptureField('Дата рождения', birth, id: 'Birth_date'),
    CaptureField('Действителен до', expires, id: 'Expiration_date'),
    CaptureField('Государство выдачи', headers.single.substring(2, 5)),
  ];
}

/// The lower line of the domestic passport is accepted only when all of
/// its printed control digits agree, including the composite digit.
List<CaptureField> parseRussianPassportMrz(String text) {
  final lines = [
    for (final line in text.toUpperCase().split('\n'))
      line.replaceAll(RegExp(r'\s+'), ''),
  ];
  // The format fixes where the filler characters go. OCR often merges
  // adjacent fillers, but named fields and all check digits must be present.
  final candidates = lines
      .map(_numberLine.firstMatch)
      .nonNulls
      .map((match) => '${match[1]}<<<<<<<${match[2]}<${match[3]}')
      .where((line) {
        return _check(line.substring(0, 9), line[9]) &&
            _check(line.substring(13, 19), line[19]) &&
            _check(line.substring(28, 42), line[42]) &&
            _check(
              line.substring(0, 10) +
                  line.substring(13, 20) +
                  line.substring(21, 43),
              line[43],
            );
      })
      .toSet();
  if (candidates.length != 1) return const [];

  final line = candidates.single;
  final birth = _date(line.substring(13, 19));
  final issue = _date(line.substring(29, 35));
  if (birth == null || issue == null) return const [];
  final subdivision = line.substring(35, 41);
  // The name line has no checksum. Explicitly show it as a field to verify.
  final names = lines
      .where((part) => part.startsWith('PNRUS') && part.length <= 44)
      .map((part) => _name(part.substring(5).split(RegExp(r'<{3,}')).first))
      .nonNulls
      .toSet();
  return [
    CaptureField(
      'ФИО',
      names.length == 1 ? names.single : '',
      needsReview: true,
    ),
    CaptureField(
      'Серия',
      line.substring(0, 3) + line[28],
      id: 'Licence_number',
    ),
    CaptureField('Номер', line.substring(3, 9), id: 'Licence_number'),
    CaptureField('Дата рождения', birth, id: 'Birth_date'),
    CaptureField('Дата выдачи', issue, id: 'Issue_date'),
    CaptureField(
      'Код подразделения',
      '${subdivision.substring(0, 3)}-${subdivision.substring(3)}',
      id: 'Issue_organisation_code',
    ),
  ];
}

/// Preserve nonempty MRZ values and add the labeled fields read from the photo.
List<CaptureField> completePassportFields(
  List<CaptureField> mrz,
  List<CaptureField> visual,
) {
  final mrzIds = {
    for (final field in mrz)
      if (field.value.trim().isNotEmpty && field.id != null) field.id,
  };
  return [
    for (final field in mrz)
      if (field.value.trim().isNotEmpty) field,
    for (final field in visual)
      if (!mrzIds.contains(field.id)) field,
  ];
}

bool _check(String data, String digit) {
  const weights = [7, 3, 1];
  var sum = 0;
  for (final (index, value) in data.codeUnits.indexed) {
    final number = value == 60
        ? 0
        : value >= 65
        ? value - 55
        : value - 48;
    sum += number * weights[index % 3];
  }
  return sum % 10 == int.parse(digit);
}

String? _date(String yymmdd) {
  final yy = yymmdd.substring(0, 2);
  final mm = yymmdd.substring(2, 4);
  final dd = yymmdd.substring(4);
  final month = int.parse(mm);
  final day = int.parse(dd);
  final calendar = DateTime.utc(2000 + int.parse(yy), month, day);
  if (calendar.month != month || calendar.day != day) return null;
  // MRZ stores two year digits and has no unambiguous century marker.
  return '$dd.$mm.$yy';
}

String? _name(String data) {
  data = data.replaceAll('0', 'O').replaceAll('1', 'I').replaceAll('5', 'S');
  if (!_letters.hasMatch(data) || !data.contains('<<')) return null;
  final parts = data
      .split(_separator)
      .where((part) => part.isNotEmpty)
      .toList();
  if (parts.length < 2) return null;
  return parts
      .map(
        (part) => part.split('').map((c) => _cyrillic[_cler.indexOf(c)]).join(),
      )
      .join(' ');
}

/// Try the lower strip of a portrait photo from a full spread or a close-up.
/// The app's OCR adapter owns the models and never sends this crop to a server.
Future<List<CaptureField>> recognizePassportPhoto(
  Uint8List png,
  Future<String> Function(Uint8List) recognize,
) async {
  final codec = await ui.instantiateImageCodec(png);
  try {
    final frame = await codec.getNextFrame();
    try {
      final source = frame.image;
      final results = <List<CaptureField>>[];
      for (final (top, scale) in [(.81, 2), (.85, 3), (.70, 2)]) {
        final crop = ui.Rect.fromLTRB(
          (.015 * source.width).roundToDouble(),
          (top * source.height).roundToDouble(),
          (.985 * source.width).roundToDouble(),
          (.966 * source.height).roundToDouble(),
        );
        if (crop.width < 1 || crop.height < 1) continue;
        final width = math.min(2600, (crop.width * scale).round());
        final height = math.max(1, (crop.height * width / crop.width).round());
        if (height > 1500 || width * height > 4200000) continue;
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder).drawImageRect(
          source,
          crop,
          ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
          ui.Paint()..filterQuality = ui.FilterQuality.high,
        );
        final picture = recorder.endRecording();
        try {
          final strip = await picture.toImage(width, height);
          try {
            final bytes = await strip.toByteData(
              format: ui.ImageByteFormat.png,
            );
            if (bytes == null) continue;
            final result = parsePassportMrz(
              await recognize(
                bytes.buffer.asUint8List(
                  bytes.offsetInBytes,
                  bytes.lengthInBytes,
                ),
              ),
            );
            if (result.isNotEmpty) {
              results.add(result);
              if (result.any(
                (field) => field.label == 'ФИО' && field.value.isNotEmpty,
              )) {
                break;
              }
            }
          } finally {
            strip.dispose();
          }
        } finally {
          picture.dispose();
        }
      }
      if (results.isEmpty) return const [];
      final numeric = results.first
          .where((field) => field.label != 'ФИО')
          .map((field) => field.value)
          .join('|');
      for (final result in results.skip(1)) {
        if (result
                .where((field) => field.label != 'ФИО')
                .map((field) => field.value)
                .join('|') !=
            numeric) {
          return const [];
        }
      }
      return results.last;
    } finally {
      frame.image.dispose();
    }
  } finally {
    codec.dispose();
  }
}
