import '../platform/clipboards.dart';
import '../platform/document_files.dart';
import 'grid_layout.dart';
import '../workspace/editor_kind.dart';
import '../l10n/app_strings.dart';
import '../ui/document_colors.dart';
import '../ui/sheet_viewport.dart';
import '../ui/grid_cells_painter.dart';
import '../workspace/draft_store.dart';

import 'dart:async';

import 'document_history.dart';
import 'grid_protection.dart';
import '../ui/office_tool_sections.dart';
import '../ui/editor_tools.dart';
import 'document_backend.dart';
import 'editor_file_actions.dart';
import 'file_information.dart';
import 'office_pdf_export.dart';
import 'office_format_export.dart';
import 'grid_window.dart';
import 'grid_view_cache.dart';
import 'grid_review.dart';
import 'grid_analysis.dart';
import '../ui/grid_plot.dart';
import 'grid_rules.dart';
import 'grid_selection.dart';
import 'grid_clipboard.dart';
import 'grid_filter_panel.dart';
import '../ui/editor_file_title.dart';
import '../ui/editor_startup.dart';
import '../workspace/bookmarks.dart';
import '../workspace/editor_launch.dart';

import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'office_import.dart';
import 'unsaved_changes_guard.dart';

class NativeGridScreen extends StatefulWidget {
  const NativeGridScreen({
    super.key,
    this.launch,
    this.onRemember,
    this.draft,
    this.backend,
    this.clipboard,
    this.files = const MobileDocumentFiles(),
  });
  final EditorLaunch? launch;
  final RememberFile? onRemember;
  final DraftSession? draft;
  final DocumentBackend? backend;
  final GridClipboard? clipboard;
  final DocumentFiles files;
  @override
  State<NativeGridScreen> createState() => _NativeGridScreenState();
}

