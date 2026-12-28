import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:artofficecraft_mobile/native/native_deck_screen.dart';
import 'package:artofficecraft_mobile/native/native_pdf_screen.dart';
import 'package:artofficecraft_mobile/native/native_word_screen.dart';
import 'package:artofficecraft_mobile/native/native_grid_screen.dart';
import 'package:artofficecraft_mobile/native/pdf_page_renderer.dart';
import 'package:artofficecraft_mobile/ui/sheet_viewport.dart';
import 'package:artofficecraft_mobile/ui/page_reading.dart';
import 'package:artofficecraft_mobile/platform/application_storage.dart';
import 'package:artofficecraft_mobile/workspace/draft_store.dart';
import 'package:artofficecraft_mobile/workspace/live_document.dart';
import 'package:artofficecraft_mobile/workspace/editor_launch.dart';
import 'package:artofficecraft_mobile/workspace/editor_kind.dart';
import 'package:artofficecraft_mobile/workspace/workspace_store.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'office_features_backend.dart';
import 'pdf_session_lifetime_test.dart' show MemoryPdfRenderer;
import 'draft_test_io.dart';

class _BookRenderer extends MemoryPdfRenderer
    implements PdfInspectingPageRenderer {
  final FeaturesBackend backend;
  _BookRenderer(this.backend);
  @override
  Future<({int session, Map<String, dynamic>? summary})> openInspected(
    Uint8List pdf,
  ) async => (session: await open(pdf), summary: await backend.inspect(pdf));
}

class _Storage implements ApplicationStorage {
  @override
  Future<Directory> workspaceDirectory() async => throw UnimplementedError();
  @override
  Future<String?> readReadingMode(String format) async => 'continuous';
  @override
  Future<void> writeReadingMode(String format, String mode) async {}
}

void main() {
  for (final kind in EditorKind.values) {
    testWidgets(
      'Restores the saved position in the ${kind.name} editor after a restart',
      (tester) async {
        final pos = switch (kind) {
          EditorKind.word => {'anchor': 50, 'offset': 100.0, 'block': 50},
          EditorKind.excel => {
            'sheet': 1,
            'selected': 'F25',
            'zoom': 1.2,
            'x': -380.0,
            'y': -920.0,
          },
          EditorKind.slides => {'slide': 7},
          _ => {'page': 13, 'fraction': 0.35},
        };
        final backend = FeaturesBackend(switch (kind) {
          EditorKind.word => {
            'paragraphs': [for (var i = 0; i < 100; i++) 'line $i'],
            'tables': 0,
            'blocks': [
              for (var i = 0; i < 100; i++)
                {
                  'text': 'line $i',
                  'block': i,
                  'editable': true,
                  'align': 'left',
                  'runs': [
                    {'text': 'line $i'},
                  ],
                },
            ],
          },
          EditorKind.excel => {
            'sheets': [
              {'name': 'Sheet A', 'cells': {}},
              {
                'name': 'Sheet B',
                'cells': {
                  'F25': {'input': 'hello', 'display': 'hello'},
                },
              },
            ],
          },
          EditorKind.slides => {
            'width': 960,
            'height': 540,
            'slides': [
              for (var i = 0; i < 12; i++)
                {
                  'id': i,
                  'shapes': [
                    {
                      'id': i + 1,
                      'text': 'Slide $i',
                      'rect': {'x': 40, 'y': 40, 'w': 700, 'h': 130},
                    },
                  ],
                },
            ],
          },
          _ => {
            'pages': [
              for (var i = 0; i < 40; i++)
                {'width': 595, 'height': 842, 'rotation': 0},
            ],
          },
        });
        final bytes = await backend.create();
        final dir = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('test-resume-'),
        ))!;
        addTearDown(() => dir.delete(recursive: true));
        final name = 'file.${kind.extension}';
        final store = WorkspaceStore(directory: dir);
        await waitDraftIO(tester, () async {
          final old = WorkspaceStore(directory: dir);
          await old.load();
          await old.remember(kind, bytes, name, open: true, position: pos);
          await store.load();
        });
        final entry = store.files.single;
        final live = LiveDocument(store, kind, id: entry.id)
          ..position = entry.position;
        final draft = DraftSession(
          DraftStore(directory: dir),
          kind,
          live: live,
        );
        final launch = EditorLaunch(name: name, bytes: bytes);
        final loaded = Completer<void>();
        Future<void> remember(Uint8List b, String n) async {
          await live.start(b, n, existing: entry);
          loaded.complete();
        }

        final screen = switch (kind) {
          EditorKind.word => NativeWordScreen(
            backend: backend,
            draft: draft,
            launch: launch,
            onRemember: remember,
          ),
          EditorKind.excel => NativeGridScreen(
            backend: backend,
            draft: draft,
            launch: launch,
            onRemember: remember,
          ),
          EditorKind.slides => NativeDeckScreen(
            backend: backend,
            draft: draft,
            launch: launch,
            onRemember: remember,
          ),
          _ => NativePdfScreen(
            djvu: kind == EditorKind.djvu,
            backend: backend,
            draft: draft,
            renderer: _BookRenderer(backend),
            storage: _Storage(),
            launch: launch,
            onRemember: remember,
          ),
        };
        tester.view.physicalSize = const Size(393, 873);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        await tester.pumpWidget(MaterialApp(home: screen));
        await waitDraftIO(tester, () => loaded.future);
        await tester.pumpAndSettle();
        expect(live.ready, true);
        if (kind == EditorKind.word) {
          final v = tester
              .widgetList<CustomScrollView>(find.byType(CustomScrollView))
              .firstWhere((v) => v.center != null);
          expect(v.controller!.offset, closeTo(100, 1));
          expect(find.text('line 60'), findsOneWidget);
        } else if (kind == EditorKind.excel) {
          expect(find.text('F25'), findsWidgets);
          final view = tester.state<SheetViewportState>(
            find.byType(SheetViewport),
          );
          expect(view.zoom, closeTo(1.2, 0.01));
          expect(view.transform.value.storage[13], closeTo(-920, 1));
        } else if (kind == EditorKind.slides) {
          expect(find.text('Слайд 8 из 12'), findsOneWidget);
        } else {
          expect(find.text('Страница 14 из 40'), findsOneWidget);
          final state = tester.state<ContinuousPagesState>(
            find.byType(ContinuousPages),
          );
          // The reader starts 35% down the fourteenth page, after 13 page gaps.
          final width = tester.getSize(find.byType(ContinuousPages)).width - 16;
          expect(
            -state.transform.value.storage[13],
            closeTo(13.35 * width * 842 / 595 + 13 * 12, 1),
          );
          expect(live.position['fraction'], closeTo(.35, .01));
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await waitDraftIO(tester, draft.close);
      },
    );
  }
}
