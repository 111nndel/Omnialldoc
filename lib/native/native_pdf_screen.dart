import '../platform/application_storage.dart';
import '../platform/pdf_renderers.dart';
import '../platform/document_files.dart';
import '../workspace/document_picker.dart';
import '../workspace/editor_kind.dart';
import '../l10n/app_strings.dart';
import '../ui/document_colors.dart';
import '../ui/pdf_viewport.dart';
import '../ui/page_reading.dart';
import 'pdf_ocr_panel.dart';
import 'page_ocr_batch.dart';
import 'pdf_drawing.dart';
import 'native_pdf_page_renderer.dart';
import 'pdf_security.dart';
import 'pdf_form_panel.dart';
import 'pdf_outline_panel.dart';
import 'document_range_panel.dart';
import 'djvu_photos.dart';
import 'pdf_page_labels.dart';
import 'pdf_text_panel.dart';
import 'pdf_text_export_dialog.dart';
import '../workspace/draft_store.dart';
import '../ui/office_tool_sections.dart';
import '../ui/editor_tools.dart';
import 'document_backend.dart';
import 'editor_file_actions.dart';
import 'file_information.dart';
import 'pdf_export.dart';
import 'picture_panel.dart';
import 'document_history.dart';
import '../ui/editor_file_title.dart';
import '../ui/editor_startup.dart';
import '../workspace/bookmarks.dart';
import '../workspace/editor_launch.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals, defaultTargetPlatform, TargetPlatform;
import 'package:material_ui/material_ui.dart';

import 'imported_filename.dart';
import 'unsaved_changes_guard.dart';

import 'pdf_page_renderer.dart';
import 'pdf_page_previews.dart';
import 'page_search.dart' show PageTextSearch;

typedef _PdfNote = ({
  int page,
  String text,
  int? annotation,
  bool editable,
  bool removable,
});

class NativePdfScreen extends StatefulWidget {
  static NativePdfScreen preview(EditorLaunch launch, DocumentFiles files) =>
      NativePdfScreen(previewOnly: true, launch: launch, files: files);

  const NativePdfScreen({
    super.key,
    this.launch,
    this.djvu = false,
    this.previewOnly = false,
    this.onRemember,
    this.draft,
    this.backend,
    this.files = const MobileDocumentFiles(),
    this.storage = const AndroidApplicationStorage(),
    this.renderer,
    this.saveData = MobileDocumentFiles.saveData,
  });
  final bool djvu;
  final bool previewOnly;
  final EditorLaunch? launch;
  final RememberFile? onRemember;
  final DraftSession? draft;
  final DocumentBackend? backend;
  final DocumentFiles files;
  final ApplicationStorage storage;
  final PdfPageRenderer? renderer;
  final SaveDocumentData saveData;
  @override
  State<NativePdfScreen> createState() => _NativePdfScreenState();
}

