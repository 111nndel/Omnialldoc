import 'page_search.dart';
import 'dart:isolate';
import 'dart:convert';
import 'dart:io';

export 'page_search.dart' show PdfFindBatch, PdfFindHit;

import 'document_worker.dart';
import 'native_core_library.dart';
import 'grid_window.dart';

import 'dart:typed_data';

import 'wordcraft_bridge.dart';
import 'word_pages.dart';
import 'gridcraft_bridge.dart';
import 'deckcraft_bridge.dart';
import 'pdfcraft_bridge.dart';
import 'pdf_page_renderer.dart' show maxPdfDocumentBytes;

enum NativeDocumentKind { word, grid, deck, pdf }

/// Injectable asynchronous boundary: widgets never parse files or call Rust FFI.
abstract interface class DocumentBackend {
  Future<Uint8List> create([String text = '']);
  Future<Map<String, dynamic>> inspect(Uint8List bytes);
  Future<Uint8List> edit(Uint8List bytes, Map<String, dynamic> request);
}

final _ownedBytes = Expando<bool>('immutable document snapshot');
Uint8List immutableDocumentBytes(Uint8List bytes) {
  if (_ownedBytes[bytes] == true) return bytes;
  return _own(Uint8List.fromList(bytes));
}

// A fresh file read and a transferred buffer have no writable aliases.
Future<Uint8List> readDocumentSnapshot(File file) async =>
    _own(await file.readAsBytes());

Uint8List _own(Uint8List bytes) {
  final owned = bytes.asUnmodifiableView();
  _ownedBytes[owned] = true;
  return owned;
}

/// An edit is published only after its resulting document can be inspected.
class DocumentSnapshot {
  DocumentSnapshot(Uint8List bytes, Map<String, dynamic> preview)
    : bytes = immutableDocumentBytes(bytes),
      preview = _freeze(preview) as Map<String, dynamic>;

  DocumentSnapshot._fromWorker(this.bytes, this.preview);

  final Uint8List bytes;
  final Map<String, dynamic> preview;
}

Object? _freeze(Object? value, [int depth = 0]) {
  if (depth > 64) throw ArgumentError('Document data is nested too deeply');
  if (value is Map) {
    return Map<String, dynamic>.unmodifiable(
      value.map((k, v) => MapEntry(k as String, _freeze(v, depth + 1))),
    );
  }
  if (value is Uint8List) return immutableDocumentBytes(value);
  if (value is List) {
    return List<dynamic>.unmodifiable(value.map((v) => _freeze(v, depth + 1)));
  }
  if (value == null ||
      value is String ||
      value is bool ||
      value is num && value.isFinite) {
    return value;
  }
  throw ArgumentError('Document data must contain JSON values');
}

abstract interface class InspectedDocumentBackend {
  Future<DocumentSnapshot> editInspected(
    Uint8List bytes,
    Map<String, dynamic> request,
  );
}

abstract interface class DocumentBackendLifetime {
  Future<void> close();
}

abstract interface class DocumentImages {
  Future<Uint8List> image(Uint8List bytes, int slide, int media);
}

typedef PdfTextBlock = ({int id, String text});
typedef PdfTextPage = ({List<PdfTextBlock> blocks, bool limited});

abstract interface class PdfImageDocuments {
  Future<Map<String, dynamic>> pdfImages(Uint8List bytes, int page);
}

abstract interface class PdfTextDocuments {
  Future<PdfTextPage> pdfTextBlocks(Uint8List bytes, int page);
}

abstract interface class PdfSearchDocuments {
  Future<PdfFindBatch> pdfFind(
    Uint8List bytes,
    String query,
    int start,
    int limit,
  );
}

abstract interface class DocumentStatistics {
  Future<Map<String, dynamic>> statistics(Uint8List bytes, {int sheet = 0});
}

abstract interface class FormatExportDocuments {
  Future<Uint8List> exportFormat(Uint8List bytes, Map<String, dynamic> options);
}

abstract interface class PdfExportDocuments {
  Future<Uint8List> exportPdf(Uint8List bytes, Map<String, dynamic> options);
}

abstract interface class PdfMergeDocuments {
  Future<Uint8List> mergePdf(
    Uint8List first,
    Uint8List second, {
    required String firstTitle,
    required String secondTitle,
  });
}

abstract interface class GridDocuments {
  Future<Map<String, dynamic>> gridView(
    Uint8List bytes,
    GridWindow window,
    String selected, {
    bool reuseLayout = false,
  });
  Future<DocumentSnapshot> editGridView(
    Uint8List bytes,
    Map<String, dynamic> edit,
    GridWindow window,
    String selected,
  );
}

