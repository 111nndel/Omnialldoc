import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import '../platform/document_files.dart';
import '../ui/document_colors.dart';
import '../ui/editor_file_title.dart';
import '../ui/editor_tools.dart';
import '../workspace/bookmarks.dart';
import '../workspace/draft_store.dart';
import '../workspace/editor_kind.dart';
import '../workspace/editor_launch.dart';
import 'book_reader.dart';
import 'editor_file_actions.dart';
import 'file_information.dart';

part 'book_panels.dart';

class BookScreen extends StatefulWidget {
  const BookScreen({
    super.key,
    this.launch,
    this.draft,
    this.onRemember,
    this.reader,
    this.files = const MobileDocumentFiles(),
  });
  final EditorLaunch? launch;
  final DraftSession? draft;
  final RememberFile? onRemember;
  final DocumentFiles files;
  final BookReader? reader;

  @override
  State<BookScreen> createState() => _BookScreenState();
}

class _BookScreenState extends State<BookScreen> {
  static const kind = EditorKind.book;
  late final reader = widget.reader ?? NativeBookReader();
  String get filename => widget.launch?.name ?? '';
  BookInfo? info;
  late Uint8List source;
  List<BookBlock> blocks = const [];
  String? failure;
  bool loading = true, focus = false;
  bool serif = true;
  double size = 19, leading = 1.5, margin = 20;
  int chapter = 0, anchor = 0, generation = 0, visible = 0;
  int? highlighted;
  final viewport = GlobalKey();
  final keys = <int, GlobalKey>{};
  bool scheduled = false;

  @override
  void initState() {
    super.initState();
    unawaited(_open());
  }

  @override
  void dispose() {
    unawaited(reader.close());
    super.dispose();
  }

  void notice(String message) {
    if (mounted) editorNotice(context, message);
  }

  Future<void> _open() async {
    try {
      final launch = widget.launch;
      if (launch == null || !launch.hasDocument) throw const FormatException();
      source = await launch.readDocument();
      if (!mounted) return;
      info = await reader.open(source, kind.suffixFor(filename), filename);
      if (!mounted) return;
      try {
        await widget.onRemember?.call(source, filename);
      } catch (_) {
        notice('Не удалось добавить книгу в недавние файлы.');
      }
      if (!mounted) return;
      final saved = widget.draft?.live?.position ?? const {};
      double value(String key, double initial, double min, double max) =>
          (saved[key] is num ? (saved[key] as num).toDouble() : initial).clamp(
            min,
            max,
          );
      size = value('size', size, 14, 34);
      margin = value('margin', margin, 4, 44);
      leading = value('leading', leading, 1.1, 2);
      serif = saved['serif'] != false;
      await _go(
        value('chapter', 0, 0, (info!.chapters.length - 1).toDouble()).toInt(),
        block: value('block', 0, 0, 500).toInt(),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() {
        loading = false;
        failure = switch (error) {
          FormatException(message: 'Protected book') =>
            'Книга защищена DRM. Откройте копию без защиты.',
          FormatException(message: 'Book exceeds reader limits') =>
            'Книга слишком велика для чтения на устройстве.',
          _ =>
            'Не удалось открыть книгу. Проверьте формат и целостность файла.',
        };
      });
    }
  }

  void _save() {
    if (blocks.isEmpty) return;
    widget.draft?.live?.move({
      'chapter': chapter,
      'block': visible,
      'size': size,
      'leading': leading,
      'margin': margin,
      'serif': serif,
    });
  }

  void _reflow(VoidCallback apply) {
    setState(() {
      apply();
      _anchor(visible);
    });
  }

  void _anchor(int index) {
    anchor = visible = index.clamp(0, blocks.length - 1);
    keys.clear();
    generation++;
    _save();
  }

  Future<void> _go(int index, {int block = 0, bool highlight = false}) async {
    if (!mounted || index < 0 || index >= info!.chapters.length) return;
    if (blocks.isNotEmpty && loading) return;
    try {
      if (!loading && index != chapter) setState(() => loading = true);
      final next = index == chapter && blocks.isNotEmpty
          ? blocks
          : await reader.chapter(index);
      if (!mounted) return;
      if (next.isEmpty) throw const FormatException();
      setState(() {
        blocks = next;
        chapter = index;
        _anchor(block);
        highlighted = highlight ? anchor : null;
        loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        loading = false;
        if (blocks.isEmpty) failure = 'Не удалось прочитать раздел';
      });
      if (blocks.isNotEmpty) notice('Не удалось прочитать раздел');
    }
  }

