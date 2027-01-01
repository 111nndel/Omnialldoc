import 'dart:convert';
import 'dart:io';

import 'package:artofficecraft_mobile/native/document_backend.dart';
import 'package:artofficecraft_mobile/native/native_deck_screen.dart';
import 'package:artofficecraft_mobile/native/native_grid_screen.dart';
import 'package:artofficecraft_mobile/native/native_pdf_screen.dart';
import 'package:artofficecraft_mobile/native/native_word_screen.dart';
import 'package:artofficecraft_mobile/native/pdf_page_renderer.dart';
import 'package:artofficecraft_mobile/platform/document_files.dart';
import 'package:artofficecraft_mobile/platform/document_origin.dart';
import 'package:artofficecraft_mobile/ui/editor_tools.dart';
import 'package:artofficecraft_mobile/workspace/editor_kind.dart';
import 'package:artofficecraft_mobile/workspace/editor_launch.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'loaded_editors_test.dart' show FakeDocumentBackend, setup;
import 'office_features_backend.dart' show FeaturesBackend;
import 'pdf_session_lifetime_test.dart' show MemoryPdfRenderer;

class _Files implements DocumentFiles, ShareDocumentFiles {
  @override
  bool get supportsSharing => true;
  Uint8List? snapshot;
  EditorKind? sharedKind;
  int saves = 0;
  @override
  Future<void> share({
    required EditorKind kind,
    required Uint8List bytes,
    required String name,
  }) async {
    snapshot = bytes;
    sharedKind = kind;
  }

  @override
  Future<String?> open(EditorKind kind) => throw StateError('Unexpected open');
  @override
  Future<String?> save({
    required EditorKind kind,
    required Uint8List bytes,
    required String name,
  }) async {
    saves++;
    return null;
  }
}

class _Djvu extends MemoryPdfRenderer implements PdfInspectingPageRenderer {
  @override
  Future<({int session, Map<String, dynamic>? summary})> openInspected(
    Uint8List pdf,
  ) async => (
    session: await open(pdf),
    summary: {
      'canCopy': true,
      'pages': [
        {'width': 595, 'height': 842},
      ],
    },
  );
}

Future<void> _share(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Меню файла'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Поделиться копией'));
  await tester.pumpAndSettle();
  expect(find.byTooltip('Меню файла'), findsOneWidget);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Snapshots are separate, typed, bounded and cleaned up on chooser failure',
    () async {
      final dir = await Directory.systemTemp.createTemp('share-test-');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() async {
        messenger.setMockMethodCallHandler(documentChannel, null);
        await dir.delete(recursive: true);
      });
      final copies = <String>[];
      var fail = false;
      String? mime;
      messenger.setMockMethodCallHandler(documentChannel, (call) async {
        if (call.method == 'shareDirectory') return dir.path;
        expect(call.method, 'shareFile');
        copies.add(call.arguments['path'] as String);
        mime = call.arguments['mime'] as String;
        if (fail) throw PlatformException(code: 'SHARE');
        return null;
      });
      const files = MobileDocumentFiles();
      for (final kind in [...EditorKind.values, EditorKind.word]) {
        final bytes = Uint8List.fromList([copies.length, 0, 255]);
        await files.share(
          kind: kind,
          bytes: bytes,
          name: '../../test\\Отчёт.csv',
        );
        final file = File(copies.last);
        expect(file.parent.parent.path, dir.path);
        expect(file.parent.uri.pathSegments, contains(startsWith('copy-')));
        expect(file.path, endsWith('/Отчёт.${kind.extension}'));
        expect(mime, kind.mimeType);
        expect(await file.readAsBytes(), bytes);
      }
      expect(copies.first, isNot(copies.last));
      expect(await File(copies.first).readAsBytes(), [0, 0, 255]);
      final long = sharedFilename('😀' * 100 + '.xls', EditorKind.excel);
      expect(utf8.encode(long).length, lessThan(256));
      expect(long, endsWith('.xlsx'));
      expect(sharedFilename('..', EditorKind.pdf), 'Document.pdf');
      expect(sharedFilename('A\u202eB?.txt', EditorKind.word), 'A_B_.docx');
      await expectLater(
        files.share(kind: EditorKind.word, bytes: Uint8List(0), name: 'Empty'),
        throwsFormatException,
      );
      fail = true;
      await expectLater(
        files.share(kind: EditorKind.pdf, bytes: Uint8List(1), name: 'File'),
        throwsA(isA<PlatformException>()),
      );
      expect(await File(copies.last).parent.exists(), isFalse);
      expect(await File(copies.first).exists(), isTrue);
    },
  );

  testWidgets(
    'Sharing commits current typing without saving or closing the document',
    (tester) async {
      final files = _Files();
      await setup(
        tester,
        const Size(393, 820),
        1,
        NativeWordScreen(
          files: files,
          backend: FakeDocumentBackend(NativeDocumentKind.word),
          launch: const EditorLaunch(create: true),
        ),
      );
      await tester.tap(find.text('Проверяемый абзац'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('word-inline-input')),
        'Свежие слова',
      );
      await tester.pump();
      await _share(tester);
      expect(jsonDecode(utf8.decode(files.snapshot!))['text'], 'Свежие слова');
      expect(files.sharedKind, EditorKind.word);
      expect(files.saves, 0);
      expect(find.text('Свежие слова'), findsOneWidget);
    },
  );

  for (final kind in [EditorKind.excel, EditorKind.slides]) {
    testWidgets(
      'Share the active $kind file without changing the save target',
      (tester) async {
        final files = _Files();
        const launch = EditorLaunch(create: true);
        final backend = FakeDocumentBackend(
          kind == EditorKind.excel
              ? NativeDocumentKind.grid
              : NativeDocumentKind.deck,
        );
        await setup(
          tester,
          const Size(393, 820),
          1,
          kind == EditorKind.excel
              ? NativeGridScreen(files: files, backend: backend, launch: launch)
              : NativeDeckScreen(
                  files: files,
                  backend: backend,
                  launch: launch,
                ),
        );
        await _share(tester);
        expect(files.sharedKind, kind);
        expect(files.snapshot, backend.bytes());
        expect(files.saves, 0);
      },
    );
  }

  for (final kind in [EditorKind.pdf, EditorKind.djvu]) {
    for (final allowed in [true, if (kind == EditorKind.pdf) false]) {
      testWidgets('Reader $kind respects copy permissions (allowed=$allowed)', (
        tester,
      ) async {
        final files = _Files();
        final backend = FeaturesBackend({
          'canCopy': allowed,
          'pages': [
            {'width': 595, 'height': 842},
          ],
        });
        final djvu = kind == EditorKind.djvu;
        final bytes = djvu
            ? Uint8List.fromList(utf8.encode('AT&TFORM'))
            : await backend.create();
        await setup(
          tester,
          const Size(393, 820),
          1,
          NativePdfScreen(
            files: files,
            backend: backend,
            djvu: djvu,
            renderer: djvu ? _Djvu() : MemoryPdfRenderer(),
            launch: EditorLaunch(bytes: bytes, name: 'Book.${kind.extension}'),
          ),
        );
        final menu = tester.widget<EditorFileMenu>(find.byType(EditorFileMenu));
        if (allowed) {
          expect(menu.onShare, isNotNull);
          await _share(tester);
          expect(files.sharedKind, kind);
          expect(files.snapshot, bytes);
        } else {
          expect(menu.onShare, isNull);
          expect(files.snapshot, isNull);
        }
        expect(files.saves, 0);
      });
    }
  }
}