typedef GridFindHit = ({int sheet, String address, bool hidden});
typedef GridFindCursor = ({int sheet, String? after});
typedef GridFindBatch = ({
  List<GridFindHit> hits,
  GridFindCursor? next,
  int scanned,
});

abstract interface class GridSearchDocuments {
  Future<GridFindBatch> findGridCells(
    Uint8List bytes,
    Map<String, dynamic> request,
  );
}

typedef GridFilterChoice = ({String? value, bool checked});

abstract interface class GridFilterDocuments {
  Future<List<GridFilterChoice>> gridFilterValues(
    Uint8List bytes,
    int sheet,
    String range,
    String column,
  );
}

abstract interface class GridClipboardDocuments {
  Future<Map<String, dynamic>> copyGridRange(
    Uint8List bytes,
    Map<String, dynamic> request,
  );
  Future<DocumentSnapshot> pasteGridRange(
    Uint8List bytes,
    Uint8List source,
    Map<String, dynamic> request,
    GridWindow window,
    String selected,
  );
}

extension GridClipboardTransactions on DocumentBackend {
  Future<Map<String, dynamic>> copyGrid(
    Uint8List bytes,
    Map<String, dynamic> request,
  ) {
    final backend = this;
    if (backend is! GridClipboardDocuments) {
      throw StateError('Grid clipboard backend unavailable');
    }
    return (backend as GridClipboardDocuments).copyGridRange(bytes, request);
  }

  Future<DocumentSnapshot> pasteGrid(
    Uint8List bytes,
    Uint8List source,
    Map<String, dynamic> request,
    GridWindow window,
    String selected,
  ) {
    final backend = this;
    if (backend is! GridClipboardDocuments) {
      throw StateError('Grid clipboard backend unavailable');
    }
    return (backend as GridClipboardDocuments).pasteGridRange(
      bytes,
      source,
      request,
      window,
      selected,
    );
  }
}

extension GridTransactions on DocumentBackend {
  Future<Map<String, dynamic>> inspectGrid(
    Uint8List bytes,
    GridWindow window,
    String selected, {
    bool reuseLayout = false,
  }) async {
    final backend = this;
    if (backend is GridDocuments) {
      return (backend as GridDocuments).gridView(bytes, window, selected, reuseLayout: reuseLayout);
    }
    final parsed = await inspect(bytes);
    final sheets = parsed['sheets'] as List;
    return {
      ...parsed,
      'selection': (sheets[window.sheet]['cells'] as Map)[selected] ?? {},
    };
  }

  Future<DocumentSnapshot> editAndInspectGrid(
    Uint8List bytes,
    Map<String, dynamic> edit,
    GridWindow window,
    String selected,
  ) async {
    final backend = this;
    if (backend is GridDocuments) {
      return (backend as GridDocuments).editGridView(
        bytes,
        edit,
        window,
        selected,
      );
    }
    final next = await this.edit(bytes, edit);
    return DocumentSnapshot(next, await inspectGrid(next, window, selected));
  }
}

extension DocumentTransactions on DocumentBackend {
  Future<DocumentSnapshot> editAndInspect(
    Uint8List bytes,
    Map<String, dynamic> request,
  ) async {
    final backend = this;
    if (backend is InspectedDocumentBackend) {
      return (backend as InspectedDocumentBackend).editInspected(
        bytes,
        request,
      );
    }
    final next = await edit(bytes, request);
    return DocumentSnapshot(next, await inspect(next));
  }
}

Future<void> closeDocumentBackend(DocumentBackend? backend) async {
  if (backend is DocumentBackendLifetime) {
    await (backend as DocumentBackendLifetime).close();
  }
}

