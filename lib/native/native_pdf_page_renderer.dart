import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import '../workspace/editor_launch.dart';
import 'document_worker.dart';
import 'pdf_page_renderer.dart';
import 'page_search.dart';
import 'native_core_library.dart';

void _pageRasterWorker((SendPort, Map<String, Object?>) args) {
  NativeDocumentCall? raster;
  serveDocumentWorker(args.$1, (operation, payload) {
    final engine = raster ??= NativeDocumentCall(
      openNativeCore(libraryPath: args.$2['library'] as String?),
      args.$2['djvu'] == true ? 'ac_djvu_render' : 'ac_pdf_render',
    );
    final request = (payload as Map).cast<String, dynamic>();
    final transfer = request.remove('bytes') as TransferableTypedData?;
    final input = transfer?.materialize().asUint8List() ?? Uint8List(0);
    return TransferableTypedData.fromList([
      engine(
        input,
        request,
        maxBytes: switch (request['op']) {
          'open' => 128 * 1024 * 1024,
          'copy' || 'exportPdf' || 'bundle' || 'photo' => maxPdfDocumentBytes,
          _ => 24 * 1024 * 1024,
        },
      ),
    ]);
  });
}

class _Session {
  _Session(this.native);
  final int native;
  bool closed = false;
}

/// Portable Rust rasterization on the serial document worker; image OCR is injectable.
final class NativePdfPageRenderer
    implements
        PdfPageRenderer,
        PdfTileRenderer,
        PdfInspectingPageRenderer,
        PageTextSearch,
        PdfReadingPageRenderer {
  NativePdfPageRenderer({
    this.recognizeImage,
    this.djvu = false,
    this.libraryPath,
    this.workerEntry = _pageRasterWorker,
  });
  final bool djvu;
  final String? libraryPath;
  final PdfImageOcr? recognizeImage;
  final DocumentWorkerEntry workerEntry;
  final _sessions = <int, _Session>{};
  DocumentWorker? _worker;
  int _next = 0, _opening = 0;
  int nativeRenders = 0;

  @override
  bool get supportsOcr => recognizeImage != null;

  _Session _get(int id) =>
      _sessions[id] ?? (throw StateError('PDF raster session is closed'));

  Future<void> _idle() async {
    if (_sessions.isNotEmpty || _opening != 0) return;
    final worker = _worker;
    _worker = null;
    await worker?.close();
  }

  @override
  Future<int> open(Uint8List pdf) async =>
      (await _open(pdf, inspect: false)).session;

  @override
  Future<({int session, Map<String, dynamic>? summary})> openInspected(
    Uint8List pdf,
  ) => _open(pdf, inspect: true);

  Future<({int session, Map<String, dynamic>? summary})> openProtected(
    Uint8List pdf,
    String password,
  ) => _open(pdf, inspect: true, password: password);

  Future<({int session, Map<String, dynamic>? summary})> openDjvuFile(
    DjvuSnapshot file,
  ) async {
    if (!djvu ||
        file.length <= DjvuSnapshot.byteLimit ||
        file.length > DjvuSnapshot.fileLimit) {
      throw const FormatException('Invalid DjVu snapshot');
    }
    return _open(null, inspect: true, disk: file);
  }

  Future<({int session, Map<String, dynamic>? summary})> _open(
    Uint8List? pdf, {
    DjvuSnapshot? disk,
    required bool inspect,
    String? password,
  }) async {
    final header = djvu ? 'AT&TFORM' : '%PDF-';
    if (pdf != null &&
        (pdf.length < header.length ||
            pdf.length > maxPdfDocumentBytes ||
            ascii.decode(pdf.sublist(0, header.length), allowInvalid: true) !=
                header)) {
      throw FormatException(djvu ? 'Invalid DjVu bytes' : 'Invalid PDF bytes');
    }
    final worker = _worker ??= DocumentWorker(
      workerEntry,
      configuration: {
        if (djvu) 'djvu': true,
        if (libraryPath != null) 'library': libraryPath,
      },
    );
    _opening++;
    try {
      final bytes = await worker.request('raster', {
        'op': 'open',
        'password': ?password,
        if (inspect) 'inspect': true,
        if (pdf != null) 'bytes': TransferableTypedData.fromList([pdf]),
        if (disk != null) ...{
          'path': await disk.file.resolveSymbolicLinks(),
          'length': disk.length,
        },
      }) as TransferableTypedData;
      final info = jsonDecode(utf8.decode(bytes.materialize().asUint8List()));
      if (info case {'session': int token, 'pageCount': int count}
          when token > 0 && count >= 1 && count <= 10000) {
        final id = ++_next;
        _sessions[id] = _Session(token);
        final summary = info['summary'];
        return (
          session: id,
          summary: summary is Map<String, dynamic> ? summary : null,
        );
      }
      throw const FormatException('Invalid native PDF session response');
    } finally {
      _opening--;
      await _idle();
    }
  }

  Future<Uint8List> encodeDjvu(List<Uint8List> images, {bool bundle=false}) async {
    if (!djvu || images.isEmpty || images.length > 32 ||
        (!bundle && images.length != 1) ||
        images.fold<int>(0,(n,bytes)=>n+bytes.length)>maxPdfDocumentBytes) {
      throw const FormatException('Invalid DjVu images');
    }
    final worker = _worker ??= DocumentWorker(workerEntry, configuration: {
      'djvu': true, if (libraryPath != null) 'library': libraryPath,
    });
    _opening++;
    try {
      final transfer = await worker.request('raster', {
        'op': bundle ? 'bundle' : 'photo',
        if (bundle) 'sizes': [for (final page in images) page.length],
        'bytes': TransferableTypedData.fromList(images),
      }) as TransferableTypedData;
      return transfer.materialize().asUint8List();
    } finally {
      _opening--;
      await _idle();
    }
  }

  Future<Uint8List> djvuCopy(
    int session,
    Map<String, dynamic> request, {
    Uint8List? source,
    Uint8List? append,
  }) async {
    final state = _get(session);
    if (!djvu ||
        (source?.length ?? 0) + (append?.length ?? 0) > maxPdfDocumentBytes) {
      throw const FormatException('Invalid DjVu copy input');
    }
    final transfer = await _worker!.request('raster', {
      ...request,
      'op': source == null ? 'exportPdf' : 'copy',
      'session': state.native,
      if (source != null) ...{
        'size': source.length,
        'bytes': TransferableTypedData.fromList([source, ?append]),
      },
    }) as TransferableTypedData;
    if (state.closed) throw StateError('Closed DjVu session');
    return transfer.materialize().asUint8List();
  }

  @override
  Future<Uint8List> render(int session, int page, {int width = 1000}) =>
      _render(session, page, width: width);

  @override
  Future<Uint8List> renderTile(int session, int page, PdfPageTile tile) async {
    pdfTileArguments(tile);
    return _render(session, page, width: tile.pageWidth, tile: tile);
  }

  Future<Uint8List> _render(
    int session,
    int page, {
    required int width,
    PdfPageTile? tile,
  }) async {
    if (page < 0 ||
        width < 96 ||
        width > (tile == null ? 1600 : maxPdfTilePageWidth)) {
      throw RangeError('Invalid PDF raster page/width');
    }
    final state = _get(session);
    final result = await _worker!.request('raster', {
      'op': tile == null ? 'page' : 'tile',
      'session': state.native,
      'page': page,
      'width': width,
      if (djvu && tile == null && width == 160) 'thumbnail': true,
      if (tile != null) 'tile': [tile.x, tile.y, tile.width, tile.height],
    }) as TransferableTypedData;
    if (state.closed) throw StateError('PDF raster session is closed');
    final png = result.materialize().asUint8List();
    if (png.length < 24 ||
        png.length > 24 * 1024 * 1024 ||
        png.take(8).join(',') != '137,80,78,71,13,10,26,10') {
      throw const FormatException('Invalid native PDF PNG');
    }
    final header = ByteData.sublistView(png);
    final w = header.getUint32(16), h = header.getUint32(20);
    if (w == 0 ||
        h == 0 ||
        w > maxPdfRasterSide ||
        h > maxPdfRasterSide ||
        w * h > maxPdfRasterPixels ||
        (tile != null && (w != tile.width || h != tile.height))) {
      throw const FormatException('Invalid native PDF raster dimensions');
    }
    nativeRenders++;
    return png;
  }

  Future<Object?> _query(int session, Map<String, Object> args) async {
    final state = _get(session);
    final bytes = await _worker!.request('raster', {
      ...args,
      'session': state.native,
    }) as TransferableTypedData;
    if (state.closed) throw StateError('Reading session is closed');
    return jsonDecode(utf8.decode(bytes.materialize().asUint8List()));
  }

  @override
  Future<PdfFindBatch> findText(
    int session,
    String query,
    int start,
    int limit,
  ) async {
    if (!djvu) throw UnsupportedError('Use the PDF document backend');
    return parsePageHits(
      await _query(session, {
        'op': 'find',
        'query': query,
        'start': start,
        'limit': limit,
      }) as Map,
    );
  }

  @override
  Future<PdfReadingText> readText(int session, int page) async {
    if (page < 0) throw RangeError.value(page, 'page');
    final result = await _query(session, {'op': 'text', 'page': page});
    if (result case {'text': String text, 'truncated': bool truncated}) {
      return (text: text, truncated: truncated);
    }
    throw const FormatException('Invalid PDF text response');
  }

  @override
  Future<PdfOcrResult> recognize(int session, int page) async {
    if (page < 0) throw RangeError.value(page, 'page');
    final state = _get(session);
    final recognize = recognizeImage;
    if (recognize == null) {
      throw UnsupportedError('Page image OCR is unavailable');
    }
    final png = await render(session, page, width: 1440);
    if (state.closed) throw StateError('PDF raster session is closed');
    final result = await recognize(png);
    if (state.closed) throw StateError('PDF raster session is closed');
    return result;
  }

  @override
  Future<void> close(int session) async {
    final state = _sessions.remove(session);
    if (state == null) return;
    state.closed = true;
    try {
      await _worker!.request('raster', {
        'op': 'close',
        'session': state.native,
      });
    } finally {
      await _idle();
    }
  }
}
