import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'native_core_library.dart';

typedef WordPageHit = ({int block, int cursor, ({int row, int column})? cell});

/// All coordinates are fractions of the printed page. Cursor positions use
/// UTF-16 code units, as in TextEditingController and the edit commands.
class WordPage {
  const WordPage({
    required this.number,
    required this.count,
    required this.width,
    required this.height,
    required this.first,
    required this.start,
    required this.image,
    this.caret,
  });

  final int number, count, first, start;
  final double width, height;
  final Uint8List image;
  final List<double>? caret;

  factory WordPage.receive(Map info, {WordPage? cached}) {
    final n = info['page'] as int, count = info['count'] as int;
    final w = (info['width'] as num).toDouble(),
        h = (info['height'] as num).toDouble();
    if (n < 0 ||
        n >= count ||
        count > 10000 ||
        w <= 0 ||
        h <= 0 ||
        !w.isFinite ||
        !h.isFinite) {
      throw const FormatException('Invalid printed page');
    }
    return WordPage(
      number: n,
      count: count,
      width: w,
      height: h,
      first: info['first'] as int,
      start: info['start'] as int,
      image: cached != null && cached.number == n && info['image'] == null
          ? cached.image
          : (info['image'] as TransferableTypedData)
                .materialize()
                .asUint8List(),
      caret: (info['caret'] as List?)
          ?.cast<num>()
          .map((n) => n.toDouble())
          .toList(),
    );
  }
}

abstract interface class WordPageDocuments {
  Future<WordPage> wordPage(
    Uint8List bytes, {
    required int page,
    int? block,
    int? cursor,
    String? draft,
  });
  Future<WordPageHit?> wordHit(int page, double x, double y);
  Future<void> closeWordPages();
}

/// One layout per serial document worker. A page turn sends only its index.
/// Layout and rasterization run together, so no other edit can interleave them.
class WordPageWorker {
  WordPageWorker(String? library)
    : _call = NativeDocumentCall(
        openNativeCore(libraryPath: library),
        'ac_docx_pages',
      );
  final NativeDocumentCall _call;
  static final _empty = Uint8List(0);
  WeakReference<Uint8List>? _input;
  int? _session;

  Map<String, dynamic> _json(
    Map<String, dynamic> request, [
    Uint8List? bytes,
  ]) =>
      jsonDecode(utf8.decode(_call(bytes ?? _empty, request, maxBytes: 4096)))
          as Map<String, dynamic>;

  Map<String, dynamic> render(Uint8List bytes, Map<String, dynamic> request) {
    if (!identical(_input?.target, bytes)) close();
    final info = _json({
      ...request,
      'op': 'layout',
      'session': ?_session,
    }, _session == null ? bytes : null);
    _session = info['session'] as int;
    _input = WeakReference(bytes);
    if (request['reuseImage'] == info['page']) return info;
    final png = _call(_empty, {
      'session': _session,
      'op': 'page',
      'page': info['page'],
      'width': 1440,
    }, maxBytes: 16 * 1024 * 1024);
    return {
      ...info,
      'image': TransferableTypedData.fromList([png]),
    };
  }

  Map<String, dynamic> hit(Map<String, dynamic> request) =>
      _json({...request, 'op': 'hit', 'session': _session});

  void close() {
    final token = _session;
    _input = null;
    _session = null;
    if (token != null) {
      _call(_empty, {'op': 'close', 'session': token}, maxBytes: 4096);
    }
  }
}
