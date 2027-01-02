import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'document_worker.dart';
import 'native_core_library.dart';

typedef BookInfo = ({String title, String author, List<String> chapters});
typedef BookBlock = ({String kind, String value});
typedef BookHit = ({int chapter, int block, String snippet});

abstract interface class BookReader {
  Future<BookInfo> open(Uint8List bytes, String extension, String name);
  Future<List<BookBlock>> chapter(int index);
  Future<Uint8List> image(int chapter, int block);
  Future<List<BookHit>> find(String query);
  Future<void> close();
}

// The isolate owns exactly one native session. Even closing the tab during
// parsing releases it in order, before DocumentWorker drains and exits.
void _bookWorker((SendPort, Map<String, Object?>) args) async {
  NativeDocumentCall? engine;
  int? session;
  try {
    await serveDocumentWorker(args.$1, (op, payload) {
      final read = engine ??= NativeDocumentCall(
        openNativeCore(libraryPath: args.$2['library'] as String?),
        'ac_ebook_read',
      );
      final params = (payload as Map).cast<String, dynamic>();
      final transfer = params.remove('bytes') as TransferableTypedData?;
      if (op == 'open' && session != null) throw StateError('Already open');
      final result = read(
        transfer?.materialize().asUint8List() ?? Uint8List(0),
        {'op': op, 'session': ?session, ...params},
        maxBytes: 20 * 1024 * 1024,
      );
      if (op == 'image') return TransferableTypedData.fromList([result]);
      final decoded = jsonDecode(utf8.decode(result));
      if (op == 'open') session = decoded['session'] as int;
      return decoded;
    });
  } finally {
    if (session != null) {
      engine!(Uint8List(0), {'op': 'close', 'session': session}, maxBytes: 1);
    }
  }
}

final class NativeBookReader implements BookReader {
  NativeBookReader({String? libraryPath})
    : _worker = DocumentWorker(
        _bookWorker,
        configuration: {'library': libraryPath},
      );

  final DocumentWorker _worker;
  @override
  Future<BookInfo> open(Uint8List bytes, String extension, String name) async {
    final info = await _worker.request('open', {
      'bytes': TransferableTypedData.fromList([bytes]),
      'name': name,
      'ext': extension,
    }) as Map;
    return (
      title: info['title'] as String,
      author: info['author'] as String,
      chapters: (info['chapters'] as List).cast<String>(),
    );
  }

  @override
  Future<List<BookBlock>> chapter(int index) async {
    final items = await _worker.request('chapter', {'chapter': index}) as List;
    return [
      for (final item in items)
        (kind: item[0] as String, value: item[1] as String),
    ];
  }

  @override
  Future<List<BookHit>> find(String query) async {
    final items = await _worker.request('find', {'query': query}) as List;
    return [
      for (final item in items)
        (
          chapter: item[0] as int,
          block: item[1] as int,
          snippet: item[2] as String,
        ),
    ];
  }

  @override
  Future<Uint8List> image(int chapter, int block) async {
    final value = await _worker.request('image', {
      'chapter': chapter,
      'block': block,
    }) as TransferableTypedData;
    return value.materialize().asUint8List();
  }

  @override
  Future<void> close() => _worker.close();
}
