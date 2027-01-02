import 'dart:async';
import 'dart:collection';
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

part 'book_flow.dart';
part 'book_panels.dart';

typedef _BookStyle = ({bool serif, double size, double leading, double margin});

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
  late final chapters = _BookChapters(reader);
  final panel = GlobalKey<EditorToolPanelState>();
  bool toolsExpanded = false;
  _Place? start, highlighted;
  _Place current = (chapter: 0, block: 0);
  int generation = 0;
  final undo = <_BookStyle>[], redo = <_BookStyle>[];
  _BookStyle? beforeDrag;
  _BookStyle get style =>
      (serif: serif, size: size, leading: leading, margin: margin);
  String? failure;
  bool loading = true, focus = false;
  bool serif = true;
  double size = 19, leading = 1.5, margin = 20;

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
    if (start == null) return;
    widget.draft?.live?.move({
      'chapter': current.chapter,
      'block': current.block,
      'size': size,
      'leading': leading,
      'margin': margin,
      'serif': serif,
    });
  }

  void _onVisible(_Place place) {
    if (loading || current == place) return;
    final changed = current.chapter != place.chapter;
    current = place;
    _save();
    if (changed && toolsExpanded) setState(() {});
  }

  // Undo applies to reading preferences only. A slider gesture is one step.
  void _record(_BookStyle previous) {
    if (style == previous) return;
    undo.add(previous);
    if (undo.length > 50) undo.removeAt(0);
    redo.clear();
  }

  void _finishDrag() {
    if (beforeDrag case final previous?) {
      setState(() => _record(previous));
      beforeDrag = null;
    }
  }

  void _reflow(VoidCallback apply) {
    setState(() {
      apply();
      start = current;
      generation++;
      _save();
    });
  }

  void _restore(List<_BookStyle> from, List<_BookStyle> to) {
    _reflow(() {
      to.add(style);
      final previous = from.removeLast();
      size = previous.size;
      margin = previous.margin;
      leading = previous.leading;
      serif = previous.serif;
    });
  }

  void _expanded(bool value) {
    if (!value) FocusScope.of(context).unfocus();
    setState(() => toolsExpanded = value);
  }

  void _toggleFocus() {
    if (toolsExpanded) {
      panel.currentState?.setExpanded(false);
    } else {
      setState(() => focus = !focus);
    }
  }

  Future<void> _go(int index, {int block = 0, bool highlight = false}) async {
    if (!mounted || index < 0 || index >= info!.chapters.length) return;
    if (start != null && loading) return;
    try {
      if (!loading) setState(() => loading = true);
      final next = await chapters.read(index);
      if (!mounted) return;
      if (toolsExpanded) {
        panel.currentState
          ?..back()
          ..setExpanded(false);
      }
      setState(() {
        current = (chapter: index, block: block.clamp(0, next.length - 1));
        start = current;
        generation++;
        highlighted = highlight ? current : null;
        loading = false;
        _save();
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        loading = false;
        if (start == null) failure = 'Не удалось прочитать раздел';
      });
      if (start != null) notice('Не удалось прочитать раздел');
    }
  }

  Widget _block(_Place place, BookBlock item, double? previous) {
    final colors = DocumentColors.of(context);
    final heading = item.kind == 'heading',
        quote = item.kind == 'quote',
        image = item.kind == 'image';
    final vertical = heading ? 12.0 : 6.0;
    return Container(
      color: highlighted == place ? colors.highlight : null,
      padding: EdgeInsets.symmetric(
        horizontal: image ? 4 : margin + (quote ? 12 : 0),
        vertical: vertical,
      ),
      child: image
          ? _Illustration(
              previousHeight: previous == null
                  ? null
                  : (previous - 2 * vertical).clamp(0, double.infinity),
              reader: reader,
              chapter: place.chapter,
              block: place.block,
            )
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

  @override
  Widget build(BuildContext context) {
    final ready = start != null;
    return PopScope(
      canPop: !focus && !toolsExpanded,
      onPopInvokedWithResult: (popped, result) {
        if (popped) return;
        if (toolsExpanded) {
          panel.currentState?.handleBack();
        } else if (focus) {
          _toggleFocus();
        }
      },
      child: Scaffold(
        appBar: focus || toolsExpanded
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
                              current.chapter,
                              offset: current.block.toDouble(),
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
                top: focus || toolsExpanded,
                bottom: focus,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _BookFlow(
                      key: ValueKey(generation),
                      start: start!,
                      chapters: chapters,
                      count: info!.chapters.length,
                      onVisible: _onVisible,
                      render: _block,
                      onTap: _toggleFocus,
                    ),
                    if (loading)
                      const Align(
                        alignment: Alignment.topCenter,
                        child: LinearProgressIndicator(),
                      ),
                  ],
                ),
              ),
        bottomNavigationBar: focus || !ready
            ? null
            : Padding(
                padding: EdgeInsets.only(
                  bottom: MediaQuery.viewInsetsOf(context).bottom,
                ),
                child: _controls(),
              ),
      ),
    );
  }
}
