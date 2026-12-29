import 'dart:async';
import 'dart:typed_data';

import 'package:artofficecraft_mobile/dictation/word_dictation_dialog.dart';
import 'package:artofficecraft_mobile/dictation/word_dictation_input.dart';
import 'package:artofficecraft_mobile/native/native_word_screen.dart';
import 'package:artofficecraft_mobile/ui/editor_tools.dart';
import 'package:artofficecraft_mobile/workspace/editor_launch.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'office_features_backend.dart';

class _WordBackend extends FeaturesBackend {
  _WordBackend(String text)
    : super({
        'paragraphs': [text],
        'tables': 0,
        'blocks': [
          {'block': 0, 'text': text, 'editable': true},
        ],
      });

  @override
  Future<Uint8List> edit(Uint8List bytes, Map<String, dynamic> request) async {
    expect(request['action'], 'paragraph');
    requests.add(request);
    final data = decode(bytes);
    final block = data['blocks'][request['block']];
    block['text'] = request['text'];
    data['paragraphs'] = [request['text']];
    return encode(data);
  }
}

class _Dictation implements WordDictationInput {
  _Dictation({this.installed = true, this.installError});
  final Object? installError;
  bool installed;
  final _result = Completer<String?>();
  final calls = <String>[];
  void Function(String)? partial;

  @override
  Future<({String modelName, int modelBytes, bool installed})> status() async =>
      (modelName: 'Test speech model', modelBytes: 14, installed: installed);

  @override
  Future<String?> listen({
    required void Function() onReady,
    required void Function(String) onPartial,
  }) async {
    calls.add('listen');
    partial = onPartial;
    onReady();
    return _result.future;
  }

  @override
  void stop() => _result.complete('new words');

  @override
  void cancel() {
    calls.add('cancel');
    if (!_result.isCompleted) _result.complete(null);
  }

  @override
  Future<void> close() async => cancel();

  @override
  Future<void> install(void Function(double?) onProgress) async {
    calls.add('install');
    onProgress(null);
    if (installError case final error?) throw error;
    installed = true;
  }

  @override
  Future<void> remove() async {}
}

void main() {
  testWidgets('First dictation start prepares the model and starts listening', (
    tester,
  ) async {
    final speech = _Dictation(installed: false);
    await tester.pumpWidget(
      MaterialApp(home: WordDictationDialog(input: speech)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Начать диктовку'));
    await tester.pumpAndSettle();
    expect(speech.calls, ['install', 'listen']);
    expect(find.text('Слушаю…'), findsOneWidget);
    expect(find.textContaining('Освободите место'), findsNothing);
  });

  testWidgets('Only a storage failure asks to free space', (tester) async {
    for (final error in [
      const FormatException('bad model'),
      WordDictationFailure.storageFull,
    ]) {
      final speech = _Dictation(installed: false, installError: error);
      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey(error),
          home: WordDictationDialog(input: speech),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Начать диктовку'));
      await tester.pumpAndSettle();
      expect(speech.calls, ['install']);
      expect(
        find.textContaining('Освободите место'),
        error == WordDictationFailure.storageFull
            ? findsOneWidget
            : findsNothing,
      );
    }
  });

  testWidgets(
    'Word inserts only the accepted dictation at the selection and can undo it',
    (tester) async {
      final speech = _Dictation();
      final backend = _WordBackend('Left old Right');
      await tester.pumpWidget(
        MaterialApp(
          home: NativeWordScreen(
            backend: backend,
            createDictationInput: (_) => speech,
            launch: EditorLaunch(bytes: await backend.create()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey(('word-paragraph', 0))));
      await tester.pumpAndSettle();
      final inline = find.byKey(const Key('word-inline-input'));
      tester.widget<TextField>(inline).controller!.selection =
          const TextSelection(baseOffset: 5, extentOffset: 8);
      final mic = find.byTooltip('Диктовка');
      expect(mic, findsOneWidget);
      expect(find.ancestor(of: mic, matching: find.byType(EditorToolPanel)), findsOneWidget);
      await tester.tap(mic);
      await tester.pumpAndSettle();
      expect(speech.calls, isEmpty);
      await tester.tap(find.text('Начать диктовку'));
      await tester.pumpAndSettle();
      expect(speech.calls, ['listen']);
      speech.partial!('new');
      await tester.pump();
      expect(find.text('new'), findsOneWidget);
      speech.partial!('new words');
      await tester.pump();
      expect(find.text('new'), findsNothing);
      expect(find.text('new words'), findsOneWidget);
      expect(backend.requests, isEmpty);
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Вставить'))
            .onPressed,
        isNull,
      );

      await tester.tap(find.text('Завершить диктовку'));
      await tester.pumpAndSettle();
      final preview = find.byKey(const Key('word-dictation-text'));
      expect(tester.widget<TextField>(preview).controller!.text, 'new words');
      expect(backend.requests, isEmpty);
      await tester.tap(find.text('Вставить'));
      await tester.pumpAndSettle();
      expect(backend.requests.single['text'], 'Left new words Right');
      expect(
        tester.widget<TextField>(inline).controller!.selection.baseOffset,
        14,
      );
      await tester.tap(find.byTooltip('Отменить'));
      await tester.pumpAndSettle();
      expect(backend.viewed!['paragraphs'], ['Left old Right']);
    },
  );

  testWidgets(
    'Closing Word dictation discards callbacks and leaves the document intact',
    (tester) async {
      final speech = _Dictation();
      final backend = _WordBackend('Existing text');
      await tester.pumpWidget(
        MaterialApp(
          home: NativeWordScreen(
            backend: backend,
            createDictationInput: (_) => speech,
            launch: EditorLaunch(bytes: await backend.create()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Диктовка'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Начать диктовку'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(speech.calls, ['listen', 'cancel']);
      speech.partial!('late result');
      await tester.pump();
      expect(backend.requests, isEmpty);
      expect(find.text('Existing text'), findsOneWidget);
      expect(find.text('late result'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
