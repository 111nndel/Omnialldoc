import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import '../ui/page_reading.dart';
import '../ui/pdf_viewport.dart';
import 'word_pages.dart';

/// An explicit navigation request. The block and UTF-16 position, when
/// present, take precedence over a physical page number.
class WordPageTarget {
  WordPageTarget(this.page, {this.block, this.cursor});
  final int page;
  final int? block, cursor;
}

class WordPageCanvas extends StatefulWidget {
  const WordPageCanvas({
    super.key,
    required this.source,
    required this.document,
    required this.target,
    required this.zoom,
    required this.disabled,
    required this.editing,
    required this.draft,
    required this.onShow,
    required this.onJump,
    required this.onEdit,
    required this.onFallback,
  });

  final WordPageDocuments source;
  final Uint8List document;
  final WordPageTarget target;
  final int zoom;
  final bool disabled;
  final ({int block, int cursor})? editing;
  final String? draft;
  final ValueChanged<WordPage> onShow;
  final ValueChanged<int> onJump;
  final ValueChanged<WordPageHit> onEdit;
  final VoidCallback onFallback;

  @override
  State<WordPageCanvas> createState() => _WordPageCanvasState();
}

class _WordPageCanvasState extends State<WordPageCanvas> {
  WordPage? _page;
  Future<Uint8List>? _image;
  Timer? _timer;
  int _revision = 0;
  bool _rendering = false, _failed = false, _tapping = false;
  WordPageTarget? _pending;

  @override
  void initState() {
    super.initState();
    _schedule(widget.target);
  }

  @override
  void didUpdateWidget(WordPageCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.target != oldWidget.target) {
      _schedule(widget.target);
    } else if (!identical(widget.document, oldWidget.document) ||
        widget.editing != oldWidget.editing ||
        widget.draft != oldWidget.draft) {
      final anchor = widget.editing ?? oldWidget.editing;
      final page = _page;
      _schedule(
        WordPageTarget(
          page?.number ?? widget.target.page,
          block: anchor?.block ?? page?.first,
          cursor: anchor?.cursor ?? page?.start,
        ),
        delayed:
            widget.editing != null &&
            widget.draft != oldWidget.draft &&
            identical(widget.document, oldWidget.document),
      );
    }
  }

  // At most one raster in flight and one queued destination. A slow render
  // cannot replace a newer paragraph, page or undo result.
  void _schedule(WordPageTarget target, {bool delayed = false}) {
    _timer?.cancel();
    _timer = null;
    _revision++;
    _pending = target;
    _failed = false;
    if (delayed) {
      _timer = Timer(const Duration(milliseconds: 400), () {
        _timer = null;
        unawaited(_drain());
      });
    } else {
      unawaited(_drain());
    }
  }

  Future<void> _drain() async {
    if (_rendering || _timer != null || _pending == null) return;
    _rendering = true;
    final target = _pending!;
    _pending = null;
    final revision = _revision;
    try {
      final draft = widget.draft;
      final next = await widget.source.wordPage(
        widget.document,
        page: target.page,
        block: draft == null ? target.block : widget.editing?.block,
        cursor: draft == null ? target.cursor : widget.editing?.cursor,
        draft: draft,
      );
      if (!mounted || revision != _revision) return;
      final previous = _page;
      setState(() {
        _page = next;
        if (!identical(previous?.image, next.image)) {
          _image = SynchronousFuture(next.image);
        }
      });
      if (previous != null && previous.image != next.image) {
        unawaited(MemoryImage(previous.image).evict());
      }
      widget.onShow(next);
    } catch (_) {
      if (mounted && revision == _revision) setState(() => _failed = true);
    } finally {
      _rendering = false;
      if (mounted && _pending != null && _timer == null) unawaited(_drain());
    }
  }

  Future<void> _tap(Offset point) async {
    if (_tapping || widget.disabled || _rendering || _pending != null) return;
    final revision = _revision;
    _tapping = true;
    try {
      final hit = await widget.source.wordHit(
        _page!.number,
        point.dx,
        point.dy,
      );
      if (mounted && revision == _revision && !widget.disabled && hit != null) {
        widget.onEdit(hit);
      }
    } catch (_) {
      if (mounted && revision == _revision) setState(() => _failed = true);
    } finally {
      _tapping = false;
    }
  }

  void _turn(int delta) {
    final page = _page;
    if (page == null || widget.disabled || _rendering || _pending != null) {
      return;
    }
    final next = page.number + delta;
    if (next >= 0 && next < page.count) widget.onJump(next);
  }

  Future<void> _choose(WordPage page) async {
    final target = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            20,
            20,
            20,
            MediaQuery.viewInsetsOf(context).bottom + 20,
          ),
          child: PageJump(
            label: 'Перейти к странице',
            fieldLabel: 'Номер страницы',
            current: page.number,
            count: page.count,
            onJump: (n) => Navigator.of(context).pop(n),
          ),
        ),
      ),
    );
    if (mounted && target != null && !widget.disabled) widget.onJump(target);
  }

  @override
  void dispose() {
    _timer?.cancel();
    if (_page case final page?) unawaited(MemoryImage(page.image).evict());
    unawaited(widget.source.closeWordPages().catchError((Object _) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const UiText(
                'Не удалось показать разметку страниц.',
                textAlign: TextAlign.center,
              ),
              TextButton(
                onPressed: widget.onFallback,
                child: const UiText('К тексту'),
              ),
            ],
          ),
        ),
      );
    }
    final page = _page;
    if (page == null) return const Center(child: CircularProgressIndicator());
    final caret = page.caret;
    final blocked = widget.disabled || _rendering || _pending != null;
    return LayoutBuilder(
      builder: (context, box) => Column(
        children: [
          Expanded(
            child: PdfViewport(
              image: _image,
              pageIdentity: page.number,
              pageWidth: page.width,
              pageHeight: page.height,
              widthFactor: widget.zoom / 100,
              followCaret: true,
              turnAxis: Axis.horizontal,
              onTurn: _turn,
              onPageTap: _tap,
              highlight:
                  widget.editing != null && caret != null && caret.length == 4
                  ? Rect.fromLTRB(caret[0], caret[1], caret[2], caret[3])
                  : null,
            ),
          ),
          if (box.maxHeight >= 110)
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  key: const Key('word-page-previous'),
                  tooltip: tr(context, 'Предыдущая'),
                  onPressed: !blocked && page.number > 0
                      ? () => _turn(-1)
                      : null,
                  icon: const Icon(Icons.chevron_left),
                ),
                Flexible(
                  child: TextButton(
                    key: const Key('word-page-number'),
                    onPressed: !blocked && page.count > 1
                        ? () => _choose(page)
                        : null,
                    child: UiText(
                      'Страница ${page.number + 1} из ${page.count}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                IconButton(
                  key: const Key('word-page-next'),
                  tooltip: tr(context, 'Следующая'),
                  onPressed: !blocked && page.number + 1 < page.count
                      ? () => _turn(1)
                      : null,
                  icon: const Icon(Icons.chevron_right),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