final class NativeDocumentBackend
    implements
        DocumentBackend,
        InspectedDocumentBackend,
        DocumentBackendLifetime,
        DocumentImages,
        PdfTextDocuments,
        PdfImageDocuments,
        PdfSearchDocuments,
        PdfMergeDocuments,
        PdfExportDocuments,
        FormatExportDocuments,
        DocumentStatistics,
        WordPageDocuments,
        GridDocuments,
        GridFilterDocuments,
        GridSearchDocuments,
        GridClipboardDocuments {
  NativeDocumentBackend(this.kind, {this.libraryPath});
  final NativeDocumentKind kind;
  final String? libraryPath;
  late final DocumentWorker _worker = DocumentWorker(
    _documentWorkerMain,
    configuration: {'kind': kind.name, 'library': libraryPath},
  );
  bool _started = false, _closed = false;
  Uint8List? _sentBytes;
  int _documentToken = 0;
  int inputTransfers = 0;
  int get workerStarts => _started ? _worker.starts : 0;

  static DocumentBackend? tryOpen(
    NativeDocumentKind kind, {
    String? libraryPath,
  }) {
    try {
      openNativeCore(libraryPath: libraryPath);
      _NativeEngine(kind, libraryPath)._open();
      return NativeDocumentBackend(kind, libraryPath: libraryPath);
    } catch (_) {
      return null;
    }
  }

  Future<Object?> _call(
    String operation,
    Uint8List? bytes,
    Map<String, dynamic> request, {
    Uint8List? source,
  }) {
    if (_closed) return Future.error(StateError('Document backend is closed'));
    // Snapshot mutable buffers and containers before the startup await. Strings
    // remain immutable; UTF-8/JSON encoding and all Rust calls stay in the worker.
    final frozenRequest = _freeze(request);
    TransferableTypedData? transfer;
    if (bytes != null &&
        (!identical(bytes, _sentBytes) || _ownedBytes[bytes] != true)) {
      transfer = TransferableTypedData.fromList([bytes]);
      _sentBytes = bytes;
      _documentToken++;
      inputTransfers++;
    }
    final payload = {
      'bytes': transfer,
      'document': bytes == null ? null : _documentToken,
      'request': frozenRequest,
      if (source != null) 'source': TransferableTypedData.fromList([source]),
    };
    _started = true;
    return _worker.request(operation, payload);
  }

  @override
  Future<Map<String, dynamic>> statistics(Uint8List bytes, {int sheet = 0}) async {
    final result = switch (kind) {
      NativeDocumentKind.grid => await _call('gridInspect', bytes, {'statistics': sheet}),
      NativeDocumentKind.word => await _call('statistics', bytes, const {}),
      _ => throw UnsupportedError('Statistics are already in the preview'),
    };
    return Map<String, dynamic>.from(result as Map);
  }

  // A caret move changes the overlay, not the pixels of the same sheet.
  // Never reuse an image for a mutable buffer, another draft or another page.
  ({int token, int? block, String? draft, WeakReference<WordPage> page})? _printed;

  @override
  Future<WordPage> wordPage(Uint8List bytes, {
    required int page, int? block, int? cursor, String? draft,
  }) async {
    final prior = _printed;
    final draftBlock = draft == null ? null : block;
    final cached = prior != null && prior.token == _documentToken &&
        identical(bytes, _sentBytes) && _ownedBytes[bytes] == true &&
        prior.block == draftBlock && prior.draft == draft
        ? prior.page.target : null;
    final pending = _call('wordPage', bytes, {
      'page': page, 'block': ?block, 'cursor': ?cursor, 'draft': ?draft,
      'reuseImage': ?cached?.number,
    });
    final token = _documentToken;
    final result = WordPage.receive(await pending as Map, cached: cached);
    _printed = (token: token, block: draftBlock, draft: draft, page: WeakReference(result));
    return result;
  }

  @override
  Future<WordPageHit?> wordHit(int page, double x, double y) async {
    final hit = await _call('wordHit', null, {'page': page, 'x': x, 'y': y});
    if (hit case {'block': int block, 'cursor': int cursor}) {
      final row = hit['row'], column = hit['column'];
      return (block: block, cursor: cursor, cell: row is int && column is int
          ? (row: row, column: column) : null);
    }
    return null;
  }

  @override
  Future<void> closeWordPages() async {
    _printed = null;
    if (_started && !_closed) await _call('wordClose', null, const {});
  }

  @override
  Future<Uint8List> exportFormat(Uint8List bytes, Map<String, dynamic> options) async =>
      _bytes(await _call('exportFormat', bytes, options));

  @override
  Future<Uint8List> exportPdf(Uint8List bytes, Map<String, dynamic> options) async =>
      _bytes(await _call('exportPdf', bytes, options));

  Uint8List _bytes(Object? value) {
    return _own((value as TransferableTypedData).materialize().asUint8List());
  }

  DocumentSnapshot _snapshot(Object? value) {
    final result = value as Map;
    return DocumentSnapshot._fromWorker(
      _bytes(result['bytes']),
      result['preview'] as Map<String, dynamic>,
    );
  }

  @override
  Future<Uint8List> create([String text = '']) async =>
      _bytes(await _call('create', null, {'text': text}));
  @override
  Future<Map<String, dynamic>> inspect(Uint8List bytes) async =>
      await _call('inspect', bytes, {}) as Map<String, dynamic>;
  @override
  Future<Uint8List> edit(Uint8List bytes, Map<String, dynamic> request) async =>
      _bytes(await _call('edit', bytes, request));
  @override
  Future<DocumentSnapshot> editInspected(
    Uint8List bytes,
    Map<String, dynamic> request,
  ) async => _snapshot(await _call('editInspect', bytes, request));

  @override
  Future<Uint8List> image(Uint8List bytes, int slide, int media) async =>
      _bytes(await _call('image', bytes, {'slide': slide, 'media': media}));
  @override
  Future<Map<String, dynamic>> pdfImages(Uint8List bytes, int page) async =>
      await _call('pdfImages', bytes, {'page': page}) as Map<String, dynamic>;

  @override
  Future<PdfTextPage> pdfTextBlocks(Uint8List bytes, int page) async {
    final result = await _call('pdfTextBlocks', bytes, {'page': page}) as Map;
    return (
      blocks: [
        for (final item in result['blocks'] as List)
          (id: item['id'] as int, text: item['text'] as String),
      ],
      limited: result['limited'] == true,
    );
  }

  @override
  Future<PdfFindBatch> pdfFind(
    Uint8List bytes,
    String query,
    int start,
    int limit,
  ) async {
    final result = await _call('pdfFind', bytes, {
      'query': query,
      'start': start,
      'limit': limit,
    }) as Map;
    return parsePageHits(result);
  }

  @override
  Future<Map<String, dynamic>> gridView(
    Uint8List bytes,
    GridWindow window,
    String selected, {
    bool reuseLayout = false,
  }) async =>
      await _call('gridInspect', bytes, {
        ...window.request(selected),
        if (reuseLayout) 'reuseLayout': true,
      })
          as Map<String, dynamic>;
  @override
  Future<GridFindBatch> findGridCells(
    Uint8List bytes,
    Map<String, dynamic> request,
  ) async {
    final result = await _call('gridInspect', bytes, {'find': request}) as Map;
    final next = result['next'] as Map?;
    return (
      hits: [
        for (final item in result['hits'] as List)
          (
            sheet: item['sheet'] as int,
            address: item['address'] as String,
            hidden: item['hidden'] == true,
          ),
      ],
      next: next == null
          ? null
          : (sheet: next['sheet'] as int, after: next['after'] as String?),
      scanned: result['scanned'] as int,
    );
  }

  @override
  Future<List<GridFilterChoice>> gridFilterValues(
    Uint8List bytes,
    int sheet,
    String range,
    String column,
  ) async {
    final result = await _call('gridInspect', bytes, {
      'filterValues': {'sheet': sheet, 'range': range, 'column': column},
    }) as Map;
    return [
      for (final item in result['items'] as List)
        (value: item['value'] as String?, checked: item['checked'] as bool),
    ];
  }

  @override
  Future<DocumentSnapshot> editGridView(
    Uint8List bytes,
    Map<String, dynamic> edit,
    GridWindow window,
    String selected,
  ) async => _snapshot(
    await _call('gridEditInspect', bytes, {
      'edit': edit,
      'view': window.request(selected),
    }),
  );

  @override
  Future<Map<String, dynamic>> copyGridRange(
    Uint8List bytes,
    Map<String, dynamic> request,
  ) async => await _call('gridCopy', bytes, request) as Map<String, dynamic>;
  @override
  Future<DocumentSnapshot> pasteGridRange(
    Uint8List bytes,
    Uint8List source,
    Map<String, dynamic> request,
    GridWindow window,
    String selected,
  ) async => _snapshot(
    await _call('gridPasteInspect', bytes, {
      'edit': request,
      'view': window.request(selected),
    }, source: source),
  );

  @override
  Future<Uint8List> mergePdf(
    Uint8List first,
    Uint8List second, {
    required String firstTitle,
    required String secondTitle,
  }) async {
    if (kind != NativeDocumentKind.pdf) {
      throw StateError('Not a PDF backend');
    }
    if (first.length + second.length > maxPdfDocumentBytes) {
      throw const FormatException('PDF merge inputs larger than 64 MiB');
    }
    return _bytes(
      await _call('pdfMerge', first, {
        'titles': [firstTitle, secondTitle],
      }, source: second),
    );
  }

  @override
  Future<void> close() async {
    _closed = true;
    if (_started) await _worker.close();
    _sentBytes = null;
  }
}

