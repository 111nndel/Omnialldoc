import 'dart:convert';
import 'dart:typed_data';

import 'package:artofficecraft_mobile/native/document_backend.dart';
import 'package:artofficecraft_mobile/workspace/editor_launch.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:artofficecraft_mobile/native/native_deck_screen.dart';
import 'package:artofficecraft_mobile/ui/document_color_settings.dart';
import 'package:artofficecraft_mobile/ui/editor_tools.dart';

class PictureDeck implements DocumentBackend, DocumentImages {
  final edits = <Map<String, dynamic>>[];
  final requests = <int, int>{};
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
  );

  @override
  Future<Uint8List> create([String text = '']) async => Uint8List(1);

  @override
  Future<Map<String, dynamic>> inspect(Uint8List bytes) async => {
    'slides': [
      {
        'shapes': [
          for (var i = 0; i < 15; i++)
            {
              'id': i + 1,
              'movable': true,
              'imageId': i + 100,
              'rect': {
                'x': (i % 5) * 160,
                'y': (i ~/ 5) * 160,
                'w': 150,
                'h': 150,
              },
            },
        ],
      },
    ],
  };

  @override
  Future<Uint8List> image(Uint8List bytes, int slide, int media) async {
    requests.update(media, (count) => count + 1, ifAbsent: () => 1);
    return png;
  }

  @override
  Future<Uint8List> edit(Uint8List bytes, Map<String, dynamic> request) async {
    edits.add(request);
    return Uint8List.fromList([1]);
  }
}

void main() {
  testWidgets('aligning a shape changes one axis on a narrow screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final deck = PictureDeck();
    await tester.pumpWidget(
      MaterialApp(
        home: NativeDeckScreen(
          backend: deck,
          launch: EditorLaunch(bytes: await deck.create()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('deck-object-editing')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('deck-object-0-7')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('deck-object-align')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('По центру горизонтали'));
    await tester.pumpAndSettle();
    expect(deck.edits.single, {
      'action': 'transform_shape',
      'shape': 7,
      'slide': 0,
      'x': 405.0,
      'y': 160.0,
      'w': 150.0,
      'h': 150.0,
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('a dark slide keeps the original picture rendering', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(393, 873);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final backend = PictureDeck();
    final colors = DocumentColorSettings(initial: true);
    addTearDown(colors.dispose);
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) =>
            DocumentColorScope(settings: colors, child: child!),
        home: NativeDeckScreen(
          backend: backend,
          launch: EditorLaunch(bytes: await backend.create()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final pictures = find.byType(Image);
    expect(pictures, findsWidgets);
    expect(
      find.ancestor(of: pictures, matching: find.byType(ColorFiltered)),
      findsNothing,
    );
    final viewer = find.byKey(const Key('deck-viewport'));
    expect(
      tester
          .widgetList<Container>(
            find.descendant(of: viewer, matching: find.byType(Container)),
          )
          .any(
            (container) =>
                container.color != null &&
                container.color!.computeLuminance() < .1,
          ),
      isTrue,
    );
  });

  testWidgets(
    'PPTX displays more than twelve embedded pictures and reuses mounted futures',
    (tester) async {
      final deck = PictureDeck();
      final bytes = await deck.create();
      Widget app() => MaterialApp(
        home: NativeDeckScreen(
          backend: deck,
          launch: EditorLaunch(bytes: bytes),
        ),
      );
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      expect(
        deck.requests.keys,
        containsAll(List.generate(15, (i) => i + 100)),
      );
      expect(find.byType(Image), findsAtLeastNWidgets(15));

      await tester.tap(find.byKey(const Key('deck-object-editing')));
      await tester.pumpAndSettle();
      final counts = Map.of(deck.requests);
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      expect(deck.requests, counts);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('DeckCraft reports unavailable native operations', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: NativeDeckScreen()));
    expect(find.textContaining('Rust недоступен'), findsWidgets);
    final menu = tester.widget<EditorFileMenu>(find.byType(EditorFileMenu));
    expect(menu.onSave, isNull);
    await tester.tap(find.byTooltip('Меню файла'));
    await tester.pumpAndSettle();
    expect(find.text('Открыть презентацию'), findsNothing);
    expect(find.text('Новый файл'), findsNothing);
  });
}
