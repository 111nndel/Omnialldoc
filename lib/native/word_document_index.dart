/// Read-only document snapshot. No document parsing or platform services.
typedef WordFindMatch = ({int block, int start, int end, bool editable});
typedef WordHeading = ({int position, int level, String text});

class WordDocumentIndex {
  WordDocumentIndex(Iterable<Map> source)
    : blocks = List.unmodifiable(
        source.map(Map<String, dynamic>.unmodifiable),
      ) {
    final headings = <WordHeading>[];
    final paragraphs = <int>[];
    final tables = <int>[];
    for (var i = 0; i < blocks.length; i++) {
      final block = blocks[i];
      _positions[block['block'] as int] = i;
      if (block.containsKey('cells')) {
        // Even a table too large to preview has a position in the document.
        tables.add(i);
        continue;
      }
      paragraphs.add(i);
      final level = block['outlineLevel'];
      final text = block['text']?.toString() ?? '';
      if (level is int && level >= 0 && level < 9 && text.trim().isNotEmpty) {
        headings.add((position: i, level: level, text: text));
      }
    }
    this.headings = List.unmodifiable(headings);
    paragraphPositions = List.unmodifiable(paragraphs);
    tablePositions = List.unmodifiable(tables);
  }

  final List<Map<String, dynamic>> blocks;
  final _positions = <int, int>{};
  late final List<WordHeading> headings;
  late final List<int> paragraphPositions;
  late final List<int> tablePositions;
  static final _word = RegExp(
    r"[\p{L}\p{N}][\p{L}\p{M}\p{N}]*(?:['’‐‑-][\p{L}\p{N}][\p{L}\p{M}\p{N}]*)*",
    unicode: true,
  );
  static int _countWords(String text) => _word.allMatches(text).length;
  late final int _bodyWords = blocks.fold<int>(
    0,
    (sum, block) => sum + _countWords(block['text']?.toString() ?? ''),
  );

  int wordCount({int? draftBlock, String? draft}) {
    final position = _positions[draftBlock];
    if (position == null || draft == null) return _bodyWords;
    final saved = blocks[position]['text']?.toString() ?? '';
    return _bodyWords - _countWords(saved) + _countWords(draft);
  }

  int? positionOf(int block) => _positions[block];
  (String, bool, int?, String?)? _findKey;
  List<WordFindMatch> _matches = const [];

  /// Exact, case-sensitive, non-overlapping UTF-16 matches, as before. Cursor
  /// motion/panel rebuilds reuse results; any query, draft or snapshot change
  /// invalidates them. The result remains bounded to 10,000 matches.
  List<WordFindMatch> find(
    String query, {
    bool wholeWords = false,
    int? draftBlock,
    String? draft,
  }) {
    final key = (query, wholeWords, draftBlock, draft);
    if (_findKey == key) return _matches;
    final found = <WordFindMatch>[];
    if (query.isNotEmpty) {
      // Keep UTF-16 offsets for the editor and match Rust's XID boundaries.
      final Pattern pattern = wholeWords
          ? RegExp(
              r'(?<!\p{XID_Continue})' +
                  RegExp.escape(query) +
                  r'(?!\p{XID_Continue})',
              unicode: true,
            )
          : query;
      for (final block in blocks) {
        final id = block['block'] as int;
        final text = draftBlock == id && draft != null
            ? draft
            : block['text']?.toString() ?? '';
        for (final match in pattern.allMatches(text)) {
          found.add((
            block: id,
            start: match.start,
            end: match.end,
            editable: block['editable'] == true,
          ));
          if (found.length == 10000) break;
        }
        if (found.length == 10000) break;
      }
    }
    _findKey = key;
    return _matches = List.unmodifiable(found);
  }
}