void _documentWorkerMain((SendPort, Map<String, Object?>) bootstrap) {
  final kind = NativeDocumentKind.values.byName(bootstrap.$2['kind'] as String);
  final engine = _NativeEngine(kind, bootstrap.$2['library'] as String?);
  Uint8List? currentBytes;
  int? currentToken;
  serveDocumentWorker(bootstrap.$1, (operation, raw) {
    final payload = raw as Map;
    final transfer = payload['bytes'] as TransferableTypedData?;
    final token = payload['document'] as int?;
    if (transfer != null) {
      currentBytes = transfer.materialize().asUint8List();
      currentToken = token;
    }
    if (token != null && (token != currentToken || currentBytes == null)) {
      throw StateError('Missing worker input snapshot');
    }
    final bytes = token == null ? null : currentBytes;
    final request = Map<String, dynamic>.from(payload['request'] as Map);
    if (request['png'] case Uint8List image) {
      request['png'] = base64Encode(image);
    }
    if (kind == NativeDocumentKind.word) {
      if (operation == 'wordPage') return engine.pages.render(bytes!, request);
      if (operation == 'wordHit') return engine.pages.hit(request);
      if (operation == 'wordClose') {
        engine.close();
        return true;
      }
    }
    if (operation == 'pdfMerge') {
      final source = (payload['source'] as TransferableTypedData)
          .materialize()
          .asUint8List();
      final next = engine.mergePdf(
        bytes!,
        source,
        (request['titles'] as List).cast<String>(),
      );
      return TransferableTypedData.fromList([next]);
    }
    if (operation == 'gridPasteInspect') {
      final source = (payload['source'] as TransferableTypedData)
          .materialize()
          .asUint8List();
      final next = engine.pasteGrid(
        bytes!,
        source,
        Map<String, dynamic>.from(request['edit'] as Map),
      );
      final preview = engine.call(
        'gridInspect',
        next,
        Map<String, dynamic>.from(request['view'] as Map),
      );
      return {
        'bytes': TransferableTypedData.fromList([next]),
        'preview': _freeze(preview),
      };
    }
    if (operation == 'editInspect' || operation == 'gridEditInspect') {
      final grid = operation == 'gridEditInspect';
      final next = engine.call(
        'edit',
        bytes,
        grid ? Map<String, dynamic>.from(request['edit'] as Map) : request,
      ) as Uint8List;
      final preview = engine.call(
        grid ? 'gridInspect' : 'inspect',
        next,
        grid ? Map<String, dynamic>.from(request['view'] as Map) : const {},
        cacheDeckImages: false,
      );
      return {
        'bytes': TransferableTypedData.fromList([next]),
        'preview': _freeze(preview),
      };
    }
    final result = engine.call(operation, bytes, request);
    return result is Uint8List
        ? TransferableTypedData.fromList([result])
        : _freeze(result);
  }).whenComplete(engine.close);
}

