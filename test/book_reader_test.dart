import 'dart:typed_data';

import 'package:artofficecraft_mobile/l10n/app_strings.dart';
import 'package:artofficecraft_mobile/native/book_reader.dart';
import 'package:artofficecraft_mobile/native/book_screen.dart';
import 'package:artofficecraft_mobile/platform/document_files.dart';
import 'package:artofficecraft_mobile/platform/incoming_documents.dart';
import 'package:artofficecraft_mobile/ui/format_icon.dart';
import 'package:artofficecraft_mobile/workspace/draft_store.dart';
import 'package:artofficecraft_mobile/workspace/editor_kind.dart';
import 'package:artofficecraft_mobile/workspace/editor_launch.dart';
import 'package:artofficecraft_mobile/workspace/live_document.dart';
import 'package:artofficecraft_mobile/workspace/workspace_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Book implements BookReader {
  _Book({this.locked = false});
  final bool locked;
  bool closed = false;
  String? extension;
  @override
  Future<BookInfo> open(Uint8List bytes, String extension, String name) async {
    this.extension = extension;
    if (locked) throw const FormatException('Protected book');
    return (
      title: 'Voyage',
      author: 'A. Sample',
      chapters: ['Coast', 'Harbour'],
    );
  }

  @override
  Future<List<BookBlock>> chapter(int index) async => [
    (kind: 'heading', value: index == 0 ? 'The coast' : 'The harbour'),
    for (int i = 1; i <= 90; i++)
      (kind: 'text', value: 'Paragraph $index.$i. Across the waves.'),
  ];
  @override
  Future<Uint8List> image(int chapter, int block) => throw UnimplementedError();
  @override
  Future<List<BookHit>> find(String query) async => query == 'waves'
      ? [(chapter: 1, block: 50, snippet: 'Across the waves.')]
      : [];
  @override
  Future<void> close() async {
    closed = true;
  }
}

Widget _screen(_Book engine, {DraftSession? draft, RememberFile? remember}) =>
    MaterialApp(
      localizationsDelegates: const [AppStrings.delegate],
      locale: const Locale('en'),
      home: BookScreen(
        reader: engine,
        draft: draft,
        onRemember: remember,
        launch: EditorLaunch(
          bytes: Uint8List.fromList([1, 2]),
          name: 'Voyage.fb2.zip',
        ),
      ),
    );

void main() {
  test(
    'Books keep their extensions, never claim office files or ordinary ZIPs',
    () {
      const book = EditorKind.book;
      for (final ext in book.extensions) {
        final file = 'Sea.$ext';
        expect(
          AndroidIncomingDocuments.identify(file.toUpperCase(), null).$1,
          book,
        );
        expect(sharedFilename(file, book), file);
        expect(book.extensionForMime(book.mimeForSave(file)), ext);
        for (final other in EditorKind.values.where((k) => k != book)) {
          expect(other.extensions, isNot(contains(ext)));
          expect(
            other.openMimeTypes.toSet().intersection(
              book.openMimeTypes.toSet(),
            ),
            isEmpty,
          );
        }
      }
      expect(
        AndroidIncomingDocuments.identify('Sea.fb2.zip', 'application/zip').$1,
        book,
      );
      expect(
        AndroidIncomingDocuments.identify('Sea.fb2', 'application/xml').$1,
        book,
      );
      expect(
        () => AndroidIncomingDocuments.identify('Sea.zip', 'application/zip'),
        throwsFormatException,
      );
      expect(
        () => AndroidIncomingDocuments.identify('Sea.pdf', book.mimeType),
        throwsFormatException,
      );
      for (final entry in {
        'txt': EditorKind.word,
        'docx': EditorKind.word,
        'pdf': EditorKind.pdf,
        'djvu': EditorKind.djvu,
        'xlsx': EditorKind.excel,
        'pptx': EditorKind.slides,
      }.entries) {
        expect(
          AndroidIncomingDocuments.identify('test.${entry.key}', null).$1,
          entry.value,
        );
      }
      expect(editableKinds, isNot(contains(book)));
    },
  );

  testWidgets(
    'Search jumps to the paragraph, changing type and reopening keep the anchor',
    (tester) async {
      tester.view.physicalSize = const Size(340, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final store = WorkspaceStore()..loaded = true;
      final drafts = DraftStore()..loaded = true;
      addTearDown(store.dispose);
      addTearDown(drafts.dispose);
      final live = LiveDocument(
        store,
        EditorKind.book,
        writable: true,
        source: 'content://test',
      )..ready = true;
      expect(live.canWrite, isFalse);
      final draft = DraftSession(drafts, EditorKind.book, live: live);
      final engine = _Book();
      await tester.pumpWidget(_screen(engine, draft: draft));
      await tester.pumpAndSettle();
      expect(engine.extension, 'fb2.zip');
      expect(find.text('The coast'), findsOneWidget);
      expect(find.text('FB2.ZIP · Read only'), findsOneWidget);
      await tester.tap(find.byTooltip('Search book'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'waves');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Across the waves.'));
      await tester.pumpAndSettle();
      final paragraph = find.text('Paragraph 1.50. Across the waves.');
      expect(paragraph.hitTestable(), findsOneWidget);
      expect(live.position['chapter'], 1);
      expect(live.position['block'], 50);
      await tester.tap(find.byTooltip('Text settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Serif typeface'));
      await tester.pumpAndSettle();
      expect(live.position['serif'], false);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(engine.closed, isTrue);
      final reopened = _Book();
      await tester.pumpWidget(_screen(reopened, draft: draft));
      await tester.pumpAndSettle();
      expect(paragraph.hitTestable(), findsOneWidget);
      expect(tester.widget<Text>(paragraph).style?.fontFamily, isNull);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -450));
      await tester.pumpAndSettle();
      expect(live.position['block'] as int, greaterThan(50));
      await tester.tap(find.byIcon(Icons.toc_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Coast'));
      await tester.pumpAndSettle();
      expect(live.position['chapter'], 0);
      await tester.tap(find.text('The coast'));
      await tester.pumpAndSettle();
      expect(find.byType(AppBar), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(AppBar), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await live.flushPosition();
      await draft.close();
    },
  );

  testWidgets('A protected book never enters recent files', (tester) async {
    bool remembered = false;
    await tester.pumpWidget(
      _screen(
        _Book(locked: true),
        remember: (bytes, name) async {
          remembered = true;
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('DRM-protected'), findsOneWidget);
    expect(remembered, isFalse);
  });
  for (final brightness in Brightness.values) {
    testWidgets('The book mark stays legible in $brightness', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: brightness),
          home: const Scaffold(
            body: Row(
              children: [
                FormatIcon(kind: EditorKind.book),
                FormatIcon(kind: EditorKind.book, compact: true),
              ],
            ),
          ),
        ),
      );
      final icons = tester
          .widgetList<Icon>(find.byIcon(Icons.menu_book_rounded))
          .toList();
      expect(icons, hasLength(2));
      expect(icons.first.color, Colors.white);
      expect(EditorKind.book.tint, const Color(0xff796b67));
      final surface = Theme.of(tester.element(find.byType(Scaffold)))
          .colorScheme
          .surface;
      final a = surface.computeLuminance() + .05,
          b = icons.last.color!.computeLuminance() + .05;
      expect(a > b ? a / b : b / a, greaterThan(3));
    });
  }
}
