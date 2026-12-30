import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'pdf_page_renderer.dart';

typedef _Page = ({int index, bool thumbnail});

/// One render at a time. Visible pages take precedence over thumbnails.
/// After navigation settles, use an idle slot for one adjacent page.
class PdfPagePreviews {
  PdfPagePreviews(this._renderer, this._session, {this.prefetch = true});

  final bool prefetch;

  final PdfPageRenderer _renderer;
  final int _session;
  final _pending = <_Page, _Preview>{};
  final _pages = _ImageCache(6, 20 * 1024 * 1024);
  final _thumbnails = _ImageCache(24, 2 * 1024 * 1024);
  Timer? _timer;
  int? _ahead;

  void scheduleAhead(int page, int count) {
    _timer?.cancel();
    _ahead = null;
    if (!prefetch ||
        _closed ||
        page < 0 ||
        page >= count ||
        _pages.contains(page)) {
      return;
    }
    _timer = Timer(const Duration(milliseconds: 160), () {
      _ahead = page;
      _warm();
    });
  }

  void _warm() {
    final page = _ahead;
    if (page == null || _closed || _rendering) return;
    _ahead = null;
    if (_pages.contains(page)) return;
    final request = _request((index: page, thumbnail: false));
    // A speculative failure must not stop navigation or poison a later retry.
    unawaited(
      request.image
          .then<void>((_) {}, onError: (Object _) {})
          .whenComplete(request.release),
    );
  }

  bool _rendering = false;
  bool _closed = false;

  _Reservation _request(_Page page) {
    if (_closed) return (image: SynchronousFuture(null), release: () {});
    final ready =
        (page.thumbnail ? _thumbnails : _pages).get(page.index) ??
        (page.thumbnail ? _pages.get(page.index) : null);
    if (ready != null) return (image: ready, release: () {});
    final preview = _pending.putIfAbsent(page, _Preview.new);
    preview.users++;
    if (!_rendering) {
      _rendering = true;
      scheduleMicrotask(_drain);
    }
    return (
      image: preview.result.future,
      release: () {
        preview.users--;
        if (preview.users == 0 && !preview.started && !_closed) {
          _pending.remove(page);
          preview.result.complete(null);
        }
      },
    );
  }

  Future<void> _drain() async {
    while (_pending.isNotEmpty) {
      final page = _pending.keys.firstWhere(
        (page) => !page.thumbnail,
        orElse: () => _pending.keys.first,
      );
      final preview = _pending[page]!;
      preview.started = true;
      try {
        final png = await _renderer.render(
          _session,
          page.index,
          width: page.thumbnail ? 160 : 1000,
        );
        if (!_closed) {
          final cache = page.thumbnail ? _thumbnails : _pages;
          cache.put(page.index, png);
          // A thumbnail can join the queue while the visible page renders.
          // Reuse that page just as we do for a later cache hit.
          if (!page.thumbnail) {
            final small = _pending.remove((index: page.index, thumbnail: true));
            if (small != null) {
              small.started = true;
              small.result.complete(png);
            }
          }
        }
        preview.result.complete(png);
      } catch (error, stack) {
        preview.result.completeError(error, stack);
      } finally {
        _pending.remove(page);
      }
    }
    _rendering = false;
    _warm();
  }

  void close() {
    _closed = true;
    _timer?.cancel();
    _ahead = null;
    for (final preview in _pending.values) {
      if (!preview.started) preview.result.complete(null);
    }
    _pending.clear();
    _pages.clear();
    _thumbnails.clear();
  }
}

// Keep the Future identity stable on cache hits, even during pinch and pan.
class _ImageCache {
  _ImageCache(this.maxEntries, this.maxBytes);
  final int maxEntries, maxBytes;
  final _entries = <int, ({int bytes, Future<Uint8List?> image})>{};
  int _bytes = 0;

  bool contains(int index) => _entries.containsKey(index);

  Future<Uint8List?>? get(int index) {
    final entry = _entries.remove(index);
    if (entry == null) return null;
    _entries[index] = entry;
    return entry.image;
  }

  void put(int index, Uint8List png) {
    final size = png.lengthInBytes;
    if (size > maxBytes) return;
    _bytes -= _entries.remove(index)?.bytes ?? 0;
    _entries[index] = (bytes: size, image: SynchronousFuture(png));
    _bytes += size;
    while (_entries.length > maxEntries || _bytes > maxBytes) {
      _bytes -= _entries.remove(_entries.keys.first)!.bytes;
    }
  }

  void clear() {
    _entries.clear();
    _bytes = 0;
  }
}

class _Preview {
  final result = Completer<Uint8List?>();
  int users = 0;
  bool started = false;
}

typedef _Reservation = ({Future<Uint8List?> image, VoidCallback release});

class PdfPreviewBuilder extends StatefulWidget {
  const PdfPreviewBuilder({
    super.key,
    required this.previews,
    required this.page,
    this.thumbnail = false,
    required this.builder,
  });

  final PdfPagePreviews previews;
  final int page;
  final bool thumbnail;
  final Widget Function(Future<Uint8List?> image) builder;

  @override
  State<PdfPreviewBuilder> createState() => _PdfPreviewBuilderState();
}

class _PdfPreviewBuilderState extends State<PdfPreviewBuilder> {
  late _Reservation _preview = _request();

  _Reservation _request() => widget.previews._request((
    index: widget.page,
    thumbnail: widget.thumbnail,
  ));

  @override
  void didUpdateWidget(covariant PdfPreviewBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.previews != widget.previews ||
        oldWidget.page != widget.page ||
        oldWidget.thumbnail != widget.thumbnail) {
      _preview.release();
      _preview = _request();
    }
  }

  @override
  void dispose() {
    _preview.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(_preview.image);
}
