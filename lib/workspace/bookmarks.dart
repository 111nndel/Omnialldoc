import 'dart:convert';
import 'dart:io';

import 'editor_kind.dart';

/// Positional bookmarks stay local, including for read-only files.
/// Printed documents use a block and UTF-16 cursor to survive repagination.
/// The saved page number labels the bookmark. It is not the jump target.
typedef DocumentPlace = ({
  int index,
  double offset,
  String? sheet,
  String? cell,
  int? wordCursor,
  int? printedPage,
});
typedef DocumentBookmark = ({String name, DocumentPlace place});

DocumentPlace documentPlace(
  int index, {
  double offset = 0,
  String? sheet,
  String? cell,
  int? wordCursor,
  int? printedPage,
}) => (index: index, offset: offset, sheet: sheet, cell: cell, wordCursor: wordCursor, printedPage: printedPage);

/// Loaded on demand. Keeping marks outside index.json avoids re-encoding
/// every book's marks whenever scrolling updates one reading position.
class BookmarkStore {
  BookmarkStore(this._file, this.kind, this._serialize);

  final Future<T> Function<T>(Future<T> Function()) _serialize;

  final File _file;
  final EditorKind kind;

  Future<List<DocumentBookmark>> read() => _serialize(() async {
    if (!await _file.exists()) return const [];
    final data = jsonDecode(await _file.readAsString()) as Map;
    if (data['kind'] != kind.name) {
      throw const FormatException('Bookmark format');
    }
    return [
      for (final item in data['items'] as List)
        (
          name: item['name'] as String,
          place: documentPlace(
            item['index'] as int,
            offset: (item['offset'] as num?)?.toDouble() ?? 0,
            sheet: item['sheet'] as String?,
            cell: item['cell'] as String?,
            wordCursor: item['wordCursor'] as int?,
            printedPage: item['printedPage'] as int?,
          ),
        ),
    ];
  });

  Future<void> write(List<DocumentBookmark> items) => _serialize(() async {
    final json = jsonEncode({
      'kind': kind.name,
      'items': [
        for (final mark in items)
          {
            'name': mark.name,
            'index': mark.place.index,
            if (mark.place.offset != 0) 'offset': mark.place.offset,
            'sheet': ?mark.place.sheet,
            'cell': ?mark.place.cell,
            'wordCursor': ?mark.place.wordCursor,
            'printedPage': ?mark.place.printedPage,
          },
      ],
    });
    final tmp = File('${_file.path}.tmp');
    await tmp.writeAsString(json, flush: true);
    await tmp.rename(_file.path);
  });
}