class _NativePdfScreenState extends State<NativePdfScreen>
    with EditorStartup<NativePdfScreen> {
  bool restoringDraft = false, draftQueued = false;
  void draftStatusChanged() {
    if (mounted) setState(() {});
  }

  void queueDraft() {
    if (draftQueued || restoringDraft || widget.draft == null) return;
    draftQueued = true;
    scheduleMicrotask(() {
      draftQueued = false;
      final bytes = contents;
      if (!mounted || restoringDraft || !_hasFile) return;
      final live=widget.draft!.live;
      if (live!=null && live.position['page']!=selected) live.move({'page':selected});
      if (widget.djvu || protectedView || bytes == null) return;
      widget.draft!.update(
        bytes: bytes,
        name: filename,
        dirty: changed,
        editor: {'changed': changed, 'page': selected},
      );
    });
  }

  final toolPanel = GlobalKey<EditorToolPanelState>();
  bool toolsExpanded = false, showThumbnails = false, focusMode = false;
  final pdfViewport = GlobalKey<PdfViewportState>();
  final stripViewport = GlobalKey<ContinuousPagesState>();
  EditorKind get kind => widget.djvu ? EditorKind.djvu : EditorKind.pdf;
  late final reading = ReadingModePreference(kind.extension, storage: widget.storage);
  late final DocumentBackend? engine =
      widget.djvu ? null : widget.backend ?? NativeDocumentBackend.tryOpen(NativeDocumentKind.pdf);
  final history = DocumentHistory();
  final noteText = TextEditingController();
  final insertionText = TextEditingController();
  final _findText = TextEditingController();
  List<PdfFindHit> _findHits = [];
  int _findIndex = -1, _findRun = 0, _searchedPages = 0;
  bool _finding = false, _findIncomplete = false, _findCapped = false;
  String? _findMessage;

  PdfFindHit? get _findHit => _findIndex < 0 ? null : _findHits[_findIndex];

  Rect? _highlightFor(int page) {
    final hit = _findHit;
    if (hit == null || hit.page != page || hit.rect.isEmpty) return null;
    final [left, top, right, bottom] = hit.rect;
    return Rect.fromLTRB(left, top, right, bottom);
  }

  void _resetFind() {
    _findRun++;
    _finding = _findIncomplete = _findCapped = false;
    _findHits = [];
    _findIndex = -1;
    _searchedPages = 0;
    _findMessage = null;
  }

  Future<PdfFindBatch> _findDjvu(String query, int page, int remaining) async {
    if (_pageRenderer case final PageTextSearch search when widget.djvu) {
      return search.findText(_session!, query, page, remaining);
    }
    // Text-only renderers can still jump to the matching page.
    final result = await (_pageRenderer as PdfReadingPageRenderer)
        .readText(_session!, page);
    return (
      hits: <PdfFindHit>[
        if (result.text.toLowerCase().contains(query.toLowerCase()))
          (page: page, rect: const <double>[]),
      ],
      next: page + 1,
      incomplete: result.truncated,
      capped: false,
    );
  }

  Future<void> _find() async {
    final backend = engine;
    final document = contents;
    final query = _findText.text.trim();
    if ((!widget.djvu && backend is! PdfSearchDocuments) ||
        !_hasFile ||
        busy ||
        _finding ||
        query.isEmpty) {
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    final count = pages.length;
    const limit = 512;
    setState(() {
      _resetFind();
      _finding = true;
    });
    final run = _findRun;
    final hits = <PdfFindHit>[];
    var incomplete = false, capped = false;
    try {
      var start = 0;
      final progress = Stopwatch()..start();
      while (start < count && hits.length < limit && !capped) {
        final result = widget.djvu || protectedView ? await _findDjvu(query, start, limit - hits.length) : await (backend as PdfSearchDocuments).pdfFind(
          document!,
          query,
          start,
          limit - hits.length,
        );
        if (!mounted || run != _findRun) return;
        if (toolPanel.currentState?.isShowing('Поиск') != true) {
          setState(_resetFind);
          return;
        }
        if (result.next <= start || result.next > count) {
          throw const FormatException('Invalid search progress');
        }
        hits.addAll(result.hits);
        incomplete |= result.incomplete;
        capped = result.capped;
        start = result.next;
        if (progress.elapsedMilliseconds >= 80) {
          progress.reset();
          setState(() => _searchedPages = start);
        }
      }
      setState(() {
        _finding = false;
        _findHits = hits;
        _findCapped = capped || start < count;
        _findIncomplete = incomplete;
        if (hits.isEmpty) {
          _findMessage = incomplete
              ? 'В проверенном тексте совпадений нет'
              : 'Совпадений не найдено';
        }
      });
      if (hits.isNotEmpty && !busy) {
        final index = hits.indexWhere((hit) => hit.page >= selected);
        _showFindHit(index < 0 ? 0 : index);
        toolPanel.currentState?.setExpanded(false);
      } else if (hits.isNotEmpty) {
        setState(() => _findIndex = 0);
      }
    } catch (_) {
      if (!mounted || run != _findRun) return;
      setState(() {
        _finding = false;
        _findMessage = widget.djvu ? 'Не удалось выполнить поиск DjVu' : 'Не удалось выполнить поиск PDF';
      });
    }
  }

  void _showFindHit(int index) {
    if (busy || _findHits.isEmpty) return;
    setState(() {
      _findIndex = index % _findHits.length;
      stopSpeech();
      selected = _findHits[_findIndex].page;
      _previews?.scheduleAhead(selected + 1, pages.length);
    });
    queueDraft();
  }

  Widget _findPanel() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const Key('pdf-find-input'),
          controller: _findText,
          textInputAction: TextInputAction.search,
          maxLength: 256,
          decoration: InputDecoration(
            labelText: tr(context, 'Текст для поиска'),
          ),
          onChanged: (_) => setState(_resetFind),
          onSubmitted: (_) => _find(),
        ),
        const SizedBox(height: 8),
        if (_finding) ...[
          const LinearProgressIndicator(),
          const SizedBox(height: 8),
          UiText('Проверено страниц: $_searchedPages из ${pages.length}'),
          OutlinedButton(
            style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: () => setState(_resetFind),
            child: const UiText('Отменить поиск'),
          ),
        ] else ...[
          FilledButton.icon(
            style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: busy || _findText.text.trim().isEmpty ? null : _find,
            icon: const Icon(Icons.search),
            label: UiText(widget.djvu ? 'Найти страницы в DjVu' : 'Найти в PDF'),
          ),
          if (_findMessage != null) UiText(_findMessage!),
          if (_findCapped)
            const UiText('Показаны первые 512 результатов')
          else if (_findIncomplete)
            const UiText('Текст некоторых страниц прочитан не полностью'),
        ],
      ],
    );
  }

  Widget _findBar() => Padding(
    padding: const EdgeInsetsDirectional.only(start: 16, end: 4),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              UiText(
                'Результат ${_findIndex + 1} из ${_findHits.length}',
                key: const Key('pdf-find-count'),
              ),
              if (_findCapped || _findIncomplete)
                UiText(
                  'Частичные результаты',
                  style: Theme.of(context).textTheme.bodySmall,
                )
              else
                UiText(
                  'Страница ${_findHit!.page + 1} из ${pages.length}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
            ],
          ),
        ),
        IconButton(
          tooltip: tr(context, 'Предыдущее совпадение'),
          onPressed: busy || _findHits.length <= 1
              ? null
              : () => _showFindHit(_findIndex - 1),
          icon: const Icon(Icons.keyboard_arrow_up),
        ),
        IconButton(
          tooltip: tr(context, 'Следующее совпадение'),
          onPressed: busy || _findHits.length <= 1
              ? null
              : () => _showFindHit(_findIndex + 1),
          icon: const Icon(Icons.keyboard_arrow_down),
        ),
        IconButton(
          tooltip: tr(context, 'Закрыть поиск'),
          onPressed: () => setState(_resetFind),
          icon: const Icon(Icons.close),
        ),
      ],
    ),
  );

  int insertionSize = 16;
  ({Uint8List document, String text, int size})? placement;
  Object _viewDocument = Object();
  Uint8List? contents;
  DjvuSnapshot? _disk;
  bool get _hasFile => _session != null;
  List<Map<String, dynamic>> pages = [];
  List<PdfBookmark> bookmarks = [];
  List<_PdfNote> notes = [];
  Map form = const {};
  bool outlineLimited = false;
  List<Size> pageSizes = [];
  late String filename = widget.djvu ? 'DjVu' : 'Новый документ.pdf';
  int selected = 0;
  bool busy = false, changed = false, prompting = false;
  late final PdfPageRenderer _pageRenderer =
      widget.renderer ?? createPdfPageRenderer(storage: widget.storage, djvu: widget.djvu);
  int? _session;
  bool canCopy = false, canAnnotate = false, canModify = false;
  bool protectedView = false, signedPdf = false;
  bool get readOnly => widget.previewOnly || widget.djvu || protectedView || signedPdf;
  bool get djvuTools => widget.djvu && _disk == null && _pageRenderer is NativePdfPageRenderer;
  String djvuTitle = '', djvuAuthor = '';
  PdfPagePreviews? _previews;

  void selectPage(int page) {
    if (busy ||
        !_hasFile ||
        page == selected ||
        page < 0 ||
        page >= pages.length) {
      return;
    }
    stopSpeech();
    final direction = page > selected ? 1 : -1;
    setState(() => selected = page);
    _previews?.scheduleAhead(selected + direction, pages.length);
    queueDraft();
  }

  DocumentPlace _bookmarkPlace() {
    final cursor = widget.draft?.live?.position;
    final fraction =
        reading.value == ReadingMode.continuous && cursor?['page'] == selected
        ? (cursor?['fraction'] as num?)?.toDouble() ?? 0.0
        : 0.0;
    return documentPlace(selected, offset: fraction);
  }

  void _jumpToBookmark(DocumentPlace place) {
    if (busy) return;
    if (place.index < 0 ||
        place.index >= pages.length ||
        !place.offset.isFinite) {
      tip('Эта позиция больше недоступна');
      return;
    }
    setState(_resetFind);
    if (place.index == selected) pdfViewport.currentState?.fitPage();
    jumpToPage(place.index);
    stripViewport.currentState?.revealBookmark(place.offset);
  }

  void jumpToPage(int page) {
    FocusManager.instance.primaryFocus?.unfocus();
    selectPage(page);
    toolPanel.currentState?.setExpanded(false);
  }

  PdfTileRaster? detailRaster(int page) {
    final renderer = _pageRenderer;
    final session = _session;
    if (renderer is! PdfTileRenderer || session == null) return null;
    return (tile) =>
        (renderer as PdfTileRenderer).renderTile(session, page, tile);
  }

  Size pageSize(Map<String, dynamic> page) {
    final width = (page['width'] as num?)?.toDouble() ?? 595;
    final height = (page['height'] as num?)?.toDouble() ?? 842;
    if (!width.isFinite || !height.isFinite || width <= 0 || height <= 0) {
      return const Size(595, 842);
    }
    return Size(width, height);
  }

  void tip(String value) {
    if (mounted) editorNotice(context, value);
  }

  Future<void> execute(Future<void> Function() task) async {
    if (busy || (!widget.djvu && engine == null)) return;
    setState(() => busy = true);
    try {
      await task();
    } catch (e) {
      tip(switch (e) {
        FormatException(
          message: 'The text does not fit here. Choose another position or a smaller size.',
        ) =>
          'Текст здесь не помещается. Выберите другое место или меньший размер.',
        FormatException(
          message: 'The PDF insertion font does not support all characters in this text',
        ) =>
          'Некоторые символы недоступны в шрифте для вставки PDF.',
        FormatException(
          message: 'This PDF page already contains searchable text',
        ) =>
          'На этой странице уже есть текстовый слой.',
        FormatException(message: 'This PDF restricts page organization') =>
          'В этом PDF запрещено менять страницы.',
        FormatException(message: 'This PDF restricts annotation editing') =>
          'В этом PDF запрещено изменять заметки.',
        FormatException(message: 'This PDF note is protected') =>
          'Эта заметка защищена.',
        FormatException(
          message: 'The selected PDF note is unavailable or has changed',
        ) =>
          'Заметка изменилась или больше недоступна.',
        FormatException(message: 'Cannot delete all PDF pages') =>
          'В PDF должна остаться хотя бы одна страница.',
        FormatException(message: 'This PDF restricts page extraction') =>
          'В этом PDF запрещено извлекать страницы.',
        FormatException(message: 'Invalid PDF password') =>
          'Недопустимый пароль PDF. Попробуйте другой.',
        FormatException(message: 'Invalid signing identity') =>
          'Проверьте пароль и файл P12 или PFX с закрытым ключом до 1 МБ.',
        FormatException(message: 'PDF signing failed' || 'PDF signature verification failed') =>
          'Не удалось создать и проверить подпись. Копия не сохранена.',
        FormatException(message: 'Redaction could not be verified' || 'Redaction failed' || 'PDF has pending redactions' || 'Invalid redaction') =>
          'Не удалось подтвердить удаление данных. Копия не сохранена.',
        FormatException(message: 'PDF already has a watermark') =>
          'В выбранном диапазоне уже есть водяной знак.',
        FormatException(message: 'PDF already has a header or footer') =>
          'В выбранном диапазоне уже есть колонтитул.',
        FormatException(message: 'PDF page too small for numbers') =>
          'Номер не помещается. Уменьшите размер шрифта.',
        FormatException(message: 'PDF watermark too long') =>
          'Водяной знак не помещается. Сократите текст.',
        FormatException(message: 'Protected or signed PDF') =>
          'Изменение PDF запрещено',
        FormatException(message: 'Encryption failed' || 'No system randomness') =>
          'Не удалось зашифровать копию PDF.',
        FormatException(message: 'PDF input exceeds size limit' || 'PDF output larger than 64 MiB') =>
          'Слишком большой PDF (>64 МБ)',
        FormatException(message: 'PDF file changed while reading') =>
          'PDF изменился во время чтения. Попробуйте открыть его снова.',
        FormatException(message: 'PDF merge inputs larger than 64 MiB') =>
          'Общий размер двух PDF превышает 64 МиБ.',
        FormatException(message: 'A source PDF restricts page extraction') =>
          'Один из PDF запрещает извлечение страниц.',
        FormatException(message: 'Merged PDF exceeds 10000 pages') =>
          'Объединённый документ превышает 10 000 страниц.',
        FormatException(message: 'Page already contains text') =>
          'На этой странице уже есть текстовый слой.',
        FormatException(message: 'Cannot remove every page') =>
          'Оставьте хотя бы одну страницу.',
        FormatException(message: 'DjVu merge size') =>
          'Общий размер двух DjVu превышает 64 МиБ.',
        _ when widget.djvu && contents != null =>
          'Не удалось создать копию. Проверьте файл или выберите меньше страниц.',
        _ when widget.djvu => 'Не удалось прочитать DjVu. Выберите книгу, все страницы которой находятся в одном файле.',
        _ => 'PDFCraft: $e',
      });
    } finally {
      if (mounted) setState(() => busy = false);
      queueDraft();
    }
  }

  Future<void> load(
    Uint8List? data, {
    DjvuSnapshot? disk,
    String? name,
    bool edited = false,
    int page = 0,
    Map<String, dynamic>? preview,
    bool retainViewport = false,
  }) async {
    if (data != null) data = immutableDocumentBytes(data);
    final renderer = _pageRenderer;
    int? newSession;
    var installed = false;
    try {
      if (disk != null) {
        if (!widget.djvu || renderer is! NativePdfPageRenderer) {
          throw const FormatException('Expected a native DjVu reader');
        }
        final opened = await renderer.openDjvuFile(disk);
        newSession = opened.session;
        preview = opened.summary;
        if (!mounted) return;
      } else if (data != null && preview == null &&
          (widget.djvu || engine is NativeDocumentBackend) &&
          renderer is PdfInspectingPageRenderer) {
        ({int session, Map<String, dynamic>? summary}) opened;
        String? password;
        while (true) {
          try {
            opened = password != null && renderer is NativePdfPageRenderer
                ? await renderer.openProtected(data, password)
                : await (renderer as PdfInspectingPageRenderer).openInspected(data);
            break;
          } on FormatException catch (e) {
            if (!mounted || widget.djvu || renderer is! NativePdfPageRenderer ||
                !const {'PDF password required', 'Wrong PDF password'}.contains(e.message)) {
              rethrow;
            }
            password = await showDialog<String>(
              context: context,
              builder: (_) => PdfPasswordDialog(mode: PdfSecret.open, wrong: password != null),
            );
            if (!mounted || password == null) return;
          }
        }
        newSession = opened.session;
        preview = opened.summary;
        if (!mounted) return;
      }
      if (widget.djvu && preview == null) {
        throw const FormatException('Missing DjVu page index');
      }
      final summary = preview ?? await engine!.inspect(data!);
      if (!mounted) return;
      final raw = summary['pages'];
      if (raw is! List || raw.isEmpty) {
        throw const FormatException('Страницы PDF не найдены');
      }
      final outline = [
        for (final item in summary['bookmarks'] as List? ?? const [])
          if (item case {
            'title': String title,
            'page': int? target,
            'depth': int depth,
          })
            (title: title, page: target, depth: depth),
      ];
      final comments = [
        for (final item in summary['notes'] as List? ?? const [])
          if (item case {'page': int page, 'text': String text}
              when page >= 0 && page < raw.length)
            (
              page: page,
              text: text,
              annotation: item['annotation'] as int?,
              editable: item['editable'] == true,
              removable: item['removable'] == true,
            ),
      ];
      final nextPages = raw
          .map((item) => Map<String, dynamic>.from(item as Map))
          .toList();
      final sizes = nextPages.map(pageSize).toList(growable: false);
      final session = newSession ??= await renderer.open(data!);
      if (!mounted) return;
      stopSpeech();
      final previousSession = _session;
      _previews?.close();
      setState(() {
        _session = session;
        if (widget.djvu) {
          djvuTitle = summary['title'] as String? ?? '';
          djvuAuthor = summary['author'] as String? ?? '';
        }
        protectedView = summary['encrypted'] == true;
        signedPdf = summary['signed'] == true;
        canCopy = summary['canCopy'] == true;
        canModify = !readOnly && summary['canModify'] != false;
        canAnnotate = !readOnly && summary['canAnnotate'] != false;
        _previews = PdfPagePreviews(renderer, session, prefetch: renderer is PdfInspectingPageRenderer);
        contents = data;
        _disk = disk;
        _resetFind();
        pages = nextPages;
        bookmarks = outline;
        notes = comments;
        form = summary['form'] as Map? ?? const {};
        outlineLimited = summary['outlineLimited'] == true;
        if (!retainViewport || !listEquals(pageSizes, sizes)) {
          pageSizes = sizes;
          _viewDocument = Object();
        }
        selected = page.clamp(0, pages.length - 1);
        _previews!.scheduleAhead(selected + 1, pages.length);
        changed = edited;
        placement = null;
        if (name != null) {
          history.clear();
          filename = name;
          _findText.clear();
          noteText.clear();
          insertionText.clear();
        }
      });
      installed = true;
      if (previousSession != null) {
        unawaited(renderer.close(previousSession).catchError((Object _) {}));
      }
    } finally {
      if (!installed && newSession != null) {
        await renderer.close(newSession).catchError((Object _) {});
      }
    }
  }

  @override
  void dispose() {
    stopSpeech();
    widget.draft?.removeListener(draftStatusChanged);
    if (widget.draft != null) unawaited(widget.draft!.close());
    noteText.dispose();
    insertionText.dispose();
    _findText.dispose();
    reading.dispose();
    _previews?.close();
    final previous = _session;
    if (previous != null) {
      unawaited(_pageRenderer.close(previous).catchError((Object _) {}));
    }
    if (widget.backend == null) unawaited(closeDocumentBackend(engine));
    super.dispose();
  }

  Future<void> create() => execute(() async {
    final strings = Localizations.of<AppStrings>(context, AppStrings);
    String translated(String value) => strings?.translate(value) ?? value;
    await load(
      await engine!.create(),
      name: translated('Новый документ.pdf'),
      edited: true,
    );
    tip('Создан PDF с одной страницей');
  });
  Future<Uint8List> readPdf(
    String path,
    int maxBytes, {
    String tooLarge = 'PDF input exceeds size limit',
  }) async {
    final file = await File(path).open();
    try {
      final length = await file.length();
      if (length > maxBytes) {
        throw FormatException(tooLarge);
      }
      final data = await file.read(length + 1);
      if (data.length != length) {
        throw const FormatException('PDF file changed while reading');
      }
      return data;
    } finally {
      await file.close();
    }
  }

  Future<void> shareCopy() => execute(() async {
    if (!_hasFile || !canCopy || restoringDraft || placement != null) return;
    final disk = _disk;
    if (disk != null) {
      try {
        await (widget.files as MobileDocumentFiles).shareDjvuFile(disk.file, filename);
      } catch (_) {
        tip('Не удалось передать копию. Проверьте свободное место и повторите попытку.');
      }
      return;
    }
    await shareEditorCopy(
      files: widget.files,
      kind: kind,
      bytes: contents!,
      name: filename,
      notify: tip,
    );
  });

  Future<void> fileInformation() => execute(() async {
    final session = _session;
    final page = selected;
    if (!_hasFile || page < 0 || page >= pages.length) return;
    String? searchable;
    final renderer = _pageRenderer;
    if (canCopy && session != null && renderer is PdfReadingPageRenderer) {
      // Read only the current page's existing text, without rendering or OCR.
      try {
        final layer = await (renderer as PdfReadingPageRenderer).readText(session, page);
        if (layer.text.trim().isNotEmpty) {
          searchable = 'Да';
        } else {
          searchable = layer.truncated ? 'Не удалось проверить' : 'Нет';
        }
      } catch (_) {
        searchable = 'Не удалось проверить';
      }
      if (!mounted || session != _session || selected != page) return;
    }
    await showFileInformation(
      context,
      name: filename,
      bytes: _disk?.length ?? contents!.length,
      details: pageDetails(
        context,
        pages: pages,
        selected: page,
        searchable: searchable,
        djvu: widget.djvu,
        title: djvuTitle,
        author: djvuAuthor,
        encrypted: protectedView,
        signed: signedPdf,
        canCopy: canCopy,
      ),
    );
  });

  Future<void> save() => execute(() async {
    if (restoringDraft) {
      tip('Черновик восстановлен не полностью. Он сохранён на главном экране.');
      return;
    }
    if (contents == null) return;
    final snapshot = contents!;
    if (widget.djvu) {
      if (!canCopy) return;
      await saveEditorCopy(files: widget.files, kind: EditorKind.djvu, bytes: snapshot,
        name: filename, notify: tip, success: 'Копия DjVu сохранена');
      return;
    }
    if (widget.previewOnly) {
      await saveEditorCopy(files: widget.files, kind: EditorKind.pdf, bytes: snapshot,
        name: filename, notify: tip, success: 'PDF сохранён');
      return;
    }
    await saveEditorAs(
      files: widget.files,
      kind: EditorKind.pdf,
      bytes: snapshot,
      name: filename,
      draft: widget.draft,
      remember: widget.onRemember,
      notify: tip,
      onSaved: (name) {
        if (!mounted || !identical(contents, snapshot)) return;
        setState(() {
          filename = name;
          changed = false;
        });
      },
    );
  });
  Future<void> exportPages(
    int first, int last, {String? subset, List<int>? order}
  ) => execute(() async {
    if (first == last && (subset == 'odd' && first.isOdd || subset == 'even' && first.isEven)) {
      tip('В диапазоне нет страниц выбранной чётности');
      return;
    }
    final current = contents;
    if (current == null) return;
    final bytes = await engine!.edit(current, {
      'action': 'extract_pages',
      'subset': ?subset,
      'page': first,
      if (order == null) 'through': last else 'pages': order,
    });
    if (!mounted) return;
    final stem = filename.replaceFirst(
      RegExp(r'\.pdf$', caseSensitive: false),
      '',
    );
    await saveEditorCopy(
      files: widget.files,
      kind: EditorKind.pdf,
      bytes: bytes,
      name: order != null
          ? '$stem-selection.pdf'
          : '$stem-${first + 1}-${last + 1}${subset == null ? '' : '-$subset'}.pdf',
      notify: tip,
      success: 'Диапазон страниц сохранён',
    );
  });

  Future<void> printDjvu({PdfSelection? selection}) => execute(() async {
    final session = _session;
    final renderer = _pageRenderer;
    if (session == null || !djvuTools || renderer is! NativePdfPageRenderer ||
        pages.isEmpty) { return; }
    final choice = selection ?? await chooseDjvuPdf(context, selected, pages.length);
    if (!mounted || choice == null || session != _session) return;
    final all = choice.first == 0 && choice.last == pages.length - 1;
    await exportPdfSnapshot(
      context,
      destination: choice.destination,
      name: all ? pdfOutputName(filename)
          : pdfOutputName(filename, first: choice.first, last: choice.last),
      files: widget.files,
      notify: tip,
      preview: NativePdfScreen.preview,
      generate: () => renderer.djvuCopy(session, {
        'page': choice.first, 'through': choice.last,
      }),
    );
  });

  Future<void> djvuCopy(String action, {
    int? first, int? last, List<PdfOcrWord>? words, List<Map<String,dynamic>>? changes,
  }) => execute(() async {
    final session = _session;
    final renderer = _pageRenderer;
    final source = contents;
    if (!djvuTools || session == null || source == null ||
        renderer is! NativePdfPageRenderer) {
      return;
    }
    Uint8List? append;
    final options = <String, dynamic>{
      'action': action,
      'page': ?first,
      'through': ?last,
      'changes': ?changes,
      if (words != null)
        'words': [for (final w in words) {'text': w.text, 'rect': w.rect}],
    };
    if (action == 'appendPhotos') {
      append = await createDjvuPhotos(context);
      if (append == null || !mounted) return;
      if (source.length + append.length > maxPdfDocumentBytes) {
        throw const FormatException('DjVu merge size');
      }
      options['action'] = 'merge';
    } else if (action == 'merge') {
      final path = await pickDocument(EditorKind.djvu, files: widget.files);
      if (!mounted || path == null) return;
      append = await readPdf(path, maxPdfDocumentBytes - source.length,
        tooLarge: 'DjVu merge size');
    } else if (action == 'metadata') {
      var title = djvuTitle, author = djvuAuthor;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: const UiText('Название и автор'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(initialValue: title, onChanged: (v) => title = v,
                decoration: const InputDecoration(label: UiText('Название'))),
              TextFormField(initialValue: author, onChanged: (v) => author = v,
                decoration: const InputDecoration(label: UiText('Автор'))),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const UiText('Отмена')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const UiText('Сохранить копию')),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
      options.addAll({'title': title, 'author': author});
    }
    if (!mounted || session != _session) return;
    final output = await renderer.djvuCopy(session, options,
      source: source, append: append);
    if (!mounted || session != _session) return;
    final stem = filename.replaceFirst(RegExp(r'\.djvu?$', caseSensitive: false), '');
    final suffix = first != null && last != null ? '-${first+1}-${last+1}' : '';
    await saveEditorCopy(
      files: widget.files,
      kind: EditorKind.djvu,
      bytes: output,
      name: '$stem-$action$suffix.djvu',
      notify: tip,
      success: 'Копия DjVu сохранена',
    );
  });

  Future<void> mergePdf() => execute(() async {
    final current = contents;
    final backend = engine;
    if (current == null || backend is! PdfMergeDocuments) return;
    final path = await pickDocument(EditorKind.pdf, files: widget.files);
    if (!mounted || path == null) return;
    final second = await readPdf(
      path,
      maxPdfDocumentBytes - current.length,
      tooLarge: 'PDF merge inputs larger than 64 MiB',
    );
    if (!mounted) return;
    final extension = RegExp(r'\.pdf$', caseSensitive: false);
    final firstTitle = filename.replaceFirst(extension, '');
    final secondTitle = importedFilename(path, 'pdf').replaceFirst(extension, '');
    final bytes = await (backend as PdfMergeDocuments).mergePdf(
      current,
      second,
      firstTitle: firstTitle,
      secondTitle: secondTitle,
    );
    if (!mounted) return;
    await saveEditorCopy(
      files: widget.files,
      kind: EditorKind.pdf,
      bytes: bytes,
      name: '$firstTitle-merged.pdf',
      notify: tip,
      success: 'Объединённый PDF сохранён',
    );
  });

  Future<void> deletePages({({int first, int last})? range, List<int>? order}) async {
    final document = contents;
    if (busy || document == null) return;
    final target = range ?? (first: selected, last: selected);
    if ((order?.length ?? target.last - target.first + 1) >= pages.length) {
      tip('В PDF должна остаться хотя бы одна страница.');
      return;
    }
    final label = order != null
        ? 'Удалить выбранные страницы (${order.length})?'
        : target.first == target.last
        ? 'Удалить страницу ${target.first + 1}?'
        : 'Удалить страницы ${target.first + 1}–${target.last + 1}?';
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: UiText(label),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (order != null) Text(order.map((i) => i + 1).join(', ')),
              const UiText('Страницы удалятся из рабочей копии. Действие можно отменить.'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const UiText('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const UiText('Удалить'),
          ),
        ],
      ),
    );
    if (!mounted || yes != true || !identical(document, contents)) return;
    await edit('delete', range: order == null ? target : null, order: order);
  }

  Future<void> secureCopy(String action, {List<List<double>>? rects}) => execute(() async {
    final source = contents, page = selected;
    if (source == null || !canModify || readOnly) return;
    final signing = action == 'sign_pdf';
    Uint8List? identity;
    try {
      if (signing) {
        identity = await pickSigningIdentity();
        if (!mounted || identity == null) return;
      }
      String? password;
      if (rects == null) {
        setState(() => prompting = true);
        try {
          password = await showDialog<String>(
            context: context,
            builder: (_) => PdfPasswordDialog(mode: signing ? PdfSecret.sign : PdfSecret.encrypt),
          );
        } finally {
          if (mounted) setState(() => prompting = false);
        }
        if (!mounted || password == null) return;
      }
      final output = await engine!.edit(source, {
        'action': action,
        'page': page,
        'password': ?password,
        'rects': ?rects,
        if (identity != null) ...{
          'identity': base64Encode(identity),
          'date': pdfDate(DateTime.now()),
        },
      });
      if (!mounted || contents != source) return;
      final stem = filename.replaceFirst(RegExp(r'\.pdf$', caseSensitive: false), '');
      final suffix = signing ? 'signed' : rects == null ? 'encrypted' : 'redacted';
      await saveEditorCopy(
        files: widget.files,
        kind: EditorKind.pdf, bytes: output, name: '$stem-$suffix.pdf',
        notify: tip,
        success: 'Копия PDF сохранена',
      );
    } finally {
      identity?.fillRange(0, identity.length, 0);
    }
  });

  int speechRun = 0;
  bool speaking = false;

  void stopSpeech() {
    speechRun++;
    if (!speaking) return;
    speaking = false;
    unawaited(pdfPlatform.invokeMethod<void>('stop').catchError((Object _) {}));
  }

  Future<void> readAloud(String language) async {
    final page = selected, session = _session;
    final renderer = _pageRenderer;
    if (!canCopy || session == null || renderer is! PdfReadingPageRenderer || speaking) return;
    final run = ++speechRun;
    setState(() => speaking = true);
    try {
      final result = await (renderer as PdfReadingPageRenderer).readText(session, page);
      if (!mounted || run != speechRun || session != _session || page != selected) return;
      if (result.text.trim().isEmpty) {
        tip('На странице нет текста. Сначала добавьте слой OCR.');
        return;
      }
      if (result.truncated || result.text.length > 65536) {
        tip('Слишком много текста для чтения вслух.');
        return;
      }
      final success = await pdfPlatform.invokeMethod<bool>('read', {
        'language': language, 'text': result.text,
      });
      if (success == false && mounted && run == speechRun) {
        tip('Проверьте, установлен ли офлайн-голос для этого языка.');
      }
    } catch (_) {
      if (mounted && run == speechRun) tip('Не удалось прочитать страницу вслух.');
    } finally {
      if (mounted && run == speechRun) setState(() => speaking = false);
    }
  }

  Widget speechPanel() {
    if (defaultTargetPlatform != TargetPlatform.android) {
      return const UiText('Чтение вслух доступно на Android.');
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const UiText('Читать текущую страницу офлайн'),
      if (speaking)
        FilledButton.icon(onPressed: () => setState(stopSpeech),
          icon: const Icon(Icons.stop), label: const UiText('Остановить'))
      else
        for (final (code, label) in [('ru','Русский'), ('en','English')])
          FilledButton.tonalIcon(
            onPressed: busy || !canCopy ? null : () => readAloud(code),
            icon: const Icon(Icons.volume_up_outlined), label: UiText(label),
          ),
    ]);
  }

  Future<void> draw(PdfPen pen) async {
    final session = _session, page = selected;
    if (busy || session == null || (pen == PdfPen.redact ? !canModify : !canAnnotate)) return;
    final drawing = await Navigator.of(context).push<Map<String,dynamic>>(
      MaterialPageRoute(builder: (_) => PdfDrawing(
        pen: pen, page: pageSizes[page],
        render: () => _pageRenderer.render(session, page, width: 1440),
      )),
    );
    if (!mounted || drawing == null || session != _session || page != selected) return;
    if (pen == PdfPen.redact) {
      await secureCopy('redact_pdf', rects: drawing['rects'] as List<List<double>>);
      return;
    }
    await edit('draw', drawing: drawing);
  }

  Future<void> edit(
    String action, {
    int? to,
    bool? reverseBacks,
    List<int>? order,
    ({int first, int last})? range,
    String? text,
    PdfTextBlock? block,
    _PdfNote? note,
    ({int page, Offset at, int size})? insertion,
    List<PdfOcrWord>? ocrWords,
    List<Map<String,dynamic>>? changes,
    Map<String,dynamic>? drawing,
    Map<String,dynamic>? picture,
    Map<String,dynamic>? pageLabel,
  }) => execute(() async {
    final previous = contents, previousPage = selected;
    if (previous == null) return;
    final operationPage =
        note?.page ?? insertion?.page ?? order?.first ?? range?.first ?? previousPage;
    final request = <String, dynamic>{
      'action': action,
      'page': operationPage,
      'drawing': ?drawing,
      'changes': ?changes,
      ...?picture,
      ...?pageLabel,
      'to': ?to,
      'reverseBacks': ?reverseBacks,
      'through': ?range?.last,
      'pages': ?order,
      'text': ?text,
      if (block != null) ...{'block': block.id, 'original': block.text},
      if (note != null) ...{'annotation': note.annotation, 'original': note.text},
      if (insertion != null) ...{
        'x': insertion.at.dx,
        'y': insertion.at.dy,
        'size': insertion.size,
      },
      if (ocrWords != null)
        'words': [
          for (final word in ocrWords) {'text': word.text, 'rect': word.rect},
        ],
    };
    final backend = engine!;
    final Uint8List bytes;
    Map<String, dynamic>? preview;
    if (backend is NativeDocumentBackend &&
        _pageRenderer is PdfInspectingPageRenderer) {
      // Opening the new renderer session supplies both the preview and the
      // retained document, so a separate inspection would parse the PDF twice.
      bytes = await backend.edit(previous, request);
    } else {
      final updated = await backend.editAndInspect(previous, request);
      bytes = updated.bytes;
      preview = updated.preview;
    }
    if (!mounted) return;
    var next = note == null ? operationPage : previousPage;
    if (action == 'delete' && order != null) {
      final before = order.where((page) => page < previousPage).length;
      next = (previousPage - before).clamp(0, pages.length - order.length - 1);
    }
    if (action == 'move_to') next = to!;
    if (action == 'reverse_pages' && range != null) {
      next = previousPage >= range.first && previousPage <= range.last
          ? range.first + range.last - previousPage
          : previousPage;
    }
    if (action == 'move_up') next--;
    if (action == 'duplicate') next = (range?.last ?? operationPage) + 1;
    if (action == 'move_down' || action == 'insert_blank') next++;
    await load(
      bytes,
      preview: preview,
      page: next,
      edited: true,
      retainViewport: changes != null || picture != null || drawing != null || note != null || insertion != null || ocrWords != null,
    );
    if (!mounted) return;
    history.push(previous, position: previousPage);
    if (action == 'add_note') {
      noteText.clear();
      tip('Заметка добавлена');
    } else if (changes != null || picture != null) {
      tip('Изменения применены');
    } else if (drawing != null) {
      tip('Рисунок добавлен на страницу');
    } else if (action == 'number_pages') {
      tip('Номера страниц добавлены');
    } else if (action == 'watermark') {
      tip('Водяной знак добавлен');
    } else if (action == 'edit_note') {
      tip('Заметка изменена');
    } else if (action == 'delete_note') {
      tip('Заметка удалена');
    } else if (action == 'replace_text_block') {
      tip('Текст страницы изменён');
    } else if (insertion != null) {
      insertionText.clear();
      tip('Текст добавлен на страницу');
    } else if (ocrWords != null) {
      tip('Текстовый слой добавлен. Сохраните копию PDF.');
    } else {
      tip('Структура PDF изменена');
    }
  });

  void startPlacement() {
    final document = contents;
    final text = insertionText.text.trim();
    if (busy || document == null || text.isEmpty) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    FocusManager.instance.primaryFocus?.unfocus();
    toolPanel.currentState?.setExpanded(false);
    setState(() {
      placement = (document: document, text: text, size: insertionSize);
    });
  }

  Future<void> placeText(int page, Offset point) async {
    final draft = placement;
    if (busy || draft == null || !identical(draft.document, contents)) return;
    setState(() => placement = null);
    await edit(
      'insert_text',
      text: draft.text,
      insertion: (page: page, at: point, size: draft.size),
    );
    if (mounted && identical(draft.document, contents)) {
      toolPanel.currentState?.setExpanded(true);
    }
  }

  Widget insertTextPanel() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      TextField(
        key: const Key('pdf-insert-text-input'),
        controller: insertionText,
        readOnly: busy,
        minLines: 2,
        maxLines: 4,
        maxLength: 1000,
        decoration: InputDecoration(labelText: tr(context, 'Новый текст PDF')),
      ),
      Wrap(
        spacing: 12,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          const UiText('Размер шрифта, pt'),
          DropdownButton<int>(
            value: insertionSize,
            items: [
              for (final size in [12, 16, 20, 24, 32])
                DropdownMenuItem(value: size, child: Text('$size')),
            ],
            onChanged: busy
                ? null
                : (size) => setState(() => insertionSize = size!),
          ),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: insertionText,
            builder: (_, value, _) => FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
              onPressed: busy || value.text.trim().isEmpty
                  ? null
                  : startPlacement,
              child: const UiText('Выбрать место'),
            ),
          ),
        ],
      ),
    ],
  );

  Future<void> restoreHistory(bool undo) => execute(() async {
    final target = undo ? history.undoTarget : history.redoTarget;
    if (target == null || contents == null) return;
    final previous = contents!, previousPage = selected;
    final page =
        (undo ? history.undoPosition : history.redoPosition) ?? selected;
    await load(target, page: page, edited: true);
    if (!mounted) return;
    if (undo) {
      history.undo(previous, position: previousPage);
    } else {
      history.redo(previous, position: previousPage);
    }
  });

  Widget addNotePanel() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      UiText('Заметка на странице ${selected + 1}'),
      const SizedBox(height: 8),
      TextField(
        key: const Key('pdf-note-text'),
        controller: noteText,
        readOnly: busy,
        minLines: 2,
        maxLines: 4,
        maxLength: 1000,
        decoration: InputDecoration(labelText: tr(context, 'Текст заметки')),
      ),
      const SizedBox(height: 8),
      ValueListenableBuilder<TextEditingValue>(
        valueListenable: noteText,
        builder: (_, value, _) => FilledButton.icon(
          style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
          onPressed: busy || value.text.trim().isEmpty
              ? null
              : () {
                  FocusManager.instance.primaryFocus?.unfocus();
                  edit('add_note', text: value.text);
                },
          icon: const Icon(Icons.add_comment_outlined),
          label: const UiText('Добавить заметку'),
        ),
      ),
    ],
  );

  Future<void> editNote(_PdfNote note) async {
    final document = contents;
    var text = note.text;
    final replacement = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          final trimmed = text.trim();
          final canApply =
              trimmed.isNotEmpty &&
              trimmed != note.text &&
              utf8.encode(trimmed).length <= 4096;
          return AlertDialog(
            title: const UiText('Изменить заметку'),
            content: TextFormField(
              key: const Key('pdf-edit-note-text'),
              initialValue: note.text,
              minLines: 2,
              maxLines: 4,
              maxLength: 1000,
              decoration: InputDecoration(labelText: tr(context, 'Текст заметки')),
              onChanged: (value) => setDialogState(() => text = value),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const UiText('Отмена'),
              ),
              FilledButton(
                onPressed: canApply
                    ? () => Navigator.pop(context, trimmed)
                    : null,
                child: const UiText('Применить'),
              ),
            ],
          );
        },
      ),
    );
    if (mounted && replacement != null && identical(document, contents)) {
      await edit('edit_note', note: note, text: replacement);
    }
  }

  Future<void> deleteNote(_PdfNote note) async {
    final document = contents;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const UiText('Удалить заметку и ответы к ней?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const UiText('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const UiText('Удалить'),
          ),
        ],
      ),
    );
    if (mounted && confirmed == true && identical(document, contents)) {
      await edit('delete_note', note: note);
    }
  }

  Widget notesPanel() => notes.isEmpty
      ? const UiText('В этом PDF нет текстовых заметок')
      : SizedBox(
          height: (notes.length * 88.0).clamp(88.0, 248.0),
          child: ListView.builder(
            primary: false,
            itemCount: notes.length,
            itemBuilder: (_, index) {
              final note = notes[index];
              return ListTile(
                minTileHeight: 56,
                leading: const Icon(Icons.sticky_note_2_outlined),
                title: UiText('Страница ${note.page + 1}'),
                subtitle: Text(note.text),
                onTap: busy ? null : () => jumpToPage(note.page),
                trailing: note.annotation != null &&
                        (note.editable || note.removable)
                    ? PopupMenuButton<bool>(
                        tooltip: tr(context, 'Действия с заметкой'),
                        enabled: !busy,
                        onSelected: (edit) =>
                            edit ? editNote(note) : deleteNote(note),
                        itemBuilder: (_) => [
                          if (note.editable)
                            const PopupMenuItem(
                              value: true,
                              child: UiText('Изменить заметку'),
                            ),
                          if (note.removable)
                            const PopupMenuItem(
                              value: false,
                              child: UiText('Удалить заметку'),
                            ),
                        ],
                      )
                    : null,
              );
            },
          ),
        );

  Widget pageTextPanel() {
    final backend = engine;
    final document = contents;
    final page = selected;
    if (backend is! PdfTextDocuments || document == null) {
      return const UiText('Правка текста PDF недоступна');
    }
    return PdfTextPanel(
      key: ValueKey((document, page)),
      busy: busy,
      load: () => (backend as PdfTextDocuments).pdfTextBlocks(document, page),
      onApply: (block, text) async {
        if (!identical(contents, document) || selected != page) return;
        await edit('replace_text_block', block: block, text: text);
      },
    );
  }

  Future<void> exportPageImage(int width) => execute(() async {
    final session = _session;
    if (session == null || !canCopy) return;
    final page = selected;
    final stem = filename.replaceFirst(RegExp(r'\.(pdf|djvu?)$', caseSensitive: false), '');
    final png = await _pageRenderer.render(session, page, width: width);
    if (!mounted || session != _session) return;
    final saved = await widget.saveData(
      name: '$stem-${page + 1}.png', mimeType: 'image/png', bytes: png,
    );
    if (saved != null) tip('Страница сохранена в PNG');
  });

  void _exportText() {
    final renderer = _pageRenderer;
    final session = _session;
    if (busy || session == null || renderer is! PdfReadingPageRenderer) return;
    final reader = renderer as PdfReadingPageRenderer;
    showDialog<void>(
      context: context,
      builder: (_) => PdfTextExportDialog(
        djvu: widget.djvu,
        page: selected,
        pageCount: pages.length,
        filename: filename,
        readPage: (page) => reader.readText(session, page),
        recognizePage: renderer.supportsOcr
            ? (page) => renderer.recognize(session, page)
            : null,
        saveData: widget.saveData,
      ),
    );
  }

  Future<void> batchOcr(int session, PdfReadingPageRenderer reader) async {
    final changes = await showDialog<List<Map<String,dynamic>>>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PageOcrBatch(
        page: selected, count: pages.length, djvu: djvuTools,
        read: (i) => reader.readText(session, i),
        recognize: (i) => _pageRenderer.recognize(session, i),
      ),
    );
    if (!mounted || changes == null || busy || session != _session) return;
    if (djvuTools) {
      await djvuCopy('ocr_batch', changes: changes);
    } else if (!readOnly) {
      await edit('ocr_batch', changes: changes);
    }
  }

  Widget ocrPanel() {
    final session = _session;
    final page = selected;
    return PdfOcrPanel(
      key: ValueKey((session, page)),
      filename: filename,
      page: page,
      saveData: widget.saveData,
      recognize: busy || session == null || !_pageRenderer.supportsOcr
          ? null
          : () => _pageRenderer.recognize(session, page),
      readOnly: readOnly && !djvuTools,
      djvuCopy: djvuTools,
      addLayer: (readOnly && !djvuTools) || busy || session == null
          ? null
          : (words) {
              if (session != _session || page != selected) return;
              if (djvuTools) {
                djvuCopy('ocr', first: page, words: words);
              } else {
                edit('add_ocr_layer', ocrWords: words);
              }
            },
    );
  }

  Widget pageThumb(int i) {
    final colors = DocumentColors.of(context);
    final p = pages[i];
    return GestureDetector(
      onTap: () => selectPage(i),
      child: Container(
        width: 110,
        margin: const EdgeInsets.all(5),
        padding: const EdgeInsets.all(5),
        decoration: BoxDecoration(
          border: Border.all(
            color: i == selected ? Colors.deepOrange : Colors.grey,
            width: i == selected ? 2 : 1,
          ),
          borderRadius: BorderRadius.circular(5),
        ),
        child: Column(
          children: [
            Expanded(
              child: Container(
                color: colors.paper,
                alignment: Alignment.center,
                child: PdfPreviewBuilder(
                  previews: _previews!,
                  page: i,
                  thumbnail: true,
                  builder: (image) => FutureBuilder<Uint8List?>(
                    future: image,
                    builder: (context, snapshot) {
                      if (snapshot.connectionState == ConnectionState.done &&
                          snapshot.hasData) {
                        return colors.pdfRaster(
                          Image.memory(snapshot.data!, fit: BoxFit.contain),
                        );
                      }
                      if (snapshot.hasError) {
                        return UiText(
                          (i + 1).toString(),
                          style: TextStyle(
                            color: colors.dark ? colors.ink : Colors.black54,
                            fontSize: 24,
                          ),
                        );
                      }
                      return const SizedBox(
                        height: 15,
                        width: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      );
                    },
                  ),
                ),
              ),
            ),
            UiText(
              widget.djvu ? '${i + 1}' : 'Стр. ${i + 1} · ${p['rotation']}°',
              style: const TextStyle(fontSize: 14),
              maxLines: 1,
            ),
          ],
        ),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    reading.addListener(() => setState(() {}));
    unawaited(reading.load());
    restoringDraft = widget.launch?.recovery != null;
    widget.draft?.addListener(draftStatusChanged);
    startEditor(
      widget.launch,
      create: widget.djvu ? null : create,
      open: (request) => execute(() async {
        final disk = request.djvuFile;
        if (disk != null) {
          final draft = widget.draft;
          final live = draft?.live;
          await load(null, disk: disk, name: request.name,
            page: live?.position['page'] as int? ?? 0);
          if (!mounted || live == null || !identical(_disk, disk)) return;
          try {
            await live.startDjvu(disk, filename);
            draft!.workspaceId = live.id;
          } catch (_) {
            if (mounted) tip('Не удалось добавить книгу в недавние файлы.');
          }
          return;
        }
        final bytes = await request.readDocument();
        if (!mounted) return;
        await load(
          bytes,
          name: request.name,
          page: widget.draft?.live?.position['page'] as int? ?? 0,
        );
        if (!mounted || contents == null) return;
        restoreDraft(request.recovery);
        if (request.recovery == null) await rememberCurrent();
      }),
    );
  }

  void restoreDraft(Map<String, dynamic>? state) {
    if (state == null) return;
    final page = state['page'] as int;
    if (page < 0 || page >= pages.length) {
      throw const FormatException(
        'Страница черновика не найдена. Черновик сохранён.',
      );
    }
    changed = state['changed'] == true;
    selected = page;
    restoringDraft = false;
    setState(() {});
    queueDraft();
  }

  Future<void> rememberCurrent() =>
      rememberEditorFile(widget.onRemember, contents, filename, tip);

  static const rotations = [
    ('Повернуть влево', Icons.rotate_left, 'rotate_ccw'),
    ('Повернуть вправо', Icons.rotate_right, 'rotate_cw'),
    ('Повернуть на 180°', Icons.rotate_90_degrees_cw_outlined, 'rotate_180'),
  ];

  Widget editorPanel() => EditorToolPanel(
    key: toolPanel,
    readOnly: readOnly,
    color: kind.tint,
    onExpandedChanged: (value) => setState(() {
      toolsExpanded = value;
      if (value) placement = null;
    }),
    undo: !busy && history.canUndo ? () => restoreHistory(true) : null,
    redo: !busy && history.canRedo ? () => restoreHistory(false) : null,
    sections: officeSections(
      kind.extension,
      exclude: {
        if (!djvuTools) 'Экспорт в PDF',
        if (!_pageRenderer.supportsOcr) 'Скан и OCR',
        if (pages.length < 2 || !canCopy || (!djvuTools && (readOnly || !canModify)) ||
            !_pageRenderer.supportsOcr || _pageRenderer is! PdfReadingPageRenderer)
          'Распознать несколько страниц',
        if (!widget.djvu && !canCopy) ...{'Скан и OCR', 'Извлечь текст', 'Читать вслух'},
        if (protectedView && !canCopy) 'Поиск',
        if (_pageRenderer is! PdfReadingPageRenderer) 'Извлечь текст',
      },
      leading: {
        'Чтение': [
          pageJumpTool(
            label: 'Перейти к странице',
            fieldLabel: 'Номер страницы',
            current: selected,
            count: pages.length,
            onJump: busy ? null : jumpToPage,
          ),
          pageSliderTool(
            label: 'Прокрутка по страницам',
            fieldLabel: 'Номер страницы',
            current: selected,
            count: pages.length,
            onJump: busy ? null : jumpToPage,
          ),
          EditorTool(
            'Предыдущая',
            Icons.chevron_left,
            onPressed: selected > 0 && !busy
                ? () => selectPage(selected - 1)
                : null,
          ),
          EditorTool(
            'Следующая',
            Icons.chevron_right,
            onPressed: selected + 1 < pages.length && !busy
                ? () => selectPage(selected + 1)
                : null,
          ),
        ],
        'Изменить': [
          EditorTool(
            'Вставить текст',
            Icons.add_box_outlined,
            builder: (_) => insertTextPanel(),
          ),
        ],
        'Страницы': [
          EditorTool(
            'Вставить страницу',
            Icons.note_add_outlined,
            onPressed: busy ? null : () => edit('insert_blank'),
          ),
        ],
      },
      overrides: {
        'Диапазон страниц': EditorTool('Диапазон страниц', Icons.file_copy_outlined,
          builder: (_) => DocumentRangePanel(
            key: ValueKey(('djvu', selected)),
            current: selected,
            count: pages.length,
            actions: [
              (label: 'Сохранить диапазон страниц', icon: Icons.save_outlined,
                onPressed: busy ? null : (first, last) => djvuCopy('extract', first: first, last: last)),
              for (final (label, icon, command) in rotations)
                (label: label, icon: icon, onPressed: busy ? null :
                  (first, last) => djvuCopy(command, first: first, last: last)),
              (label: 'Сохранить без этих страниц', icon: Icons.delete_outline,
                onPressed: busy || pages.length <= 1 ? null : (first, last) => djvuCopy('remove', first: first, last: last)),
            ],
          )),
        'Добавить фото': EditorTool('Добавить фото', Icons.add_photo_alternate_outlined,
          onPressed: busy ? null : () => djvuCopy('appendPhotos')),
        'Объединить DjVu': EditorTool('Объединить DjVu', Icons.library_add_outlined,
          onPressed: busy ? null : () => djvuCopy('merge')),
        'Название и автор': EditorTool('Название и автор', Icons.info_outline,
          onPressed: busy ? null : () => djvuCopy('metadata')),
        'Экспорт в PDF': EditorTool('Экспорт в PDF', Icons.picture_as_pdf_outlined,
          builder: (_) => DocumentRangePanel(
            current: 0,
            initialLast: pages.length - 1,
            count: pages.length,
            actions: [
              (label: 'Предпросмотр', icon: Icons.preview_outlined,
                onPressed: busy ? null : (first, last) => printDjvu(selection:
                    (first: first, last: last, destination: PdfDestination.preview))),
              (label: 'Сохранить PDF', icon: Icons.save_outlined,
                onPressed: busy ? null : (first, last) => printDjvu(selection:
                    (first: first, last: last, destination: PdfDestination.save))),
            ],
          )),
        'Читать вслух': EditorTool('Читать вслух', Icons.volume_up_outlined,
          builder: (_) => speechPanel()),
        'Пароль и шифрование': EditorTool('Пароль и шифрование', Icons.lock_outline,
          onPressed: busy || !canModify ? null : () => secureCopy('encrypt_pdf')),
        'Редакция данных': EditorTool('Редакция данных', Icons.crop,
          onPressed: busy || !canModify ? null : () => draw(PdfPen.redact)),
        'Цифровая подпись': EditorTool('Цифровая подпись', Icons.verified_outlined,
          onPressed: busy || !canModify ? null : () => secureCopy('sign_pdf')),
        'Поиск': EditorTool(
          'Поиск',
          Icons.search,
          builder: (_) => widget.djvu || engine is PdfSearchDocuments
              ? _findPanel()
              : const UiText('Поиск по PDF недоступен'),
        ),
        'Режим чтения': readingModeTool(reading),
        'Извлечь текст': EditorTool(
          'Извлечь текст',
          Icons.subject,
          onPressed: _session != null && !busy ? _exportText : null,
        ),
        'Конвертация': EditorTool(
          'Конвертация',
          Icons.image_outlined,
          builder: (_) => !canCopy
              ? const UiText('Для этого PDF недоступно копирование страниц.')
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    UiText('Страница ${selected + 1} из ${pages.length}'),
                    const UiText('Сохранить страницу как изображение'),
                    for (final width in [1000, 1600])
                      FilledButton.tonalIcon(
                        onPressed: busy || _session == null ? null : () => exportPageImage(width),
                        icon: const Icon(Icons.save_alt),
                        label: UiText('PNG шириной до $width пикселей'),
                      ),
                  ],
                ),
        ),
        'Распознать несколько страниц': EditorTool(
          'Распознать несколько страниц',
          Icons.document_scanner_outlined,
          onPressed: busy || _session == null
              ? null
              : () => batchOcr(_session!, _pageRenderer as PdfReadingPageRenderer),
        ),
        'Скан и OCR': EditorTool(
          'Скан и OCR',
          Icons.document_scanner_outlined,
          builder: (_) => ocrPanel(),
        ),
        'Поля формы': EditorTool('Поля формы', Icons.edit_note, builder: (_) {
          final original = contents;
          return PdfFormPanel(
            key: ValueKey(original),
            form: form,
            currentPage: selected,
            onJump: busy ? null : selectPage,
            apply: busy || original == null ? null : (changes) {
              if (identical(original, contents)) edit('fill_form', changes: changes);
            },
          );
        }),
        'Изображения PDF': EditorTool('Изображения PDF', Icons.image_outlined,
          builder: (_) {
            final document = contents, page = selected, backend = engine;
            if (document == null || !canModify) return const UiText('Изменение PDF запрещено');
            return PicturePanel(
              key: ValueKey((document,page)),
              apply: busy ? null : (request) async {
                if (contents != document || selected != page) return;
                await edit(request['action'] as String,picture:request);
              },
              listImages: backend is PdfImageDocuments
                ? () => (backend as PdfImageDocuments).pdfImages(document,page) : null,
            );
          },
        ),
        'Текст PDF': EditorTool(
          'Текст PDF',
          Icons.text_fields,
          builder: (_) => pageTextPanel(),
        ),
        for (final (label, icon, pen) in const [
          ('Рисование', Icons.draw_outlined, PdfPen.ink),
          ('Выделить', Icons.border_color, PdfPen.highlight),
          ('Подпись', Icons.gesture, PdfPen.signature),
          ('Отметка', Icons.done, PdfPen.mark),
        ])
          label: EditorTool(label, icon, onPressed: busy || !canAnnotate ? null : () => draw(pen)),
        'Комментарий': EditorTool(
          'Комментарий',
          Icons.add_comment_outlined,
          builder: (_) => addNotePanel(),
        ),
        'Все комментарии': EditorTool(
          'Все комментарии',
          Icons.comment_outlined,
          builder: (_) => notesPanel(),
        ),
        'Оглавление': EditorTool(
          'Оглавление',
          Icons.list_alt_outlined,
          builder: (_) => PdfOutlinePanel(
            key: ObjectKey(contents),
            entries: bookmarks,
            djvu: widget.djvu,
            limited: outlineLimited,
            onJump: busy ? null : jumpToPage,
          ),
        ),
        'Порядок страниц': EditorTool(
          'Порядок страниц',
          Icons.reorder,
          children: [
            EditorTool(
              'На одну страницу выше',
              Icons.arrow_upward,
              onPressed: !busy && selected > 0 ? () => edit('move_up') : null,
            ),
            EditorTool(
              'На одну страницу ниже',
              Icons.arrow_downward,
              onPressed: !busy && selected + 1 < pages.length
                  ? () => edit('move_down')
                  : null,
            ),
            EditorTool(
              'Переместить страницу или диапазон',
              Icons.my_location,
              builder: (_) => DocumentRangePanel(
                key: ObjectKey(contents),
                current: selected,
                count: pages.length,
                disabled: busy || pages.length < 2,
                move: (first, last, to) => edit(
                  'move_to', to: to, range: (first: first, last: last),
                ),
              ),
            ),
            EditorTool(
              'Собрать двусторонний скан',
              Icons.auto_stories_outlined,
              builder: (_) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const UiText('Выберите сначала все лицевые стороны, затем все оборотные. Укажите порядок оборотных сторон в файле.'),
                  const SizedBox(height: 8),
                  DocumentRangePanel(
                    key: ObjectKey(contents),
                    current: 0,
                    initialLast: pages.length - 1,
                    count: pages.length,
                    actions: [
                      for (final (label, reverse) in const [
                        ('Обороты по порядку (2, 4, 6)', false),
                        ('Обороты в обратном порядке (6, 4, 2)', true),
                      ])
                        (
                          label: label,
                          icon: Icons.layers_outlined,
                          onPressed: busy ? null : (first, last) {
                            final count = last - first + 1;
                            if (count < 4 || count.isOdd) {
                              tip('Выберите чётное число страниц, минимум четыре.');
                              return;
                            }
                            edit('collate_scans', reverseBacks: reverse,
                              range: (first: first, last: last));
                          },
                        ),
                    ],
                  ),
                ],
              ),
            ),
            EditorTool(
              'Обратный порядок страниц',
              Icons.swap_vert,
              builder: (_) => DocumentRangePanel(
                key: ObjectKey(contents),
                current: 0,
                initialLast: pages.length - 1,
                count: pages.length,
                actions: [
                  (
                    label: 'Изменить порядок на обратный',
                    icon: Icons.swap_vert,
                    onPressed: busy || pages.length < 2
                        ? null
                        : (first, last) {
                            if (first == last) {
                              tip('Выберите хотя бы две страницы');
                              return;
                            }
                            edit(
                              'reverse_pages',
                              range: (first: first, last: last),
                            );
                          },
                  ),
                ],
              ),
            ),
          ],
        ),

        'Масштаб': EditorTool(
          'Масштаб',
          Icons.zoom_in,
          children: [
            EditorTool(
              'По ширине страницы',
              Icons.width_normal,
              onPressed: () {
                stripViewport.currentState?.fitWidth();
                pdfViewport.currentState?.fitWidth();
              },
            ),
            if (reading.value != ReadingMode.continuous)
              EditorTool(
                'Вся страница',
                Icons.fit_screen,
                onPressed: () => pdfViewport.currentState?.fitPage(),
              ),
          ],
        ),
        'Повернуть': EditorTool(
          'Повернуть',
          Icons.rotate_right,
          children: [
            for (final (label, icon, command) in rotations)
              EditorTool(label, icon, onPressed: busy ? null : () => edit(command)),
            if (pages.length > 1)
              EditorTool(
                'Повернуть диапазон',
                Icons.rotate_90_degrees_cw_outlined,
                builder: (_) => DocumentRangePanel(
                  key: ValueKey((pages.length, selected)),
                  current: selected,
                  count: pages.length,
                  actions: [
                    for (final (label, icon, command) in rotations)
                      (
                        label: label,
                        icon: icon,
                        onPressed: busy
                            ? null
                            : (first, last) =>
                                edit(command, range: (first: first, last: last)),
                      ),
                  ],
                ),
              ),
          ],
        ),
        'Объединить PDF': EditorTool(
          'Объединить PDF',
          Icons.merge_type,
          onPressed: busy || engine is! PdfMergeDocuments ? null : mergePdf,
        ),
        'Страницы по списку': EditorTool(
          'Страницы по списку',
          Icons.format_list_numbered,
          builder: (_) => PdfPageListPanel(
            key: ObjectKey(contents),
            count: pages.length,
            actions: [
              (
                label: 'Сохранить выбранные страницы',
                icon: Icons.save_alt,
                apply: busy ? null : (order) => exportPages(order.first, order.last, order: order),
              ),
              for (final (label, icon, command) in rotations)
                (label: label, icon: icon, apply: busy ? null : (order) => edit(command, order: order)),
              if (pages.length > 1)
                (
                  label: 'Удалить выбранные страницы',
                  icon: Icons.delete_outline,
                  apply: busy ? null : (order) => deletePages(order: order),
                ),
            ],
          ),
        ),
        for (final (label, icon, action) in const [
          ('Нумерация страниц', Icons.format_list_numbered, 'number_pages'),
          ('Водяной знак', Icons.branding_watermark_outlined, 'watermark'),
        ])
          label: EditorTool(
            label,
            icon,
            builder: (_) => PdfPageLabels(
              key: ValueKey((action, _session)),
              count: pages.length,
              watermark: action == 'watermark',
              onApply: busy || !canModify ? null : (first, last, options) =>
                  edit(action, range: (first: first, last: last), pageLabel: options),
            ),
          ),
        'Сохранить диапазон страниц': EditorTool(
          'Сохранить диапазон страниц',
          Icons.file_copy_outlined,
          builder: (_) => DocumentRangePanel(
            key: ValueKey((_session, pages.length, selected)),
            current: selected,
            count: pages.length,
            actions: [
              for (final (label, icon, subset) in const [
                ('Сохранить нечётные страницы', Icons.filter_1_outlined, 'odd'),
                ('Сохранить чётные страницы', Icons.filter_2_outlined, 'even'),
                ('Сохранить в обратном порядке', Icons.swap_vert, 'reverse'),
                ('Сохранить отдельный PDF', Icons.save_alt, null),
              ])
                (
                  label: label,
                  icon: icon,
                  onPressed: busy ? null : (a, b) => exportPages(a, b, subset: subset),
                ),
            ],
          ),
        ),
        'Дублировать': EditorTool(
          'Дублировать',
          Icons.copy,
          onPressed: busy ? null : () => edit('duplicate'),
        ),
        'Дублировать диапазон страниц': EditorTool(
          'Дублировать диапазон страниц',
          Icons.copy_all_outlined,
          builder: (_) => DocumentRangePanel(
            key: ObjectKey(contents),
            current: selected,
            count: pages.length,
            actions: [
              (
                label: 'Дублировать выбранные страницы',
                icon: Icons.copy_outlined,
                onPressed: busy
                    ? null
                    : (first, last) => edit(
                        'duplicate',
                        range: (first: first, last: last),
                      ),
              ),
            ],
          ),
        ),
        'Удалить': EditorTool(
          'Удалить',
          Icons.delete_outline,
          onPressed: pages.length > 1 && !busy ? deletePages : null,
        ),
        'Удалить диапазон страниц': EditorTool(
          'Удалить диапазон страниц',
          Icons.delete_sweep_outlined,
          builder: pages.length <= 2
              ? null
              : (_) => DocumentRangePanel(
                  key: ValueKey((_session, pages.length, selected)),
                  current: selected,
                  count: pages.length,
                  actions: [
                    (
                      label: 'Удалить выбранные страницы',
                      icon: Icons.delete_outline,
                      onPressed: busy
                          ? null
                          : (first, last) => deletePages(
                              range: (first: first, last: last),
                            ),
                    ),
                  ],
                ),
        ),
      },
    ).where((s) => !readOnly || djvuTools || s.label == 'Чтение' ||
        s.label == 'Экспорт' && (widget.djvu || canCopy)).toList(growable: false),
  );

  @override
  Widget build(BuildContext context) {
    final available = widget.djvu || engine != null;
    final opening = startupView(kind, loaded: _hasFile);
    if (opening != null) return opening;
    return UnsavedChangesGuard(
      interceptBack: focusMode || toolsExpanded,
      onInterceptBack: () {
        if (focusMode) {
          setState(() => focusMode = false);
        } else {
          toolPanel.currentState?.handleBack();
        }
      },
      onDiscard: widget.draft?.discard,
      dirty: changed,
      busy: busy,
      child: Scaffold(
        bottomNavigationBar: _hasFile && !focusMode
            ? Padding(
                padding: EdgeInsets.only(
                  bottom: MediaQuery.viewInsetsOf(context).bottom,
                ),
                child: editorPanel(),
              )
            : null,
        appBar: toolsExpanded || focusMode
            ? null
            : AppBar(
                toolbarHeight: editorToolbarHeight(context),
                title: EditorFileTitle(
                  filename: filename,
                  status: _disk != null ? 'DjVu · свыше 64 МиБ · только чтение' : djvuTools ? 'DjVu · изменения в копии' : widget.djvu ? 'DjVu · только чтение' :
                      widget.previewOnly ? 'Предпросмотр PDF' : readOnly ? 'PDF · только чтение' : available
                      ? (changed
                            ? 'PDF · есть изменения${tr(context, widget.draft?.status ?? '')}'
                            : 'PDF · на устройстве')
                      : 'Rust недоступен',
                  color: kind.tint,
                  showSaveStatus: !readOnly,
                ),
                actions: [
                  EditorFileMenu(
                    onShare: _hasFile && canCopy && !restoringDraft &&
                            placement == null && canShareDocument(widget.files)
                        ? shareCopy : null,
                    onInfo: _hasFile && pages.isNotEmpty && placement == null
                        ? fileInformation : null,
                    bookmarks: _hasFile && !busy && placement == null
                        ? (current: _bookmarkPlace, jump: _jumpToBookmark)
                        : null,
                    busy: busy,
                    copyLabel: widget.djvu
                        ? (canCopy && contents != null ? 'Сохранить копию' : null)
                        : readOnly && !widget.previewOnly ? null : 'Сохранить PDF',
                    onSave: (!readOnly || widget.previewOnly || widget.djvu && canCopy) &&
                        contents != null && !busy ? save : null,
                    onExportPdf: djvuTools && contents != null
                        ? printDjvu : null,
                  ),
                ],
              ),
        body: EditorSurface(
          busy: busy && !prompting,
          bottom: focusMode,
          child: !available
              ? const Center(child: UiText('PDFCraft Rust недоступен'))
              : !_hasFile
              ? const EditorLoadError()
              : Column(
                  children: [
                    Expanded(
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onTap: focusMode ? () => setState(() => focusMode = false) : null,
                        child: pageCanvas(),
                      ),
                    ),
                    if (!focusMode && showThumbnails && !toolsExpanded && placement == null)
                      SizedBox(
                        height: 136,
                        child: ListView.builder(
                          scrollDirection: Axis.horizontal,
                          itemCount: pages.length,
                          itemBuilder: (c, i) => pageThumb(i),
                        ),
                      ),
                    if (!focusMode) ...[
                    if (_findHit != null && !toolsExpanded && placement == null)
                      _findBar()
                    else
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Row(
                          children: [
                            Expanded(
                              child: UiText(
                                placement != null
                                    ? 'Коснитесь страницы, чтобы вставить текст'
                                    : 'Страница ${selected + 1} из ${pages.length}',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ),
                            if (placement == null && !toolsExpanded)
                              IconButton(
                                tooltip: tr(context, 'Скрыть панели'),
                                onPressed: busy ? null : () => setState(() => focusMode = true),
                                icon: const Icon(Icons.fullscreen),
                              ),
                            if (placement != null)
                              IconButton(
                                tooltip: tr(context, 'Отмена'),
                                onPressed: () =>
                                    toolPanel.currentState?.setExpanded(true),
                                icon: const Icon(Icons.close),
                              )
                            else
                              IconButton(
                                tooltip: tr(context, 'Миниатюры страниц'),
                                isSelected: showThumbnails,
                                onPressed: () => setState(
                                  () => showThumbnails = !showThumbnails,
                                ),
                                icon: const Icon(Icons.view_carousel_outlined),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
        ),
      ),
    );
  }

  Widget pageCanvas() {
    if (reading.value == ReadingMode.continuous) {
      return ContinuousPages(
        key: stripViewport,
        sizes: pageSizes,
        page: selected,
        enabled: !busy,
        onPageChanged: selectPage,
        initialFraction: (widget.draft?.live?.position['fraction'] as num?)?.toDouble() ?? 0,
        onLocation:(page,fraction)=>widget.draft?.live?.move({'page':page,'fraction':fraction}),
        reveal: switch (_highlightFor(selected)) {
          final Rect rect => (page: selected, fraction: rect.top),
          null => null,
        },
        pageBuilder: (_, page, view) => RepaintBoundary(
          child: PdfPreviewBuilder(
            previews: _previews!,
            page: page,
            builder: (image) => PdfPageImage(
              image: image,
              pageSize: pageSizes[page],
              view: view,
              renderTile: detailRaster(page),
              fit: BoxFit.contain,
              onPageTap: placement == null
                  ? null
                  : (point) => placeText(page, point),
              highlight: _highlightFor(page),
            ),
          ),
        ),
      );
    }
    final page = selected;
    return IgnorePointer(
      ignoring: busy,
      child: PdfPreviewBuilder(
        previews: _previews!,
        page: page,
        builder: (image) => PdfViewport(
          key: pdfViewport,
          image: image,
          renderTile: detailRaster(page),
          pageWidth: pageSizes[page].width,
          pageHeight: pageSizes[page].height,
          pageIdentity: (_viewDocument, page),
          highlight: _highlightFor(page),
          turnAxis: reading.value.swipeAxis,
          onTurn: (delta) => selectPage(selected + delta),
          onPageTap: placement == null ? null : (point) => placeText(page, point),
        ),
      ),
    );
  }
}