  // Keep the first visible paragraph stable across reflow and width changes.
  bool _onScroll(ScrollNotification change) {
    if (change.depth != 0 || scheduled) return false;
    scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      scheduled = false;
      if (!mounted || loading) return;
      final box = viewport.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) return;
      int? first;
      for (final entry in keys.entries) {
        final child =
            entry.value.currentContext?.findRenderObject() as RenderBox?;
        if (child == null || !child.attached || !child.hasSize) continue;
        final y = child.localToGlobal(Offset.zero, ancestor: box).dy;
        if (y + child.size.height > 1 &&
            y < box.size.height &&
            (first == null || entry.key < first)) {
          first = entry.key;
        }
      }
      if (first != null && visible != first) {
        visible = first;
        _save();
      }
    });
    return false;
  }

  Widget _block(int i) {
    final item = blocks[i];
    final colors = DocumentColors.of(context);
    final heading = item.kind == 'heading',
        quote = item.kind == 'quote',
        image = item.kind == 'image';
    return Container(
      key: keys.putIfAbsent(i, () => GlobalKey()),
      color: highlighted == i ? colors.highlight : null,
      padding: EdgeInsets.symmetric(
        horizontal: image ? 4 : margin + (quote ? 12 : 0),
        vertical: heading ? 12 : 6,
      ),
      child: image
          ? _Illustration(reader: reader, chapter: chapter, block: i)
          : Text(
              item.value,
              textAlign: heading ? TextAlign.center : TextAlign.start,
              style: TextStyle(
                color: colors.ink,
                fontFamily: serif ? 'serif' : null,
                fontWeight: heading ? FontWeight.bold : FontWeight.normal,
                fontStyle: quote ? FontStyle.italic : FontStyle.normal,
                fontSize: heading ? size * 1.24 : size,
                height: leading,
              ),
            ),
    );
  }

  Widget _page() {
    // Two lazy lists share an origin. Jump directly to a bookmark without
    // laying out every preceding paragraph or image.
    const center = ValueKey('book-start');
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => setState(() => focus = !focus),
      child: NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: ColoredBox(
          key: viewport,
          color: DocumentColors.of(context).paper,
          child: CustomScrollView(
            key: ValueKey(generation),
            center: center,
            primary: false,
            slivers: [
              SliverList.builder(
                itemCount: anchor,
                itemBuilder: (_, i) => _block(anchor - 1 - i),
              ),
              SliverList.builder(
                key: center,
                itemCount: blocks.length - anchor,
                itemBuilder: (_, i) => _block(anchor + i),
              ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Center(
                    child: chapter + 1 < info!.chapters.length
                        ? FilledButton.tonalIcon(
                            onPressed: loading ? null : () => _go(chapter + 1),
                            icon: const Icon(Icons.arrow_forward_rounded),
                            label: const UiText('Следующий раздел'),
                          )
                        : Text(
                            tr(context, 'Конец книги'),
                            style: TextStyle(
                              color: DocumentColors.of(context).ink,
                            ),
                          ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _controls() {
    final count = info!.chapters.length;
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            IconButton(
              tooltip: tr(context, 'Предыдущий раздел'),
              icon: const Icon(Icons.chevron_left),
              onPressed: chapter == 0 || loading
                  ? null
                  : () => _go(chapter - 1),
            ),
            Expanded(
              child: TextButton(
                onPressed: loading ? null : _contents,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _label(context, info!, chapter),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.toc_rounded, size: 18),
                        const SizedBox(width: 4),
                        Flexible(
                          child: FittedBox(
                            child: Text('${chapter + 1} / $count'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            IconButton(
              tooltip: tr(context, 'Следующий раздел'),
              icon: const Icon(Icons.chevron_right),
              onPressed: chapter + 1 >= count || loading
                  ? null
                  : () => _go(chapter + 1),
            ),
            if (kind.suffixFor(filename) != 'cbz') ...[
              IconButton(
                tooltip: tr(context, 'Найти в книге'),
                icon: const Icon(Icons.search),
                onPressed: loading ? null : _search,
              ),
              IconButton(
                tooltip: tr(context, 'Вид текста'),
                icon: const Icon(Icons.text_fields_rounded),
                onPressed: loading ? null : _appearance,
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ready = blocks.isNotEmpty;
    return PopScope(
      canPop: !focus,
      onPopInvokedWithResult: (popped, result) {
        if (!popped && focus) setState(() => focus = false);
      },
      child: Scaffold(
        appBar: focus
            ? null
            : AppBar(
                toolbarHeight: editorToolbarHeight(context),
                title: EditorFileTitle(
                  filename: filename.isEmpty ? tr(context, 'Книга') : filename,
                  status:
                      '${kind.formatFor(filename)} · ${tr(context, "только чтение")}',
                  color: kind.tint,
                  showSaveStatus: false,
                ),
                actions: [
                  EditorFileMenu(
                    busy: loading,
                    bookmarks: ready && !loading
                        ? (
                            current: () => documentPlace(
                              chapter,
                              offset: visible.toDouble(),
                            ),
                            jump: (p) => _go(p.index, block: p.offset.toInt()),
                          )
                        : null,
                    onShare: ready && canShareDocument(widget.files)
                        ? () => shareEditorCopy(
                            files: widget.files,
                            kind: kind,
                            bytes: source,
                            name: filename,
                            notify: notice,
                          )
                        : null,
                    onInfo: ready
                        ? () => showFileInformation(
                            context,
                            name: filename,
                            bytes: source.length,
                            details: {
                              if (info!.title.isNotEmpty)
                                'Название книги': info!.title,
                              if (info!.author.isNotEmpty)
                                'Автор': info!.author,
                              'Разделов': info!.chapters.length,
                            },
                          )
                        : null,
                  ),
                ],
              ),
        body: failure != null
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: UiText(failure!, textAlign: TextAlign.center),
                ),
              )
            : !ready
            ? const Center(child: CircularProgressIndicator())
            : SafeArea(
                top: focus,
                bottom: focus,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _page(),
                    if (loading)
                      const Align(
                        alignment: Alignment.topCenter,
                        child: LinearProgressIndicator(),
                      ),
                  ],
                ),
              ),
        bottomNavigationBar: focus || !ready ? null : _controls(),
      ),
    );
  }
}
