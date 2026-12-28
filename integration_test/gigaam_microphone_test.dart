import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:artofficecraft_mobile/capture/structured_ocr.dart';
import 'package:artofficecraft_mobile/dictation/gigaam_dictation.dart';
import 'package:artofficecraft_mobile/platform/application_storage.dart';
import 'package:artofficecraft_mobile/platform/bundled_pdf_image_ocr.dart';
import 'package:artofficecraft_mobile/main.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('PaddleOCR reads bilingual text and positions offline', (
    tester,
  ) async {
    const storage = AndroidApplicationStorage();
    final folder = await storage.workspaceDirectory();
    final png = await File('${folder.path}/ocr-android.png').readAsBytes();
    final ocr = bundledPdfImageOcr(storage);
    List<double>? uprightFirstBox;
    for (final pass in ['cold', 'warm']) {
      final elapsed = Stopwatch()..start();
      final result = await ocr.recognize(png);
      debugPrint('PP-OCRv6 $pass: ${elapsed.elapsedMilliseconds} ms');
      expect(result.text, contains('ПРОВЕРКА ТЕКСТА'));
      expect(result.text, contains('OFFLINE TEST'));
      expect(result.words, isNotEmpty);
      uprightFirstBox = result.words.first.rect;
    }

    final codec = await ui.instantiateImageCodec(png);
    final source = (await codec.getNextFrame()).image;
    codec.dispose();
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder)
      ..translate(source.height.toDouble(), 0)
      ..rotate(math.pi / 2)
      ..drawImage(source, ui.Offset.zero, ui.Paint());
    final picture = recorder.endRecording();
    final sideways = await picture.toImage(source.height, source.width);
    picture.dispose();
    final encoded = (await sideways.toByteData(
      format: ui.ImageByteFormat.png,
    ))!;
    sideways.dispose();
    final elapsed = Stopwatch()..start();
    final result = await ocr.recognize(encoded.buffer.asUint8List());
    debugPrint('PP-OCRv6 sideways: ${elapsed.elapsedMilliseconds} ms');
    expect(result.text, contains('ПРОВЕРКА ТЕКСТА'));
    expect(result.text, contains('OFFLINE TEST'));
    final [left, top, right, bottom] = uprightFirstBox!;
    final expected = [1 - bottom, left, 1 - top, right];
    for (var i = 0; i < expected.length; i++) {
      expect(result.words.first.rect[i], closeTo(expected[i], 0.02));
    }

    final photoRecorder = ui.PictureRecorder();
    ui.Canvas(photoRecorder)
      ..drawColor(const Color(0xff3c3833), BlendMode.src)
      ..translate(150, 85)
      ..transform(
        (Matrix4.identity()
              ..setEntry(3, 0, 0.00011)
              ..setEntry(3, 1, -0.00014))
            .storage,
      )
      ..drawImage(source, ui.Offset.zero, ui.Paint());
    final photoPicture = photoRecorder.endRecording();
    final photo = await photoPicture.toImage(1250, 630);
    photoPicture.dispose();
    source.dispose();
    final photoPng = (await photo.toByteData(format: ui.ImageByteFormat.png))!;
    photo.dispose();
    final text = await ocr.recognizePhoto(photoPng.buffer.asUint8List());
    expect(text, contains('ПРОВЕРКА ТЕКСТА'));
    expect(text, contains('OFFLINE TEST'));
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets(
    'The scanner opens and takes a picture with the Android camera offline',
    (tester) async {
      await tester.pumpWidget(const OmnialldocApp(initialLanguage: 'ru'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Распознавание'));
      final shutter = find.widgetWithText(FilledButton, 'Снять документ');
      final limit = DateTime.now().add(const Duration(seconds: 25));
      while (shutter.evaluate().isEmpty ||
          tester.widget<FilledButton>(shutter).onPressed == null) {
        if (DateTime.now().isAfter(limit)) {
          fail('The scanner did not start streaming from the Android camera');
        }
        await tester.pump(const Duration(milliseconds: 150));
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.byType(AndroidView), findsOneWidget);
      await tester.tap(shutter);
      final review = find.byKey(const Key('capture-reviewed-text'));
      final captureLimit = DateTime.now().add(const Duration(minutes: 2));
      while (review.evaluate().isEmpty) {
        if (DateTime.now().isAfter(captureLimit)) {
          fail('The scanner did not load the captured photo into review');
        }
        await tester.pump(const Duration(milliseconds: 150));
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
      expect(find.byType(AndroidView), findsNothing);
      await tester.tap(find.byTooltip('Закрыть'));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );

  testWidgets('Android microphone supplies PCM and GigaAM loads on device', (
    tester,
  ) async {
    final input = GigaAmDictation(const AndroidApplicationStorage());
    addTearDown(input.close);
    await input.install((_) {});
    expect((await input.status()).installed, isTrue);

    var started = false;
    final preview = Completer<void>();
    final recording = input.listen(
      onReady: () => started = true,
      onPartial: (_) {
        if (!preview.isCompleted) preview.complete();
      },
    );
    // The emulator can supply silence. A preview signal still requires
    // captured PCM and a loaded native model.
    await Future.any<void>([
      preview.future,
      recording.then((_) {
        if (!preview.isCompleted) {
          throw StateError('Microphone stopped before it supplied PCM');
        }
      }),
    ]).timeout(const Duration(seconds: 60));
    expect(started, isTrue);
    // Silence can be supplied by an emulator, but the session must survive
    // beyond one model window until the caller explicitly stops recording.
    await Future.any<void>([
      Future<void>.delayed(const Duration(seconds: 30)),
      recording.then((_) => throw StateError('Dictation stopped by itself')),
    ]);
    input.stop();
    expect(await recording.timeout(const Duration(seconds: 30)), isNotNull);
  }, timeout: const Timeout(Duration(minutes: 7)));

  testWidgets(
    'RussianDocsOCR reads the available synthetic templates offline',
    (tester) async {
      addTearDown(closeStructuredOcr);
      final workspace = await const AndroidApplicationStorage()
          .workspaceDirectory();
      const fixtures = {
        '2_SYN_BIRTHCERT_2010.jpg': (
          'BIRTHCERT_1998',
          ['БОРИСОВА', 'АНАСТАСИЯ АЛЕКСЕЕВНА', '22.06.2010'],
        ),
        '1_SYN_BIRTHCERT_2020.jpg': (
          'BIRTHCERT_2018',
          ['КАЗАКОВ', 'ЛЕОНИД ВАДИМОВИЧ', '15.10.2020'],
        ),
      };
      for (final fixture in fixtures.entries) {
        final photo = await File('${workspace.path}/${fixture.key}')
            .readAsBytes();
        final document = await readStructuredDocument(photo);
        final (type, expected) = fixture.value;
        expect(document?.type, type);
        final values = document!.fields.map((field) => field.value);
        expect(values, containsAll(expected));
        expect(values.length, greaterThanOrEqualTo(8));
      }
      const types = [
        'INN_2017',
        'VISARUS_ALL',
        'INTPASSPORTADDR_ALL',
        'MIGRATIONCARD_ALL',
        'SNILS_1996',
        'STS_1996',
        'STS_2019',
        'STSBACK_1996',
        'STSBACK_2019',
      ];
      for (final type in types) {
        final photo = await File('${workspace.path}/synth_01_$type.jpg')
            .readAsBytes();
        final document = await readStructuredDocument(photo);
        expect(document?.type, type, reason: type);
        expect(document?.fields, isNotEmpty, reason: type);
        debugPrint('RussianDocsOCR $type: ${document!.fields.length} fields');
      }
    },
    timeout: const Timeout(Duration(minutes: 7)),
  );
}
