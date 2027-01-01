import '../platform/document_files.dart';
import '../platform/application_storage.dart';
import '../dictation/gigaam_dictation.dart';
import '../dictation/word_dictation_dialog.dart';
import '../dictation/word_dictation_input.dart';
import '../workspace/editor_kind.dart';
import '../l10n/app_strings.dart';
import '../workspace/draft_store.dart';

import 'dart:async';
import 'dart:convert';

import '../ui/document_colors.dart';
import '../ui/office_tool_sections.dart';
import '../ui/editor_tools.dart';
import 'word_inline_controller.dart';
import 'word_page_canvas.dart';
import 'word_pages.dart';
import 'word_document_index.dart';
import 'word_table.dart';
import 'word_navigation_panel.dart';
import 'document_history.dart';
import 'document_backend.dart';
import 'editor_file_actions.dart';
import 'file_information.dart';
import 'office_pdf_export.dart';
import 'office_format_export.dart';
import 'picture_panel.dart';
import 'word_references.dart';
import 'word_revisions.dart';
import 'imported_filename.dart';
import 'dart:io';
import '../ui/editor_file_title.dart';
import '../ui/editor_startup.dart';
import '../workspace/bookmarks.dart';
import '../workspace/editor_launch.dart';

import 'dart:typed_data';

import 'package:flutter/rendering.dart' show RenderAbstractViewport, RenderSliverMultiBoxAdaptor;
import 'package:material_ui/material_ui.dart';

import 'office_import.dart';
import 'unsaved_changes_guard.dart';

/// Editable reflow, paginated print layout and selectable reading view.
class NativeWordScreen extends StatefulWidget {
  const NativeWordScreen({
    super.key,
    this.launch,
    this.onRemember,
    this.draft,
    this.backend,
    this.files = const MobileDocumentFiles(),
    this.storage = const AndroidApplicationStorage(),
    this.createDictationInput = GigaAmDictation.new,
  });
  final EditorLaunch? launch;
  final RememberFile? onRemember;
  final DraftSession? draft;
  final DocumentBackend? backend;
  final DocumentFiles files;
  final ApplicationStorage storage;
  final CreateWordDictationInput createDictationInput;
  @override
  State<NativeWordScreen> createState() => _NativeWordScreenState();
}

