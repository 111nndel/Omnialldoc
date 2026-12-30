import 'package:artofficecraft_mobile/native/word_document_index.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'Whole words respect Unicode, literal queries, drafts and cache keys',
    () {
      final index = WordDocumentIndex([
        {'block': 1, 'text': '😀акт, контракт, акт2, _акт, акт\u0301 и акт!'},
      ]);
      expect(index.find('акт'), hasLength(6));
      expect(index.find('акт', wholeWords: true).map((m) => m.start), [
        2,
        '😀акт, контракт, акт2, _акт, акт\u0301 и '.length,
      ]);
      expect(index.find('акт'), hasLength(6));
      final result = index.find(
        'a a',
        wholeWords: true,
        draftBlock: 1,
        draft: 'xa a a',
      );
      expect(result.single.start, 3);
      expect(
        index
            .find('C++', wholeWords: true, draftBlock: 1, draft: 'C++, XC++')
            .single
            .start,
        0,
      );
    },
  );

  test('Words use body paragraphs and include the active draft once', () {
    final index = WordDocumentIndex([
      {'block': 2, 'text': 'Отчёт — по-русски, 42.'},
      {'block': 5, 'text': "Don't stop 😀"},
    ]);
    expect(index.wordCount(), 5);
    expect(index.wordCount(draftBlock: 2, draft: '💬'), 2);
    expect(index.wordCount(draftBlock: 5, draft: 'а б в'), 6);
    expect(index.wordCount(), 5);
  });

  test(
    'Navigation uses paragraph positions despite non-paragraph block gaps',
    () {
      final source = <Map<String, dynamic>>[
        {'block': 0, 'text': 'Начало', 'outlineLevel': 0},
        {'block': 2, 'text': 'Body', 'outlineLevel': 9},
        {'block': 5, 'text': 'Подраздел 😀', 'outlineLevel': 2},
        {'block': 7, 'text': '  ', 'outlineLevel': 1},
        {'block': 9, 'text': 'Bad metadata', 'outlineLevel': -1},
      ];
      final index = WordDocumentIndex(source);
      source[0]['text'] = 'Mutated';
      expect(index.blocks.first['text'], 'Начало');
      expect(index.positionOf(5), 2);
      expect(index.positionOf(1), isNull);
      expect(index.headings, [
        (position: 0, level: 0, text: 'Начало'),
        (position: 2, level: 2, text: 'Подраздел 😀'),
      ]);
    },
  );

  test(
    'Exact UTF16 search refreshes for query, draft, cancel and new snapshot',
    () {
      final index = WordDocumentIndex([
        {'block': 0, 'text': '😀 cat cat Cat', 'editable': true},
        {'block': 4, 'text': 'cat', 'editable': false},
      ]);
      expect(index.find('cat'), [
        (block: 0, start: 3, end: 6, editable: true),
        (block: 0, start: 7, end: 10, editable: true),
        (block: 4, start: 0, end: 3, editable: false),
      ]);
      expect(index.find('cat', draftBlock: 0, draft: '😀 cat'), [
        (block: 0, start: 3, end: 6, editable: true),
        (block: 4, start: 0, end: 3, editable: false),
      ]);
      expect(index.find('cat', draftBlock: 0, draft: 'gone'), [
        (block: 4, start: 0, end: 3, editable: false),
      ]);
      expect(index.find('cat').length, 3);
      expect(index.find('Cat').single.start, 11);
      expect(index.find(''), isEmpty);
      expect(
        WordDocumentIndex([
          {'block': 0, 'text': 'changed'},
        ]).find('cat'),
        isEmpty,
      );
    },
  );

  test('Search stops at the existing 10000 non-overlapping match bound', () {
    final index = WordDocumentIndex([
      {'block': 0, 'text': 'a' * 30000},
    ]);
    final hits = index.find('aa');
    expect(hits.length, 10000);
    expect(hits.last.start, 19998);
    expect(() => hits.clear(), throwsUnsupportedError);
  });
}