class _NativeEngine {
  _NativeEngine(this.kind, this.library);
  final NativeDocumentKind kind;
  final String? library;
  Object? _bridge;
  WordPageWorker? _pages;
  WordPageWorker get pages => _pages ??= WordPageWorker(library);
  int? _gridReader;
  WeakReference<Uint8List>? _gridInput;
  int? _deckReader;
  WeakReference<Uint8List>? _deckInput;

  void close() {
    _pages?.close();
    final reader = _gridReader;
    _gridReader = null;
    _gridInput = null;
    if (reader != null) (_bridge as GridCraftBridge).closeReader(reader);
    final deckReader = _deckReader;
    _deckReader = null;
    _deckInput = null;
    if (deckReader != null) {
      (_bridge as DeckCraftBridge).closeImageReader(deckReader);
    }
  }

  Map<String, dynamic> _gridView(
    GridCraftBridge engine,
    Uint8List bytes,
    Map<String, dynamic> request,
  ) {
    if (!identical(_gridInput?.target, bytes)) {
      close(); // Release the old model before parsing its replacement.
      _gridReader = engine.openReader(bytes);
      _gridInput = WeakReference(bytes);
    }
    final reader = _gridReader;
    return reader == null
        ? engine.inspectWindow(bytes, request)
        : engine.readWindow(reader, request);
  }

