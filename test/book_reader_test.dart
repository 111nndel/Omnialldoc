import 'dart:typed_data';

import 'package:artofficecraft_mobile/l10n/app_strings.dart';
import 'package:artofficecraft_mobile/native/book_reader.dart';
import 'package:artofficecraft_mobile/native/book_screen.dart';
import 'package:artofficecraft_mobile/platform/document_files.dart';
import 'package:artofficecraft_mobile/platform/incoming_documents.dart';
import 'package:artofficecraft_mobile/ui/editor_tools.dart';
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

class _ShortBook extends _Book {
  final reads = <int>[];
  int? fail;
  @override
  Future<BookInfo> open(Uint8List bytes, String extension, String name) async =>
      (
        title: 'Letters',
        author: 'A. Sample',
        chapters: List.generate(240, (i) => 'Letter $i'),
      );
  @override
  Future<List<BookBlock>> chapter(int index) async {
    reads.add(index);
    if (fail == index) throw const FormatException();
    return [(kind: 'text', value: 'Entry $index')];
  }
}

Future<void> _expand(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Expand tools'));
  await tester.pumpAndSettle();
}

Widget _screen(
  _Book engine, {
  DraftSession? draft,
  RememberFile? remember,
  String filename = 'Voyage.fb2.zip',
}) => MaterialApp(
  localizationsDelegates: const [AppStrings.delegate],
  locale: const Locale('en'),
  home: BookScreen(
    reader: engine,
    draft: draft,
    onRemember: remember,
    launch: EditorLaunch(bytes: Uint8List.fromList([1, 2]), name: filename),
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
      expect(find.byType(EditorToolPanel), findsOneWidget);
      expect(find.text('Read'), findsOneWidget);
      expect(find.text('Search book'), findsNothing);
      expect(find.byIcon(Icons.text_fields_rounded), findsNothing);
      expect(find.byIcon(Icons.toc_rounded), findsNothing);
      await _expand(tester);
      expect(find.text('1 / 2 · Coast'), findsOneWidget);
      await tester.tap(find.text('Search book'));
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
      await _expand(tester);
      await tester.tap(find.text('Text settings'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Serif typeface'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Serif typeface'));
      await tester.pumpAndSettle();
      expect(live.position['serif'], false);
      await tester.tap(find.byTooltip('Collapse tools'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Undo'));
      await tester.pumpAndSettle();
      expect(live.position['serif'], true);
      await tester.tap(find.byTooltip('Redo'));
      await tester.pumpAndSettle();
      expect(live.position['serif'], false);
      expect(live.position['block'], 50);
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
      await _expand(tester);
      expect(find.text('2 / 2 · Harbour'), findsOneWidget);
      await tester.tap(find.text('Table of contents'));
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

  testWidgets(
    'A short section flows into the next and back, without paging buttons',
    (tester) async {
      final engine = _ShortBook();
      await tester.pumpWidget(_screen(engine));
      await tester.pumpAndSettle();
      expect(find.text('Entry 0').hitTestable(), findsOneWidget);
      expect(find.text('Entry 1').hitTestable(), findsOneWidget);
      expect(engine.reads.length, lessThan(40));
      expect(find.byIcon(Icons.chevron_left), findsNothing);
      expect(find.byIcon(Icons.chevron_right), findsNothing);
      expect(find.text('Next section'), findsNothing);
      expect(find.text('Previous section'), findsNothing);
      final flow = find.byType(CustomScrollView);
      await tester.drag(flow, const Offset(0, -340));
      await tester.pumpAndSettle();
      expect(find.text('Entry 0').hitTestable(), findsNothing);
      await tester.tap(find.byKey(const Key('tool-section-caption')));
      await tester.pumpAndSettle();
      expect(find.text('Table of contents'), findsOneWidget);
      expect(find.text('1 / 240 · Letter 0'), findsNothing);
      await tester.tap(find.text('Table of contents'));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView), const Offset(0, 2000));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Letter 4'));
      await tester.pumpAndSettle();
      expect(find.text('Entry 4').hitTestable(), findsOneWidget);
      expect(find.text('Entry 3').hitTestable(), findsNothing);
      await tester.drag(flow, const Offset(0, 320));
      await tester.pumpAndSettle();
      expect(find.text('Entry 0').hitTestable(), findsOneWidget);
      expect(engine.reads.toSet(), hasLength(engine.reads.length));
    },
  );

  testWidgets('Scrolling beyond the cache and back restores evicted text', (
    tester,
  ) async {
    final engine = _ShortBook();
    await tester.pumpWidget(_screen(engine));
    await tester.pumpAndSettle();
    final list = find.descendant(
      of: find.byType(CustomScrollView),
      matching: find.byType(Scrollable),
    );
    final position = tester.state<ScrollableState>(list).position;
    for (var i = 0; i < 32 && engine.reads.length < 145; i++) {
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
    }
    expect(engine.reads.length, greaterThan(128));
    expect(engine.reads.length, lessThan(240));
    expect(find.text('Entry 0'), findsNothing);
    position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(position.pixels, 0);
    expect(find.text('Entry 0').hitTestable(), findsOneWidget);
    expect(engine.reads.where((i) => i == 0), hasLength(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Failure loading a neighbour keeps the current text and allows retry',
    (tester) async {
      final book = _ShortBook()..fail = 1;
      await tester.pumpWidget(_screen(book));
      await tester.pumpAndSettle();
      expect(find.text('Entry 0'), findsOneWidget);
      expect(find.text('Entry 1'), findsNothing);
      book.fail = null;
      await tester.tap(find.text('Cannot read section. Retry'));
      await tester.pumpAndSettle();
      expect(find.text('Entry 1').hitTestable(), findsOneWidget);
      expect(book.reads.where((i) => i == 0), hasLength(1));
    },
  );

  testWidgets('A slider drag is one undo step and does not change the book', (
    tester,
  ) async {
    final engine = _ShortBook();
    await tester.pumpWidget(_screen(engine));
    await tester.pumpAndSettle();
    final first = find.text('Entry 0');
    double? size() => tester.widget<Text>(first).style?.fontSize;
    final initial = size();
    await _expand(tester);
    await tester.tap(find.text('Text settings'));
    await tester.pumpAndSettle();
    await tester.timedDrag(
      find.byType(Slider).first,
      const Offset(85, 0),
      const Duration(milliseconds: 400),
    );
    await tester.pumpAndSettle();
    expect(size(), greaterThan(initial!));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Undo'));
    await tester.pumpAndSettle();
    expect(size(), initial);
    expect(
      tester
          .widget<IconButton>(find.widgetWithIcon(IconButton, Icons.undo))
          .onPressed,
      isNull,
    );
    expect(engine.reads.where((i) => i == 0), hasLength(1));
  });

  testWidgets('CBZ has a page index and no text tools', (tester) async {
    await tester.pumpWidget(_screen(_ShortBook(), filename: 'Voyage.cbz'));
    await tester.pumpAndSettle();
    expect(find.text('1 / 240'), findsNothing);
    await _expand(tester);
    expect(find.text('Pages'), findsOneWidget);
    expect(find.text('1 / 240'), findsOneWidget);
    expect(find.text('Search book'), findsNothing);
    expect(find.text('Text settings'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Pages'), findsNothing);
  });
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