class _NativeGridScreenState extends State<NativeGridScreen>
    with EditorStartup<NativeGridScreen> {
  late final clipboard = widget.clipboard ?? defaultGridClipboard;
  bool restoringDraft = false, draftQueued = false;
  void draftStatusChanged() {
    if (mounted) setState(() {});
  }

  void queueDraft() {
    if (draftQueued || restoringDraft || widget.draft == null) return;
    draftQueued = true;
    scheduleMicrotask(() {
      draftQueued = false;
      final bytes = book;
      if (!mounted || restoringDraft || bytes == null) return;
      final view = gridViewport.currentState;
      final region = visibleRegion;
      widget.draft!.live?.move({
        'sheet': sheetIndex,
        'selected': selected,
        if (region != null && region.sheet == sheetIndex) ...{
          'viewRow': region.row,
          'viewColumn': region.column,
        },
        if (view != null) ...{
          'x': view.transform.value.storage[12],
          'y': view.transform.value.storage[13],
          'zoom': view.zoom,
        },
      });
      widget.draft!.update(
        bytes: bytes,
        pending: inputDirty
            ? {'sheet': sheetIndex, 'address': selected, 'value': input.text}
            : null,
        apply: (command) => bridge!.edit(bytes, command),
        name: filename,
        dirty: modified || inputDirty,
        editor: {
          'modified': modified,
          'sheet': sheetIndex,
          'selected': selected,
          'input': input.text,
        },
      );
    });
  }

  final toolPanel = GlobalKey<EditorToolPanelState>();
  bool toolsExpanded = false;
  bool headingsPinned = false;
  bool formulaExpanded = false;
  late final DocumentBackend? bridge =
      widget.backend ?? NativeDocumentBackend.tryOpen(NativeDocumentKind.grid);
  Uint8List? book;
  String filename = 'Книга.xlsx', selected = 'A1';
  int sheetIndex = 0;
  bool modified = false, busy = false, structureProtected = false;
  Map<String,dynamic> calculation = const {};
  final input = TextEditingController();
  final history = DocumentHistory();
  final _findText = TextEditingController();
  List<GridFindHit> _findHits = [];
  int _findIndex = -1, _findRun = 0, _findScanned = 0;
  bool _finding = false, _findBook = false, _findFormulas = false;
  bool _findMatchCase = false, _findWholeCell = false;
  bool _findLimited = false;
  String? _findMessage;

  void _clearFind() {
    _findRun++;
    _findHits = [];
    _findIndex = -1;
    _finding = false;
    _findLimited = false;
    _findScanned = 0;
    _findMessage = null;
  }

  Future<void> _find({int direction = 1, bool advance = false}) =>
      run(() async {
    final backend = bridge;
    if (book == null || backend is! GridSearchDocuments ||
        _findText.text.trim().isEmpty) {
      return;
    }
    await flushInput();
    final document = book!;
    final originSheet = sheetIndex;
    final origin = gridAddress(selected)!;
    final query = _findText.text;
    final fromPanel = toolPanel.currentState?.isShowing('Найти') == true;
    setState(() {
      _clearFind();
      _finding = true;
    });
    final generation = _findRun;
    final hits = <GridFindHit>[];
    GridFindCursor? cursor;
    try {
      do {
        final batch = await (backend as GridSearchDocuments).findGridCells(
          document,
          {
            'query': query,
            'sheet': originSheet,
            'lookIn': _findFormulas ? 'formulas' : 'values',
            'workbook': _findBook,
            'matchCase': _findMatchCase,
            'wholeCell': _findWholeCell,
            'limit': 512 - hits.length,
            if (cursor != null)
              'cursor': {'sheet': cursor.sheet, 'after': cursor.after},
          },
        );
        if (!mounted || generation != _findRun) return;
        if (fromPanel && toolPanel.currentState?.isShowing('Найти') != true) {
          setState(_clearFind);
          return;
        }
        if (batch.next != null && batch.next == cursor) {
          throw const FormatException('Invalid Excel search progress');
        }
        hits.addAll(batch.hits);
        cursor = batch.next;
        setState(() => _findScanned += batch.scanned);
      } while (cursor != null && hits.length < 512);
      setState(() {
        _finding = false;
        _findHits = hits;
        _findLimited = cursor != null;
        if (hits.isEmpty) _findMessage = 'Совпадений не найдено';
      });
      if (hits.isEmpty) return;
      int compare(GridFindHit hit) {
        if (hit.sheet != originSheet) return hit.sheet.compareTo(originSheet);
        final at = gridAddress(hit.address)!;
        final row = at.row.compareTo(origin.row);
        return row == 0 ? at.column.compareTo(origin.column) : row;
      }
      var index = direction > 0
          ? hits.indexWhere((hit) => advance ? compare(hit) > 0 : compare(hit) >= 0)
          : hits.lastIndexWhere((hit) => compare(hit) < 0);
      if (index < 0) index = direction > 0 ? 0 : hits.length - 1;
      await _showFindHit(index);
      if (mounted && generation == _findRun && fromPanel) {
        toolPanel.currentState?.setExpanded(false);
      }
    } catch (_) {
      if (!mounted || generation != _findRun) return;
      setState(() {
        _finding = false;
        _findMessage = 'Не удалось выполнить поиск по таблице';
      });
    }
  });

  DocumentPlace _bookmarkPlace() => documentPlace(
    sheetIndex,
    sheet: sheets[sheetIndex]['name'].toString(),
    cell: selected,
  );

  Future<void> _jumpToBookmark(DocumentPlace place) => run(() async {
    final sheet = sheets.indexWhere(
      (s) => s['name'] == place.sheet && s['visible'] != false,
    );
    final cell = place.cell;
    if (sheet < 0 || cell == null || gridAddress(cell) == null) {
      tip('Эта позиция больше недоступна');
      return;
    }
    await flushInput();
    if (!mounted) return;
    await _revealCell(sheet, cell);
  });

  Future<void> _showFindHit(int index) {
    final hit = _findHits[index];
    return _revealCell(hit.sheet, hit.address, findIndex: index);
  }

  Future<void> _revealCell(int sheet, String address, {int? findIndex}) async {
    final generation = _findRun;
    final at = gridAddress(address)!;
    final window = GridWindow(
      sheet, at.row, at.column, rows: 1, columns: 1,
    ).buffered;
    final document = book!;
    final parsed = await bridge!.inspectGrid(document, window, address);
    if (!mounted || generation != _findRun || !identical(document, book)) {
      return;
    }
    setState(() {
      if (findIndex == null) {
        _clearFind();
      } else {
        _findIndex = findIndex;
      }
      if (sheetIndex != sheet) visibleRegion = null;
      sheetIndex = sheet;
      selected = address;
      rangeSelection = null;
      rangeInput.clear();
      acceptView(parsed, window);
      input.text = currentInput;
    });
    FocusManager.instance.primaryFocus?.unfocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && identical(document, book) &&
          selected == address && sheetIndex == sheet) {
        gridViewport.currentState?.goToCell(at.row, at.column);
      }
    });
  }

  Future<void> _stepFind(int delta) {
    if (inputDirty) return _find(direction: delta, advance: true);
    return run(() async {
      if (_findHits.isEmpty) return;
      await _showFindHit((_findIndex + delta) % _findHits.length);
    });
  }

  Widget _findPanel() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      TextField(
        key: const Key('grid-find-input'),
        controller: _findText,
        readOnly: busy,
        maxLength: 256,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(labelText: tr(context, 'Текст для поиска')),
        onChanged: (_) => setState(_clearFind),
        onSubmitted: (_) => _find(),
      ),
      DropdownButtonFormField<bool>(
        key: const Key('grid-find-look-in'),
        initialValue: _findFormulas,
        decoration: InputDecoration(labelText: tr(context, 'Искать в')),
        items: const [
          DropdownMenuItem(value: false, child: UiText('Значения ячеек')),
          DropdownMenuItem(value: true, child: UiText('Формулы')),
        ],
        onChanged: busy ? null : (value) => setState(() {
          _clearFind();
          _findFormulas = value!;
        }),
      ),
      const SizedBox(height: 8),
      SwitchListTile(
        key: const Key('grid-find-workbook'),
        contentPadding: EdgeInsets.zero,
        title: const UiText('Во всей книге'),
        subtitle: const UiText('По умолчанию поиск на текущем листе'),
        value: _findBook,
        onChanged: busy ? null : (value) => setState(() {
          _clearFind();
          _findBook = value;
        }),
      ),
      const SizedBox(height: 8),
      SwitchListTile(
        key: const Key('grid-find-match-case'),
        contentPadding: EdgeInsets.zero,
        title: const UiText('Учитывать регистр'),
        value: _findMatchCase,
        onChanged: busy
            ? null
            : (value) => setState(() {
                _clearFind();
                _findMatchCase = value;
              }),
      ),
      SwitchListTile(
        key: const Key('grid-find-whole-cell'),
        contentPadding: EdgeInsets.zero,
        title: const UiText('Ячейка целиком'),
        subtitle: const UiText('Искать точное совпадение всего содержимого'),
        value: _findWholeCell,
        onChanged: busy
            ? null
            : (value) => setState(() {
                _clearFind();
                _findWholeCell = value;
              }),
      ),
      if (_finding) _findProgress() else ...[
        FilledButton.icon(
          style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
          onPressed: busy || _findText.text.trim().isEmpty ? null : _find,
          icon: const Icon(Icons.search),
          label: const UiText('Найти в таблице'),
        ),
        if (_findMessage != null) UiText(_findMessage!),
        if (_findLimited) const UiText('Показано до 512 найденных ячеек'),
      ],
    ],
  );

  Widget _findProgress() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12),
    child: Row(
      children: [
        Expanded(child: UiText('Проверено ячеек: $_findScanned')),
        IconButton(
          tooltip: tr(context, 'Отменить поиск'),
          onPressed: () => setState(_clearFind),
          icon: const Icon(Icons.close),
        ),
      ],
    ),
  );

  Widget _findBar() {
    final hit = _findHits[_findIndex];
    final name = sheets[hit.sheet]['name'] as String? ?? '';
    final location = '$name · ${hit.address}';
    final label = hit.hidden
        ? '$location · ${tr(context, 'Ячейка скрыта')}'
        : location;
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
      child: Row(
        children: [
          Expanded(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              UiText(
                'Результат ${_findIndex + 1} из ${_findHits.length}${_findLimited ? '+' : ''}',
                key: const Key('grid-find-count'),
              ),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          )),
          IconButton(
            tooltip: tr(context, 'Предыдущее совпадение'),
            onPressed: busy ? null : () => _stepFind(-1),
            icon: const Icon(Icons.keyboard_arrow_up),
          ),
          IconButton(
            tooltip: tr(context, 'Следующее совпадение'),
            onPressed: busy ? null : () => _stepFind(1),
            icon: const Icon(Icons.keyboard_arrow_down),
          ),
          IconButton(
            tooltip: tr(context, 'Закрыть поиск'),
            onPressed: () => setState(_clearFind),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
    );
  }

  final addressInput = TextEditingController();
  Map<String, dynamic> selectedCell = {};
  GridLayout layout = GridLayout.fromJson(null);
  GridSelection? installedFilter;
  GridWindow loadedWindow = const GridWindow(0, 0, 0);
  GridWindow? visibleRegion;
  final viewCache = GridViewCache();
  Timer? viewTimer;
  final _loadingView = ValueNotifier(false);
  bool viewFailed = false;
  bool get inputDirty => input.text != currentInput;
  Map<String, dynamic> get cellStyle =>
      Map<String, dynamic>.from(selectedCell['style'] as Map? ?? {});
  List<Map<String, dynamic>> sheets = [];
  @override
  void dispose() {
    widget.draft?.removeListener(draftStatusChanged);
    if (widget.draft != null) unawaited(widget.draft!.close());
    inputFocus.dispose();
    newSheetName.dispose();
    renameSheetName.dispose();
    rangeInput.dispose();
    viewTimer?.cancel();
    _loadingView.dispose();
    addressInput.dispose();
    input.dispose();
    _findText.dispose();
    if (widget.backend == null) unawaited(closeDocumentBackend(bridge));
    super.dispose();
  }

  Map<String, dynamic> get cells => viewCache.cells;

  String get currentInput {
    return selectedCell['input']?.toString() ?? '';
  }

  void tip(String value) {
    if (mounted) editorNotice(context, value);
  }

  Future<void> run(Future<void> Function() task) async {
    if (busy || bridge == null) return;
    setState(() => busy = true);
    try {
      await task();
    } catch (e) {
      tip(switch (e) {
        FormatException(message: 'Invalid goal seek cells' || 'Invalid changing cell') =>
          'Выберите формулу и укажите отдельную числовую ячейку.',
        FormatException(message: 'Goal seek did not converge') =>
          'Решение не найдено. Значение сохранено без изменений.',
        FormatException(message: 'Could not unlock sheet') =>
          'Не удалось снять защиту. Проверьте пароль.',
        FormatException(message: 'Could not protect sheet') => 'Не удалось защитить лист',
        FormatException(message: 'Invalid worksheet password') => 'Недопустимый пароль листа',
        FormatException(message: 'Selection overlaps another conditional format') =>
          'Выделение пересекает другое правило подсветки. Выберите его диапазон целиком.',
        FormatException(message: 'Too many rules') => 'На листе уже 256 правил подсветки.',
        FormatException(message: 'Invalid conditional text') => 'Введите текст без управляющих символов.',
        FormatException(message: 'Overlapping validation') => 'У диапазона уже есть другое правило проверки.',
        FormatException(message: 'Missing validation') => 'У диапазона нет правила проверки.',
        FormatException(message: 'Value outside list') => 'Выберите значение из списка.',
        FormatException(message: 'Number outside allowed range') => 'Введите число в разрешённых границах.',
        FormatException(message: 'Invalid text length') => 'Длина текста вне разрешённых границ.',
        FormatException(message: 'Integer outside allowed range') => 'Введите целое число в разрешённых границах.',
        FormatException(message: 'No editable matches') => 'Совпадений не найдено',
        FormatException(message: 'Too many matches; narrow the search') => 'Слишком много совпадений — уточните запрос',
        FormatException(message: 'No visible numbers changed') => 'В видимых ячейках нет чисел для изменения.',
        FormatException(message: 'Numeric result out of bounds') => 'Результат слишком велик. Изменения отменены.',
        FormatException(message: 'Join requires text or blank cells') => 'Выберите только текст и пустые ячейки.',
        FormatException(message: 'Join requires visible columns') => 'В диапазоне или справа есть скрытый столбец.',
        FormatException(message: 'Join destination blocked') => 'Столбец справа занят. Данные не изменены.',
        FormatException(message: 'No column for results') => 'На листе нет места для итогов.',
        FormatException(message: 'No gaps to fill') => 'Нет пустых ячеек с подходящим значением рядом.',
        FormatException(message: 'No separator found') => 'В видимом тексте нет такого разделителя.',
        FormatException(message: 'Split exceeds range') => 'Результат выходит за пределы листа или превышает 4096 ячеек.',
        FormatException(message: 'Split destination blocked') => 'Ячейки справа заняты или скрыты. Данные не изменены.',
        FormatException(message: 'No visible text changed') =>
          'В видимых ячейках нет текста для изменения.',
        FormatException(message: 'Cell text too long') =>
          'После обработки текст не помещается в ячейку.',
        FormatException(message: 'Invalid series seed') =>
          'Введите одно или два числа в начале диапазона.',
        FormatException(message: 'Series destination is occupied') =>
          'Освободите ячейки после начальных чисел.',
        FormatException(message: 'Series requires a visible line of plain cells') =>
          'Выберите одну видимую строку или столбец без формул и изображений.',
        FormatException(message: 'Totals destination is occupied') =>
          'Освободите ячейки для итогов. Данные не изменены.',
        FormatException(message: 'Totals require visible cells') =>
          'Для итогов нужны видимые строки и столбцы.',
        FormatException(message: 'Invalid totals destination') =>
          'На листе нет места для итогов.',
        FormatException(message: 'No duplicate rows found') => 'Повторов не найдено',
        FormatException(message: 'Duplicate removal requires visible values only') =>
          'Для удаления дубликатов выберите видимые ячейки без формул и изображений.',
        FormatException(message: 'Transposed paste requires unmerged cells') =>
          'Для транспонирования нужны ячейки без объединения.',
        _ => 'Ошибка: $e',
      });
    } finally {
      if (mounted) setState(() => busy = false);
      queueDraft();
      scheduleView();
    }
  }

  // The saved cell is a hint for clean files, but recovered input must
  // never be applied to a different sheet or address.
  Future<({Map<String, dynamic> parsed, GridWindow window, String? address})>
  _initialView(
    Uint8List data,
    Map<String, dynamic>? cursor,
    bool recovering,
  ) async {
    final sheet = cursor?['sheet'];
    final address = cursor?['selected'];
    final at = address is String ? gridAddress(address) : null;
    if (sheet is int && sheet >= 0 && at != null && address is String) {
      // Scrolling can leave the selection off screen. Older sessions
      // only recorded the selected cell, so center the first batch on it.
      final row = cursor?['viewRow'];
      final column = cursor?['viewColumn'];
      final window = GridWindow(
        sheet,
        (row is int ? row : at.row - 32).clamp(0, gridMaxRows - 64),
        (column is int ? column : at.column - 8).clamp(0, gridMaxColumns - 16),
      );
      try {
        final parsed = await bridge!.inspectGrid(data, window, address);
        final tabs = parsedSheets(parsed);
        if (sheet < tabs.length && tabs[sheet]['visible'] != false) {
          return (parsed: parsed, window: window, address: address);
        }
      } catch (_) {
        // An external edit may have removed the saved sheet.
        if (recovering || !mounted) rethrow;
      }
    }
    if (recovering) {
      throw const FormatException(
        'Не удалось восстановить выбранную ячейку. Черновик сохранён.',
      );
    }
    var window = const GridWindow(0, 0, 0);
    var parsed = await bridge!.inspectGrid(data, window, 'A1');
    final tabs = parsedSheets(parsed);
    var active = parsed['activeSheet'] as int? ?? 0;
    if (active < 0 ||
        active >= tabs.length ||
        tabs[active]['visible'] == false) {
      active = tabs.indexWhere((tab) => tab['visible'] != false);
      if (active < 0) throw const FormatException('Нет видимых листов');
    }
    if (active != window.sheet) {
      window = GridWindow(active, 0, 0);
      parsed = await bridge!.inspectGrid(data, window, 'A1');
    }
    return (parsed: parsed, window: window, address: null);
  }

  Future<void> setBook(
    Uint8List data, {
    String? name,
    bool edited = false,
    Map<String, dynamic>? resume,
    Map<String, dynamic>? recovery,
  }) async {
    data = immutableDocumentBytes(data);
    final cursor = recovery ?? resume;
    final (:parsed, :window, :address) = await _initialView(
      data,
      cursor,
      recovery != null,
    );
    if (!mounted) return;
    setState(() {
      book = data;
      visibleRegion = null;
      _clearFind();
      _findText.clear();
      rangeSelection = null;
      rangeInput.clear();
      sheetIndex = window.sheet;
      selected = address ?? 'A1';
      acceptView(parsed, window);
      input.text = recovery?['input'] as String? ?? currentInput;
      if (name != null) filename = name;
      modified = edited || recovery?['modified'] == true;
      history.clear();
    });
    restoringDraft = false;
    gridViewport.currentState?.reset();
    initialView = null;
    if (address != null) {
      final at = gridAddress(address)!;
      initialView = switch (cursor) {
        {'x': num x, 'y': num y, 'zoom': num zoom} => (
          zoom: zoom.toDouble(),
          x: x.toDouble(),
          y: y.toDouble(),
        ),
        _ => (
          zoom: 1.0,
          x: -layout.columns.offset(at.column),
          y: -layout.rows.offset(at.row),
        ),
      };
    }
  }

  Future<void> create() => run(() async {
    final strings = Localizations.of<AppStrings>(context, AppStrings);
    String translated(String value) => strings?.translate(value) ?? value;
    final bytes = await bridge!.create();
    await setBook(
      bytes,
      name: translated('Новая книга.xlsx'),
      edited: true,
    );
  });
  Future<void> fileInformation() => run(() async {
    if (restoringDraft || book == null) return;
    await flushInput();
    if (!mounted) return;
    final counts = await (bridge as DocumentStatistics).statistics(book!, sheet: sheetIndex);
    if (!mounted) return;
    await showFileInformation(
      context,
      name: filename,
      importedExtension: widget.draft?.live?.importedExtension,
      bytes: book!.length,
      details: sheetDetails(counts),
    );
  });

  Future<void> exportCopy([EditorExport target = EditorExport.pdf]) => run(() async {
    if (restoringDraft || book == null) return;
    await flushInput();
    if (!mounted) return;
    if (target == EditorExport.share) {
      await shareEditorCopy(
        files: widget.files,
        kind: EditorKind.excel,
        bytes: book!,
        name: filename,
        notify: tip,
      );
      return;
    }
    if (target == EditorExport.format) {
      await exportOfficeFormat(
        context,
        backend: bridge as FormatExportDocuments,
        kind: EditorKind.excel,
        bytes: book!,
        name: filename,
        sourceExtension: widget.draft?.live?.importedExtension ??
            widget.launch?.name?.split('.').last,
        csvSeparator: widget.draft?.live?.csvSeparator,
        files: widget.files,
        sheet: sheetIndex,
        notify: tip,
      );
      return;
    }
    await exportOfficePdf(
      context,
      backend: bridge as PdfExportDocuments,
      kind: NativeDocumentKind.grid,
      bytes: book!,
      name: filename,
      files: widget.files,
      sheet: sheetIndex,
      notify: tip,
    );
  });

  Future<void> save() => run(() async {
    if (restoringDraft) {
      tip('Черновик восстановлен не полностью. Он сохранён на главном экране.');
      return;
    }
    if (book == null) return;
    await flushInput();
    if (!mounted) return;
    final snapshot = book!;
    await saveEditorAs(
      files: widget.files,
      kind: EditorKind.excel,
      bytes: snapshot,
      name: filename,
      draft: widget.draft,
      remember: widget.onRemember,
      notify: tip,
      onSaved: (name) {
        if (!mounted || !identical(book, snapshot)) return;
        setState(() {
          filename = name;
          modified = false;
        });
      },
    );
  });
  List<Map<String, dynamic>> parsedSheets(Map<String, dynamic> parsed) {
    final list = parsed['sheets'];
    if (list is! List || list.isEmpty) {
      throw const FormatException('Листы не найдены');
    }
    return list.map((x) => Map<String, dynamic>.from(x as Map)).toList();
  }

  void acceptView(
    Map<String, dynamic> parsed,
    GridWindow window, {
    bool selection = true,
  }) {
    final nextLayout = viewCache.isBoundTo(book!, window.sheet)
        ? layout
        : GridLayout.fromJson(parsed['layout'] as Map?);
    sheets = parsedSheets(parsed);
    structureProtected = parsed['structureProtected'] == true;
    calculation = (parsed['calculation'] as Map? ?? const {}).cast<String,dynamic>();

    final selectedRecord = Map<String, dynamic>.from(
      parsed['selection'] as Map? ?? {},
    );
    viewCache.bind(book!, window.sheet);
    viewCache.put(
      window,
      (sheets[window.sheet]['cells'] as Map).cast<String, dynamic>(),
      selectedRecord,
      emptyStyle: (parsed['defaultCellStyle'] as Map?)?.cast<String, dynamic>(),
    );
    if (selection) {
      selectedCell = selectedRecord;
      selected = selectedCell['address'] as String? ?? selected;
    }
    layout = nextLayout;
    installedFilter = switch (parsed['filterRange']) {
      final String range => GridSelection.parse(range),
      _ => null,
    };
    final visible = visibleRegion;
    loadedWindow = visible != null && visible.sheet == window.sheet
        ? viewCache.coveringWindow(visible) ?? window
        : window;
    viewFailed = false;
  }

  void visibleWindow(GridWindow region) {
    final visible = region.rowIndices != null
        ? GridWindow.visible(
            sheetIndex,
            region.rowIndices!,
            region.columnIndices!,
          )
        : GridWindow(
            sheetIndex,
            region.row,
            region.column,
            rows: region.rows,
            columns: region.columns,
          );
    visibleRegion = visible;
    if(widget.draft?.live!=null) queueDraft();
    if (viewFailed) setState(() => viewFailed = false);
    scheduleView();
  }

  void scheduleView() {
    if (!mounted) return;
    final visible = visibleRegion;
    if (visible == null || visible.sheet != sheetIndex) return;
    final cached = viewCache.coveringWindow(visible);
    if (cached != null) {
      loadedWindow = cached;
      viewTimer?.cancel();
      return;
    }
    // Throttle/coalesce during a gesture; never postpone every read until the
    // user stops moving. Only one native request is allowed in flight.
    if (busy ||
        _loadingView.value ||
        viewFailed ||
        book == null ||
        viewTimer?.isActive == true) {
      return;
    }
    viewTimer = Timer(const Duration(milliseconds: 32), loadVisibleWindow);
  }

  Future<void> loadVisibleWindow() async {
    final bytes = book;
    final visible = visibleRegion;
    if (!mounted ||
        busy ||
        _loadingView.value ||
        viewFailed ||
        bytes == null ||
        visible == null ||
        visible.sheet != sheetIndex) {
      return;
    }
    final cached = viewCache.coveringWindow(visible);
    if (cached != null) {
      loadedWindow = cached;
      return;
    }
    final window = prefetchGridWindow(visible, layout);
    final address = selected;
    _loadingView.value = true;
    try {
      final parsed = await bridge!.inspectGrid(bytes, window, address,
          reuseLayout: viewCache.isBoundTo(bytes, window.sheet));
      if (mounted &&
          !busy &&
          identical(bytes, book) &&
          window.sheet == sheetIndex) {
        setState(
          () => acceptView(parsed, window, selection: address == selected),
        );
      }
    } catch (_) {
      if (mounted &&
          identical(bytes, book) &&
          window.sheet == sheetIndex &&
          (visibleRegion == null || window.covers(visibleRegion!)) &&
          viewCache.coveringWindow(visibleRegion ?? window) == null) {
        setState(() => viewFailed = true);
      }
    } finally {
      if (mounted) {
        _loadingView.value = false;
        scheduleView();
      }
    }
  }

  void install(
    Uint8List bytes,
    Map<String, dynamic> parsed,
    GridWindow window,
  ) {
    setState(() {
      book = bytes;
      _clearFind();
      if (sheetIndex != window.sheet) {
        visibleRegion = null;
        rangeSelection = null;
        rangeInput.clear();
      }
      sheetIndex = window.sheet;
      acceptView(parsed, window);
      input.text = currentInput;
      modified = true;
    });
  }

  Future<void> acceptEdit(
    Uint8List previous,
    DocumentSnapshot updated,
    GridWindow window, {
    bool resetView = false,
  }) async {
    parsedSheets(updated.preview);
    if (!mounted) return;
    if (resetView) {
      visibleRegion = null;
      rangeSelection = null;
      rangeInput.clear();
    }
    history.push(previous, position: sheetIndex,
        label: [sheets[sheetIndex]['name'], selected].join(' · '));
    install(updated.bytes, updated.preview, window);
    if (resetView) gridViewport.currentState?.reset();
    if(widget.draft?.live==null) await rememberCurrent();
  }

  Future<void> applyEdit(Map<String, dynamic> request) async {
    final previous = book!, window = loadedWindow;
    final updated = await bridge!.editAndInspectGrid(
      previous,
      request,
      window,
      selected,
    );
    await acceptEdit(previous, updated, window);
  }

  Future<void> flushInput() async {
    if (book == null || !inputDirty) return;
    await applyEdit({
      'sheet': sheetIndex,
      'address': selected,
      'value': input.text,
    });
  }

  Future<void> commit() => run(() async {
    await flushInput();
    inputFocus.unfocus();
  });
  static const aggregates = [
    ('Среднее', 'AVERAGE'),
    ('Количество чисел', 'COUNT'),
    ('Минимум', 'MIN'),
    ('Максимум', 'MAX'),
    ('Медиана', 'MEDIAN'),
    ('Произведение', 'PRODUCT'),
  ];

  Future<void> rangeTotals(String axis, String function) => run(() async {
    if (book == null) return;
    final range = selectedRange;
    final blocked = rangeBlockReason(range);
    if (blocked != null) {
      tip(blocked);
      return;
    }
    if (await applyUndoableEdit({
      'action': 'range_totals', 'axis': axis, 'function': function,
      'range': range.address, if (inputDirty) 'value': input.text,
    }, flushPending: false)) {
      inputFocus.unfocus();
      tip('Формулы итогов добавлены');
    }
  });

  Future<void> insertAggregate([String function = 'SUM']) => run(() async {
    if (book == null) return;
    if (input.text.isNotEmpty || currentInput.isNotEmpty) {
      tip('Выберите пустую ячейку под числами или справа от них');
      return;
    }
    await applyEdit({
      'action': 'autosum',
      if (function != 'SUM') 'function': function,
      'sheet': sheetIndex,
      'address': selected,
    });
    inputFocus.unfocus();
  });
  Future<void> goalSeek() => run(() async {
    if (book == null || undoableEditBlocked != null) return;
    final form = GlobalKey<FormState>();
    String change = '';
    double? target;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const UiText('Подбор параметра'),
        scrollable: true,
        content: Form(
          key: form,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [const UiText('Ячейка с формулой'), const SizedBox(width: 8), Text(selected)]),
            TextFormField(
              decoration: const InputDecoration(label: UiText('Целевое значение')),
              keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
              validator: (v) {
                target = double.tryParse((v ?? '').trim().replaceAll(',', '.'));
                return target?.isFinite == true ? null : tr(ctx, 'Введите число');
              },
            ),
            TextFormField(
              decoration: const InputDecoration(label: UiText('Изменяемая ячейка'), hintText: 'B2'),
              validator: (v) {
                change = (v ?? '').trim().toUpperCase();
                return change != selected && RegExp(r'^[A-Z]{1,3}[1-9][0-9]{0,6}$').hasMatch(change)
                    ? null : tr(ctx, 'Укажите другую ячейку');
              },
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const UiText('Отмена')),
          FilledButton(onPressed: () {
            if (form.currentState!.validate()) Navigator.pop(ctx, true);
          }, child: const UiText('Подобрать')),
        ],
      ),
    );
    if (!mounted || accepted != true) return;
    if (await applyUndoableEdit({'action': 'goal_seek', 'target': target, 'changing': change}, focus: change)) {
      tip('Решение найдено. Изменение можно отменить.');
    }
  });

  Future<void> recalculate() => run(() async {
    if (book == null) return;
    await flushInput();
    await applyEdit({
      'action': 'recalculate',
      'sheet': sheetIndex,
      'address': selected,
    });
    inputFocus.unfocus();
    tip('Формулы пересчитаны');
  });
  void selectKnownCell(Map<String, dynamic> record, {required bool keepRange}) {
    selectedCell = record;
    selected = record['address'] as String;
    if (!keepRange) {
      rangeSelection = null;
      rangeInput.clear();
    }
    input.text = currentInput;
  }

  Future<void> selectCell(
    String address, {
    bool reveal = false,
    bool keepRange = false,
  }) async {
    if (busy || bridge == null) return;
    if (address == selected && !reveal) {
      if (!keepRange) {
        setState(() {
          rangeSelection = null;
          rangeInput.clear();
        });
      }
      return;
    }
    final cached = inputDirty ? null : viewCache.selectionAt(address, layout);
    if (cached != null) {
      setState(() => selectKnownCell(cached, keepRange: keepRange));
      if (reveal) {
        final at = gridAddress(address)!;
        gridViewport.currentState?.goToCell(at.row, at.column);
        FocusManager.instance.primaryFocus?.unfocus();
      }
      queueDraft();
      return;
    }
    await run(() async {
      await flushInput();
      final position = gridAddress(address);
      if (position == null) {
        throw const FormatException('Введите адрес от A1 до XFD1048576');
      }
      final window = loadedWindow.contains(position.row, position.column)
          ? loadedWindow
          : GridWindow(
              sheetIndex,
              position.row,
              position.column,
              rows: 1,
              columns: 1,
            ).buffered;
      final parsed = await bridge!.inspectGrid(book!, window, address);
      if (!mounted) return;
      setState(() {
        selected = address;
        if (!keepRange) {
          rangeSelection = null;
          rangeInput.clear();
        }
        acceptView(parsed, window);
        input.text = currentInput;
      });
      if (reveal) {
        gridViewport.currentState?.goToCell(position.row, position.column);
      }
      if (reveal) FocusManager.instance.primaryFocus?.unfocus();
    });
  }

  Future<void> chooseSheet(int idx) => run(() async {
    if (idx == sheetIndex || idx < 0 || idx >= sheets.length || sheets[idx]['visible'] == false) return;
    await flushInput();
    final window = GridWindow(idx, 0, 0);
    final parsed = await bridge!.inspectGrid(book!, window, 'A1');
    if (!mounted) return;
    setState(() {
      visibleRegion = null;
      sheetIndex = idx;
      rangeSelection = null;
      rangeInput.clear();
      selected = 'A1';
      acceptView(parsed, window);
      input.text = currentInput;
    });
    gridViewport.currentState?.reset();
  });
  Future<void> formatCell(Map<String, dynamic> style) => run(() async {
    if (book == null) return;
    if (rangeSelection != null) {
      await flushInput();
      await applyEdit({
        'action': 'format_range',
        'sheet': sheetIndex,
        'address': selected,
        'range': rangeSelection!.address,
        'style': style,
      });
      return;
    }
    await applyEdit({
      'action': 'format',
      'sheet': sheetIndex,
      'address': selected,
      if (inputDirty) 'value': input.text,
      'style': style,
    });
  });
  Future<void> changeProtection(bool protect, String password) => run(() async {
    if (book == null || structureProtected) return;
    await flushInput();
    if (!mounted) return;
    final window = loadedWindow;
    final updated = await bridge!.editAndInspectGrid(book!, {
      'action': 'sheet_protection',
      'sheet': sheetIndex,
      'address': selected,
      'protect': protect,
      'password': password,
    }, window, selected);
    if (!mounted) return;
    final next = parsedSheets(updated.preview);
    if (next[sheetIndex]['sheetProtected'] != protect) {
      throw FormatException(protect ? 'Could not protect sheet' : 'Could not unlock sheet');
    }
    viewTimer?.cancel();
    install(updated.bytes, updated.preview, window);
    // A snapshot from before the change must never undo a new protection.
    history.clear();
    if (widget.draft?.live == null) await rememberCurrent();
    if (!mounted) return;
    toolPanel.currentState?.setExpanded(false);
    tip(protect ? 'Лист защищён' : 'Защита листа снята');
  });

  Future<void> restore(bool undo, [int steps = 1]) => run(() async {
    if (book == null) return;
    if (inputDirty) {
      if (undo) setState(() => input.text = currentInput);
      return;
    }
    final state = history.peek(undo, steps);
    if (state == null) return;
    final target = state.bytes, targetSheet = state.position ?? sheetIndex;
    final differentSheet = targetSheet != sheetIndex;
    final window = differentSheet
        ? GridWindow(targetSheet, 0, 0)
        : loadedWindow;
    final parsed = await bridge!.inspectGrid(
      target,
      window,
      differentSheet ? 'A1' : selected,
    );
    parsedSheets(parsed);
    if (!mounted) return;
    history.move(book!, undo: undo, steps: steps, position: sheetIndex);
    viewTimer?.cancel();
    install(target, parsed, window);
    if (differentSheet) gridViewport.currentState?.reset();
    await rememberCurrent();
  });

  GridSelection? rangeSelection;
  final rangeInput = TextEditingController();
  bool updateRange(GridSelection value, {bool message = true}) {
    final expanded = value.includingMerges(layout);
    if (expanded.cellCount > GridSelection.maxCells) {
      if (message) tip('Выберите не более 4096 ячеек за одну операцию');
      return false;
    }
    setState(() {
      rangeSelection = expanded;
      rangeInput.text = expanded.address;
    });
    return true;
  }

  Future<void> beginRange(String address) async {
    await selectCell(address);
    if (!mounted || busy || selected != address) return;
    inputFocus.unfocus();
    final p = gridAddress(selected)!;
    updateRange(GridSelection(p.row, p.column, p.row, p.column));
  }

  Future<void> focusRange() async {
    final value = rangeSelection;
    if (value == null || busy) return;
    await selectCell(
      '${gridColumnName(value.column)}${value.row + 1}',
      keepRange: true,
    );
  }

  Future<void> chooseRange() async {
    final parsed = GridSelection.parse(rangeInput.text);
    if (parsed == null) {
      tip('Введите диапазон, например A1:D10');
      return;
    }
    final value = parsed.includingMerges(layout);
    if (value.cellCount > GridSelection.maxCells) {
      tip('Выберите не более 4096 ячеек за одну операцию');
      return;
    }
    final address = '${gridColumnName(value.column)}${value.row + 1}';
    await selectCell(address);
    if (!mounted || busy || selected != address) return;
    updateRange(value);
    FocusManager.instance.primaryFocus?.unfocus();
    gridViewport.currentState?.goToCell(value.row, value.column);
  }

  Future<void> clearSelected() => run(() async {
    if (book == null) return;
    await flushInput();
    final p = gridAddress(selected)!;
    final range =
        rangeSelection ??
        GridSelection(p.row, p.column, p.row, p.column).includingMerges(layout);
    await applyEdit({
      'action': 'clear_range',
      'sheet': sheetIndex,
      'address': selected,
      'range': range.address,
    });
    inputFocus.unfocus();
  });

  String? rangeBlockReason(GridSelection range) =>
      undoableEditBlocked ??
      (layout.mergesIn(range).isNotEmpty ||
              layout.tables.any(
                (t) =>
                    t.row <= range.endRow &&
                    t.endRow >= range.row &&
                    t.column <= range.endColumn &&
                    t.endColumn >= range.column,
              )
          ? 'Выберите диапазон без объединённых ячеек и форматированных таблиц'
          : null);

  Future<void> applyRangeEdit(String command, {
    String? direction, String? mode, Map<String, dynamic>? replacement, double? operand,
  }) => run(() async {
    if (book == null) return;
    final range = selectedRange, blocked = rangeBlockReason(selectedRange);
    if (blocked != null) {
      tip(blocked);
      return;
    }
    if (!await applyUndoableEdit({
      'action': command,
      'mode': ?mode,
      'operand': ?operand,
      ...?replacement,
      'range': range.address,
      'direction': ?direction,
      if (inputDirty) 'value': input.text,
    }, flushPending: false)) {
      return;
    }
    inputFocus.unfocus();
    tip(switch (command) {
      'split_columns' => 'Текст разделён по столбцам',
      'join_columns' => 'Текст собран в соседнем столбце',
      'range_math' => 'Числа в диапазоне изменены',
      'replace_text' || 'transform_text' => 'Текст в ячейках обновлён',
      _ => 'Диапазон заполнен',
    });
  });

  ({int first, int count, String label}) lineSpan(bool rows) {
    final cell = gridAddress(selected)!;
    final range = rangeSelection;
    final first = rows ? range?.row ?? cell.row : range?.column ?? cell.column;
    final last = rows
        ? range?.endRow ?? cell.row
        : range?.endColumn ?? cell.column;
    String name(int index) => rows ? '${index + 1}' : gridColumnName(index);
    return (
      first: first,
      count: last - first + 1,
      label: first == last ? name(first) : '${name(first)}–${name(last)}',
    );
  }

  String? get undoableEditBlocked {
    if (sheets.isNotEmpty && sheets[sheetIndex]['protected'] == true) {
      return 'Лист защищён';
    }
    if (book != null && book!.length > history.byteBudget) {
      return 'Для отмены изменений размер книги должен быть не больше 24 МиБ';
    }
    return null;
  }

  Future<bool> applyUndoableEdit(
    Map<String, dynamic> request, {
    String? focus,
    bool flushPending = true,
  }) async {
    if (flushPending) await flushInput();
    if (!mounted) return false;
    // GridCraft inserts a pivot sheet immediately before its source.
    final pivot = request['action'] == 'pivot';
    final previous = book!, window = pivot ? GridWindow(sheetIndex, 0, 0) : loadedWindow;
    if (previous.length > history.byteBudget) {
      tip('Для отмены изменений размер книги должен быть не больше 24 МиБ');
      return false;
    }
    final updated = await bridge!.editAndInspectGrid(
      previous,
      {'sheet': sheetIndex, 'address': selected, ...request},
      window,
      pivot ? 'A3' : focus ?? selected,
    );
    if (updated.bytes.length > history.byteBudget) {
      tip('Результат превышает 24 МиБ и не помещается в историю отмены');
      return false;
    }
    await acceptEdit(previous, updated, window, resetView:pivot);
    return mounted;
  }

  void applyReview(Map<String, dynamic> request) => run(() async {
    if (book == null || undoableEditBlocked != null) return;
    if (await applyUndoableEdit(request)) {
      tip('Изменения применены');
    }
  });

  Future<void> editLines(bool rows, String operation) => run(() async {
    if (book == null) return;
    final blocked = undoableEditBlocked;
    final span = lineSpan(rows);
    if (blocked != null || span.count > 256) {
      tip(blocked ?? 'Выберите не больше 256 строк или столбцов');
      return;
    }
    if (!await applyUndoableEdit({
      'action': 'line_structure',
      'axis': rows ? 'rows' : 'columns',
      'operation': operation,
      'start': span.first,
      'count': span.count,
    })) {
      return;
    }
    setState(() {
      rangeSelection = null;
      rangeInput.clear();
    });
    inputFocus.unfocus();
    tip(switch (operation) {
      'insert' => rows ? 'Строки вставлены' : 'Столбцы вставлены',
      'delete' => rows ? 'Строки удалены' : 'Столбцы удалены',
      _ => rows ? 'Высота строк подобрана' : 'Ширина столбцов подобрана',
    });
  });

  EditorTool lineTool() {
    final reason = undoableEditBlocked;
    return EditorTool(
      'Строки и столбцы',
      Icons.table_rows_outlined,
      children: [
        EditorTool(
          'Строки и столбцы',
          Icons.info_outline,
          inline: true,
          builder: (_) => reason == null
              ? const SizedBox.shrink()
              : Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: UiText(reason),
                ),
        ),
        ...lineAxisTools(true),
        ...lineAxisTools(false),
      ],
    );
  }

  List<EditorTool> lineAxisTools(bool rows) {
    final span = lineSpan(rows);
    final enabled =
        book != null && undoableEditBlocked == null && span.count <= 256;
    final label = rows ? 'Строки ${span.label}' : 'Столбцы ${span.label}';
    return [
      EditorTool(
        label,
        Icons.table_rows_outlined,
        inline: true,
        builder: (_) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              UiText(
                label,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              if (span.count > 256)
                const UiText('Выберите не больше 256 строк или столбцов'),
            ],
          ),
        ),
      ),
      EditorTool(
        rows ? 'Вставить строки выше' : 'Вставить столбцы слева',
        Icons.add_box_outlined,
        onPressed: enabled && !busy ? () => editLines(rows, 'insert') : null,
      ),
      EditorTool(
        rows ? 'Автоподбор высоты строк' : 'Автоподбор ширины столбцов',
        rows ? Icons.height : Icons.swap_horiz,
        onPressed: enabled && !busy ? () => editLines(rows, 'autofit') : null,
      ),
      EditorTool(
        rows ? 'Удалить строки' : 'Удалить столбцы',
        Icons.delete_outline,
        builder: enabled
            ? (context) {
                final colors = Theme.of(context).colorScheme;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    UiText(
                      rows
                          ? 'Будут удалены строки ${span.label} целиком.'
                          : 'Будут удалены столбцы ${span.label} целиком.',
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: colors.error,
                        foregroundColor: colors.onError,
                      ),
                      onPressed: busy
                          ? null
                          : () {
                              toolPanel.currentState?.back();
                              editLines(rows, 'delete');
                            },
                      icon: const Icon(Icons.delete_outline),
                      label: const UiText('Удалить'),
                    ),
                  ],
                );
              }
            : null,
      ),
    ];
  }

  Future<void> removeDuplicates(GridSelection range, bool header) => run(() async {
    if (book == null || rangeBlockReason(range) != null) return;
    if (await applyUndoableEdit({
      'action': 'remove_duplicates',
      'range': range.address,
      'header': header,
      if (inputDirty) 'value': input.text,
    }, flushPending: false)) {
      inputFocus.unfocus();
      tip('Повторяющиеся строки удалены');
    }
  });

  Future<void> sortRange(
    GridSelection range,
    String column,
    String order,
    bool header,
  ) => run(() async {
    if (book == null) return;
    final blocked = undoableEditBlocked;
    if (blocked != null) {
      tip(blocked);
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    if (await applyUndoableEdit({
      'action': 'sort_range',
      'range': range.address,
      'column': column,
      'order': order,
      'header': header,
    })) {
      tip('Диапазон отсортирован');
    }
  });

  EditorTool sortTool() => EditorTool(
    'Сортировать',
    Icons.sort,
    builder: (_) {
      final range = rangeSelection;
      final reason = undoableEditBlocked;
      if (reason != null) return UiText(reason);
      if (range == null || range.endRow == range.row) {
        return const UiText(
          'Выделите диапазон минимум из двух строк. Удерживайте ячейку и потяните за маркер.',
        );
      }
      if (range.endColumn - range.column >= 128) {
        return const UiText('Выберите не больше 128 столбцов для сортировки');
      }
      return _GridSortOptions(
        key: ValueKey((sheetIndex, range.address)),
        range: range,
        onSort: busy
            ? null
            : (column, order, header) {
                sortRange(range, column, order, header);
              },
      );
    },
  );

  Future<void> changeFilter(
    GridSelection range,
    int column,
    Set<String?>? values,
  ) => run(() async {
    final blocked = undoableEditBlocked;
    if (book == null || inputDirty) return;
    if (blocked != null) {
      tip(blocked);
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    try {
      final updated = await applyUndoableEdit({
        'action': 'filter_range',
        'range': range.address,
        'column': gridColumnName(column),
        if (values == null) 'remove': true else 'values': values.toList(),
      }, focus: '${gridColumnName(column)}${range.row + 1}');
      if (!updated) return;
      gridViewport.currentState?.goToCell(range.row, column);
      tip(values == null ? 'Автофильтр снят' : 'Фильтр применён');
    } on FormatException catch (error) {
      tip(gridFilterError(error));
    }
  });

  EditorTool filterTool() => EditorTool(
    'Фильтр',
    Icons.filter_alt_outlined,
    builder: (_) {
      final range = installedFilter ?? rangeSelection;
      final bytes = book;
      final backend = bridge;
      final reason = undoableEditBlocked;
      if (reason != null) return UiText(reason);
      if (bytes == null || backend is! GridFilterDocuments) {
        return const UiText('Фильтр недоступен');
      }
      if (range == null || range.endRow == range.row) {
        return const UiText(
          'Выделите строку заголовка и строки данных. Удерживайте ячейку и потяните за маркер.',
        );
      }
      if (range.endRow - range.row > 4096 ||
          range.endColumn - range.column >= 128) {
        return const UiText(
          'Выделите заголовок и до 4096 строк данных и 128 столбцов',
        );
      }
      if (inputDirty) {
        return FilledButton(
          onPressed: busy ? null : commit,
          child: const UiText('Подтвердить ввод'),
        );
      }
      final columns = [
        for (var col = range.column; col <= range.endColumn; col++)
          if (layout.columns.extent(col) > 0) col,
      ];
      if (columns.isEmpty) {
        return const UiText('Выберите видимый столбец для фильтра');
      }
      final currentColumn = gridAddress(selected)?.column;
      final initial = columns.contains(currentColumn)
          ? currentColumn!
          : columns.first;
      final sheet = sheetIndex;
      return GridFilterPanel(
        key: ValueKey((sheet, range.address)),
        source: bytes,
        range: range.address,
        columns: columns,
        initialColumn: initial,
        load: (column) => (backend as GridFilterDocuments).gridFilterValues(
          bytes,
          sheet,
          range.address,
          gridColumnName(column),
        ),
        onApply: busy
            ? null
            : (column, values) => changeFilter(range, column, values),
        onRemove: busy || installedFilter == null
            ? null
            : () => changeFilter(range, initial, null),
      );
    },
  );

  GridSelection get selectedRange {
    final cell = gridAddress(selected)!;
    return rangeSelection ??
        GridSelection(
          cell.row,
          cell.column,
          cell.row,
          cell.column,
        ).includingMerges(layout);
  }

  Future<void> copyClipboard() => run(() async {
    if (book == null) return;
    if (book!.length > GridClip.maxSource) {
      tip('Для копирования с оформлением файл должен быть не больше 24 МиБ');
      return;
    }
    await flushInput();
    final area = selectedRange;
    final info = await bridge!.copyGrid(book!, {
      'sheet': sheetIndex,
      'range': area.address,
    });
    if (!mounted) return;
    final entry = GridClip(book!, sheetIndex, info);
    await clipboard.write(entry);
    if (!mounted) return;
    setState(() {});
    inputFocus.unfocus();
    tip('Диапазон скопирован');
  });
  Future<void> pasteClipboard(
    String mode, {
    bool transpose = false,
  }) => run(() async {
    if (book == null) return;
    final data = await clipboard.read();
    if (data == null) {
      if (mounted) setState(() {});
      tip('В буфере обмена нет текста');
      return;
    }
    final rich = data.rich;
    if (rich == null && (mode != 'all' || transpose)) {
      if (mounted) setState(() {});
      tip('Сначала скопируйте диапазон в приложении');
      return;
    }
    await flushInput();
    final at = gridAddress(selected)!;
    if (rich == null) {
      await applyEdit({
        'action': 'paste_text',
        'sheet': sheetIndex,
        'address': selected,
        'text': data.text,
      });
    } else {
      final rows = transpose ? rich.columns : rich.rows;
      final columns = transpose ? rich.rows : rich.columns;
      if (at.row + rows > gridMaxRows ||
          at.column + columns > gridMaxColumns) {
        tip('Вставляемый диапазон выходит за границы листа');
        return;
      }
      final previous = book!, window = loadedWindow;
      final updated = await bridge!.pasteGrid(
        previous,
        rich.source,
        {
          'sheet': sheetIndex,
          'address': selected,
          'sourceSheet': rich.sheet,
          'sourceRange': rich.range.address,
          'mode': mode,
          if (transpose) 'transpose': true,
        },
        window,
        selected,
      );
      await acceptEdit(previous, updated, window);
      if (mounted) {
        updateRange(
          GridSelection(
            at.row,
            at.column,
            at.row + rows - 1,
            at.column + columns - 1,
          ),
        );
      }
    }
    inputFocus.unfocus();
    tip('Данные вставлены');
  });

  final newSheetName = TextEditingController();
  final renameSheetName = TextEditingController();
  List<int> get visibleSheets => [
    for (var i = 0; i < sheets.length; i++)
      if (sheets[i]['visible'] != false) i,
  ];
  bool get canEditSheets => !busy && !structureProtected &&
      book != null && book!.length <= history.byteBudget;

  Future<void> editSheet(
    String operation, {
    String? name,
    int? target,
    String? freeze,
    bool? gridlines,
    String? color,
  }) async {
    if (book == null) return;
    if (structureProtected) { tip('Структура книги защищена'); return; }
    final previous = book!;
    if (previous.length > history.byteBudget) {
      tip('Для отмены изменений размер книги должен быть не больше 24 МиБ');
      return;
    }
    final visible = visibleSheets;
    if ((operation == 'delete' || operation == 'hide') && visible.length <= 1) {
      tip('В книге должен остаться хотя бы один видимый лист');
      return;
    }
    final preserveView = const {'rename', 'move', 'copy', 'gridlines', 'tab_color', 'freeze'}
        .contains(operation);
    final next = switch (operation) {
      'add' => sheets.length,
      'copy' => sheetIndex + 1,
      'move' || 'unhide' => target!,
      'hide' => visible.firstWhere((i) => i != sheetIndex),
      'delete' => visible.any((i) => i > sheetIndex)
          ? visible.firstWhere((i) => i > sheetIndex) - 1
          : visible.lastWhere((i) => i < sheetIndex),
      _ => sheetIndex,
    };
    final oldWindow = loadedWindow;
    final window = !preserveView ? GridWindow(next, 0, 0)
        : oldWindow.rowIndices != null
        ? GridWindow.visible(next, oldWindow.rowIndices!, oldWindow.columnIndices!)
        : GridWindow(next, oldWindow.row, oldWindow.column,
            rows: oldWindow.rows, columns: oldWindow.columns);
    final update = await bridge!.editAndInspectGrid(previous, {
      'action': 'sheet_structure', 'operation': operation,
      'sheet': sheetIndex, 'address': selected,
      if (inputDirty) 'value': input.text,
      'name': ?name,
      'mode': ?freeze,
      'on': ?gridlines,
      'color': ?color,
      if (operation == 'move') 'to': target,
      if (operation == 'unhide') 'target': target,
    }, window, preserveView ? selected : 'A1');
    if (update.bytes.length > history.byteBudget) {
      tip('Результат превышает 24 МиБ и не помещается в историю отмены');
      return;
    }
    viewTimer?.cancel();
    await acceptEdit(previous, update, window, resetView: !preserveView);
    if (!mounted) return;
    FocusManager.instance.primaryFocus?.unfocus();
    if (operation == 'unhide') toolPanel.currentState?.back();
    if (operation == 'add') newSheetName.clear();
    tip(switch (operation) {
      'add' => 'Лист создан', 'rename' => 'Лист переименован',
      'move' => 'Лист перемещён', 'delete' => 'Лист удалён',
      'hide' => 'Лист скрыт', 'copy' => 'Копия листа создана',
      'gridlines' => gridlines == true
          ? 'Линии сетки показаны'
          : 'Линии сетки скрыты',
      'tab_color' => 'Цвет вкладки изменён',
      _ => 'Лист показан',
    });
  }

  Future<void> addSheet() => run(() async {
    final name = newSheetName.text.trim();
    await editSheet('add', name: name.isEmpty ? null : name);
  });

  Future<void> renameSheet() => run(() async {
    if (book == null) return;
    final previous = book!, draft = input.text;
    final form = GlobalKey<FormState>();
    renameSheetName.text = sheets[sheetIndex]['name'].toString();
    renameSheetName.selection = TextSelection(baseOffset: 0,
        extentOffset: renameSheetName.text.length);
    final name = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
      title: const UiText('Переименовать лист'),
      content: Form(key: form, child: TextFormField(
        key: const Key('grid-rename-sheet'), controller: renameSheetName,
        autofocus: true, maxLength: 31,
        decoration: InputDecoration(labelText: tr(ctx, 'Имя листа')),
        validator: (value) => value == null || value.trim().isEmpty
            ? tr(ctx, 'Введите имя листа') : null,
        onFieldSubmitted: (_) {
          if (form.currentState!.validate()) Navigator.pop(ctx, renameSheetName.text.trim());
        },
      )),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const UiText('Отмена')),
        FilledButton(onPressed: () {
          if (form.currentState!.validate()) Navigator.pop(ctx, renameSheetName.text.trim());
        }, child: const UiText('Переименовать')),
      ],
    ));
    if (name == null || !mounted || !identical(previous, book) || draft != input.text) return;
    if (name == sheets[sheetIndex]['name'] && !inputDirty) return;
    await editSheet('rename', name: name);
  });

  Future<void> deleteSheet() => run(() async {
    if (book == null) return;
    final previous = book!, draft = input.text;
    final confirmed = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const UiText('Удалить лист?'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start,
        children: [Text(sheets[sheetIndex]['name'].toString()), const SizedBox(height: 12),
          const UiText('Данные листа будут удалены, ссылки на него станут #REF!. Действие можно отменить.')]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const UiText('Отмена')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const UiText('Удалить')),
      ],
    )) ?? false;
    if (!confirmed || !mounted || !identical(previous, book) || draft != input.text) return;
    await editSheet('delete');
  });
  String? mergeBlockReason(GridSelection range) =>
      undoableEditBlocked ??
      (layout.tables.any(
            (t) =>
                t.row <= range.endRow &&
                t.endRow >= range.row &&
                t.column <= range.endColumn &&
                t.endColumn >= range.column,
          )
          ? 'Объединение и разъединение недоступны внутри форматированной таблицы'
          : null);

  Future<void> mergeCells(String mode) => run(() async {
    if (book == null) return;
    final range = selectedRange, blocked = mergeBlockReason(selectedRange);
    if (blocked != null || range.cellCount > GridSelection.maxCells) {
      tip(blocked ?? 'Выберите не более 4096 ячеек за одну операцию');
      return;
    }
    final anchor = '${gridColumnName(range.column)}${range.row + 1}';
    final bytes = book!, draft = input.text, pending = inputDirty;
    var confirmed = false;
    if (mode != 'unmerge') {
      final window = GridWindow(
        sheetIndex,
        range.row,
        range.column,
        rows: range.endRow - range.row + 1,
        columns: range.endColumn - range.column + 1,
      );
      Map records = cells;
      if (viewCache.coveringWindow(window) == null) {
        records = {};
        // A 4096-cell selection can be wider than one native window (2048
        // columns). Inspect it in at most two bounded reads, including hidden cells.
        for (var col = range.column; col <= range.endColumn; col += 2048) {
          final part = GridWindow(
            sheetIndex,
            range.row,
            col,
            rows: window.rows,
            columns: (range.endColumn - col + 1).clamp(1, 2048),
          );
          final parsed = await bridge!.inspectGrid(bytes, part, selected);
          records.addAll(parsedSheets(parsed)[sheetIndex]['cells'] as Map);
        }
      }
      var removed = 0;
      for (final entry in records.entries) {
        final at = gridAddress(entry.key as String), record = entry.value;
        if (at == null ||
            !window.contains(at.row, at.column) ||
            entry.key == anchor ||
            pending && entry.key == selected ||
            record is! Map) {
          continue;
        }
        final occupied =
            record['hasContent'] as bool? ??
            (record['formula'] == true ||
                (record['input']?.toString() ?? '').isNotEmpty ||
                (record['display']?.toString() ?? '').isNotEmpty);
        if (occupied) removed++;
      }
      final at = gridAddress(selected)!;
      if (pending &&
          selected != anchor &&
          window.contains(at.row, at.column) &&
          draft.isNotEmpty) {
        removed++;
      }
      if (!mounted || !identical(bytes, book) || input.text != draft) return;
      if (removed > 0) {
        confirmed =
            await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: const UiText('Объединить ячейки?'),
                content: UiText(
                  'Останется содержимое ячейки $anchor. Будет очищено ячеек: $removed.',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const UiText('Отмена'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const UiText('Объединить'),
                  ),
                ],
              ),
            ) ??
            false;
        if (!confirmed) return;
      }
    }
    if (!mounted || !identical(bytes, book) || input.text != draft) return;
    if (await applyUndoableEdit(
      {
        'action': 'merge_range',
        'mode': mode,
        'range': range.address,
        'allowContentLoss': confirmed,
        if (pending) 'value': draft,
      },
      focus: anchor,
      flushPending: false,
    )) {
      setState(() {
        rangeSelection = range;
        rangeInput.text = range.address;
      });
      inputFocus.unfocus();
    }
  });

  Widget mergePanel() {
    final range = selectedRange;
    final reason =
        mergeBlockReason(range) ??
        (range.cellCount > GridSelection.maxCells
            ? 'Выберите не более 4096 ячеек за одну операцию'
            : null);
    final hasMerge = layout.merges.any(
      (m) =>
          m.row <= range.endRow &&
          m.endRow >= range.row &&
          m.column <= range.endColumn &&
          m.endColumn >= range.column,
    );
    final exact = layout.merges.any(
      (m) =>
          (m.row, m.column, m.endRow, m.endColumn) ==
          (range.row, range.column, range.endRow, range.endColumn),
    );
    final enabled =
        !busy && reason == null && range.cellCount <= GridSelection.maxCells;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (reason != null) UiText(reason),
        if (reason == null && range.cellCount == 1)
          const UiText('Выделите минимум две ячейки для объединения.'),
        TextField(
          key: const Key('grid-merge-range'),
          controller: rangeInput,
          readOnly: busy,
          textCapitalization: TextCapitalization.characters,
          decoration: InputDecoration(
            labelText: tr(context, 'Диапазон'),
            hintText: range.address,
          ),
          onSubmitted: (_) {
            if (!busy) chooseRange();
          },
        ),
        const SizedBox(height: 8),
        OutlinedButton(
          onPressed: busy ? null : chooseRange,
          child: const UiText('Выделить ячейки'),
        ),
        const SizedBox(height: 8),
        const UiText('Объединение сохраняет содержимое верхней левой ячейки.'),
        const SizedBox(height: 8),
        for (final choice in [
          ('Объединить', 'merge', range.cellCount > 1 && !exact),
          ('Объединить и выровнять по центру', 'center', range.cellCount > 1),
          ('Разъединить', 'unmerge', hasMerge),
        ])
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: FilledButton.tonal(
              onPressed: enabled && choice.$3
                  ? () => mergeCells(choice.$2)
                  : null,
              child: UiText(choice.$1),
            ),
          ),
      ],
    );
  }

  final inputFocus = FocusNode();
  Widget header(String text) => Container(
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      border: Border(
        right: BorderSide(color: DocumentColors.of(context).rule),
        bottom: BorderSide(color: DocumentColors.of(context).rule),
      ),
    ),
    child: Text(
      text,
      maxLines: 1,
      textScaler: TextScaler.noScaling,
      overflow: TextOverflow.clip,
      style: TextStyle(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        fontSize: 11,
        height: 1,
        fontWeight: FontWeight.w500,
      ),
    ),
  );
  Widget cell(String address) {
    final colors = DocumentColors.of(context);
    final item = address == selected ? selectedCell : cells[address];
    final position = gridAddress(address)!;
    final known =
        item is Map || viewCache.contains(position.row, position.column);
    final value = !known
        ? '…'
        : item is Map
        ? item['display']?.toString() ?? ''
        : '';
    final style = item is Map ? item['style'] as Map? ?? const {} : const {};
    final numeric = item is Map && item['numeric'] == true;
    final conditional = item is Map ? item['conditionalFill'] : null;
    final fill = DocumentColors.explicitRgb(conditional ?? style['fill']) ?? colors.paper;
    final spark = value.isEmpty ? GridPlot.spark(layout.sparks[address],colors.ink) : null;
    final text = Text(
      value,
      softWrap: style['wrap'] == true,
      textAlign: switch (style['align']) {
        'center' => TextAlign.center,
        'right' => TextAlign.right,
        _ => numeric ? TextAlign.right : TextAlign.left,
      },
      textScaler: TextScaler.noScaling,
      style: TextStyle(
        height: 1.1,
        color: colors.gridInk(DocumentColors.explicitRgb(style['color']), fill),
        fontSize: ((style['fontSize'] as num?)?.toDouble() ?? 12) * 4 / 3,
        fontFamily: style['fontName'] as String?,
        fontWeight: style['bold'] == true ? FontWeight.bold : FontWeight.normal,
        fontStyle: style['italic'] == true
            ? FontStyle.italic
            : FontStyle.normal,
        decoration: TextDecoration.combine([
          if (style['underline'] == true) TextDecoration.underline,
          if (style['strike'] == true) TextDecoration.lineThrough,
        ]),
      ),
      maxLines: style['wrap'] == true ? null : 1,
      overflow: TextOverflow.clip,
    );
    return InkWell(
      key: ValueKey('grid-cell-$address'),
      onTap: busy ? null : () => selectCell(address),
      onLongPress: busy ? null : () => beginRange(address),
      child: Container(
        alignment: Alignment(
          switch (style['align']) {
            'left' => -1.0,
            'center' => 0.0,
            'right' => 1.0,
            _ => numeric ? 1.0 : -1.0,
          },
          switch (style['verticalAlign']) {
            'top' => -1.0,
            'bottom' => 1.0,
            _ => 0.0,
          },
        ),
        padding: EdgeInsets.only(
          left: 3 + ((style['indent'] as num?)?.toDouble() ?? 0) * 8,
          right: 3,
        ),
        decoration: BoxDecoration(
          color: address == selected
              ? Color.alphaBlend(const Color(0x16188458), fill)
              : fill,
          border: address == selected
              ? Border.all(color: const Color(0xff188458), width: 2)
              : Border(
                  left: cellBorder(style, 'left', colors),
                  right: cellBorder(style, 'right', colors),
                  top: cellBorder(style, 'top', colors),
                  bottom: cellBorder(style, 'bottom', colors),
                ),
        ),
        child: ClipRect(
          child: spark != null ? SizedBox.expand(child: CustomPaint(painter:spark))
              : style['shrink'] == true && style['wrap'] != true
              ? FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment(switch (style['align']) {
                    'center' => 0.0,
                    'right' => 1.0,
                    _ => numeric ? 1.0 : -1.0,
                  }, 0),
                  child: text,
                )
              : text,
        ),
      ),
    );
  }

  BorderSide cellBorder(Map style, String side, DocumentColors colors) {
    final border = (style['borders'] as Map?)?[side] as Map?;
    final width = (border?['width'] as num?)?.toDouble() ?? 0;
    return BorderSide(
      color: width > 0
          ? DocumentColors.explicitRgb(border?['color']) ??
                (colors.dark ? colors.ink : Colors.black)
          : layout.showGridlines
          ? colors.rule
          : Colors.transparent,
      width: width > 0 ? width.clamp(.3, 6).toDouble() : .7,
    );
  }

  SheetView? initialView;
  final gridViewport = GlobalKey<SheetViewportState>();
  Map<String, dynamic> compactCells(
    Rect rect,
    GridAxis rows,
    GridAxis columns,
  ) {
    final r = rows.visible(rect.top, rect.bottom, buffer: 0);
    final c = columns.visible(rect.left, rect.right, buffer: 0);
    return r.isEmpty || c.isEmpty
        ? const {}
        : viewCache.cellsFor(GridWindow.visible(sheetIndex, r, c));
  }

  Widget grid() => Stack(
    children: [
      SheetViewport.cells(
        key: gridViewport,
        initialView: initialView,
        rowCount: gridMaxRows,
        columnCount: gridMaxColumns,
        rowHeaderExtent: 46,
        columnHeaderExtent: 28,
        layout: layout,
        selection: rangeSelection,
        onSelectionChanged: busy
            ? null
            : (value) => updateRange(value, message: false),
        onSelectionEnd: busy ? null : focusRange,
        freezeHeadings: headingsPinned,
        compactCellsBuilder: (_, rect, rows, columns) => RepaintBoundary(
          child: CustomPaint(
            key: const Key('grid-cells-canvas'),
            painter: GridCellsPainter(
              layout,
              compactCells(rect, rows, columns),
              selected,
              viewport: rect,
              scale: gridViewport.currentState?.zoom ?? 1,
              colors: DocumentColors.of(context),
              rows: rows,
              columns: columns,
            ),
          ),
        ),
        onCellTap: (row, col) => selectCell('${gridColumnName(col)}${row + 1}'),
        onCellLongPress: (row, col) =>
            beginRange('${gridColumnName(col)}${row + 1}'),
        onResize: busy ? null : resizeLine,
        corner: header(''),
        columnHeaderBuilder: (context, col) => header(gridColumnName(col)),
        rowHeaderBuilder: (context, row) => header('${row + 1}'),
        cellBuilder: (context, row, col) =>
            cell('${gridColumnName(col)}${row + 1}'),
        onWindowChanged: visibleWindow,
      ),
      if (viewFailed)
        Positioned(
          top: 28,
          left: 4,
          right: 4,
          child: Material(
            color: Theme.of(context).colorScheme.errorContainer,
            child: TextButton.icon(
              onPressed: () {
                setState(() => viewFailed = false);
                scheduleView();
              },
              icon: const Icon(Icons.refresh),
              label: const UiText('Повторить загрузку области'),
            ),
          ),
        ),
    ],
  );

  Future<void> resizeLine(bool row, int index, double size) => run(() async {
    if (book == null) return;
    await flushInput();
    await applyEdit({
      'action': row ? 'rowHeight' : 'columnWidth',
      'sheet': sheetIndex,
      'address': selected,
      'index': index,
      'size': size,
    });
  });

  void goToAddress() {
    final position = gridAddress(addressInput.text);
    if (position == null) {
      tip('Введите адрес от A1 до XFD1048576');
      return;
    }
    unawaited(
      selectCell(
        '${gridColumnName(position.column)}${position.row + 1}',
        reveal: true,
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    restoringDraft = widget.launch?.recovery != null;
    widget.draft?.addListener(draftStatusChanged);
    input.addListener(() {
      if (mounted) setState(() {});
      queueDraft();
    });
    inputFocus.addListener(() {
      if (mounted) setState(() {});
      queueDraft();
    });
    startEditor(
      widget.launch,
      create: create,
      open: (request) => run(() async {
        final copy = await prepareOfficeCopy(
          EditorKind.excel,
          await request.readDocument(),
          request.name ?? filename,
        );
        if (!mounted) return;
        await setBook(
          copy.bytes,
          name: copy.name,
          resume: widget.draft?.live?.position,
          recovery: request.recovery,
        );
        if (!mounted) return;
        if (copy.sourceExtension case final String ext) {
          widget.draft?.live?.rememberImport(ext, separator: copy.csvSeparator);
          tip(importNotice);
        }
        if (request.recovery == null) await rememberCurrent();
      }),
    );
  }

  Future<void> rememberCurrent() =>
      rememberEditorFile(widget.onRemember, book, filename, tip);

  Widget editorPanel() {
    EditorTool action(
      String label,
      IconData icon,
      Map<String, dynamic> patch,
    ) => EditorTool(
      label,
      icon,
      onPressed: busy ? null : () => formatCell(patch),
    );
    EditorTool colors(String title, String property, IconData icon) =>
        EditorTool(
          title,
          icon,
          children: [
            action(
              property == 'fill' ? 'Без заливки' : 'Автоматический',
              icon,
              {property: null},
            ),
            for (final (label, color) in officeColors)
              EditorTool(
                label, Icons.circle,
                iconColor: DocumentColors.explicitRgb(color),
                onPressed: busy ? null : () => formatCell({property: color}),
              ),
          ],
        );
    EditorTool columnsTool(bool join) => EditorTool(
      join ? 'Собрать текст по строкам' : 'Текст по столбцам',
      join ? Icons.join_full : Icons.view_column_outlined,
      builder: (_) {
        final range = selectedRange, blocked = rangeBlockReason(range);
        if (blocked != null) return UiText(blocked);
        if (join == (range.column == range.endColumn)) {
          return UiText(join ? 'Выберите хотя бы два столбца.' : 'Выберите ячейки одного столбца.');
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(range.address),
            UiText(join
                ? 'Текст каждой строки попадёт в пустой столбец справа. Исходные ячейки сохранятся. Пустые ячейки пропускаются.'
                : 'Выберите разделитель. Первая часть останется в ячейке, остальные займут пустые ячейки справа.'),
            for (final (label, mode) in [
              if (join) ('Без разделителя', 'none'),
              ('Пробел', 'space'),
              ('Точка с запятой', 'semicolon'), ('Запятая', 'comma'),
              ('Перенос строки', 'line'),
              if (!join) ...[('Табуляция', 'tab'), ('Вертикальная черта |', 'pipe')],
            ])
              FilledButton.tonal(
                onPressed: busy || book == null ? null :
                    () => applyRangeEdit(join ? 'join_columns' : 'split_columns', mode: mode),
                child: UiText(label),
              ),
          ],
        );
      },
    );
    final canEditAppearance = canEditSheets && undoableEditBlocked == null;
    final zoomTool = EditorTool(
      'Масштаб',
      Icons.zoom_in,
      children: [
        for (final percent in [
          10,
          15,
          25,
          33,
          50,
          75,
          100,
          125,
          150,
          200,
          300,
          400,
          500,
        ])
          EditorTool(
            '$percent%',
            Icons.zoom_in,
            onPressed: () => gridViewport.currentState?.setZoom(percent / 100),
          ),
      ],
    );
    return EditorToolPanel(
      key: toolPanel,
      color: EditorKind.excel.tint,
      onExpandedChanged: (value) => setState(() => toolsExpanded = value),
      undo: !busy && (inputDirty || history.canUndo)
          ? () => restore(true)
          : null,
      redo: !busy && !inputDirty && history.canRedo
          ? () => restore(false)
          : null,
      sections: officeSections(
        'grid',
        exclude: {'Ж', 'Масштаб'},
        leading: {
          'Формулы': [
            EditorTool(
              'Автосумма складывает соседние числа сверху, а если их нет — слева. Выберите пустую ячейку для результата.',
              Icons.info_outline,
              inline: true,
              builder: (_) => const Padding(
                padding: EdgeInsets.all(12),
                child: UiText(
                  'Автосумма складывает соседние числа сверху, а если их нет — слева. Выберите пустую ячейку для результата.',
                ),
              ),
            ),
          ],
          'Вид': [
            zoomTool,
            EditorTool(
              layout.showGridlines
                  ? 'Скрыть линии сетки'
                  : 'Показать линии сетки',
              Icons.grid_on,
              onPressed: canEditAppearance
                  ? () => run(
                      () => editSheet('gridlines', gridlines: !layout.showGridlines),
                    )
                  : null,
            ),
            EditorTool(
              headingsPinned ? 'Открепить заголовки' : 'Закрепить заголовки',
              Icons.push_pin_outlined,
              onPressed: () => setState(() => headingsPinned = !headingsPinned),
            ),
            EditorTool(
              'Перейти к ячейке',
              Icons.my_location,
              builder: (_) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    key: const Key('grid-address-input'),
                    controller: addressInput,
                    textCapitalization: TextCapitalization.characters,
                    decoration: InputDecoration(
                      labelText: tr(context, 'Адрес ячейки'),
                      hintText: 'AA1000',
                    ),
                    onSubmitted: (_) => goToAddress(),
                  ),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: busy ? null : goToAddress,
                    child: const UiText('Перейти'),
                  ),
                ],
              ),
            ),
          ],
          'Главная': [
            EditorTool(
              'Найти',
              Icons.search,
              builder: (_) => bridge is GridSearchDocuments
                  ? _findPanel()
                  : const UiText('Поиск по таблице недоступен'),
            ),
            EditorTool(
              'Стиль',
              Icons.text_fields,
              inline: true,
              builder: (_) => EditorTextStyleControls(
                bold: cellStyle['bold'] == true,
                italic: cellStyle['italic'] == true,
                underline: cellStyle['underline'] == true,
                fontSize: (cellStyle['fontSize'] as num?)?.toDouble(),
                onBold: busy
                    ? null
                    : () => formatCell({'bold': cellStyle['bold'] != true}),
                onItalic: busy
                    ? null
                    : () => formatCell({'italic': cellStyle['italic'] != true}),
                onUnderline: busy
                    ? null
                    : () => formatCell({
                        'underline': cellStyle['underline'] != true,
                      }),
                onSize: busy ? null : (v) => formatCell({'fontSize': v}),
              ),
            ),
          ],
        },
        overrides: {
          for (final (label, mode, icon) in [
            ('Диаграмма','chart', Icons.bar_chart),
            ('Сводная таблица','pivot', Icons.view_list_outlined),
            ('Таблица и спарклайны','table', Icons.table_chart_outlined),
          ])
            label: EditorTool(label, icon, builder: (_) => GridAnalysis(
              key: ValueKey((book,sheetIndex,selectedRange.address,mode)),
              mode: mode,
              initial: selectedRange,
              layout: layout,
              blocked: undoableEditBlocked,
              apply: busy ? null : applyReview,
            )),
          'Закрепление областей': EditorTool(
            'Закрепление областей', Icons.view_quilt_outlined,
            builder: (_) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('${tr(context, 'Строк сверху')} ${layout.frozenRows} · '
                    '${tr(context, 'Столбцов слева')} ${layout.frozenColumns}'),
                if (undoableEditBlocked != null) UiText(undoableEditBlocked!),
                for (final (label, mode) in [
                  ('Закрепить верхнюю строку','row'),
                  ('Закрепить первый столбец','column'),
                  ('Выше и левее ячейки','cell'),
                  ('Снять закрепление областей','clear'),
                ])
                  ListTile(
                    title: Text([tr(context,label), if (mode=='cell') selected].join(' ')),
                    onTap: !canEditAppearance || (mode=='cell' && selected=='A1') ||
                        (mode=='clear' && layout.frozenRows==0 && layout.frozenColumns==0)
                        ? null : () => run(() => editSheet('freeze',freeze:mode)),
                  ),
                const UiText('Если область не помещается на экране, уменьшите масштаб.'),
              ],
            ),
          ),
          'Защита и история': EditorTool('Защита и история', Icons.lock_outline,
            builder: (_) {
              if (sheets.isEmpty) return const SizedBox.shrink();
              final sheet = sheets[sheetIndex];
              final locked = sheet['sheetProtected'] == true;
              return GridProtection(
                key: ValueKey((book, sheetIndex, 'protect')),
                locked: locked,
                needsPassword: sheet['passwordRequired'] == true,
                history: history,
                reason: structureProtected ? 'Структура книги защищена' : null,
                onChange: busy || structureProtected ? null
                    : (password) => changeProtection(!locked, password),
                onRestore: busy || inputDirty ? null
                    : (undo, steps) => restore(undo, steps),
              );
            },
          ),
          'Движок формул': EditorTool('Движок формул', Icons.calculate_outlined,
            builder: (_) => GridRules(
              key: ValueKey((book,'calc')),
              calculation: calculation,
              blocked: undoableEditBlocked ?? (sheets.any((s)=>s['protected']==true)
                  ? 'В книге есть защищённые листы' : null),
              onApply: busy ? null : applyReview,
            ),
          ),
          'Условный формат': EditorTool('Условный формат', Icons.format_color_fill,
            builder: (_) {
              final range = selectedRange;
              final rule = layout.conditional[range.address];
              return GridRules(
                key: ValueKey((book,sheetIndex,range.address,rule)),
                address: range.address,
                rule: rule,
                blocked: rangeBlockReason(range),
                onApply: busy ? null : applyReview,
              );
            },
          ),
          'Комментарий': EditorTool('Комментарий', Icons.comment_outlined,
            builder: (_) => GridReview(
              key: ValueKey((sheetIndex, selected, selectedCell['comment'])),
              address: selected,
              note: selectedCell['comment'] as String? ?? '',
              blocked: selectedCell['noteLocked'] == true
                  ? 'Обсуждения и длинные комментарии доступны только для чтения.'
                  : undoableEditBlocked,
              onApply: busy ? null : applyReview,
            ),
          ),
          'Проверка данных': EditorTool('Проверка данных', Icons.rule,
            builder: (_) {
              final range = selectedRange;
              final bounds = layout.integerRules[range.address];
              final rule = layout.validationRules[range.address];
              return GridReview(
                key: ValueKey((sheetIndex, range.address, bounds, rule)),
                rule: rule,
                address: range.address,
                bounds: bounds,
                blocked: rangeBlockReason(range),
                onApply: busy ? null : applyReview,
              );
            },
          ),
          'Строки и столбцы': lineTool(),
          'Сортировать': sortTool(),
          'Найти и заменить': EditorTool(
            'Найти и заменить',
            Icons.find_replace,
            builder: (_) {
              final range = selectedRange, blocked = rangeBlockReason(range);
              if (blocked != null) return UiText(blocked);
              return BatchReplacePanel(
                range: range.address,
                onApply: busy || book == null ? null :
                    (values) => applyRangeEdit('replace_text', replacement: values),
              );
            },
          ),
          'Текст по столбцам': columnsTool(false),
          'Собрать текст по строкам': columnsTool(true),
          'Текст в ячейках': EditorTool(
            'Текст в ячейках',
            Icons.text_fields,
            builder: (_) {
              final range = selectedRange;
              final blocked = rangeBlockReason(range);
              if (blocked != null) return UiText(blocked);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(range.address),
                  const UiText('Изменится только видимый текст. Формулы и числа сохранятся.'),
                  for (final (label, mode) in const [
                    ...textCaseOptions,
                    ('Убрать лишние пробелы', 'spaces'),
                  ])
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: FilledButton.tonal(
                        onPressed: busy || book == null
                            ? null : () => applyRangeEdit('transform_text', mode: mode),
                        child: UiText(label),
                      ),
                    ),
                ],
              );
            },
          ),
          'Удалить дубликаты': EditorTool(
            'Удалить дубликаты',
            Icons.filter_alt_off_outlined,
            builder: (_) {
              final range = selectedRange;
              final blocked = rangeBlockReason(range);
              if (blocked != null) return UiText(blocked);
              if (range.row == range.endRow) {
                return const UiText('Выберите минимум две строки с данными');
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(range.address, style: Theme.of(context).textTheme.titleMedium),
                  const UiText('Сравниваются все выбранные столбцы без учёта регистра. Останется первая из совпавших строк. Ячейки сдвинутся вверх только внутри диапазона.'),
                  const SizedBox(height: 12),
                  for (final header in [true, false])
                    FilledButton.tonal(
                      onPressed: busy || header && range.endRow - range.row < 2
                          ? null : () => removeDuplicates(range, header),
                      child: UiText(header ? 'Удалить повторы под заголовком' : 'Удалить повторы во всём диапазоне'),
                    ),
                ],
              );
            },
          ),
          'Фильтр': filterTool(),
          'Копировать': EditorTool(
            'Копировать',
            Icons.copy,
            onPressed: busy || book == null ? null : copyClipboard,
          ),
          'Вставить': EditorTool(
            'Вставить',
            Icons.content_paste,
            builder: (_) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const UiText(
                  'Вставка начинается с выбранной ячейки. Масштаб не меняется.',
                ),
                const SizedBox(height: 12),
                for (final choice in [
                  ('Вставить всё', 'all'),
                  ('Только значения', 'values'),
                  ('Только формулы', 'formulas'),
                  ('Только оформление', 'formats'),
                ]) ...[
                  FilledButton.tonalIcon(
                    onPressed:
                        busy ||
                            (choice.$2 != 'all' && clipboard.current == null)
                        ? null
                        : () => pasteClipboard(choice.$2),
                    icon: Icon(
                      choice.$2 == 'all'
                          ? Icons.content_paste
                          : Icons.content_paste_go,
                    ),
                    label: UiText(choice.$1),
                  ),
                  const SizedBox(height: 8),
                ],
                FilledButton.tonalIcon(
                  onPressed: busy || clipboard.current == null
                      ? null
                      : () => pasteClipboard('all', transpose: true),
                  icon: const Icon(Icons.swap_horiz),
                  label: const UiText('Вставить с транспонированием'),
                ),
                if (clipboard.current == null)
                  UiText(
                    clipboard.supportsFormatting
                        ? 'Копирование в приложении сохраняет формулы и оформление. Текст из других приложений можно вставить через «Вставить всё».'
                        : 'Доступна вставка текста через «Вставить всё». Формулы и оформление не переносятся.',
                  ),
              ],
            ),
          ),
          'Заполнить диапазон': EditorTool(
            'Заполнить диапазон',
            Icons.copy_all,
            builder: (_) {
              final range = selectedRange,
                  blocked = rangeBlockReason(selectedRange);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(range.address),
                  const SizedBox(height: 8),
                  const UiText(
                    'Выделите диапазон вместе с исходной строкой или столбцом. Формулы и оформление копируются, относительные ссылки изменяются.',
                  ),
                  const SizedBox(height: 12),
                  for (final (label, direction, icon, vertical) in const [
                    ('Заполнить вниз', 'down', Icons.arrow_downward, true),
                    ('Заполнить вправо', 'right', Icons.arrow_forward, false),
                    ('Заполнить вверх', 'up', Icons.arrow_upward, true),
                    ('Заполнить влево', 'left', Icons.arrow_back, false),
                  ]) ...[
                    FilledButton.tonalIcon(
                      onPressed: busy || book == null || blocked != null ||
                              (vertical ? range.row == range.endRow : range.column == range.endColumn)
                          ? null
                          : () => applyRangeEdit('fill_range', direction: direction),
                      icon: Icon(icon),
                      label: UiText(label),
                    ),
                    const SizedBox(height: 8),
                  ],
                  if (range.cellCount > 1)
                    for (final (label, direction, icon, available) in [
                      ('Заполнить пропуски сверху', 'down', Icons.arrow_downward, range.row != range.endRow),
                      ('Заполнить пропуски слева', 'right', Icons.arrow_forward, range.column != range.endColumn),
                    ])
                      if (available)
                        FilledButton.tonalIcon(
                          onPressed: busy || book == null || blocked != null ? null :
                              () => applyRangeEdit('fill_blanks', direction: direction),
                          icon: Icon(icon),
                          label: UiText(label),
                        ),
                  if (range.cellCount > 1 &&
                      (range.row == range.endRow || range.column == range.endColumn)) ...[
                    FilledButton.tonalIcon(
                      onPressed: busy || book == null || blocked != null ? null : () => applyRangeEdit('number_series'),
                      icon: const Icon(Icons.numbers),
                      label: const UiText('Продолжить числовой ряд'),
                    ),
                    const UiText('Первое число задаёт начало ряда. Второе задаёт шаг, по умолчанию +1. Остальные ячейки должны быть пустыми.'),
                    const SizedBox(height: 8),
                  ],
                  UiText(blocked ?? 'Для заполнения вверх используется последняя строка, влево — последний столбец. Строки, скрытые фильтром, сохраняются.'),
                ],
              );
            },
          ),
          'Очистить содержимое': EditorTool(
            'Очистить содержимое',
            Icons.backspace_outlined,
            onPressed: busy || book == null ? null : clearSelected,
          ),
          'Выделить диапазон': EditorTool(
            'Выделить диапазон',
            Icons.select_all,
            builder: (_) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  key: const Key('grid-range-input'),
                  controller: rangeInput,
                  textCapitalization: TextCapitalization.characters,
                  decoration: InputDecoration(
                    labelText: tr(context, 'Диапазон'),
                    hintText: 'A1:D10',
                  ),
                  onSubmitted: (_) {
                    if (!busy) chooseRange();
                  },
                ),
                const SizedBox(height: 12),
                if (rangeSelection != null)
                  Text(
                    '${rangeSelection!.address} · ${rangeSelection!.cellCount} ${tr(context, 'ячеек')}',
                  ),
                FilledButton.icon(
                  onPressed: busy ? null : chooseRange,
                  icon: const Icon(Icons.select_all),
                  label: const UiText('Выделить ячейки'),
                ),
                const SizedBox(height: 8),
                OutlinedButton(
                  onPressed: busy || rangeSelection == null
                      ? null
                      : () => setState(() {
                          rangeSelection = null;
                          rangeInput.clear();
                        }),
                  child: const UiText('Снять выделение'),
                ),
                const SizedBox(height: 8),
                const UiText(
                  'Удерживайте ячейку, затем тяните круглые маркеры. Формат применяется ко всему диапазону.',
                ),
              ],
            ),
          ),

          'Новый лист': EditorTool(
            'Новый лист',
            Icons.add_box_outlined,
            builder: (_) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  key: const Key('new-sheet-name'),
                  controller: newSheetName,
                  maxLength: 31,
                  decoration: InputDecoration(
                    labelText: tr(context, 'Имя листа'),
                    hintText: tr(context, 'Автоматически, если пусто'),
                  ),
                  onSubmitted: (_) {
                    if (canEditSheets && sheets.length < 256) addSheet();
                  },
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: canEditSheets && sheets.length < 256 ? addSheet : null,
                  icon: const Icon(Icons.add),
                  label: const UiText('Создать лист'),
                ),
              ],
            ),
          ),

          'Операции с числами': EditorTool(
            'Операции с числами', Icons.calculate,
            builder: (_) {
              final range = selectedRange, blocked = rangeBlockReason(range);
              if (blocked != null) return UiText(blocked);
              return _RangeMath(
                key: ValueKey((sheetIndex, range.address)),
                range: range.address,
                onApply: busy || book == null ? null : (mode, value) =>
                    applyRangeEdit('range_math', mode: mode, operand: value),
              );
            },
          ),
          'Итоги диапазона': EditorTool(
            'Итоги диапазона',
            Icons.calculate_outlined,
            children: [
              for (final (title,axis,icon) in const [
                ('Под каждым столбцом', 'columns', Icons.vertical_align_bottom),
                ('Справа от каждой строки', 'rows', Icons.align_horizontal_right),
              ])
                EditorTool(title, icon, children: [
                  EditorTool(selectedRange.address, Icons.grid_on, inline:true,
                    builder: (_) => Text(selectedRange.address)),
                  for (final (label, function) in const [
                    ('Сумма', 'SUM'), ...aggregates, ('Количество непустых', 'COUNTA'),
                  ])
                    EditorTool(label, Icons.functions, onPressed: busy || book == null
                        ? null : () => rangeTotals(axis, function)),
                ]),
            ],
          ),
          'ƒx Функции': EditorTool(
            'ƒx Функции',
            Icons.functions,
            children: [
              for (final (label, function) in aggregates)
                EditorTool(label, Icons.functions, onPressed: busy || book == null
                    ? null : () => insertAggregate(function)),
            ],
          ),
          '∑ Автосумма': EditorTool(
            '∑ Автосумма',
            Icons.functions,
            onPressed: busy || book == null ? null : insertAggregate,
          ),
          'Подбор параметра': EditorTool(
            'Подбор параметра', Icons.adjust,
            onPressed: busy || book == null || undoableEditBlocked != null ? null : goalSeek,
          ),
          'Пересчитать': EditorTool(
            'Пересчитать',
            Icons.refresh,
            onPressed: busy || book == null ? null : recalculate,
          ),
          'Формат ячейки': EditorTool(
            'Формат ячейки',
            Icons.numbers,
            children: [
              EditorTool(
                'Числовой формат',
                Icons.numbers,
                children: [
                  for (final format in [
                    ('Общий', 'General'),
                    ('Целое число', '0'),
                    ('Числовой', '#,##0.00'),
                    ('Денежный (₽)', '#,##0.00 "₽"'),
                    ('Процентный', '0.00%'),
                    ('Дата', 'dd.mm.yyyy'),
                    ('Время', 'hh:mm'),
                    ('Текстовый', '@'),
                  ])
                    action(format.$1, Icons.numbers, {'numFmt': format.$2}),
                ],
              ),
              EditorTool(
                'Выравнивание',
                Icons.format_align_left,
                children: [
                  action('По значению', Icons.align_horizontal_left, {
                    'align': 'general',
                  }),
                  action('Слева', Icons.format_align_left, {'align': 'left'}),
                  action('По центру', Icons.format_align_center, {
                    'align': 'center',
                  }),
                  action('Справа', Icons.format_align_right, {
                    'align': 'right',
                  }),
                  action('Сверху', Icons.vertical_align_top, {
                    'verticalAlign': 'top',
                  }),
                  action('Посередине', Icons.vertical_align_center, {
                    'verticalAlign': 'center',
                  }),
                  action('Снизу', Icons.vertical_align_bottom, {
                    'verticalAlign': 'bottom',
                  }),
                ],
              ),
              action(
                cellStyle['wrap'] == true
                    ? 'Выключить перенос текста'
                    : 'Перенос текста',
                Icons.wrap_text,
                {'wrap': cellStyle['wrap'] != true},
              ),
              colors('Цвет текста', 'color', Icons.format_color_text),
              action(
                cellStyle['shrink'] == true
                    ? 'Выключить уменьшение текста'
                    : 'Уменьшить текст по ширине',
                Icons.fit_screen,
                {'shrink': cellStyle['shrink'] != true},
              ),
              EditorTool(
                'Объединение ячеек',
                Icons.call_merge,
                builder: (_) => mergePanel(),
              ),
            ],
          ),
          'Заливка': colors('Заливка', 'fill', Icons.format_color_fill),
          'Границы': EditorTool(
            'Границы',
            Icons.border_all,
            children: [
              action('Все границы', Icons.border_all, {'borders': 'all'}),
              action('Без границ', Icons.border_clear, {'borders': 'none'}),
            ],
          ),
          'Управление листами': EditorTool(
            'Управление листами',
            Icons.tab,
            children: [
              for (final i in visibleSheets)
                EditorTool(
                  sheets[i]['name']?.toString() ?? tr(context, 'Лист'),
                  i == sheetIndex ? Icons.radio_button_checked : Icons.radio_button_off,
                  localize: false,
                  onPressed: busy ? null : () => chooseSheet(i),
                ),
              EditorTool('Переименовать лист', Icons.edit_outlined,
                onPressed: canEditSheets ? renameSheet : null),
              EditorTool('Дублировать лист', Icons.copy_outlined,
                onPressed: canEditSheets && sheets.length < 256
                    ? () => run(() => editSheet('copy')) : null),
              EditorTool(
                'Цвет вкладки листа',
                Icons.palette_outlined,
                children: [
                  for (final (label, color) in const [
                    ('Без цвета', 'none'),
                    ('Синий', '#3565CA'),
                    ('Зелёный', '#17815C'),
                    ('Красный', '#C64246'),
                    ('Фиолетовый', '#7B45A0'),
                  ])
                    EditorTool(
                      label,
                      color == 'none' ? Icons.format_color_reset : Icons.circle,
                      onPressed: canEditAppearance
                          ? () => run(() => editSheet('tab_color', color: color))
                          : null,
                    ),
                ],
              ),
              EditorTool('Переместить лист влево', Icons.arrow_back,
                onPressed: canEditSheets && visibleSheets.first != sheetIndex
                    ? () => run(() => editSheet('move', target:
                        visibleSheets[visibleSheets.indexOf(sheetIndex) - 1])) : null),
              EditorTool('Переместить лист вправо', Icons.arrow_forward,
                onPressed: canEditSheets && visibleSheets.last != sheetIndex
                    ? () => run(() => editSheet('move', target:
                        visibleSheets[visibleSheets.indexOf(sheetIndex) + 1])) : null),
              EditorTool('Скрыть лист', Icons.visibility_off_outlined,
                onPressed: canEditSheets && visibleSheets.length > 1
                    ? () => run(() => editSheet('hide')) : null),
              if (sheets.any((s) => s['visible'] == false))
                EditorTool('Скрытые листы', Icons.visibility_outlined, children: [
                  for (var i = 0; i < sheets.length; i++)
                    if (sheets[i]['visible'] == false)
                      EditorTool(sheets[i]['name'].toString(), Icons.visibility,
                        localize: false, onPressed: canEditSheets
                            ? () => run(() => editSheet('unhide', target: i)) : null),
                ]),
              EditorTool('Удалить лист', Icons.delete_outline,
                onPressed: canEditSheets && visibleSheets.length > 1 ? deleteSheet : null),
            ],
          ),
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final online = bridge != null;
    final opening = startupView(EditorKind.excel, loaded: book != null);
    if (opening != null) return opening;
    return UnsavedChangesGuard(
      interceptBack: toolsExpanded,
      onInterceptBack: () => toolPanel.currentState?.handleBack(),
      onDiscard: widget.draft?.discard,
      dirty: modified || inputDirty,
      busy: busy,
      child: Scaffold(
        bottomNavigationBar: book != null
            ? Padding(
                padding: EdgeInsets.only(
                  bottom: MediaQuery.viewInsetsOf(context).bottom,
                ),
                child: editorPanel(),
              )
            : null,
        resizeToAvoidBottomInset: true,
        appBar: toolsExpanded
            ? null
            : AppBar(
                toolbarHeight: editorToolbarHeight(context),
                title: EditorFileTitle(
                  filename: filename,
                  status: online
                      ? (modified || inputDirty
                            ? 'XLSX · есть изменения${tr(context, widget.draft?.status ?? '')}'
                            : 'XLSX · на устройстве')
                      : 'Rust недоступен',
                  color: EditorKind.excel.tint,
                ),
                actions: [
                  EditorFileMenu(
                    onShare: book != null && !restoringDraft && canShareDocument(widget.files)
                        ? () => exportCopy(EditorExport.share) : null,
                    onInfo: book != null && !restoringDraft && bridge is DocumentStatistics
                        ? fileInformation : null,
                    onExportFormat: book != null && !restoringDraft && bridge is FormatExportDocuments
                        ? () => exportCopy(EditorExport.format) : null,
                    onExportPdf: book != null && !restoringDraft && bridge is PdfExportDocuments
                        ? exportCopy : null,
                    bookmarks: book != null && sheets.isNotEmpty && !busy
                        ? (current: _bookmarkPlace, jump: _jumpToBookmark)
                        : null,
                    busy: busy,
                    copyLabel: 'Сохранить копию',
                    onSave: book != null && !busy ? save : null,
                  ),
                ],
              ),
        body: EditorSurface(
          busy: busy,
          loading: _loadingView,
          child: !online
              ? const Center(
                  child: UiText(
                    'Нет нативной GridCraft-библиотеки для Android ARM64',
                  ),
                )
              : book == null
              ? const EditorLoadError()
              : Column(
                  children: [
                    Expanded(child: grid()),
                    if (_finding && !toolsExpanded) _findProgress(),
                    if (_findIndex >= 0 && !toolsExpanded) _findBar(),
                    Material(
                      key: const Key('grid-formula-bar'),
                      color: Theme.of(context).colorScheme.surface,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        child: Row(
                          children: [
                            SizedBox(
                              width: selected.length > 5 ? 104 : 52,
                              child: UiText(
                                selected,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: Color(0xff17815c),
                                ),
                              ),
                            ),
                            if ((!inputFocus.hasFocus && !inputDirty &&
                                sheets.isNotEmpty && sheets[sheetIndex]['protected'] != true
                                ? layout.optionsAt(selected) : null) case final List<String> options)
                              PopupMenuButton<String>(
                                key: const Key('cell-dropdown'),
                                enabled: !busy,
                                tooltip: tr(context, 'Выберите значение из списка.'),
                                icon: const Icon(Icons.arrow_drop_down_circle_outlined),
                                itemBuilder: (_) => [
                                  for (final option in options)
                                    PopupMenuItem(value: option, child: Text(option)),
                                ],
                                onSelected: (value) {
                                  if (busy || inputDirty || layout.optionsAt(selected)?.contains(value) != true) return;
                                  input.text = value.startsWith("'") || value.startsWith('=') ||
                                      num.tryParse(value) != null && value.startsWith('0') && value.length > 1
                                      ? "'$value" : value;
                                  commit();
                                },
                              )
                            else if (!inputFocus.hasFocus)
                              const Padding(
                                padding: EdgeInsets.symmetric(horizontal: 12),
                                child: UiText(
                                  'ƒₓ',
                                  style: TextStyle(fontSize: 24),
                                ),
                              ),
                            Expanded(
                              key: const ValueKey('formula-input'),
                              child: TextField(
                                readOnly: busy || sheets.isEmpty ||
                                    sheets[sheetIndex]['protected'] == true,
                                controller: input,
                                focusNode: inputFocus,
                                minLines: 1,
                                maxLines: formulaExpanded ? 4 : 1,
                                decoration: InputDecoration(
                                  hintText: tr(context, 'Введите…'),
                                  contentPadding: EdgeInsets.all(12),
                                ),
                                textInputAction: TextInputAction.done,
                                onSubmitted: (_) => commit(),
                              ),
                            ),
                            if (inputFocus.hasFocus) ...[
                              IconButton(
                                tooltip: tr(context, 'Отменить ввод'),
                                onPressed: busy
                                    ? null
                                    : () {
                                        setState(
                                          () => input.text = currentInput,
                                        );
                                        inputFocus.unfocus();
                                      },
                                icon: const Icon(Icons.close),
                              ),
                              IconButton(
                                tooltip: tr(context, 'Применить'),
                                onPressed: busy ? null : commit,
                                icon: const Icon(
                                  Icons.check,
                                  color: Colors.green,
                                ),
                              ),
                            ] else
                              IconButton(
                                tooltip: tr(
                                  context,
                                  formulaExpanded
                                      ? 'Свернуть формулу'
                                      : 'Развернуть формулу',
                                ),
                                onPressed: () => setState(
                                  () => formulaExpanded = !formulaExpanded,
                                ),
                                icon: Icon(
                                  formulaExpanded
                                      ? Icons.keyboard_arrow_down
                                      : Icons.keyboard_arrow_up,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    if (!toolsExpanded)
                      SingleChildScrollView(
                        key: const Key('grid-sheet-tabs'),
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            for (final i in visibleSheets)
                              TextButton(
                                onPressed: busy ? null : () => chooseSheet(i),
                                style: TextButton.styleFrom(
                                  foregroundColor: i == sheetIndex
                                      ? const Color(0xff17815c)
                                      : null,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (DocumentColors.explicitRgb(
                                          sheets[i]['tabColor'],
                                        )
                                        case final Color color) ...[
                                      Container(
                                        key: ValueKey('grid-sheet-tab-color-$i'),
                                        width: 8,
                                        height: 8,
                                        decoration: BoxDecoration(
                                          color: color,
                                          shape: BoxShape.circle,
                                          border: Border.all(
                                            color: Theme.of(context)
                                                .colorScheme.outline,
                                            width: .6,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                    ],
                                    Text(
                                      sheets[i]['name']?.toString() ?? tr(context, 'Лист'),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
        ),
      ),
    );
  }
}

class _GridSortOptions extends StatefulWidget {
  const _GridSortOptions({
    super.key,
    required this.range,
    required this.onSort,
  });

  final GridSelection range;
  final void Function(String column, String order, bool header)? onSort;

  @override
  State<_GridSortOptions> createState() => _GridSortOptionsState();
}

class _GridSortOptionsState extends State<_GridSortOptions> {
  late String column = gridColumnName(widget.range.column);
  String order = 'asc';
  bool header = false;

  @override
  Widget build(BuildContext context) {
    final range = widget.range;
    final onSort = widget.onSort;
    final enoughRows = range.endRow - range.row >= (header ? 2 : 1);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(range.address, style: Theme.of(context).textTheme.titleMedium),
        const UiText('Строки перемещаются внутри выделенного диапазона.'),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          initialValue: column,
          isExpanded: true,
          menuMaxHeight: 320,
          decoration: InputDecoration(
            labelText: tr(context, 'Столбец сортировки'),
          ),
          items: [
            for (var index = range.column; index <= range.endColumn; index++)
              DropdownMenuItem(
                value: gridColumnName(index),
                child: Text(gridColumnName(index)),
              ),
          ],
          onChanged: onSort == null
              ? null
              : (value) {
                  if (value != null) setState(() => column = value);
                },
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<String>(
          initialValue: order,
          isExpanded: true,
          decoration: InputDecoration(labelText: tr(context, 'Порядок')),
          items: const [
            DropdownMenuItem(value: 'asc', child: UiText('По возрастанию')),
            DropdownMenuItem(value: 'desc', child: UiText('По убыванию')),
          ],
          onChanged: onSort == null
              ? null
              : (value) {
                  if (value != null) setState(() => order = value);
                },
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const UiText('Первая строка — заголовок'),
          value: header,
          onChanged: onSort == null
              ? null
              : (value) {
                  setState(() => header = value);
                },
        ),
        if (!enoughRows) const UiText('Выберите минимум две строки с данными'),
        FilledButton.icon(
          style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
          onPressed: onSort == null || !enoughRows
              ? null
              : () => onSort(column, order, header),
          icon: const Icon(Icons.sort),
          label: const UiText('Сортировать диапазон'),
        ),
      ],
    );
  }
}

class _RangeMath extends StatefulWidget {
  const _RangeMath({super.key, required this.range, required this.onApply});

  final String range;
  final void Function(String mode, double value)? onApply;

  @override
  State<_RangeMath> createState() => _RangeMathState();
}

class _RangeMathState extends State<_RangeMath> {
  String input = '';

  @override
  Widget build(BuildContext context) {
    final value = double.tryParse(input.trim().replaceAll(',', '.'));
    final valid = value != null && value.isFinite;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(widget.range),
        const UiText('Изменятся только видимые числа, включая даты в числовом формате. Формулы и текст сохранятся.'),
        TextField(
          key: const Key('grid-operand'),
          enabled: widget.onApply != null,
          keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
          decoration: InputDecoration(
            labelText: tr(context, 'Число для операции'),
            errorText: input.isEmpty || valid ? null : tr(context, 'Введите число'),
          ),
          onChanged: (next) => setState(() => input = next),
        ),
        for (final (label, mode) in const [
          ('Прибавить', 'add'), ('Вычесть', 'subtract'),
          ('Умножить', 'multiply'), ('Разделить', 'divide'),
        ])
          FilledButton.tonal(
            onPressed: !valid || widget.onApply == null || (mode == 'divide' && value == 0)
                ? null : () {
                    FocusManager.instance.primaryFocus?.unfocus();
                    widget.onApply!(mode, value);
                  },
            child: UiText(label),
          ),
      ],
    );
  }
}