  Object _open() => switch (kind) {
    NativeDocumentKind.word =>
      library == null
          ? WordCraftBridge.tryOpen()!
          : WordCraftBridge.openLibraryForTesting(library!),
    NativeDocumentKind.grid =>
      library == null
          ? GridCraftBridge.tryOpen()!
          : GridCraftBridge.openLibraryForTesting(library!),
    NativeDocumentKind.deck =>
      library == null
          ? DeckCraftBridge.tryOpen()!
          : DeckCraftBridge.openLibraryForTesting(library!),
    NativeDocumentKind.pdf =>
      library == null
          ? PdfCraftBridge.tryOpen()!
          : PdfCraftBridge.openLibraryForTesting(library!),
  };
  Uint8List pasteGrid(
    Uint8List bytes,
    Uint8List source,
    Map<String, dynamic> request,
  ) {
    if (kind != NativeDocumentKind.grid) {
      throw StateError('Not a workbook backend');
    }
    close();
    return ((_bridge ??= _open()) as GridCraftBridge).pasteRange(
      bytes,
      source,
      request,
    );
  }

  Uint8List mergePdf(Uint8List first, Uint8List second, List<String> titles) =>
      ((_bridge ??= _open()) as PdfCraftBridge).merge(first, second, titles);

  Object call(
    String operation,
    Uint8List? bytes,
    Map<String, dynamic> request, {
    bool cacheDeckImages = true,
  }) {
    if (operation == 'exportPdf' || operation == 'exportFormat') {
      if (kind != NativeDocumentKind.word) close();
      return NativeDocumentCall(
        openNativeCore(libraryPath: library),
        operation == 'exportPdf' ? 'ac_office_pdf' : 'ac_office_export',
      )(bytes!, {...request, 'kind': kind.name}, maxBytes: maxPdfDocumentBytes);
    }
    final bridge = _bridge ??= _open();
    switch (kind) {
      case NativeDocumentKind.word:
        final engine = bridge as WordCraftBridge;
        if (operation == 'statistics') return engine.statistics(bytes!);
        if (operation == 'create') {
          return engine.create(request['text'] as String? ?? '');
        }
        if (operation == 'inspect') return engine.inspect(bytes!);
        if (request['action'] == 'append') {
          return engine.appendParagraph(bytes!, request['text'] as String);
        }
        return engine.edit(bytes!, request);
      case NativeDocumentKind.grid:
        final engine = bridge as GridCraftBridge;
        if (operation == 'gridInspect') {
          return _gridView(engine, bytes!, request);
        }
        close(); // Stateless writes/copies must not keep a second parsed model.
        if (operation == 'create') return engine.create();
        if (operation == 'inspect') return engine.inspect(bytes!);
        if (operation == 'gridCopy') return engine.copyRange(bytes!, request);
        return engine.edit(bytes!, request);
      case NativeDocumentKind.deck:
        final engine = bridge as DeckCraftBridge;
        if (operation == 'image') {
          final input = bytes!;
          final slide = request['slide'] as int;
          final media = request['media'] as int;
          if (slide < 0 || media < 0 || !engine.supportsImageReader) {
            return engine.image(input, slide, media);
          }
          if (!identical(_deckInput?.target, input)) {
            close();
            _deckReader = engine.openImageReader(input, preview: false).session;
            _deckInput = WeakReference(input);
          }
          final reader = _deckReader;
          return (reader == null
                  ? null
                  : engine.readImage(reader, slide, media)) ??
              engine.image(input, slide, media);
        }
        if (operation == 'inspect') {
          final input = bytes!;
          if (cacheDeckImages &&
              engine.supportsImageReader &&
              !identical(_deckInput?.target, input)) {
            close();
            final opened = engine.openImageReader(input, preview: true);
            _deckReader = opened.session;
            _deckInput = WeakReference(input);
            return opened.preview!;
          }
          return engine.inspect(input);
        }
        close();
        if (operation == 'create') return engine.create();
        return engine.edit(bytes!, request);
      case NativeDocumentKind.pdf:
        final engine = bridge as PdfCraftBridge;
        if (operation == 'create') return engine.create();
        if (operation == 'inspect') return engine.inspect(bytes!);
        if (operation == 'pdfFind') return engine.find(bytes!, request);
        if (operation == 'pdfImages') {
          return engine.pageImages(bytes!, request['page'] as int);
        }
        if (operation == 'pdfTextBlocks') {
          return engine.textBlocks(bytes!, request['page'] as int);
        }
        return engine.edit(bytes!, request);
    }
  }
}