class _NativeWordScreenState extends State<NativeWordScreen>
    with EditorStartup<NativeWordScreen> {
  bool restoringDraft = false, draftQueued = false;
  void draftStatusChanged() {
    if (mounted) setState(() {});
  }

  bool reading = false, pageEditable = true;
  bool paged = false;
  int _printedPage = 0, _firstCursor = 0;
  WordPageTarget _target = WordPageTarget(0);

  bool get tracking => review['tracking']==true;
  bool canType(Map block) => block['editable']==true || tracking && block['trackable']==true;
  Map<String,dynamic> typedText(int id) => {
    'action':'paragraph', 'block':id,'text':inline.text,
    if(tracking) 'date':DateTime.now().toUtc().toIso8601String(),
  };

  Future<List<Map>?> compareCopy() async {
    if(busy || operationPending || inlineDirty || engine==null) return null;
    final snapshot=document;
    final path=await widget.files.open(EditorKind.word);
    if(!mounted || path==null || document!=snapshot) return null;
    final file=File(path);
    if(await file.length()>64*1024*1024) throw const FormatException('File too large');
    final copy=await prepareOfficeCopy(EditorKind.word,await file.readAsBytes(),
      pickedFilename(path,EditorKind.word));
    if(!mounted || document!=snapshot) return null;
    final second=await engine!.inspect(copy.bytes);
    if(!mounted || document!=snapshot) return null;
    return (second['blocks'] as List).cast<Map>();
  }

  int zoom = 100;

  void queueDraft() {
    if (draftQueued || restoringDraft || widget.draft == null) return;
    draftQueued = true;
    scheduleMicrotask(() {
      draftQueued = false;
      final bytes = document;
      if (!mounted || restoringDraft || bytes == null) return;
      widget.draft!.live?.move({
        'anchor':_anchorBlock,'offset':_scrollOffset,
        if (reading) 'reading': true,
        if (paged) 'printedPage': _printedPage,
        if (zoom != 100) 'zoom': zoom,
        'block':activeBlock ?? selectedBlock,'cursor':inline.selection.extentOffset,
      });
      widget.draft!.update(
        bytes: bytes,
        pending: inlineDirty && activeBlock != null
              ? typedText(activeBlock!) : null,
        apply: (command) => engine!.edit(bytes,command),
        name: filename,
        dirty: changed || inlineDirty,
        editor: {
          'changed': changed,
          'activeBlock': activeBlock,
          'text': inline.text,
          'baseOffset': inline.selection.baseOffset,
          'extentOffset': inline.selection.extentOffset,
        },
      );
    });
  }

  final findText = TextEditingController(),
      replaceText = TextEditingController();
  static const _documentCenter = ValueKey('word-document-center');
  int _anchorBlock = 0, _scrollRevision = 0;
  double _scrollOffset = 0;
  ScrollController? _restoredScroll;
  final _before = GlobalKey(), _after = GlobalKey();
  static const _pageGap = 14.0, _paperPadding = 32.0;

  // Inspect only mounted paragraphs when the menu is opened. A remote search
  // result may be the center of two slivers with negative scroll offsets.
  DocumentPlace _bookmarkPlace() {
    if (paged) return documentPlace(_anchorBlock, wordCursor: _firstCursor, printedPage: _printedPage);
    DocumentPlace? place;
    double best = double.infinity;
    for (final key in [_before, _after]) {
      final list = key.currentContext?.findRenderObject();
      if (list is! RenderSliverMultiBoxAdaptor || !list.attached) continue;
      final viewport = RenderAbstractViewport.of(list);
      for (
        var child = list.firstChild;
        child != null;
        child = list.childAfter(child)
      ) {
        final y = child.localToGlobal(Offset.zero, ancestor: viewport).dy;
        if (!y.isFinite || y >= best || y + child.size.height <= 0) continue;
        final row = list.indexOf(child);
        final index = key == _before
            ? _anchorBlock - 1 - row
            : _anchorBlock + row;
        if (index < 0 || index >= blocks.length) continue;
        best = y;
        place = documentPlace(
          index,
          offset: (index == 0 ? _pageGap + _paperPadding : 0.0) - y,
        );
      }
    }
    return place ?? documentPlace(_anchorBlock, offset: _scrollOffset);
  }

  Future<void> _jumpToBookmark(DocumentPlace place) => guarded(() async {
    if (place.index < 0 ||
        place.index >= blocks.length ||
        !place.offset.isFinite) {
      inform('Эта позиция больше недоступна');
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      navigationTarget = selectedBlock = blocks[place.index]['block'] as int;
      if (place.wordCursor != null && engine is WordPageDocuments) {
        paged = true;
        reading = false;
      }
      _positionAt(place.index, place.offset, cursor: place.wordCursor);
    });
  });

  void _positionAt(int anchor, double offset, {int? cursor}) {
    if (paged && anchor >= 0 && anchor < blocks.length) {
      _anchorBlock = anchor;
      _scrollOffset = 0;
      _firstCursor = cursor ?? 0;
      _target = WordPageTarget(_printedPage,
          block: blocks[anchor]['block'] as int, cursor: _firstCursor);
      return;
    }
    final old = _restoredScroll;
    _anchorBlock = anchor;
    _scrollOffset = offset;
    _restoredScroll = ScrollController(
      initialScrollOffset: offset,
      keepScrollOffset: false,
    );
    _scrollRevision++;
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
  }

  void restorePosition() {
    final position = widget.draft?.live?.position;
    if (position == null || position.isEmpty || blocks.isEmpty) return;
    reading = position['reading'] == true;
    final scale = position['zoom'];
    if (scale is int && scale >= 75 && scale <= 200) zoom = scale;
    _positionAt(
      (position['anchor'] as int? ?? 0).clamp(0, blocks.length - 1),
      (position['offset'] as num? ?? 0).toDouble(),
    );
    if (position['printedPage'] case final int page
        when page >= 0 && engine is WordPageDocuments) {
      paged = true;
      reading = false;
      _printedPage = page;
      _target = WordPageTarget(page);
    }
    final block = position['block'];
    if (block is int && textIndex.positionOf(block) != null) {
      selectedBlock = block;
    }
  }

  int findCursor = -1;
  bool wholeWords = false;
  Map<String,dynamic> review = const {};
  Map<String,Uint8List> pictures = const {};
  WordDocumentIndex textIndex = WordDocumentIndex(const []);
  int? navigationTarget;
  List<WordFindMatch> get findMatches => textIndex.find(
    findText.text,
    wholeWords: wholeWords,
    draftBlock: inlineDirty ? activeBlock : null,
    draft: inlineDirty ? inline.text : null,
  );

  Future<void> findNext(int direction) => guarded(() async {
    final matches = findMatches;
    if (matches.isEmpty) return;
    findCursor = findCursor < 0
        ? (direction > 0 ? 0 : matches.length - 1)
        : (findCursor + direction) % matches.length;
    final match = matches[findCursor];
    final position = textIndex.positionOf(match.block);
    if (position == null) return;
    final block = blocks[position];
    if (match.editable) {
      startInline(block, focus: false);
      inline.selection = TextSelection(
        baseOffset: match.start,
        extentOffset: match.end,
      );
    } else {
      setState(() => selectedBlock = match.block);
    }
    revealBlock(match.block, cursor: match.start);
  });

  Future<void> replaceFound(bool all) => guarded(() async {
    if (document == null) return;
    final matches = findMatches;
    if (matches.isEmpty) return;
    final match = matches[(findCursor < 0 ? 0 : findCursor) % matches.length];
    if ((!all && !match.editable) || (all && matches.any((m) => !m.editable))) {
      inform('Некоторые совпадения защищены от редактирования');
      return;
    }
    final previous = document!;
    final replacement = replaceText.text;
    final result = await engine!.editAndInspect(previous, {
      'action': all ? 'replace_all' : 'replace_one',
      'find': findText.text,
      'replacement': replacement,
      if (wholeWords) 'wholeWords': true,
      if (!all) ...{
        'block': match.block,
        'start': match.start,
        'end': match.end,
      },
    });
    await updatePreview(result.bytes, preview: result.preview);
    if (!mounted) return;
    history.push(previous);
    final after = findMatches;
    final next = after.indexWhere(
      (m) =>
          m.block > match.block ||
          m.block == match.block && m.start >= match.start + replacement.length,
    );
    setState(() {
      changed = true;
      findCursor = all || next < 0 ? -1 : next;
    });
    inform(
      '${tr(context, 'Заменено совпадений')}: ${all ? matches.length : 1}',
    );
  });

  Widget linkPanel() {
    final id = activeBlock;
    final selection = inline.selection;
    const hint = UiText('Выделите текст или поставьте курсор на ссылку.');
    if (id == null || !selection.isValid) return hint;
    final source = inline.text;
    var start = selection.start, end = selection.end;
    String? existing;
    if (!inlineDirty) {
      final paragraph = blocks[textIndex.positionOf(id)!];
      int offset = 0;
      int linkStart = 0;
      String? previous;
      for (final run in paragraph['runs'] as List? ?? const []) {
        final link = run['link'] as String?;
        if (link != previous) linkStart = offset;
        offset += (run['text'] as String? ?? '').length;
        if (link != null && start >= linkStart && start < offset) {
          if (selection.isCollapsed) {
            start = linkStart;
            end = offset;
          }
          if (end <= offset) existing = link;
        }
        previous = link;
      }
    }
    if (start >= end || end > source.length) return hint;
    return _WordLinkForm(
      key: ValueKey((id, start, end, existing)),
      initial: existing ?? '',
      onChange: busy || operationPending ? null : (url) async {
        if (activeBlock != id || inline.text != source) return;
        final saved = await commitInline(patch: {
          'start': start, 'end': end, 'char': {'link': url},
        });
        if (mounted && saved) {
          toolPanel.currentState?.setExpanded(false);
          inform(url == null ? 'Ссылка удалена' : 'Ссылка сохранена');
        }
      },
    );
  }

  Widget searchPanel() {
    final matches = findMatches;
    final enabled = !busy && !operationPending && matches.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const Key('word-find-input'),
          controller: findText,
          maxLength: 256,
          decoration: InputDecoration(labelText: tr(context, 'Найти текст')),
          onChanged: (_) => setState(() => findCursor = -1),
          onSubmitted: (_) {
            if (!busy) findNext(1);
          },
        ),
        Text(tr(context, 'Точное совпадение с учётом регистра')),
        WholeWordsOption(
          value: wholeWords,
          onChanged: busy || operationPending ? null : (value) => setState(() {
            wholeWords = value;
            findCursor = -1;
          }),
        ),
        if (tables > 0)
          const UiText('Содержимое таблиц пока не участвует в поиске'),
        Text('${tr(context, 'Совпадений')}: ${matches.length}'),
        if (matches.length >= 10000)
          const UiText('Слишком много совпадений — уточните запрос'),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: enabled ? () => findNext(-1) : null,
              icon: const Icon(Icons.arrow_upward),
              label: const UiText('Предыдущее совпадение'),
            ),
            OutlinedButton.icon(
              onPressed: enabled ? () => findNext(1) : null,
              icon: const Icon(Icons.arrow_downward),
              label: const UiText('Следующее совпадение'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        TextField(
          key: const Key('word-replace-input'),
          controller: replaceText,
          maxLength: 1024,
          decoration: InputDecoration(labelText: tr(context, 'Заменить на')),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton(
              onPressed: enabled ? () => replaceFound(false) : null,
              child: const UiText('Заменить совпадение'),
            ),
            OutlinedButton(
              onPressed: enabled && matches.length < 10000
                  ? () => replaceFound(true)
                  : null,
              child: const UiText('Заменить все'),
            ),
          ],
        ),
      ],
    );
  }

  final toolPanel = GlobalKey<EditorToolPanelState>();
  bool toolsExpanded = false;
  late final DocumentBackend? engine =
      widget.backend ?? NativeDocumentBackend.tryOpen(NativeDocumentKind.word);
  final history = DocumentHistory();
  List<Map<String, dynamic>> blocks = [];
  int? selectedBlock;
  Uint8List? document;
  String filename = 'Документ.docx';
  int tables = 0;
  bool changed = false;
  bool busy = false;
  final inline = WordInlineController();
  final inlineFocus = FocusNode();
  int? activeBlock;
  bool inlineDirty = false;
  bool operationPending = false;

  int? get _dictationTarget {
    final id = activeBlock ?? selectedBlock;
    final position = id == null ? null : textIndex.positionOf(id);
    return position != null && blocks[position]['editable'] == true ? id : null;
  }

  void selectionChanged() {
    if (mounted) setState(() {});
    queueDraft();
  }

  void startInline(
    Map<String, dynamic> block, {
    bool focus = true,
    TextSelection? selection,
  }) {
    inline.load(block, selection: selection);
    setState(() {
      activeBlock = block['block'] as int;
      selectedBlock = activeBlock;
      inlineDirty = false;
      navigationTarget = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && focus && activeBlock != null) inlineFocus.requestFocus();
    });
  }

  Future<bool> commitInline({
    Map<String, dynamic> patch = const {},
    bool finish = false,
    int? block,
  }) async {
    final id = block ?? activeBlock;
    if (id == null) return true;
    if (busy || document == null) return false;
    final editing = activeBlock == id;
    if ((editing && inlineDirty) || patch.isNotEmpty) {
      final previous = document!;
      final selection = inline.selection;
      setState(() => busy = true);
      try {
        final updated = await engine!.editAndInspect(previous, {
          'action': 'paragraph',
          'block': id,
          if (editing && inlineDirty) ...typedText(id),
          if (patch.containsKey('char') || patch.containsKey('case')) ...{
            'start': selection.isValid && !selection.isCollapsed
                ? selection.start
                : 0,
            'end': selection.isValid && !selection.isCollapsed
                ? selection.end
                : inline.text.length,
          },
          ...patch,
        });
        await updatePreview(updated.bytes, preview: updated.preview);
        if (!mounted) return false;
        history.push(previous);
        if (editing && tracking) finish=true;
        if (editing && !tracking) {
          final updatedBlock = blocks[textIndex.positionOf(id)!];
          var next = selection;
          if (patch.containsKey('case') && selection.isValid && !selection.isCollapsed) {
            final delta = (updatedBlock['text'] as String).length - inline.text.length;
            next = selection.copyWith(
              baseOffset: selection.baseOffset == selection.end
                  ? selection.end + delta : selection.start,
              extentOffset: selection.extentOffset == selection.end
                  ? selection.end + delta : selection.start,
            );
          }
          inline.load(updatedBlock, selection: next);
        }
        setState(() {
          changed = true;
          inlineDirty = false;
          selectedBlock = id;
        });
      } catch (error) {
        if (editing && inlineDirty) {
          inform(
            'Не удалось применить изменения. Введённый текст оставлен на экране: $error',
          );
        } else {
          inform('Операция не выполнена: $error');
        }
        return false;
      } finally {
        if (mounted) setState(() => busy = false);
        queueDraft();
      }
    }
    if (mounted && finish) {
      inlineFocus.unfocus();
      setState(() {
        activeBlock = null;
        inlineDirty = false;
      });
    }
    return true;
  }

  Future<void> finishInline() async {
    if (operationPending) return;
    await commitInline(finish: true);
  }

  Future<void> formatInline(String property) async {
    if (operationPending) return;
    await commitInline(
      patch: {
        'char': {property: !inline.propertyAtSelection(property)},
      },
    );
  }

  static final _afterWord = RegExp(
    r'[\p{L}\p{M}\p{N}.,!?;:…»)]$',
    unicode: true,
  );
  static final _beforeWord = RegExp(r'^[\p{L}\p{N}]', unicode: true);

  Future<void> dictate() async {
    final id = _dictationTarget;
    final sourceDocument = document;
    if (id == null || sourceDocument == null || busy || operationPending) {
      return;
    }
    final editing = activeBlock == id;
    final before = editing
        ? inline.text
        : blocks[textIndex.positionOf(id)!]['text']?.toString() ?? '';
    final selection = inline.selection;
    final start = editing && selection.isValid
        ? selection.start.clamp(0, before.length)
        : before.length;
    final end = editing && selection.isValid
        ? selection.end.clamp(start, before.length)
        : start;
    inlineFocus.unfocus();
    final dictation = widget.createDictationInput(widget.storage);
    final dictated = await showDialog<String>(
      context: context,
      builder: (_) => WordDictationDialog(input: dictation),
    );
    if (!mounted ||
        dictated == null ||
        !identical(document, sourceDocument) ||
        _dictationTarget != id ||
        (editing && (activeBlock != id || inline.text != before))) {
      return;
    }
    final left = before.substring(0, start);
    final right = before.substring(end);
    final words = dictated;
    final prefix = _afterWord.hasMatch(left) && _beforeWord.hasMatch(words)
        ? ' '
        : '';
    final suffix = _afterWord.hasMatch(words) && _beforeWord.hasMatch(right)
        ? ' '
        : '';
    final text = '$left$prefix$words$suffix$right';
    if (text == before) return;
    if (utf8.encode(text).length > 65536) {
      inform('Для диктовки выберите более короткий абзац.');
      return;
    }
    await guarded(() async {
      final previous = document!;
      final updated = await engine!.editAndInspect(previous, {
        'action': 'paragraph',
        'block': id,
        'text': text,
      });
      await updatePreview(updated.bytes, preview: updated.preview);
      if (!mounted) return;
      history.push(previous);
      setState(() => changed = true);
      if (!editing) revealBlock(id);
      startInline(
        blocks[textIndex.positionOf(id)!],
        focus: false,
        selection: TextSelection.collapsed(
          offset: left.length + prefix.length + words.length + suffix.length,
        ),
      );
    });
  }

  @override
  void dispose() {
    _restoredScroll?.dispose();
    widget.draft?.removeListener(draftStatusChanged);
    if (widget.draft != null) unawaited(widget.draft!.close());
    inline.removeListener(selectionChanged);
    inline.dispose();
    inlineFocus.dispose();
    findText.dispose();
    replaceText.dispose();
    if (widget.backend == null) unawaited(closeDocumentBackend(engine));
    super.dispose();
  }

  void inform(String value) {
    if (mounted) editorNotice(context, value);
  }

  Future<void> updatePreview(
    Uint8List bytes, {
    Map<String, dynamic>? preview,
    bool newDocument = false,
  }) async {
    bytes = immutableDocumentBytes(bytes);
    final summary = preview ?? await engine!.inspect(bytes);
    if (!mounted) return;
    final paragraphs = summary['blocks'];
    if (paragraphs is! List) {
      throw const FormatException('WordCraft не вернул абзацы');
    }
    final index = WordDocumentIndex(paragraphs.cast<Map>());
    setState(() {
      document = bytes;
      textIndex = index;
      review = (summary['review'] as Map? ?? const {}).cast<String,dynamic>();
      pictures = (summary['pictures'] as Map? ?? const {}).cast<String,Uint8List>();
      pageEditable = summary['pageSetup']?['editable'] != false;
      blocks = textIndex.blocks;
      if (newDocument) navigationTarget = null;
      if (newDocument || _anchorBlock >= blocks.length) {
        _anchorBlock = 0;
        _scrollRevision++;
      }
      selectedBlock =
          blocks.where((b) => b['editable'] == true).firstOrNull?['block']
              as int?;
      tables = (summary['tables'] as num?)?.toInt() ?? 0;
    });
  }

  Future<void> guarded(Future<void> Function() action) async {
    if (busy || operationPending || engine == null) return;
    operationPending = true;
    try {
      if (!await commitInline(finish: true) || !mounted) return;
      setState(() => busy = true);
      await action();
    } catch (error) {
      inform('Операция не выполнена: $error');
    } finally {
      operationPending = false;
      if (mounted) setState(() => busy = false);
      queueDraft();
    }
  }

  Future<void> createNew() => guarded(() async {
    final strings = Localizations.of<AppStrings>(context, AppStrings);
    String translated(String value) => strings?.translate(value) ?? value;
    final bytes = await engine!.create();
    await updatePreview(bytes, newDocument: true);
    setState(() {
      filename = translated('Новый документ.docx');
      changed = true;
    });
    history.clear();
  });

  Future<void> appendParagraph() => guarded(() async {
    if (document == null) return;
    final previous = document!;
    final updated = await engine!.editAndInspect(previous, {
      'action': 'append',
      'text': '',
    });
    await updatePreview(updated.bytes, preview: updated.preview);
    if (!mounted) return;
    history.push(previous);
    setState(() => changed = true);
    revealBlock(blocks.last['block'] as int);
    startInline(blocks.last);
    toolPanel.currentState?.setExpanded(false);
  });

  Future<void> changeParagraph(int anchor, String action, int offset, {int? split}) => guarded(() async {
    if (document == null) return;
    final previous = document!;
    final joinAt = action == 'join_next'
        ? (blocks[textIndex.positionOf(anchor)!]['text'] as String).length
        : null;
    final result = await engine!.editAndInspect(previous, {
      'action': action,
      'block': anchor,
      if (action == 'insert_paragraph') 'before': offset == 0,
      'start': ?split,
    });
    final id = anchor + offset;
    await updatePreview(result.bytes, preview: result.preview);
    if (!mounted) return;
    history.push(previous);
    setState(() => changed = true);
    // A split already happens at the visible caret. Recentring the viewport
    // on the second half would hide the line the user just edited.
    final caret = split != null ? 0 : joinAt;
    if (caret == null) revealBlock(id);
    startInline(
      blocks[textIndex.positionOf(id)!],
      selection: caret == null ? null : TextSelection.collapsed(offset: caret),
    );
    toolPanel.currentState?.setExpanded(false);
  });

  Future<void> editReference(int? id, Map<String, dynamic> request) =>
      guarded(() async {
        final previous = document!;
        final result = await engine!.editAndInspect(previous, {
          ...request,
          'block': ?id,
        });
        await updatePreview(result.bytes, preview: result.preview);
        if (!mounted) return;
        history.push(previous);
        setState(() {
          changed = true;
          if (id != null) selectedBlock = id;
        });
        toolPanel.currentState?.setExpanded(false);
        if (request['action'] == 'insert_toc') {
          revealBlock(0);
        } else if (id != null) {
          revealBlock(request['action'] == 'insert_picture' ? id + 1 : id);
        }
      });

  Future<void> editTable(int id, Map<String,dynamic> command) => guarded(() async {
    final previous = document!;
    final result = await engine!.editAndInspect(previous, {
      'action': 'table', 'block': id, ...command,
    });
    await updatePreview(result.bytes, preview: result.preview);
    if (!mounted) return;
    history.push(previous);
    setState(() => changed = true);
    if (command['operation'] == 'insert') {
      toolPanel.currentState?.setExpanded(false);
      revealBlock(id + 1);
    }
  });

  Future<void> editParagraph(Map<String, dynamic> block) async {
    if (busy ||
        operationPending ||
        !canType(block) ||
        activeBlock == block['block']) {
      return;
    }
    final id = block['block'];
    operationPending = true;
    try {
      if (!await commitInline(finish: true) || !mounted) return;
      startInline(blocks.firstWhere((b) => b['block'] == id));
    } finally {
      operationPending = false;
    }
  }

  Future<void> restoreHistory(bool undo) => guarded(() async {
    if (document == null || (undo ? !history.canUndo : !history.canRedo)) {
      return;
    }
    final previous = document!;
    final target = undo ? history.undoTarget : history.redoTarget;
    if (target == null) return;
    await updatePreview(target);
    if (!mounted) return;
    if (undo) {
      history.undo(previous);
    } else {
      history.redo(previous);
    }
    setState(() => changed = true);
  });
  Future<void> fileInformation() => guarded(() async {
    if (restoringDraft || document == null) return;
    final counts = await (engine as DocumentStatistics).statistics(document!);
    if (!mounted) return;
    await showFileInformation(
      context,
      name: filename,
      importedExtension: widget.draft?.live?.importedExtension,
      bytes: document!.length,
      details: textDetails(counts),
    );
  });

  Future<void> exportCopy([EditorExport target = EditorExport.pdf]) => guarded(() async {
    if (restoringDraft || document == null) return;
    if (!mounted) return;
    if (target == EditorExport.share) {
      await shareEditorCopy(
        files: widget.files,
        kind: EditorKind.word,
        bytes: document!,
        name: filename,
        notify: inform,
      );
      return;
    }
    if (target == EditorExport.format) {
      await exportOfficeFormat(
        context,
        backend: engine as FormatExportDocuments,
        kind: EditorKind.word,
        bytes: document!,
        name: filename,
        sourceExtension: widget.draft?.live?.importedExtension ??
            widget.launch?.name?.split('.').last,
        files: widget.files,
        notify: inform,
      );
      return;
    }
    await exportOfficePdf(
      context,
      backend: engine as PdfExportDocuments,
      kind: NativeDocumentKind.word,
      bytes: document!,
      name: filename,
      files: widget.files,
      notify: inform,
    );
  });

  Future<void> saveAs() => guarded(() async {
    if (restoringDraft) {
      inform('Черновик восстановлен не полностью. Он сохранён на главном экране.');
      return;
    }
    if (document == null) return;
    final snapshot = document!;
    await saveEditorAs(
      files: widget.files,
      kind: EditorKind.word,
      bytes: snapshot,
      name: filename,
      draft: widget.draft,
      remember: widget.onRemember,
      notify: inform,
      onSaved: (name) {
        if (!mounted || !identical(document, snapshot)) return;
        setState(() {
          filename = name;
          changed = false;
        });
      },
    );
  });

  @override
  void initState() {
    super.initState();
    restoringDraft = widget.launch?.recovery != null;
    widget.draft?.addListener(draftStatusChanged);
    inline.addListener(selectionChanged);
    startEditor(
      widget.launch,
      create: createNew,
      open: (request) => guarded(() async {
        final copy = await prepareOfficeCopy(
          EditorKind.word,
          await request.readDocument(),
          request.name ?? filename,
        );
        if (!mounted) return;
        await updatePreview(copy.bytes, newDocument: true);
        if (!mounted) return;
        setState(() {
          filename = copy.name;
          changed = false;
        });
        if (request.recovery == null) restorePosition();
        restoreDraft(request.recovery);
        if (copy.sourceExtension case final String ext) {
          widget.draft?.live?.rememberImport(ext);
          inform(importNotice);
        }
        if (request.recovery == null) await rememberCurrent();
      }),
    );
  }

  void restoreDraft(Map<String, dynamic>? state) {
    if (state == null) return;
    final id = state['activeBlock'];
    if (id != null) {
      final block = blocks
          .where((b) => b['block'] == id && canType(b))
          .firstOrNull;
      if (block == null) {
        throw const FormatException(
          'Абзац черновика не найден. Черновик оставлен для повторного восстановления.',
        );
      }
      inline.load(block);
      revealBlock(id as int);
      activeBlock = id;
      selectedBlock = activeBlock;
      inline.text = state['text'] as String;
      final base = (state['baseOffset'] as int? ?? inline.text.length).clamp(
        0,
        inline.text.length,
      );
      final extent = (state['extentOffset'] as int? ?? base).clamp(
        0,
        inline.text.length,
      );
      inline.selection = TextSelection(baseOffset: base, extentOffset: extent);
      inlineDirty = inline.text != block['text'];
    }
    changed = state['changed'] == true;
    restoringDraft = false;
    setState(() {});
    queueDraft();
  }

  Future<void> rememberCurrent() =>
      rememberEditorFile(widget.onRemember, document, filename, inform);

  Future<void> setPageOption(String option, Object value) => guarded(() async {
    if (document == null || !pageEditable) return;
    final previous = document!, block = selectedBlock;
    final updated = await engine!.editAndInspect(previous, {
      'action': 'page_setup', 'option': option, 'value': value,
    });
    if (!mounted) return;
    await updatePreview(updated.bytes, preview: updated.preview);
    if (!mounted) return;
    history.push(previous);
    setState(() {
      selectedBlock = block;
      changed = true;
    });
    inform('Параметры применены ко всем разделам документа.');
  });

  Future<void> setView({bool? read, int? scale, bool pages = false}) => guarded(() async {
    final place = _bookmarkPlace();
    setState(() {
      if (scale != null) {
        zoom = scale;
        if (!paged) _positionAt(place.index, place.offset);
      } else {
        reading = read == true;
        paged = pages && engine is WordPageDocuments;
        _positionAt(place.index, place.offset, cursor: place.wordCursor);
      }
    });
    toolPanel.currentState?.setExpanded(false);
  });

  EditorTool pageOption(String title, String option, Object value, IconData icon) =>
      EditorTool(title, icon, onPressed: busy || !pageEditable
          ? null : () => setPageOption(option, value));

  Widget editorPanel() {
    final editing = activeBlock != null && !busy && !operationPending && !tracking;
    final canReview = !busy && !operationPending && review['canReview']==true &&
        document!=null && document!.length<=history.byteBudget;
    final anchor = activeBlock ?? selectedBlock;
    final at = textIndex.positionOf(anchor ?? -1);
    final canEditAnchor =
        !busy &&
        !operationPending &&
        at != null &&
        blocks[at]['editable'] == true;
    bool canReorder(int delta) {
      if (!canEditAnchor || anchor == null || blocks[at]['sectionEnd'] == true) {
        return false;
      }
      final neighbor = textIndex.positionOf(anchor + delta);
      return neighbor != null && blocks[neighbor]['editable'] == true &&
          blocks[neighbor]['sectionEnd'] != true;
    }
    final cursor = inline.selection;
    final canSplit = editing && canEditAnchor && cursor.isCollapsed &&
        cursor.start > 0 && cursor.start < inline.text.length;
    final following = anchor == null ? null : textIndex.positionOf(anchor + 1);
    final canJoin = canEditAnchor && blocks[at]['sectionEnd'] != true &&
        following != null && blocks[following]['editable'] == true &&
        blocks[following]['pageBreakBefore'] != true;
    final hasPageBreak = at != null && blocks[at]['pageBreakBefore'] == true;
    EditorTool alignment(String name, String value, IconData icon) =>
        EditorTool(
          name,
          icon,
          onPressed: editing
              ? () => commitInline(patch: {'align': value})
              : null,
        );
    return EditorToolPanel(
      key: toolPanel,
      color: EditorKind.word.tint,
      quickAction: EditorTool(
        'Диктовка',
        Icons.mic_none,
        onPressed: _dictationTarget != null && !busy && !operationPending ? dictate : null,
      ),
      onExpandedChanged: (value) => setState(() => toolsExpanded = value),
      undo: !busy && (history.canUndo || inlineDirty)
          ? () => restoreHistory(true)
          : null,
      redo: !busy && history.canRedo ? () => restoreHistory(false) : null,
      sections: officeSections(
        'word',
        exclude: {'Шрифт и стиль', 'Ж', 'К', 'Ч'},
        leading: {
          'Главная': [
            EditorTool(
              'Стиль',
              Icons.text_fields,
              inline: true,
              builder: (_) => EditorTextStyleControls(
                bold: editing && inline.propertyAtSelection('bold'),
                italic: editing && inline.propertyAtSelection('italic'),
                underline: editing && inline.propertyAtSelection('underline'),
                strike: editing && inline.propertyAtSelection('strike'),
                onStrike: editing ? () => formatInline('strike') : null,
                onBold: editing ? () => formatInline('bold') : null,
                onItalic: editing ? () => formatInline('italic') : null,
                onUnderline: editing ? () => formatInline('underline') : null,
                onSize: editing
                    ? (v) => commitInline(
                        patch: {
                          'char': {'size': v},
                        },
                      )
                    : null,
              ),
            ),
            EditorTool(
              'Готово',
              Icons.check,
              onPressed: activeBlock == null || busy ? null : finishInline,
            ),
          ],
          'Вставка': [
            EditorTool(
              'Новый абзац',
              Icons.add,
              children: [
                EditorTool(
                  'Перед текущим абзацем',
                  Icons.vertical_align_top,
                  onPressed: canEditAnchor
                      ? () => changeParagraph(anchor!, 'insert_paragraph', 0)
                      : null,
                ),
                EditorTool(
                  'После текущего абзаца',
                  Icons.vertical_align_bottom,
                  onPressed: canEditAnchor
                      ? () => changeParagraph(anchor!, 'insert_paragraph', 1)
                      : null,
                ),
                EditorTool(
                  'В конце документа',
                  Icons.post_add,
                  onPressed: busy || !pageEditable ? null : appendParagraph,
                ),
              ],
            ),
          ],
        },
        overrides: {
          'Исправления': EditorTool('Исправления', Icons.rate_review_outlined,
            builder: (_) => WordRevisions(
              blocks: blocks, tracking: tracking,
              jump: (block)=>jumpToBlock(textIndex.positionOf(block)??-1),
              apply: canReview ? (request)=>editReference(request['block'] as int?,request) : null,
            )),
          'Сравнение и слияние': EditorTool('Сравнение и слияние', Icons.compare_outlined,
            builder: (_) => inlineDirty ? const UiText('Завершите ввод перед сравнением')
                : WordComparison(
                  key: ValueKey(document),
                  current: blocks,
                  pick: busy || document==null ? null : compareCopy,
                  apply: canReview ? (request)=>editReference(null,request) : null,
                )),
          for (final (label, mode, icon) in [
            ('Комментарий','add_comment', Icons.add_comment_outlined),
            ('Сноска','footnote', Icons.format_list_numbered),
            ('Цитаты и источники','cite', Icons.format_quote),
            ('Комментарии','comments', Icons.forum_outlined),
          ])
            label: EditorTool(label, icon, builder: (_) => WordReferences(
              key: ValueKey((document,anchor,mode)),
              mode: mode,
              review: review,
              selection: editing ? cursor : null,
              onJump: (block) => jumpToBlock(textIndex.positionOf(block) ?? -1),
              apply: (mode=='comments' ? pageEditable && !busy : canEditAnchor)
                  ? (request)=>editReference(mode=='comments'?null:anchor,request)
                  : null,
            )),
          'Оглавление': EditorTool('Оглавление', Icons.format_list_bulleted,
            builder: (_) {
              final hasHeadings = textIndex.headings.any((h)=>h.level<3);
              if (review['hasToc'] == true) {
                if (review['canUpdateToc'] != true) return const UiText('Это оглавление доступно только для чтения.');
                if (!hasHeadings) return const UiText('Нет заголовков уровней 1–3');
                return FilledButton(onPressed: busy || !pageEditable || tracking ? null
                    : () => editReference(null, {'action':'update_toc'}),
                  child: const UiText('Обновить оглавление'));
              }
              if(!hasHeadings) return const UiText('Нет заголовков уровней 1–3');
              return FilledButton(onPressed: busy || !pageEditable ? null
                  : ()=>editReference(null,{'action':'insert_toc','text':tr(context,'Оглавление')}),
                child: const UiText('Вставить оглавление в начало'));
            }),
          'Изображение': EditorTool('Изображение', Icons.image_outlined,
            builder: (_) => PicturePanel(
              key: ValueKey((document,anchor)),
              apply: canEditAnchor && blocks[at]['sectionEnd'] != true
                  ? (request) => editReference(anchor,request) : null,
            ),
          ),
          'Поля страницы': EditorTool('Поля страницы', Icons.margin_outlined,
            children: [
              for (final mm in [10, 15, 20, 25, 30])
                pageOption('$mm ${tr(context, 'мм')}', 'margin', mm, Icons.margin_outlined),
            ],
          ),
          'Ориентация': EditorTool('Ориентация', Icons.screen_rotation_outlined,
            children: [
              pageOption('Книжная', 'orientation', false, Icons.crop_portrait),
              pageOption('Альбомная', 'orientation', true, Icons.crop_landscape),
            ],
          ),
          'Размер и колонки': EditorTool('Размер и колонки', Icons.view_column_outlined,
            children: [
              for (final size in ['A4', 'A5', 'Letter'])
                pageOption(size, 'size', size, Icons.description_outlined),
              for (final n in [1, 2, 3])
                pageOption(['Одна колонка', 'Две колонки', 'Три колонки'][n-1],
                    'columns', n, Icons.view_column_outlined),
              if (engine is WordPageDocuments)
                EditorTool('Разметка страниц', Icons.description_outlined,
                  onPressed: busy ? null : () => setView(pages: true)),
            ],
          ),
          'Страница / чтение': EditorTool('Страница / чтение', Icons.menu_book_outlined,
            children: [
              if (engine is WordPageDocuments)
                EditorTool('Страницы', paged ? Icons.check : Icons.description_outlined,
                  onPressed: busy ? null : () => setView(pages: true)),
              EditorTool('Без страниц', !reading && !paged ? Icons.check : Icons.wrap_text,
                onPressed: busy ? null : () => setView(read: false)),
              EditorTool('Чтение', reading ? Icons.check : Icons.menu_book_outlined,
                onPressed: busy ? null : () => setView(read: true)),
            ],
          ),
          'Масштаб': EditorTool('Масштаб', Icons.zoom_in, children: [
            for (final n in [75, 100, 125, 150, 175, 200])
              EditorTool('$n%', n == zoom ? Icons.check : Icons.zoom_in,
                  onPressed: busy ? null : () => setView(scale: n)),
          ]),
          'Ссылка': EditorTool(
            'Ссылка', Icons.link, builder: (_) => linkPanel(),
          ),
          'Таблица': EditorTool(
            'Вставить таблицу', Icons.table_chart_outlined,
            builder: (_) => WordTableSize(
              insert: canEditAnchor ? (cmd) => editTable(anchor!, cmd) : null,
            ),
          ),
          'Разрыв страницы': EditorTool(
            hasPageBreak
                ? 'Убрать разрыв страницы'
                : 'Начать с новой страницы',
            Icons.insert_page_break_outlined,
            onPressed: canEditAnchor
                ? () => commitInline(
                    block: anchor,
                    patch: {'pageBreakBefore': !hasPageBreak},
                  )
                : null,
          ),
          'Список': EditorTool(
            'Список',
            Icons.format_list_bulleted,
            children: [
              for (final (label, icon, kind) in const [
                ('Маркированный список', Icons.format_list_bulleted, 'bullet'),
                ('Нумерованный список', Icons.format_list_numbered, 'numbered'),
                ('Убрать список', Icons.format_clear, 'none'),
              ])
                EditorTool(
                  label,
                  icon,
                  onPressed: editing
                      ? () => commitInline(patch: {'list': kind})
                      : null,
                ),
            ],
          ),
          'Изменить регистр': EditorTool(
            'Изменить регистр',
            Icons.text_fields,
            children: [
              for (final (label, mode) in textCaseOptions)
                EditorTool(
                  label,
                  Icons.text_fields,
                  onPressed: editing && inline.text.isNotEmpty
                      ? () => commitInline(patch: {'case': mode})
                      : null,
                ),
            ],
          ),
          'Убрать лишние пробелы': EditorTool(
            'Убрать лишние пробелы',
            Icons.space_bar,
            onPressed: editing && inline.text.isNotEmpty
                ? () => commitInline(patch: {'case': 'spaces'})
                : null,
          ),
          'Очистить форматирование текста': EditorTool(
            'Очистить форматирование текста',
            Icons.format_clear,
            onPressed: editing
                ? () => commitInline(
                    patch: {
                      'char': {'clear': true},
                    },
                  )
                : null,
          ),
          'Цвет выделения текста': EditorTool(
            'Цвет выделения текста',
            Icons.border_color_outlined,
            children: [
              for (final (label, value) in const [
                ('Без выделения', 'none'),
                ('Жёлтый', 'yellow'),
                ('Салатовый', 'green'),
                ('Бирюзовый', 'cyan'),
                ('Розовый', 'magenta'),
                ('Светло-серый', 'lightGray'),
              ])
                EditorTool(
                  label,
                  value == 'none'
                      ? Icons.format_color_reset
                      : Icons.border_color,
                  onPressed: editing
                      ? () => commitInline(
                          patch: {
                            'char': {'highlight': value},
                          },
                        )
                      : null,
                ),
            ],
          ),
          'Цвет текста': EditorTool(
            'Цвет текста',
            Icons.format_color_text,
            children: [
              for (final (label, value) in const [
                ('Автоматический', null),
                ('Чёрный', '#000000'),
                ('Синий', '#3565CA'),
                ('Зелёный', '#147553'),
                ('Красный', '#C64246'),
                ('Фиолетовый', '#7B45A0'),
              ])
                EditorTool(
                  label,
                  value == null ? Icons.format_color_reset : Icons.circle,
                  iconColor: DocumentColors.explicitRgb(value),
                  onPressed: editing
                      ? () => commitInline(
                          patch: {
                            'char': {'color': value},
                          },
                        )
                      : null,
                ),
            ],
          ),
          'Отступы': EditorTool(
            'Отступы',
            Icons.format_indent_increase,
            children: [
              for (final value in [0, 12, 24, 36])
                EditorTool(
                  '$value pt',
                  Icons.format_indent_increase,
                  localize: false,
                  onPressed: editing
                      ? () => commitInline(patch: {'indentLeft': value})
                      : null,
                ),
            ],
          ),

          'Навигация': EditorTool(
            'Навигация',
            Icons.list_alt,
            builder: (_) => WordNavigationPanel(
              index: textIndex,
              draftBlock: inlineDirty ? activeBlock : null,
              draftText: inlineDirty ? inline.text : null,
              enabled: !busy && !operationPending,
              onJump: jumpToBlock,
            ),
          ),
          'Найти и заменить': EditorTool(
            'Найти и заменить',
            Icons.find_replace,
            builder: (_) => searchPanel(),
          ),

          'Абзац': EditorTool(
            'Абзац',
            Icons.format_align_justify,
            children: [
              alignment('Слева', 'left', Icons.format_align_left),
              alignment('По центру', 'center', Icons.format_align_center),
              alignment('Справа', 'right', Icons.format_align_right),
              alignment('По ширине', 'justify', Icons.format_align_justify),
              EditorTool(
                'Разделить абзац по курсору',
                Icons.call_split,
                onPressed: canSplit
                    ? () => changeParagraph(anchor!, 'split_paragraph', 1, split: cursor.start)
                    : null,
              ),
              EditorTool(
                'Соединить со следующим абзацем',
                Icons.call_merge,
                onPressed: canJoin ? () => changeParagraph(anchor!, 'join_next', 0) : null,
              ),
              for (final (label, icon, action, offset) in const [
                ('Дублировать абзац', Icons.copy, 'duplicate_paragraph', 1),
                ('Переместить абзац выше', Icons.arrow_upward, 'paragraph_up', -1),
                ('Переместить абзац ниже', Icons.arrow_downward, 'paragraph_down', 1),
              ])
                EditorTool(
                  label, icon,
                  onPressed: canReorder(action == 'duplicate_paragraph' ? 0 : offset)
                      ? () => changeParagraph(anchor!, action, offset)
                      : null,
                ),
              EditorTool(
                'Межстрочный интервал',
                Icons.format_line_spacing,
                children: [
                  for (final v in [1.0, 1.15, 1.5, 2.0])
                    EditorTool(
                      '$v',
                      Icons.format_line_spacing,
                      onPressed: editing
                          ? () => commitInline(patch: {'lineSpacing': v})
                          : null,
                    ),
                ],
              ),
              for (final (label, property, icon) in [
                ('Интервал до абзаца', 'spaceBefore', Icons.vertical_align_top),
                (
                  'Интервал после абзаца',
                  'spaceAfter',
                  Icons.vertical_align_bottom,
                ),
              ])
                EditorTool(
                  label,
                  icon,
                  children: [
                    for (final points in [0, 6, 12, 18, 24, 36])
                      EditorTool(
                        '$points pt',
                        icon,
                        onPressed: editing
                            ? () => commitInline(patch: {property: points})
                            : null,
                      ),
                  ],
                ),
            ],
          ),
        },
      ),
    );
  }

  Future<void> jumpToBlock(int position) => guarded(() async {
    if (position < 0 || position >= blocks.length) return;
    final id = blocks[position]['block'] as int;
    setState(() {
      selectedBlock = id;
      navigationTarget = id;
    });
    FocusManager.instance.primaryFocus?.unfocus();
    revealBlock(id);
    toolPanel.currentState?.setExpanded(false);
  });

  // Two lazy slivers meet at the requested block. A far search result can
  // be mounted immediately, while earlier paragraphs remain scrollable.
  void revealBlock(int id, {int? cursor}) {
    final position = textIndex.positionOf(id);
    if (position == null) return;
    setState(() => _positionAt(position, 0, cursor: cursor));
  }

  void _pageShown(WordPage page) {
    if (!mounted || !paged) return;
    final anchor = textIndex.positionOf(page.first) ?? 0;
    setState(() {
      _printedPage = page.number;
      _anchorBlock = anchor;
      _firstCursor = page.start;
      _scrollOffset = 0;
      if (activeBlock == null && _target.block == null) selectedBlock = page.first;
    });
    queueDraft();
  }

  Future<void> _turnPage(int page) => guarded(() async {
    setState(() {
      _target = WordPageTarget(page);
      navigationTarget = null;
    });
  });

  Future<void> _editOnPage(WordPageHit hit) async {
    if (!paged || busy || operationPending) return;
    if (hit.cell case final cell?) {
      Map<String,dynamic>? command;
      await guarded(() async {
        final index = textIndex.positionOf(hit.block);
        if (index == null) return;
        final block = blocks[index];
        final rows = block['cells'];
        if (block['tableEditable'] != true || rows is! List ||
            cell.row < 0 || cell.row >= rows.length ||
            cell.column < 0 || cell.column >= (rows[cell.row] as List).length) {
          inform('Эта таблица доступна только для чтения.');
          return;
        }
        await WordTable(block: block, edit: (cmd) => command = cmd)
            .openCell(context, cell.row, cell.column, rows[cell.row][cell.column] as String);
      });
      if (mounted && command != null) await editTable(hit.block, command!);
      return;
    }
    if (hit.block == activeBlock) {
      inline.selection = TextSelection.collapsed(offset: hit.cursor.clamp(0, inline.text.length));
      inlineFocus.requestFocus();
      return;
    }
    await guarded(() async {
      final index = textIndex.positionOf(hit.block);
      if (index == null) return;
      final block = blocks[index];
      if (!canType(block)) {
        if (block.containsKey('cells')) return;
        // Embedded objects have dedicated controls in the text view.
        setState(() {
          paged = false;
          selectedBlock = navigationTarget = hit.block;
          _positionAt(index, 0);
        });
        return;
      }
      final text = block['text'] as String;
      startInline(block, selection: TextSelection.collapsed(
        offset: hit.cursor.clamp(0, text.length),
      ));
    });
  }

  Widget _printedDocument() {
    final active = activeBlock;
    return LayoutBuilder(builder: (context, box) => Column(
      children: [
        Expanded(child: WordPageCanvas(
          source: engine as WordPageDocuments,
          document: document!,
          target: _target,
          zoom: zoom,
          disabled: busy || operationPending,
          editing: active == null ? null : (block: active, cursor: inline.selection.extentOffset.clamp(0, inline.text.length)),
          draft: inlineDirty && !tracking && active != null ? inline.text : null,
          onShow: _pageShown,
          onJump: _turnPage,
          onEdit: _editOnPage,
          onFallback: () => setView(read: false),
        )),
        if (active != null && !toolsExpanded && box.maxHeight >= 54)
          Material(
            color: Theme.of(context).colorScheme.surface,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: box.maxHeight * .55 + 24),
              child: Row(children: [
                Expanded(child: TextField(
                  key: const Key('word-inline-input'),
                  controller: inline,
                  focusNode: inlineFocus,
                  readOnly: busy,
                  minLines: 1, maxLines: box.maxHeight < 250 ? 1 : 3,
                  keyboardType: TextInputType.multiline,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    border: InputBorder.none, isDense: true,
                    contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  ),
                  onChanged: (_) {
                    final index = textIndex.positionOf(active);
                    if (index != null) setState(() => inlineDirty = inline.text != blocks[index]['text']);
                  },
                )),
                IconButton(
                  key: const Key('word-page-done'),
                  onPressed: busy ? null : finishInline,
                  tooltip: tr(context,'Готово'),
                  icon: const Icon(Icons.check),
                ),
              ]),
            ),
          ),
      ],
    ));
  }

  Widget documentViewport() {
    if (paged) return _printedDocument();
    final media = MediaQuery.of(context);
    return MediaQuery(
      data: media.copyWith(
        textScaler: TextScaler.linear(media.textScaler.scale(16) / 16 * zoom / 100),
      ),
      child: reading ? SelectionArea(child: pageContent()) : pageContent(),
    );
  }

  Widget pageContent() {
    final colors = DocumentColors.of(context);
    return ColoredBox(
      color: DocumentColors.surroundOf(context),
      child: NotificationListener<ScrollNotification>(
        onNotification:(event){
          if(event.depth==0 && event.metrics.axis==Axis.vertical){
            _scrollOffset=event.metrics.pixels;
            queueDraft();
          }
          return false;
        },
        child: CustomScrollView(
        controller:_restoredScroll,
        key: ValueKey(('word-document', _scrollRevision)),
        center: _documentCenter,
        slivers: [
          if (_anchorBlock > 0) paragraphSliver(before: true),
          paragraphSliver(before: false),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
            sliver: SliverFillRemaining(
              hasScrollBody: false,
              child: ColoredBox(color: colors.paper),
            ),
          ),
        ],
      )),
    );
  }

  Widget paragraphSliver({required bool before}) => SliverPadding(
    key: before ? null : _documentCenter,
    padding: EdgeInsets.fromLTRB(
      14,
      before || _anchorBlock == 0 ? _pageGap : 0,
      14,
      0,
    ),
    sliver: DecoratedSliver(
      decoration: BoxDecoration(color: DocumentColors.of(context).paper),
      sliver: SliverPadding(
        padding: EdgeInsets.fromLTRB(
          reading ? 10 : 26,
          before || _anchorBlock == 0 ? _paperPadding : 0,
          reading ? 10 : 26,
          before ? 0 : 32,
        ),
        sliver: SliverList.builder(
          key: before ? _before : _after,
          itemCount: before ? _anchorBlock : blocks.length - _anchorBlock,
          itemBuilder: (_, offset) => paragraph(
            before ? _anchorBlock - 1 - offset : _anchorBlock + offset,
          ),
        ),
      ),
    ),
  );

  double paragraphSpacing(Map<String, dynamic> block, String key) =>
      ((block[key] as num?)?.toDouble() ?? (key == 'spaceAfter' ? 9.0 : 0.0))
          .clamp(0.0, 2000.0)
          .toDouble();

  Widget paragraph(int position) {
    final block = blocks[position];
    final colors = DocumentColors.of(context);
    if (block.containsKey('cells')) {
      return WordTable(
        block: block,
        edit: busy || reading ? null : (cmd) => editTable(block['block'] as int, cmd),
      );
    }
    if (block['picture'] case {'key': String key, 'w': num w, 'h': num h}) {
      final image = pictures[key];
      if (image != null && w > 0 && h > 0) {
        return KeyedSubtree(
          key: ValueKey(('word-paragraph', block['block'] as int)),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Center(child: Image.memory(image,
              width: w * 4 / 3 * zoom / 100, fit: BoxFit.contain,
              cacheWidth: (w * 4).round().clamp(64, 1440),
              errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined),
            )),
          ),
        );
      }
    }
    final highlighted = navigationTarget == block['block'];
    final alignment = switch (block['align']) {
      'left' => TextAlign.left,
      'center' => TextAlign.center,
      'right' => TextAlign.right,
      _ => TextAlign.justify,
    };
    final style = TextStyle(
      fontFamily: 'serif',
      color: colors.ink,
      fontSize: 17,
      height: ((block['lineSpacing'] as num?)?.toDouble() ?? 1.5)
          .clamp(.5, 8.0)
          .toDouble(),
    );
    final runs = block['runs'] as List? ?? const [];
    final text = block['text']?.toString() ?? '';
    final marker = block['listMarker'] as String?;
    final previous = position > 0 ? blocks[position - 1] : null;
    var before = paragraphSpacing(block, 'spaceBefore');
    if (previous != null &&
        block['block'] as int == (previous['block'] as int) + 1 &&
        block['pageBreakBefore'] != true) {
      before -= paragraphSpacing(previous, 'spaceAfter');
    }
    final content = Padding(
      padding: EdgeInsets.only(
        left:
            ((block['indentLeft'] as num?)?.toDouble() ?? 0).clamp(
              0.0,
              2000.0,
            ) *
            4 /
            3,
        top: before.clamp(0.0, 2000.0).toDouble() * 4 / 3,
        bottom: paragraphSpacing(block, 'spaceAfter') * 4 / 3,
      ),
      child: Material(
        color: highlighted ? colors.highlight : Colors.transparent,
        child: InkWell(
          onTap: busy || reading || !canType(block)
              ? null
              : () => editParagraph(block),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: _withListMarker(
              marker,
              style,
              activeBlock == block['block']
                  ? TextField(
                      key: const Key('word-inline-input'),
                      controller: inline,
                      focusNode: inlineFocus,
                      readOnly: busy,
                      minLines: 1,
                      maxLines: null,
                      keyboardType: TextInputType.multiline,
                      textCapitalization: TextCapitalization.sentences,
                      onChanged: (_) => setState(
                        () => inlineDirty = inline.text != block['text'],
                      ),
                      textAlign: alignment,
                      style: style,
                      decoration: const InputDecoration.collapsed(hintText: null),
                    )
                  : Text.rich(
                      TextSpan(
                        text: runs.isEmpty ? text : null,
                        children: [
                          for (final run in runs)
                            TextSpan(
                              text: run['text']?.toString() ?? '',
                              style: colors.readableStyle(
                                WordInlineController.runStyle(run as Map),
                                background: highlighted
                                    ? colors.highlight
                                    : null,
                              ),
                            ),
                        ],
                      ),
                      semanticsLabel: !reading && text.isEmpty && canType(block)
                          ? tr(context, 'Пустой абзац')
                          : null,
                      textAlign: alignment,
                      style: style,
                    ),
            ),
          ),
        ),
      ),
    );
    return KeyedSubtree(
      key: ValueKey(('word-paragraph', block['block'] as int)),
      child: block['pageBreakBefore'] == true
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Divider(color: colors.rule),
                UiText(
                  'Разрыв страницы',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: colors.ink.withValues(alpha: .75),
                  ),
                ),
                content,
              ],
            )
          : content,
    );
  }

  Widget _withListMarker(String? marker, TextStyle style, Widget paragraph) {
    if (marker == null) return paragraph;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 60),
          child: Text(
            marker,
            style: style,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(child: paragraph),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final enabled = engine != null;
    final opening = startupView(EditorKind.word, loaded: document != null);
    if (opening != null) return opening;
    return UnsavedChangesGuard(
      interceptBack: toolsExpanded,
      onInterceptBack: () => toolPanel.currentState?.handleBack(),
      onDiscard: widget.draft?.discard,
      dirty: changed || inlineDirty,
      busy: busy || operationPending,
      child: Scaffold(
        bottomNavigationBar: document != null
            ? Padding(
                padding: EdgeInsets.only(
                  bottom: MediaQuery.viewInsetsOf(context).bottom,
                ),
                child: editorPanel(),
              )
            : null,
        appBar: toolsExpanded
            ? null
            : AppBar(
                toolbarHeight: editorToolbarHeight(context),
                title: EditorFileTitle(
                  filename: filename,
                  status: enabled
                      ? (changed || inlineDirty
                            ? 'DOCX · есть изменения${tr(context, widget.draft?.status ?? '')}'
                            : 'DOCX · на устройстве')
                      : 'Rust недоступен',
                  color: EditorKind.word.tint,
                ),
                actions: [
                  EditorFileMenu(
                    onShare: document != null && !restoringDraft && canShareDocument(widget.files)
                        ? () => exportCopy(EditorExport.share) : null,
                    onInfo: document != null && !restoringDraft && engine is DocumentStatistics
                        ? fileInformation : null,
                    onExportFormat: document != null && !restoringDraft && engine is FormatExportDocuments
                        ? () => exportCopy(EditorExport.format) : null,
                    onExportPdf: document != null && !restoringDraft && engine is PdfExportDocuments
                        ? exportCopy : null,
                    bookmarks: document != null && !busy && !operationPending
                        ? (current: _bookmarkPlace, jump: _jumpToBookmark)
                        : null,
                    busy: busy || operationPending,
                    copyLabel: 'Сохранить как DOCX',
                    onSave: document != null && !busy && !operationPending ? saveAs : null,
                  ),
                ],
              ),
        body: EditorSurface(
          busy: busy,
          child: Column(
            children: [
              if (!enabled)
                const Padding(
                  padding: EdgeInsets.all(22),
                  child: UiText(
                    'Нативная библиотека libartoffice_core.so недоступна. '
                    'Для реального DOCX требуется Android ARM64.',
                  ),
                ),
              if (enabled && document == null)
                const Expanded(child: EditorLoadError())
              else if (document != null) ...[
                Expanded(child: documentViewport()),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _WordLinkForm extends StatefulWidget {
  const _WordLinkForm({super.key, required this.initial, required this.onChange});
  final String initial;
  final ValueChanged<String?>? onChange;

  @override
  State<_WordLinkForm> createState() => _WordLinkFormState();
}

class _WordLinkFormState extends State<_WordLinkForm> {
  late String address = widget.initial;

  @override
  Widget build(BuildContext context) {
    final url = address.trim();
    final uri = Uri.tryParse(url);
    final valid = uri != null && (url.startsWith('https://') || url.startsWith('http://')) &&
        uri.host.isNotEmpty && uri.userInfo.isEmpty && utf8.encode(url).length <= 2048 &&
        !url.contains(RegExp(r'[\s<>\\"]'));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextFormField(
          key: const Key('word-link'),
          initialValue: widget.initial,
          keyboardType: TextInputType.url,
          enabled: widget.onChange != null,
          autocorrect: false,
          maxLength: 2048,
          decoration: InputDecoration(
            labelText: tr(context, 'Адрес ссылки'),
            hintText: 'https://example.org',
            errorText: url.isEmpty || valid ? null : tr(context, 'Укажите веб-адрес с https:// или http://'),
            counterText: '',
          ),
          onChanged: (value) => setState(() => address = value),
        ),
        FilledButton.icon(
          onPressed: valid && widget.onChange != null ? () => widget.onChange!(url) : null,
          icon: const Icon(Icons.link),
          label: const UiText('Сохранить ссылку'),
        ),
        OutlinedButton.icon(
          onPressed: widget.onChange == null ? null : () => widget.onChange!(null),
          icon: const Icon(Icons.link_off),
          label: const UiText('Удалить ссылку'),
        ),
      ],
    );
  }
}
