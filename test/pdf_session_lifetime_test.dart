import 'dart:async';
import 'dart:convert';

import 'package:artofficecraft_mobile/native/document_backend.dart';
import 'package:artofficecraft_mobile/native/native_pdf_screen.dart';
import 'package:artofficecraft_mobile/native/pdf_page_renderer.dart';
import 'package:artofficecraft_mobile/workspace/editor_launch.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'loaded_editors_test.dart' show FakeDocumentBackend, setup;
import 'office_features_backend.dart';

void main() {
  testWidgets(
    'Fast swipes skip abandoned PDF previews and show cached pages immediately',
    (tester) async {
      final renderer = _PausedPdfRenderer();
      final backend = FeaturesBackend({
        'pages': List.generate(
          8,
          (_) => {'width': 595, 'height': 842, 'rotation': 0},
        ),
      });
      await setup(
        tester,
        const Size(393, 873),
        1,
        NativePdfScreen(
          backend: backend,
          renderer: renderer,
          launch: EditorLaunch(bytes: await backend.create()),
        ),
      );
      Future<void> swipe(double distance) async {
        await tester.drag(
          find.byKey(const Key('pdf-viewport')),
          Offset(distance, 0),
        );
        await tester.pump();
      }

      await swipe(-160);
      await swipe(-160);
      await swipe(-160);
      expect(find.text('Страница 4 из 8'), findsOneWidget);
      expect(renderer.pages, [0, 1]);

      renderer.resume.complete();
      await tester.pumpAndSettle();
      expect(renderer.pages, [0, 1, 3]);
      await swipe(160);
      await tester.pumpAndSettle();
      await swipe(-160);
      expect(find.text('Страница 4 из 8'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(renderer.pages, [0, 1, 3, 2]);
      expect(tester.takeException(), isNull);
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'Replacing a PDF render session closes the old document and disposes the current one',
    (tester) async {
      final renderer = MemoryPdfRenderer();
      await setup(
        tester,
        const Size(393, 873),
        1,
        NativePdfScreen(
          backend: FakeDocumentBackend(NativeDocumentKind.pdf),
          renderer: renderer,
          launch: const EditorLaunch(create: true),
        ),
      );
      expect(renderer.opened, 1);
      expect(renderer.closed, isEmpty);
      await tester.tap(find.text('Чтение'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Страницы'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Дублировать'));
      await tester.pumpAndSettle();
      expect(renderer.opened, 2);
      expect(renderer.closed, [1]);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(renderer.closed, [1, 2]);
      expect(tester.takeException(), isNull);
    },
  );
}

class _PausedPdfRenderer extends MemoryPdfRenderer {
  final pages = <int>[];
  final resume = Completer<void>();

  @override
  Future<Uint8List> render(int session, int page, {int width = 1000}) async {
    pages.add(page);
    if (page == 1) await resume.future;
    return super.render(session, page, width: width);
  }
}

// No Android channel: the editor only needs the renderer contract.
class MemoryPdfRenderer implements PdfPageRenderer {
  MemoryPdfRenderer({this.onRender});
  final void Function(int)? onRender;
  bool failNextOpen = false;
  @override
  bool get supportsOcr => true;
  int opened = 0;
  final closed = <int>[];
  final image = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
  );
  @override
  Future<int> open(Uint8List pdf) async {
    if (failNextOpen) {
      failNextOpen = false;
      throw StateError('Renderer open failed');
    }
    return ++opened;
  }

  @override
  Future<Uint8List> render(int session, int page, {int width = 1000}) async {
    onRender?.call(page);
    return image;
  }

  @override
  Future<PdfOcrResult> recognize(int session, int page) async =>
      (text: '', words: <PdfOcrWord>[]);
  @override
  Future<void> close(int session) async {
    closed.add(session);
  }
}
