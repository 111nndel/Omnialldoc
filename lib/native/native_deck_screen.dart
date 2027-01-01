import '../platform/application_storage.dart';
import '../platform/document_files.dart';
import '../workspace/editor_kind.dart';
import '../l10n/app_strings.dart';
import '../workspace/draft_store.dart';

import 'dart:async';
import 'dart:math' as math;

import '../ui/document_colors.dart';
import '../ui/office_tool_sections.dart';
import '../ui/editor_tools.dart';
import '../ui/page_reading.dart';
import 'document_backend.dart';
import 'editor_file_actions.dart';
import 'file_information.dart';
import 'office_pdf_export.dart';
import 'office_format_export.dart';
import 'picture_panel.dart';
import 'deck_search_panel.dart';
import 'deck_table_panel.dart';
import 'deck_text_format.dart';
import 'document_history.dart';
import 'document_range_panel.dart';
import '../ui/editor_file_title.dart';
import '../ui/editor_startup.dart';
import '../workspace/bookmarks.dart';
import '../workspace/editor_launch.dart';


import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'office_import.dart';
import 'unsaved_changes_guard.dart';

class NativeDeckScreen extends StatefulWidget {
  const NativeDeckScreen({
    super.key,
    this.launch,
    this.onRemember,
    this.draft,
    this.backend,
    this.files = const MobileDocumentFiles(),
    this.storage = const AndroidApplicationStorage(),
  });
  final EditorLaunch? launch;
  final RememberFile? onRemember;
  final DraftSession? draft;
  final DocumentBackend? backend;
  final DocumentFiles files;
  final ApplicationStorage storage;
  @override
  State<NativeDeckScreen> createState() => _NativeDeckScreenState();
}

class _NativeDeckScreenState extends State<NativeDeckScreen>
    with EditorStartup<NativeDeckScreen> {
  bool restoringDraft = false, draftQueued = false;
  void draftStatusChanged() {
    if (mounted) setState(() {});
  }

  void queueDraft() {
    if (draftQueued || restoringDraft || widget.draft == null) return;
    draftQueued = true;
    scheduleMicrotask(() {
      draftQueued = false;
      final bytes = data;
      if (!mounted || restoringDraft || bytes == null) return;
      widget.draft!.live?.move({'slide':index});
      widget.draft!.update(
        bytes: bytes,
        pending: textDraftDirty ? {...textEdit!, 'text':deckText.text} : null,
        apply: (command) => engine!.edit(bytes,command),
        name: filename,
        dirty: modified || textDraftDirty,
        editor: {
          'modified': modified,
          'slide': index,
          'textEdit': textEdit == null
              ? null
              : Map<String, dynamic>.of(textEdit!),
          'text': deckText.text,
          'initial': textInitial,
          'heading': textHeading,
        },
      );
    });
  }

  final toolPanel = GlobalKey<EditorToolPanelState>();
  final stripViewport = GlobalKey<ContinuousPagesState>();
  final slideTransform = TransformationController();
  late final reading = ReadingModePreference('deck', storage: widget.storage);
  bool toolsExpanded = false;
  bool objectEditing = false;
  int? selectedObject;
  final objectPreview = ValueNotifier<Rect?>(null);
  Rect? _objectStart;
  Offset _objectDelta = Offset.zero;
  late final DocumentBackend? engine =
      widget.backend ?? NativeDocumentBackend.tryOpen(NativeDocumentKind.deck);
  final history = DocumentHistory();
  Uint8List? data;
  List<Map<String, dynamic>> slides = [], layouts = [], themes = [];
  List<Size> slideSizes = [];
  String filename = 'Новая презентация.pptx';
  int index = 0;
  double pageW = 960, pageH = 540;
  bool busy = false, modified = false;
  // Reuse a bounded set of recently viewed images between thumbnails and slides.
  final _pictures = <(int, int), Future<Uint8List?>>{};
  bool get loaded => data != null;
  void message(String value) {
    if (mounted) editorNotice(context, value);
  }

  Future<void> action(Future<void> Function() work) async {
    if (busy || engine == null) return;
    setState(() => busy = true);
    try {
      await work();
    } catch (e) {
      message(switch (e) {
        FormatException(message: 'No editable matches') => 'Совпадений не найдено',
        FormatException(message: 'Too many matches; narrow the search') => 'Слишком много совпадений — уточните запрос',
        _ => 'Ошибка DeckCraft: $e',
      });
    } finally {
      if (mounted) setState(() => busy = false);
      queueDraft();
    }
  }

  Future<void> load(
    Uint8List bytes, {
    String? name,
    bool changed = false,
    int selected = 0,
    Map<String, dynamic>? preview,
  }) async {
    bytes = immutableDocumentBytes(bytes);
    final report = preview ?? await engine!.inspect(bytes);
    if (!mounted) return;
    final raw = report['slides'];
    if (raw is! List || raw.isEmpty) {
      throw const FormatException('PPTX не содержит доступных слайдов');
    }
    final next = raw.map((s) => Map<String, dynamic>.from(s as Map)).toList();
    setState(() {
      data = bytes;
      _pictures.clear();
      slides = next;
      themes = (report['themes'] as List? ?? const [])
          .map((t) => Map<String, dynamic>.from(t as Map)).toList();
      layouts = (report['layouts'] as List? ?? const [])
          .map((l) => Map<String, dynamic>.from(l as Map)).toList();
      pageW = (report['width'] as num?)?.toDouble() ?? 960;
      pageH = (report['height'] as num?)?.toDouble() ?? 540;
      if (!pageW.isFinite || pageW <= 0) pageW = 960;
      if (!pageH.isFinite || pageH <= 0) pageH = 540;
      slideSizes = List.filled(next.length, Size(pageW, pageH));
      final nextIndex = selected.clamp(0, next.length - 1);
      if (selectedObject != null &&
          (nextIndex != index ||
              !(next[nextIndex]['shapes'] as List? ?? const [])
                  .whereType<Map>()
                  .any((shape) => shape['id'] == selectedObject))) {
        selectedObject = null;
      }
      index = nextIndex;
      modified = changed;
      if (name != null) {
        history.clear();
        filename = name;
        textEdit = null;
        objectEditing = false;
        selectedObject = null;
      }
    });
    slideTransform.value = Matrix4.identity();
  }

  Future<void> create() => action(() async {
    final strings = Localizations.of<AppStrings>(context, AppStrings);
    String translated(String value) => strings?.translate(value) ?? value;
    final bytes = await engine!.create();
    await load(
      bytes,
      name: translated('Новая презентация.pptx'),
      changed: true,
    );
  });
  Future<void> fileInformation() => action(() async {
    if (restoringDraft || data == null) return;
    if (textDraftDirty) await applyTextDraft();
    if (!mounted) return;
    await showFileInformation(
      context,
      name: filename,
      importedExtension: widget.draft?.live?.importedExtension,
      bytes: data!.length,
      details: slideDetails(slides),
    );
  });

  Future<void> exportCopy([EditorExport target = EditorExport.pdf]) => action(() async {
    if (restoringDraft || data == null) return;
    if (textDraftDirty) await applyTextDraft();
    if (!mounted) return;
    if (target == EditorExport.share) {
      await shareEditorCopy(
        files: widget.files,
        kind: EditorKind.slides,
        bytes: data!,
        name: filename,
        notify: message,
      );
      return;
    }
    if (target == EditorExport.format) {
      await exportOfficeFormat(
        context,
        backend: engine as FormatExportDocuments,
        kind: EditorKind.slides,
        bytes: data!,
        name: filename,
        sourceExtension: widget.draft?.live?.importedExtension ??
            widget.launch?.name?.split('.').last,
        files: widget.files,
        notify: message,
      );
      return;
    }
    await exportOfficePdf(
      context,
      backend: engine as PdfExportDocuments,
      kind: NativeDocumentKind.deck,
      bytes: data!,
      name: filename,
      files: widget.files,
      notify: message,
    );
  });

  Future<void> save() => action(() async {
    if (restoringDraft) {
      message('Черновик восстановлен не полностью. Он сохранён на главном экране.');
      return;
    }
    if (!loaded) return;
    if (textDraftDirty) await applyTextDraft();
    if (!mounted) return;
    final snapshot = data!;
    await saveEditorAs(
      files: widget.files,
      kind: EditorKind.slides,
      bytes: snapshot,
      name: filename,
      draft: widget.draft,
      remember: widget.onRemember,
      notify: message,
      onSaved: (name) {
        if (!mounted || !identical(data, snapshot)) return;
        setState(() {
          filename = name;
          modified = false;
        });
      },
    );
  });
  final deckText = TextEditingController();
  Map<String, dynamic>? textEdit;
  String textHeading = 'Текст', textInitial = '';
  Map get formatPatch => textEdit?['format'] as Map? ?? const {};
  TextRange? get formatRange {
    if (textEdit?['selection'] case [int start, int end]) {
      if (start >= 0 && start < end && end <= deckText.text.length) {
        return TextRange(start:start,end:end);
      }
    }
    if (formatPatch.isNotEmpty) return null;
    final selected=deckText.selection;
    return selected.isValid && !selected.isCollapsed
        ? TextRange(start:selected.start,end:selected.end) : null;
  }

  Map get baseFormat {
    final edit = textEdit;
    if (edit == null || edit['action'] != 'edit_text') return const {};
    final i = edit['slide'] as int;
    if (i < 0 || i >= slides.length) return const {};
    final shapes = (slides[i]['shapes'] as List? ?? const []).whereType<Map>();
    final active = shapes.where((s) => s['id'] == edit['shape']).firstOrNull;
    final base = active?['textStyle'] as Map? ?? const {};
    final range = formatRange;
    if (range == null || deckText.text != textInitial) return base;
    return selectedDeckStyle(base,range);
  }

  bool get textDraftDirty => textEdit != null &&
      (deckText.text != textInitial || formatPatch.isNotEmpty &&
        (textEdit!['action'] == 'edit_text' || deckText.text.trim().isNotEmpty));

  void changeFormat(Map<String, dynamic> patch) {
    if (textEdit == null || busy) return;
    setState(() {
      final range = formatRange;
      textEdit = Map.of(textEdit!)..remove('format')..remove('selection');
      if (patch.isNotEmpty) {
        textEdit!['format'] = patch;
        if(range != null) textEdit!['selection'] = [range.start, range.end];
      }
    });
    queueDraft();
  }

  void beginText(
    String heading,
    Map<String, dynamic> request, {
    String initial = '',
  }) {
    if (busy) return;
    if (textDraftDirty) {
      message('Сначала примените или отмените введённый текст.');
      toolPanel.currentState?.openTool(0, [0]);
      return;
    }
    setState(() {
      textEdit = request;
      textHeading = heading;
      textInitial = initial;
      deckText.text = initial;
    });
    toolPanel.currentState?.openTool(0, [0]);
  }

  void finishText(bool apply) {
    final request = textEdit;
    if (!apply || request == null) {
      setState(() => textEdit = null);
      toolPanel.currentState?.back();
      queueDraft();
      return;
    }
    action(applyTextDraft);
  }

  Future<void> applyTextDraft() async {
    final request = textEdit;
    if (request == null) return;
    final text = deckText.text;
    if (request['action'] == 'add_text' && text.trim().isEmpty) return;
    final selected = request['action'] == 'add_slide'
        ? slides.length
        : (request['slide'] as int? ?? index);
    final previous = data!, previousIndex = index;
    final update = await engine!.editAndInspect(previous, {
      ...request,
      'text': text,
    });
    await load(
      update.bytes,
      preview: update.preview,
      selected: selected,
      changed: true,
    );
    if (mounted) {
      history.push(previous, position: previousIndex);
      setState(() => textEdit = null);
      toolPanel.currentState?.back();
    }
  }

  @override
  void dispose() {
    widget.draft?.removeListener(draftStatusChanged);
    if (widget.draft != null) unawaited(widget.draft!.close());
    deckText.dispose();
    slideTransform.dispose();
    objectPreview.dispose();
    reading.dispose();
    if (widget.backend == null) unawaited(closeDocumentBackend(engine));
    super.dispose();
  }

  void newSlide() =>
      beginText('Заголовок нового слайда', {'action': 'add_slide'});
  void insertText() =>
      beginText('Новый текстовый блок', {'action': 'add_text', 'slide': index});

  Future<void> insertShape({String? preset, int? source, Map<String,dynamic>? request}) => action(() async {
    if (data == null) return;
    await applyPendingText();
    if (!mounted) return;
    final previous = data!, slide = index;
    final update = await engine!.editAndInspect(previous, {
      'slide': slide,
      if (request != null) ...request else ...{
        'action': source == null ? 'add_shape' : 'duplicate_shape',
        if (source == null) 'preset': preset else 'shape': source,
      },
    });
    final shapes = (update.preview['slides'] as List)[slide]['shapes'] as List;
    final id = shapes.last['id'] as int;
    await load(
      update.bytes,
      preview: update.preview,
      selected: slide,
      changed: true,
    );
    if (!mounted) return;
    history.push(previous, position: slide);
    setState(() {
      objectEditing = true;
      selectedObject = id;
    });
    toolPanel.currentState?.setExpanded(false);
  });

  void editNotes() {
    final notes = slides[index]['notes'];
    if (notes is! String) {
      message('Заметки слишком объёмны для редактирования.');
      return;
    }
    beginText('Заметки к слайду', {
      'action': 'edit_notes',
      'slide': index,
    }, initial: notes);
  }

  void changeText(Map shape) => beginText('Изменить текст', {
    'action': 'edit_text',
    'slide': index,
    'shape': shape['id'],
  }, initial: shape['text']?.toString() ?? '');

  DocumentPlace _bookmarkPlace() => documentPlace(index);

  Future<void> _jumpToBookmark(DocumentPlace place) async {
    if (place.index < 0 || place.index >= slides.length) {
      message('Эта позиция больше недоступна');
      return;
    }
    if (textEdit != null) await action(applyPendingText);
    if (mounted && !busy && textEdit == null) jumpToSlide(place.index);
  }

  void jumpToSlide(int slide) {
    FocusManager.instance.primaryFocus?.unfocus();
    selectSlide(slide);
    toolPanel.currentState?.setExpanded(false);
  }

  void selectSlide(int slide) {
    if (busy || slide == index || slide < 0 || slide >= slides.length) return;
    slideTransform.value = Matrix4.identity();
    setState(() {
      index = slide;
      selectedObject = null;
    });
    queueDraft();
  }

  void toggleObjectEditing() {
    if (busy || objectPreview.value != null) return;
    slideTransform.value = Matrix4.identity();
    setState(() {
      objectEditing = !objectEditing;
      selectedObject = null;
    });
  }

  Map? get selectedShape {
    final shapes = slides[index]['shapes'] as List? ?? const [];
    return shapes.whereType<Map>().where((s) => s['id'] == selectedObject).firstOrNull;
  }

  Future<void> editObject(Map<String, dynamic> patch) => action(() async {
    final id = patch['action'] == 'edit_table' ? patch['shape'] as int : selectedObject;
    final background = const {'slide_background', 'slide_theme', 'slide_master', 'slide_size'}
        .contains(patch['action']);
    if ((!background && id == null) || data == null) return;
    final slide = index;
    try {
      await applyPendingText();
      if (!mounted || slide != index ||
          (patch['action'] != 'edit_table' && id != selectedObject)) {
        return;
      }
      final previous = data!;
      final update = await engine!.editAndInspect(previous, {
        ...patch,
        'slide': slide,
        if (!background) 'shape': id,
      });
      await load(
        update.bytes,
        preview: update.preview,
        selected: slide,
        changed: true,
      );
      if (mounted) {
        history.push(previous, position: slide);
        if (patch['action'] == 'edit_table') {
          setState(() => selectedObject = id);
          toolPanel.currentState?.setExpanded(false);
        }
      }
    } finally {
      if (mounted) cancelObjectDrag();
    }
  });

  EditorTool animationTool() {
    final current = slides.isEmpty ? null : slides[index];
    final steps = current?['entrances'];
    final shape = current == null ? null : selectedShape;
    final step = steps is List
        ? steps
              .whereType<Map>()
              .where((s) => s['shape'] == selectedObject)
              .firstOrNull
        : null;
    return EditorTool(
      'Анимация объекта',
      Icons.animation,
      children: [
        if (steps == null)
          EditorTool(
            'Сложная анимация',
            Icons.lock_outline,
            inline: true,
            builder: (_) =>
                const UiText('Сложная анимация сохранена без изменений'),
          )
        else if (!objectEditing || shape?['movable'] != true)
          EditorTool(
            'Выбрать фигуру',
            Icons.open_with,
            inline: true,
            builder: (_) => const UiText(
              'Включите «Правка объектов» и выберите фигуру на слайде.',
            ),
          )
        else ...[
          for (final (label, effect, direction) in [
            ('Появление', 'appear', null),
            ('Плавное появление', 'fade', null),
            ('Приближение', 'zoom', null),
            ('Вылет слева', 'fly', 'l'),
            ('Вылет справа', 'fly', 'r'),
            ('Вылет сверху', 'fly', 't'),
            ('Вылет снизу', 'fly', 'b'),
            ('Без анимации', 'none', null),
          ])
            EditorTool(
              label,
              (step?['effect'] ?? 'none') == effect && (direction == null || direction == step?['direction'])
                  ? Icons.check
                  : Icons.play_arrow,
              onPressed: busy || ((step?['effect'] ?? 'none') == effect &&
                      (direction == null || direction == step?['direction']))
                  ? null
                  : () => editObject({
                      'action': 'object_animation',
                      'effect': effect,
                      'direction': ?direction,
                    }),
            ),
          if (step != null && step['effect'] != 'appear')
            EditorTool('Длительность', Icons.timer_outlined, children: [
              for (final (label, ms) in [('0,25 с',250),('0,5 с',500),('1 с',1000),('2 с',2000)])
                EditorTool(label, step['ms'] == ms ? Icons.check : Icons.timelapse,
                  onPressed: busy || step['ms'] == ms ? null : () => editObject({
                    'action':'object_animation', 'effect': step['effect'],
                    'direction': ?step['direction'], 'ms':ms,
                  })),
            ]),
        ],
      ],
    );
  }

  Widget tablePanel(BuildContext context) {
    if (slides.isEmpty) return const SizedBox.shrink();
    final canAdd = slides[index]['canAddShape'] != false;
    final images = <int, (int, int)>{};
    if (canAdd) {
      for (final (source, slide) in slides.indexed) {
        for (final shape in slide['shapes'] as List? ?? const []) {
          if (shape['reusable'] == true) {
            images.putIfAbsent(shape['imageId'] as int, () => (source, shape['id'] as int));
          }
        }
      }
    }
    final entries = images.entries.toList(growable: false);
    return DeckTablePanel(
      key: ValueKey((data, index, 'table')),
      shapes: slides[index]['shapes'] as List? ?? const [],
      selected: selectedObject,
      canAdd: canAdd,
      apply: busy ? null : (request) => request['action'] == 'edit_table'
          ? editObject(request) : insertShape(request: request),
      pictures: entries.isEmpty ? null : SizedBox(
        height: 84,
        child: ListView.builder(
          scrollDirection: Axis.horizontal,
          itemCount: entries.length,
          itemExtent: 100,
          itemBuilder: (_, i) {
            final (source, shape) = entries[i].value;
            final id = entries[i].key;
            return Semantics(
              button: true,
              label: [tr(context, 'Слайд'), source + 1, tr(context, 'Изображение'), i + 1].join(' '),
              child: InkWell(
                onTap: busy ? null : () => insertShape(request: {
                  'action': 'reuse_picture', 'source': source, 'shape': shape, 'imageId': id,
                }),
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: _DeckPicture(source: (slides, source, id), thumbnail: true,
                    load: () => _picture(source, id)),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  EditorTool masterTool() => EditorTool(
    'Образцы и размер',
    Icons.aspect_ratio_outlined,
    builder: (_) {
      if (slides.isEmpty) return const SizedBox.shrink();
      final slide = slides[index];
      final show = slide['graphics'] != false;
      void master(int layout, bool graphics) => editObject({
        'action': 'slide_master', 'layout': layout, 'graphics': graphics,
      });
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const UiText('Размер всех слайдов'),
        Wrap(spacing: 8, runSpacing: 4, children: [
          for (final (label, w, h) in [
            ('16:9',960,540), ('4:3',720,540), ('16:10',720,450),
            ('1:1',540,540), ('9:16',540,960),
          ])
            ChoiceChip(
              label: Text(label),
              selected: pageW == w && pageH == h,
              onSelected: busy || pageW == w && pageH == h ? null
                  : (_) => editObject({'action':'slide_size','preset':label}),
            ),
        ]),
        const UiText('Объекты впишутся в новый размер. Проверьте переносы текста.'),
        SwitchListTile(
          title: const UiText('Графика образца на этом слайде'),
          value: show,
          onChanged: busy || slide['layout']==null ? null
              : (v) => master(slide['layout'] as int, v),
        ),
        const UiText('Применить макет к текущему слайду'),
        for (final (i, layout) in layouts.indexed)
          ListTile(
            title: Text((layout['name'] as String? ?? '').trim().isEmpty
                ? '${tr(context, 'Макет')} ${i+1}' : layout['name'] as String),
            subtitle: Text([layout['master'],layout['theme']].whereType<String>()
                .where((s)=>s.isNotEmpty).toSet().join(' · ')),
            trailing: layout['id']==slide['layout'] ? const Icon(Icons.check) : null,
            onTap: busy || layout['id']==slide['layout'] ? null
                : () => master(layout['id'] as int, show),
          ),
      ]);
    },
  );

  EditorTool themeTool() => EditorTool(
    'Тема',
    Icons.palette_outlined,
    builder: (_) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const UiText('Тема для слайдов с общим образцом'),
        for (final theme in themes)
          ListTile(
            title: Text(theme['name'] as String),
            subtitle: Text(theme['font'] as String? ?? ''),
            leading: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final color in theme['colors'] as List? ?? const [])
                  Container(
                    width: 10,
                    height: 24,
                    color: DocumentColors.explicitRgb(color),
                  ),
              ],
            ),
            trailing:
                slides.isNotEmpty && slides[index]['theme'] == theme['name']
                ? const Icon(Icons.check)
                : null,
            onTap: busy || slides.isEmpty
                ? null
                : () => editObject({
                    'action': 'slide_theme',
                    'theme': theme['name'],
                  }),
          ),
      ],
    ),
  );

  EditorTool fillTool({bool background = false}) {
    final shape = selectedShape;
    final slide = slides.isEmpty ? const {} : slides[index];
    final current = background ? slide['backgroundRgb'] : shape?['fillRgb'];
    final enabled = background ? slides.isNotEmpty : objectEditing && shape?['canFill'] == true;
    return EditorTool(
      background ? 'Фон слайда' : 'Заливка фигуры',
      Icons.format_color_fill,
      children: [
        if (!enabled)
          EditorTool(
            'Выбрать фигуру',
            Icons.open_with,
            inline: true,
            builder: (_) => const Padding(
              padding: EdgeInsets.all(16),
              child: UiText('Включите «Правка объектов» и выберите фигуру на слайде.'),
            ),
          ),
        if (background)
          EditorTool(
            'Фон из макета', Icons.restore,
            onPressed: busy || slide['customBackground'] != true
                ? null
                : () => editObject({'action': 'slide_background', 'color': null}),
          ),
        for (final (label, color) in officeColors)
          EditorTool(
            label,
            current == color ? Icons.check_circle : Icons.circle,
            iconColor: DocumentColors.explicitRgb(color),
            onPressed: !enabled || busy || current == color
                ? null
                : () => editObject({'action': background ? 'slide_background' : 'fill_shape', 'color': color}),
          ),
      ],
    );
  }

  Widget objectAlignmentMenu() {
    final id = selectedObject;
    final shape = selectedShape;
    final rect = shape == null ? Rect.zero : shapeRect(shape);
    final slide = index;
    final dx = pageW - rect.width;
    final dy = pageH - rect.height;
    return PopupMenuButton<Rect>(
      key: const Key('deck-object-align'),
      icon: const Icon(Icons.align_horizontal_center),
      tooltip: tr(context, 'Выровнять по слайду'),
      enabled: !busy && id != null && shape?['movable'] == true,
      onSelected: (next) {
        if (!busy && slide == index && id != null && id == selectedObject) {
          commitObjectRect(next);
        }
      },
      itemBuilder: (_) => [
        for (final (label, x, y) in [
          ('По левому краю', 0.0, rect.top),
          ('По центру горизонтали', dx / 2, rect.top),
          ('По правому краю', dx, rect.top),
          ('По верхнему краю', rect.left, 0.0),
          ('По центру вертикали', rect.left, dy / 2),
          ('По нижнему краю', rect.left, dy),
        ])
          PopupMenuItem(
            value: Rect.fromLTWH(x, y, rect.width, rect.height),
            enabled: x != rect.left || y != rect.top,
            child: UiText(label),
          ),
      ],
    );
  }

  Widget objectOrderMenu() {
    final shapes = slides[index]['shapes'] as List? ?? const [];
    final position = selectedObject == null
        ? -1
        : shapes.indexWhere(
            (shape) => shape is Map && shape['id'] == selectedObject,
          );
    final canOrder =
        !busy &&
        slides[index]['truncated'] != true &&
        position >= 0 &&
        shapes.length > 1;
    return PopupMenuButton<({bool front, bool step})>(
      key: const Key('deck-object-order'),
      icon: const Icon(Icons.layers_outlined),
      tooltip: tr(context, 'Порядок объектов'),
      enabled: canOrder,
      onSelected: (move) => editObject({
        'action': 'reorder_shape',
        'front': move.front,
        if (move.step) 'step': true,
      }),
      itemBuilder: (_) => [
        for (final (label, front, step) in const [
          ('На передний план', true, false),
          ('На слой вперёд', true, true),
          ('На слой назад', false, true),
          ('На задний план', false, false),
        ])
          PopupMenuItem(
            value: (front: front, step: step),
            enabled: front ? position < shapes.length - 1 : position > 0,
            child: UiText(label),
          ),
      ],
    );
  }

  Rect shapeRect(Map shape) {
    final rect = shape['rect'] as Map;
    double read(String key) => (rect[key] as num?)?.toDouble() ?? 0;
    return Rect.fromLTWH(read('x'), read('y'), read('w'), read('h'));
  }

  void beginObjectDrag(int id, Rect original) {
    if (busy) return;
    setState(() => selectedObject = id);
    _objectStart = original;
    _objectDelta = Offset.zero;
    objectPreview.value = original;
  }

  void updateObjectDrag(
    Offset delta,
    double width,
    double height, {
    bool resize = false,
    bool proportional = false,
  }) {
    final original = _objectStart;
    if (original == null) return;
    _objectDelta += Offset(delta.dx * pageW / width, delta.dy * pageH / height);
    if (!resize) {
      final x = (original.left + _objectDelta.dx).clamp(
        0.0,
        math.max(0.0, pageW - original.width),
      );
      final y = (original.top + _objectDelta.dy).clamp(
        0.0,
        math.max(0.0, pageH - original.height),
      );
      objectPreview.value = Rect.fromLTWH(
        x.toDouble(),
        y.toDouble(),
        original.width,
        original.height,
      );
      return;
    }
    final maxW = math.max(1.0, pageW - original.left);
    final maxH = math.max(1.0, pageH - original.top);
    final minW = math.min(8.0, maxW), minH = math.min(8.0, maxH);
    var w = (original.width + _objectDelta.dx).clamp(minW, maxW);
    var h = (original.height + _objectDelta.dy).clamp(minH, maxH);
    if (proportional) {
      final x = _objectDelta.dx / original.width;
      final y = _objectDelta.dy / original.height;
      final upper = math.min(maxW / original.width, maxH / original.height);
      final lower = math.min(
        upper,
        math.max(minW / original.width, minH / original.height),
      );
      final scale = (1 + (x.abs() > y.abs() ? x : y)).clamp(lower, upper);
      w = original.width * scale;
      h = original.height * scale;
    }
    objectPreview.value = Rect.fromLTWH(original.left, original.top, w, h);
  }

  void cancelObjectDrag() {
    _objectStart = null;
    objectPreview.value = null;
  }

  void finishObjectDrag() {
    final old = _objectStart;
    final next = objectPreview.value;
    final id = selectedObject;
    _objectStart = null;
    if (busy || next == null || next == old || id == null || data == null) {
      cancelObjectDrag();
      return;
    }
    commitObjectRect(next);
  }

  Future<void> commitObjectRect(Rect next) => editObject({
    'action': 'transform_shape',
    'x': next.left,
    'y': next.top,
    'w': next.width,
    'h': next.height,
  });

  Future<bool> confirmRemoval(String title) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: UiText(title),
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
    ) ?? false;

  Future<void> deleteObject() async {
    final id = selectedObject;
    if (await confirmRemoval('Удалить объект?') && mounted && selectedObject == id) {
      await editObject({'action':'delete_shape'});
    }
  }


  Future<void> removeSlide() => action(() async {
    await applyPendingText();
    if (!mounted) return;
    if (slides.length <= 1) {
      message('Нельзя удалить последний слайд');
      return;
    }
    if (!await confirmRemoval('Удалить слайд?') || !mounted) return;
    final previous = data!, previousIndex = index;
    final update = await engine!.editAndInspect(previous, {
      'action': 'delete_slide',
      'slide': index,
    });
    await load(
      update.bytes,
      preview: update.preview,
      selected: index == 0 ? 0 : index - 1,
      changed: true,
    );
    if (mounted) history.push(previous, position: previousIndex);
    message('Слайд удалён');
  });
  Future<void> changeSlides(
    String command, {
    int? first,
    int? last,
    int? target,
    bool toEnd = false,
    int? layout,
    bool? hidden,
    String? effect,
    Map<String, dynamic>? replacement,
  }) => action(() async {
    if (data == null) return;
    await applyPendingText();
    if (!mounted) return;
    final previous = data!, previousIndex = index;
    final all = replacement?['allSlides'] == true;
    final start = all ? 0 : first ?? index, end = last ?? start;
    if (command == 'duplicate_slide' && slides.length + end - start + 1 > 256) {
      message('После копирования будет больше 256 слайдов.');
      return;
    }
    if (command == 'reverse_slides' && start == end) {
      message('Выберите хотя бы два слайда.');
      return;
    }
    final to = toEnd ? slides.length - 1 : target;
    final update = await engine!.editAndInspect(previous, {
      'action': command,
      'layout': ?layout,
      'slide': start,
      'hidden': ?hidden,
      'effect': ?effect,
      'through': ?(all ? slides.length - 1 : last),
      if (replacement != null) ...{
        'find': replacement['find'],
        'replacement': replacement['replacement'],
        'notes': replacement['notes'],
        'wholeWords': ?replacement['wholeWords'],
      },
      'to': ?to,
    });
    final selected = switch (command) {
      'replace_text' || 'slide_visibility' || 'slide_transition' => previousIndex,
      'duplicate_slide' || 'insert_layout' => end + 1,
      'reverse_slides' => index >= start && index <= end ? start + end - index : index,
      _ => to!,
    };
    await load(update.bytes, preview: update.preview, selected: selected, changed: true);
    if (mounted) history.push(previous, position: previousIndex);
    if (replacement != null) message('Текст презентации обновлён');
  });

  Future<void> present({bool fromStart = false, bool preview = false, bool speaker = false}) =>
      action(() async {
        await applyPendingText();
        if (!mounted || slides.isEmpty) return;
        final order = [
          for (int i = 0; i < slides.length; i++)
            if (preview ? i == index : slides[i]['hidden'] != true) i,
        ];
        final first = fromStart ? 0 : order.indexWhere((i) => i >= index);
        if (order.isEmpty || first < 0) {
          message('Нет видимых слайдов для показа.');
          return;
        }
        FocusManager.instance.primaryFocus?.unfocus();
        toolPanel.currentState?.setExpanded(false);
        await Navigator.of(context).push<void>(MaterialPageRoute<void>(
          fullscreenDialog: true,
          builder: (_) => _SlideShow(
            speaker: speaker,
            slides: slides,
            order: order,
            first: first,
            buildSlide: (i,step) => slideCanvas(slideIndex: i, presenting: true, step: step),
          ),
        ));
      });

  Future<void> applyPendingText() async {
    if (textEdit != null) {
      if (textDraftDirty) {
        final viewing = index;
        await applyTextDraft();
        if (!mounted) return;
        if (textEdit != null) {
          throw const FormatException(
            'Сначала примените или отмените введённый текст.',
          );
        }
        setState(() => index = viewing.clamp(0, slides.length - 1));
        queueDraft();
      } else {
        setState(() => textEdit = null);
      }
    }
  }

  Future<void> restoreHistory(bool undo) => action(() async {
    if (data == null) return;
    if (textDraftDirty) {
      if (undo) {
        setState(() {
          deckText.text = textInitial;
          textEdit = null;
        });
      }
      return;
    }
    final target = undo ? history.undoTarget : history.redoTarget;
    if (target == null) return;
    final previous = data!, previousIndex = index;
    final position =
        (undo ? history.undoPosition : history.redoPosition) ?? index;
    await load(target, selected: position, changed: true);
    if (!mounted) return;
    if (undo) {
      history.undo(previous, position: previousIndex);
    } else {
      history.redo(previous, position: previousIndex);
    }
    setState(() => textEdit = null);
  });
  Widget slideCanvas({
    int? slideIndex,
    bool allowEdit = false,
    bool presenting = false,
    int? step,
  }) {
    final colors = presenting ? DocumentColors.light : DocumentColors.of(context);
    final slideNumber = slideIndex ?? index;
    final current = slides[slideNumber];
    final raw = current['shapes'];
    final shapes = raw is List ? raw.whereType<Map>() : const <Map>[];
    final entrances = current['entrances'] as List? ?? const [];
    final effects = <int,Map>{
      if (step != null)
        for (final (i, entry) in entrances.whereType<Map>().indexed)
          entry['shape'] as int: {...entry, 'shown': i < step},
    };
    final interactive = slideIndex == null || allowEdit;
    final editing = interactive && slideNumber == index && objectEditing;
    return AspectRatio(
      aspectRatio: pageW / pageH,
      child: LayoutBuilder(
        builder: (ctx, size) {
          final w = size.maxWidth, h = size.maxHeight;
          Widget surface(Rect? preview) => Container(
            color: DocumentColors.explicitRgb(current['backgroundRgb']) ?? colors.paper,
            child: Stack(
              clipBehavior: Clip.hardEdge,
              children: [
                for (final shape in shapes)
                  if (shape['rect'] is Map &&
                      ((shape['text']?.toString() ?? '').isNotEmpty ||
                          shape['fillRgb'] != null ||
                          shape['strokeRgb'] != null ||
                          shape['table'] is Map || shape['imageId'] is int))
                    _paintShape(
                      shape,
                      w,
                      h,
                      colors,
                      slide: slideNumber,
                      interactive: interactive,
                      thumbnail: !interactive && !presenting,
                      effect: effects[shape['id']],
                      editing: editing,
                      preview: editing && shape['id'] == selectedObject
                          ? preview
                          : null,
                    ),
                if (!presenting && textEdit?['action'] == 'add_text' &&
                    textEdit?['slide'] == slideNumber && deckText.text.trim().isNotEmpty)
                  _paintShape(
                    {
                      'draft': true, 'text': deckText.text,
                      'rect': {'x': pageW * .08, 'y': pageH * .31, 'w': pageW * .82, 'h': pageH * .49},
                    },
                    w, h, colors,
                    slide: slideNumber,
                    interactive: false,
                    thumbnail: !interactive,
                    editing: false,
                  ),
                if (editing)
                  for (final shape in shapes)
                    if (shape['movable'] == true &&
                        shape['id'] == selectedObject)
                      resizeHandle(shape, preview ?? shapeRect(shape), w, h),
              ],
            ),
          );
          return editing
              ? ValueListenableBuilder<Rect?>(
                  valueListenable: objectPreview,
                  builder: (_, preview, _) => surface(preview),
                )
              : surface(null);
        },
      ),
    );
  }

  Widget resizeHandle(
    Map shape,
    Rect rect,
    double w,
    double h,
  ) {
    final id = shape['id'] as int;
    return Positioned(
      left: (rect.right * w / pageW - 22).clamp(0.0, math.max(0.0, w - 44)),
      top: (rect.bottom * h / pageH - 22).clamp(0.0, math.max(0.0, h - 44)),
      width: 44,
      height: 44,
      child: GestureDetector(
        key: const Key('deck-object-resize'),
        behavior: HitTestBehavior.opaque,
        onPanStart: busy ? null : (_) => beginObjectDrag(id, shapeRect(shape)),
        onPanUpdate: busy
            ? null
            : (event) => updateObjectDrag(
                event.delta,
                w,
                h,
                resize: true,
                proportional: shape['kind'] == 'picture',
              ),
        onPanEnd: busy ? null : (_) => finishObjectDrag(),
        onPanCancel: busy ? null : cancelObjectDrag,
        child: Center(
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Theme.of(context).colorScheme.primary,
              border: Border.all(color: Colors.white, width: 2),
            ),
            child: const SizedBox.square(dimension: 16),
          ),
        ),
      ),
    );
  }

  Future<Uint8List?> _picture(int slide, int mediaId) {
    final document = data;
    final backend = engine;
    if (backend is! DocumentImages || document == null) return Future.value();
    final key = (slide, mediaId);
    final future = _pictures.remove(key) ??
        (backend as DocumentImages)
            .image(document, slide, mediaId)
            .then<Uint8List?>((bytes) => bytes, onError: (Object _) => null);
    _pictures[key] = future;
    if (_pictures.length > 12) _pictures.remove(_pictures.keys.first);
    return future;
  }

  Widget _paintShape(
    Map shape,
    double width,
    double height,
    DocumentColors colors, {
    required int slide,
    required bool interactive,
    required bool thumbnail,
    required bool editing,
    Map? effect,
    Rect? preview,
  }) {
    final original = shapeRect(shape), rect = preview ?? original;
    final x = rect.left * width / pageW;
    final y = rect.top * height / pageH;
    final w = rect.width * width / pageW;
    final h = rect.height * height / pageH;
    if (!x.isFinite ||
        !y.isFinite ||
        !w.isFinite ||
        !h.isFinite ||
        w <= 0 ||
        h <= 0) {
      return const SizedBox.shrink();
    }
    final fill = DocumentColors.explicitRgb(shape['fillRgb']);
    final stroke = DocumentColors.explicitRgb(shape['strokeRgb']);
    final draft = textEdit?['action'] == 'edit_text' &&
        textEdit?['slide'] == slide && textEdit?['shape'] == shape['id'];
    final text = draft ? deckText.text : (shape['text'] ?? '').toString();
    final style = shape['textStyle'] as Map? ?? const {};
    final editable = interactive && shape['editableText'] == true;
    final id = shape['id'];
    final canDrag = editing && !busy && shape['movable'] == true && id is int;
    final picked = editing && id == selectedObject;
    final geometryData = shape['geometry'];
    final geometry =
        (geometryData is Map ? geometryData['name'] : geometryData)
            ?.toString()
            .toLowerCase() ??
        '';
    final isOval = geometry.contains('ellipse') || geometry.contains('oval');
    final radius = geometry.contains('round')
        ? BorderRadius.circular(12)
        : null;
    final border = BorderSide(
      color:
          (picked ? Theme.of(context).colorScheme.primary : stroke) ??
          (editable
              ? (colors.dark ? colors.rule : const Color(0xffd4dce5))
              : Colors.transparent),
      width: picked ? 2 : (stroke == null ? 0.7 : 1.5),
    );
    final surface =
        fill ?? DocumentColors.explicitRgb(slides[slide]['backgroundRgb']);
    final ink = surface == null
        ? (colors.dark ? colors.ink : const Color(0xff273341))
        : colors.readableInk(
            surface.computeLuminance() < 0.23
                ? Colors.white
                : const Color(0xff273341),
            surface,
          );
    final content = GestureDetector(
      key: interactive ? ValueKey('deck-object-$slide-$id') : null,
      behavior: canDrag ? HitTestBehavior.opaque : null,
      onTap: canDrag
          ? () => setState(() => selectedObject = id)
          : interactive && editable && !editing
          ? () {
              selectSlide(slide);
              changeText(shape);
            }
          : null,
      onPanStart: canDrag ? (_) => beginObjectDrag(id, original) : null,
      onPanUpdate: canDrag
          ? (event) => updateObjectDrag(event.delta, width, height)
          : null,
      onPanEnd: canDrag ? (_) => finishObjectDrag() : null,
      onPanCancel: canDrag ? cancelObjectDrag : null,
      child: Container(
        clipBehavior: Clip.hardEdge,
        padding: EdgeInsets.all(text.isEmpty ? 0 : 4),
        decoration: isOval
            ? ShapeDecoration(
                color: fill,
                shape: OvalBorder(side: border),
              )
            : BoxDecoration(
                color: fill,
                borderRadius: radius,
                border: Border.fromBorderSide(border),
              ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (shape['table'] case final Map table)
              CustomPaint(painter: DeckTablePreview(table, ink)),
            if (shape['imageId'] case final int id)
              _DeckPicture(
                source: (slides, slide, id),
                thumbnail: thumbnail,
                load: () => _picture(slide, id),
              ),
            if (text.isNotEmpty)
              DeckStyledText(
                text: text,
                base: draft && text != textInitial ? (Map.of(style)..remove('runs')) : style,
                patch: draft || shape['draft'] == true ? formatPatch : const {},
                range: (draft || shape['draft'] == true) && formatPatch.isNotEmpty ? formatRange : null,
                scale: width / pageW,
                colors: colors,
                ink: ink,
                surface: surface ?? colors.paper,
              ),
          ],
        ),
      ),
    );
    Widget child = content;
    if (effect != null) {
      final shown = effect['shown'] == true;
      if (MediaQuery.disableAnimationsOf(context) ||
          effect['effect'] == 'appear') {
        child = Visibility(visible: shown, child: content);
      } else {
        child = TweenAnimationBuilder<double>(
          key: ValueKey('deck-entrance-$slide-$id'),
          tween: Tween(begin: 0.0, end: shown ? 1.0 : 0.0),
          duration: Duration(
            milliseconds: (effect['ms'] as int? ?? 500).clamp(0, 2500),
          ),
          child: content,
          builder: (_, t, body) {
            if (effect['effect'] == 'zoom') return Transform.scale(scale: t, child: body);
            if (effect['effect'] == 'fly') {
              final offset = switch (effect['direction']) {
                'l' => Offset(-x-w,0), 'r' => Offset(width-x,0),
                't' => Offset(0,-y-h), _ => Offset(0,height-y),
              };
              return Visibility(visible: t>0, child: Transform.translate(offset:offset*(1-t),child:body));
            }
            return Opacity(opacity: t, child: body);
          },
        );
      }
    }
    return Positioned(left: x, top: y, width: w, height: h, child: child);
  }

  @override
  void initState() {
    super.initState();
    reading.addListener(() => setState(() {}));
    unawaited(reading.load());
    restoringDraft = widget.launch?.recovery != null;
    widget.draft?.addListener(draftStatusChanged);
    deckText.addListener(() {
      if (mounted) setState(() {});
      queueDraft();
    });
    startEditor(
      widget.launch,
      create: create,
      open: (request) => action(() async {
        final copy = await prepareOfficeCopy(
          EditorKind.slides,
          await request.readDocument(),
          request.name ?? filename,
        );
        if (!mounted) return;
        await load(
          copy.bytes,
          name: copy.name,
          selected: widget.draft?.live?.position['slide'] as int? ?? 0,
        );
        if (!mounted) return;
        restoreDraft(request.recovery);
        if (copy.sourceExtension case final String ext) {
          widget.draft?.live?.rememberImport(ext);
          message(importNotice);
        }
        if (request.recovery == null) await rememberCurrent();
      }),
    );
  }

  void restoreDraft(Map<String, dynamic>? state) {
    if (state == null) return;
    final slide = state['slide'] as int;
    if (slide < 0 || slide >= slides.length) {
      throw const FormatException(
        'Слайд черновика не найден. Черновик сохранён.',
      );
    }
    index = slide;
    final edit = state['textEdit'];
    if (edit != null) {
      final request = Map<String, dynamic>.from(edit as Map);
      if (!const {'add_text', 'add_slide', 'edit_text', 'edit_notes'}.contains(request['action'])) {
        throw const FormatException('Неизвестный текстовый черновик.');
      }
      textEdit = request;
      textInitial = state['initial'] as String;
      deckText.text = state['text'] as String;
      textHeading = state['heading'] as String;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) toolPanel.currentState?.openTool(0, [0]);
      });
    }
    modified = state['modified'] == true;
    restoringDraft = false;
    setState(() {});
    queueDraft();
  }

  Future<void> rememberCurrent() =>
      rememberEditorFile(widget.onRemember, data, filename, message);

  Widget editorPanel() => EditorToolPanel(
    key: toolPanel,
    color: EditorKind.slides.tint,
    onExpandedChanged: (value) => setState(() => toolsExpanded = value),
    undo: !busy && (history.canUndo || textDraftDirty)
        ? () => restoreHistory(true)
        : null,
    redo: !busy && !textDraftDirty && history.canRedo
        ? () => restoreHistory(false)
        : null,
    sections: officeSections(
      'deck',
      leading: {
        'Вид': [
          readingModeTool(reading),
          pageJumpTool(
            label: 'Перейти к слайду',
            fieldLabel: 'Номер слайда',
            current: index,
            count: slides.length,
            onJump: busy ? null : jumpToSlide,
          ),
          pageSliderTool(
            label: 'Прокрутка по слайдам',
            fieldLabel: 'Номер слайда',
            current: index,
            count: slides.length,
            onJump: busy ? null : jumpToSlide,
          ),
          EditorTool(
            'Поиск по слайдам',
            Icons.search,
            builder: (_) => DeckSearchPanel(slides: slides, onJump: busy ? null : jumpToSlide),
          ),
        ],
        'Главная': [
          EditorTool(
            'Текст',
            Icons.text_fields,
            builder: (_) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                UiText(
                  textHeading,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('deck-text-input'),
                  controller: deckText,
                  readOnly: busy || textEdit?['selection'] != null,
                  minLines: 2,
                  maxLines: 4,
                  decoration: InputDecoration(
                    hintText: tr(
                      context,
                      textEdit?['action'] == 'edit_notes'
                          ? 'Заметки к слайду'
                          : 'Текст на слайде',
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: () => finishText(false),
                      child: const UiText('Отмена'),
                    ),
                    FilledButton(
                      onPressed: textEdit != null && !busy
                          ? () => finishText(true)
                          : null,
                      child: const UiText('Применить'),
                    ),
                  ],
                ),
                if (textEdit != null && textEdit!['action'] != 'edit_notes')
                  DeckTextFormat(
                    selected: formatRange != null,
                    base: baseFormat,
                    patch: formatPatch,
                    onChange: busy ? null : changeFormat,
                  ),
              ],
            ),
          ),
          EditorTool(
            'Текстовые объекты',
            Icons.list_alt,
            children: [
              for (final shape
                  in (slides[index]['shapes'] as List? ?? []).where(
                    (x) => x['editableText'] == true,
                  ))
                EditorTool(
                  shape['text']?.toString() ?? tr(context, 'Текст'),
                  localize: false,
                  Icons.text_fields,
                  onPressed: busy
                      ? null
                      : () =>
                            changeText(shape as Map),
                ),
            ],
          ),
          EditorTool(
            'Удалить слайд',
            Icons.delete_outline,
            onPressed: !busy && slides.length > 1 ? removeSlide : null,
          ),
        ],
      },
      exclude: {'Текст'},
      overrides: {
        'Изображение': EditorTool('Изображение', Icons.image_outlined,
          builder: (_) => PicturePanel(
            key: ValueKey((data,index)),
            apply: busy || slides.isEmpty || slides[index]['canAddShape'] == false
                ? null : (request) => insertShape(request: request),
          ),
        ),
        'Макет': EditorTool(
          'Макет', Icons.dashboard_outlined,
          builder: (_) => Column(children: [
            const UiText('Вставить слайд после текущего'),
            if (layouts.isEmpty) const UiText('В файле нет макетов'),
            for (var i = 0; i < layouts.length; i++)
              ListTile(
                title: Text((layouts[i]['name'] as String? ?? '').trim().isEmpty
                    ? '${tr(context, 'Макет')} ${i + 1}' : layouts[i]['name'] as String),
                onTap: busy || slides.length >= 256 ? null
                    : () => changeSlides('insert_layout', layout: layouts[i]['id'] as int),
              ),
          ]),
        ),
        'Режим докладчика': EditorTool(
          'Режим докладчика', Icons.co_present_outlined,
          onPressed: busy || slides.isEmpty ? null : () => present(speaker: true),
        ),
        'С начала': EditorTool(
          'С начала', Icons.slideshow,
          onPressed: busy || slides.isEmpty ? null : () => present(fromStart: true),
        ),
        'С текущего': EditorTool(
          'С текущего', Icons.play_arrow,
          onPressed: busy || slides.isEmpty ? null : () => present(),
        ),
        'Просмотр': EditorTool(
          'Просмотр', Icons.preview_outlined,
          onPressed: busy || slides.isEmpty ? null : () => present(preview: true),
        ),
        'Скрыть слайд': EditorTool(
          slides.isNotEmpty && slides[index]['hidden'] == true
              ? 'Показать слайд' : 'Скрыть слайд',
          slides.isNotEmpty && slides[index]['hidden'] == true
              ? Icons.visibility : Icons.visibility_off_outlined,
          onPressed: busy || slides.isEmpty ? null :
              () => changeSlides('slide_visibility', hidden: slides[index]['hidden'] != true),
        ),
        'Переход слайда': EditorTool(
          'Переход слайда', Icons.animation,
          children: [
            for (final (effect, label, icon) in const [
              ('none', 'Без перехода', Icons.block),
              ('fade', 'Плавное появление', Icons.gradient),
              ('push', 'Сдвиг', Icons.arrow_back),
              ('wipe', 'Стирание', Icons.view_sidebar_outlined),
            ])
              EditorTool(
                label,
                slides.isNotEmpty && (slides[index]['transition'] ?? 'none') == effect
                    ? Icons.check : icon,
                children: [
                  EditorTool(
                    'Только этот слайд', Icons.crop_landscape,
                    onPressed: busy || slides.isEmpty ? null :
                        () => changeSlides('slide_transition', effect: effect),
                  ),
                  EditorTool(
                    'Все слайды', Icons.copy_all,
                    onPressed: busy || slides.isEmpty ? null :
                        () => changeSlides('slide_transition', effect: effect,
                            first: 0, last: slides.length - 1),
                  ),
                ],
              ),
          ],
        ),
        'Найти и заменить': EditorTool(
          'Найти и заменить',
          Icons.find_replace,
          builder: (_) => BatchReplacePanel(
            onApply: busy || slides.isEmpty ? null :
                (values) => changeSlides('replace_text', replacement: values),
          ),
        ),
        'Формат объекта': fillTool(),
        'Таблицы и медиа': EditorTool('Таблицы и медиа', Icons.table_chart_outlined,
          builder: tablePanel),
        'Тема': themeTool(),
        'Образцы и размер': masterTool(),
        'Анимация объекта': animationTool(),
        'Фон слайда': fillTool(background: true),
        'Удалить объект': EditorTool(
          'Удалить объект', Icons.delete_outline,
          onPressed: !busy && objectEditing && selectedShape?['canDelete'] == true
              ? deleteObject : null,
        ),
        'Дублировать объект': EditorTool(
          'Дублировать объект',
          Icons.copy_all,
          onPressed: !busy && objectEditing && selectedShape?['canDuplicate'] == true &&
                  slides[index]['canAddShape'] != false
              ? () => insertShape(source: selectedObject)
              : null,
        ),
        'Дублировать': EditorTool(
          'Дублировать слайд',
          Icons.copy_outlined,
          onPressed: !busy && slides.length < 256 ? () => changeSlides('duplicate_slide') : null,
        ),
        'Заметки': EditorTool(
          'Заметки',
          Icons.speaker_notes_outlined,
          onPressed: busy ? null : editNotes,
        ),
        'Масштаб': EditorTool(
          'Масштаб',
          Icons.zoom_in,
          children: [
            EditorTool(
              reading.value == ReadingMode.continuous
                  ? 'По ширине страницы'
                  : 'Весь слайд',
              Icons.fit_screen,
              onPressed: () {
                stripViewport.currentState?.fitWidth();
                slideTransform.value = Matrix4.identity();
              },
            ),
          ],
        ),
        'Порядок слайдов': EditorTool(
          'Порядок слайдов',
          Icons.reorder,
          children: [
            EditorTool(
              'На один слайд выше',
              Icons.arrow_upward,
              onPressed: !busy && index > 0 ? () => changeSlides('move_slide', target: index - 1) : null,
            ),
            EditorTool(
              'На один слайд ниже',
              Icons.arrow_downward,
              onPressed: !busy && index + 1 < slides.length
                  ? () => changeSlides('move_slide', target: index + 1)
                  : null,
            ),
            EditorTool(
              'Переместить слайд или диапазон',
              Icons.my_location,
              builder: (_) => DocumentRangePanel(
                key: ObjectKey(data),
                slides: true,
                current: index,
                count: slides.length,
                disabled: busy || slides.length < 2,
                move: (first, last, to) => changeSlides(
                  'move_slide', target: to, first: first, last: last,
                ),
              ),
            ),
            EditorTool(
              'Копирование и разворот диапазона',
              Icons.copy_all_outlined,
              builder: (_) => DocumentRangePanel(
                key: ObjectKey(data),
                slides: true,
                current: index,
                count: slides.length,
                actions: [
                  (
                    label: 'Обратный порядок слайдов',
                    icon: Icons.swap_vert,
                    onPressed: busy || slides.length < 2 ? null : (first, last) =>
                        changeSlides('reverse_slides', first: first, last: last),
                  ),
                  (
                    label: 'Дублировать слайды',
                    icon: Icons.copy_all_outlined,
                    onPressed: busy || slides.length >= 256 ? null : (first, last) =>
                        changeSlides('duplicate_slide', first: first, last: last),
                  ),
                ],
              ),
            ),
            EditorTool(
              'В начало',
              Icons.first_page,
              onPressed: !busy && index > 0 ? () => changeSlides('move_slide', target: 0) : null,
            ),
            EditorTool(
              'В конец',
              Icons.last_page,
              onPressed: !busy && index + 1 < slides.length
                  ? () => changeSlides('move_slide', toEnd: true)
                  : null,
            ),
          ],
        ),

        'Новый слайд': EditorTool(
          'Новый слайд',
          Icons.add,
          onPressed: busy ? null : newSlide,
        ),
        'Текстовый блок': EditorTool(
          'Текстовый блок',
          Icons.text_fields,
          onPressed: busy ? null : insertText,
        ),
        'Фигура': EditorTool(
          'Фигура',
          Icons.category_outlined,
          children: [
            for (final (label, icon, preset) in const [
              ('Прямоугольник', Icons.rectangle_outlined, 'rect'),
              (
                'Скруглённый прямоугольник',
                Icons.rounded_corner_outlined,
                'roundRect',
              ),
              ('Овал', Icons.circle_outlined, 'ellipse'),
            ])
              EditorTool(
                label,
                icon,
                onPressed: busy || slides[index]['canAddShape'] == false
                    ? null
                    : () => insertShape(preset: preset),
              ),
          ],
        ),
      },
    ),
  );

  @override
  Widget build(BuildContext context) {
    final enabled = engine != null;
    final compact = MediaQuery.sizeOf(context).height < 650;
    final opening = startupView(EditorKind.slides, loaded: loaded);
    if (opening != null) return opening;
    return UnsavedChangesGuard(
      interceptBack: toolsExpanded,
      onInterceptBack: () => toolPanel.currentState?.handleBack(),
      onDiscard: widget.draft?.discard,
      dirty: modified || textDraftDirty,
      busy: busy,
      child: Scaffold(
        bottomNavigationBar: loaded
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
                      ? (modified || textDraftDirty
                            ? 'PPTX · есть изменения${tr(context, widget.draft?.status ?? '')}'
                            : 'PPTX · на устройстве')
                      : 'Rust недоступен',
                  color: EditorKind.slides.tint,
                ),
                actions: [
                  EditorFileMenu(
                    onShare: data != null && !restoringDraft && canShareDocument(widget.files)
                        ? () => exportCopy(EditorExport.share) : null,
                    onInfo: data != null && !restoringDraft
                        ? fileInformation : null,
                    onExportFormat: data != null && !restoringDraft && engine is FormatExportDocuments
                        ? () => exportCopy(EditorExport.format) : null,
                    onExportPdf: data != null && !restoringDraft && engine is PdfExportDocuments
                        ? exportCopy : null,
                    bookmarks: loaded && slides.isNotEmpty && !busy
                        ? (current: _bookmarkPlace, jump: _jumpToBookmark)
                        : null,
                    busy: busy,
                    copyLabel: 'Сохранить копию PPTX',
                    onSave: loaded && !busy ? save : null,
                  ),
                ],
              ),
        body: EditorSurface(
          busy: busy,
          child: !enabled
              ? const Center(
                  child: UiText('DeckCraft Rust недоступен на этом устройстве'),
                )
              : !loaded
              ? const EditorLoadError()
              : Column(
                  children: [
                    Expanded(child: readingCanvas()),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 4,
                      ),
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          const key = Key('deck-object-editing');
                          final label = objectEditing
                              ? 'Готово'
                              : 'Правка объектов';
                          final icon = Icon(
                            objectEditing ? Icons.check : Icons.open_with,
                          );
                          final onPressed = busy ? null : toggleObjectEditing;
                          final textScale =
                              MediaQuery.textScalerOf(context).scale(14) / 14;
                          return Row(
                            children: [
                              Expanded(
                                child: UiText(
                                  'Слайд ${index + 1} из ${slides.length}',
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ),
                              if (objectEditing) ...[
                                objectAlignmentMenu(),
                                objectOrderMenu(),
                              ],
                              if (constraints.maxWidth <
                                  (objectEditing ? 320 : 260) * textScale)
                                IconButton(
                                  key: key,
                                  tooltip: tr(context, label),
                                  onPressed: onPressed,
                                  icon: icon,
                                )
                              else
                                TextButton.icon(
                                  key: key,
                                  onPressed: onPressed,
                                  icon: icon,
                                  label: UiText(label),
                                ),
                            ],
                          );
                        },
                      ),
                    ),
                    if (!compact && !toolsExpanded)
                      Container(
                        height: 112,
                        color: Theme.of(context).colorScheme.surfaceContainer,
                        child: ListView.builder(
                          scrollDirection: Axis.horizontal,
                          itemCount: slides.length,
                          itemBuilder: (c, i) {
                            final selected = i == index;
                            return GestureDetector(
                              onTap: busy ? null : () => selectSlide(i),
                              child: Container(
                                width: 138,
                                margin: const EdgeInsets.all(5),
                                padding: const EdgeInsets.all(5),
                                decoration: BoxDecoration(
                                  border: Border.all(
                                    color: selected
                                        ? Colors.deepOrange
                                        : Colors.grey,
                                    width: selected ? 2 : 1,
                                  ),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Column(
                                  children: [
                                    Expanded(
                                      child: Container(
                                        decoration: BoxDecoration(
                                          color: DocumentColors.of(c).paper,
                                        ),
                                        alignment: Alignment.center,
                                        clipBehavior: Clip.hardEdge,
                                        child: IgnorePointer(
                                          child: slideCanvas(slideIndex: i),
                                        ),
                                      ),
                                    ),
                                    Row(
                                      mainAxisAlignment: MainAxisAlignment.center,
                                      children: [
                                        if (slides[i]['hidden'] == true)
                                          Icon(Icons.visibility_off_outlined, size: 14,
                                              semanticLabel: tr(c, 'Скрытый слайд')),
                                        Text((i + 1).toString(),
                                            style: const TextStyle(fontSize: 14)),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                  ],
                ),
        ),
      ),
    );
  }

  Widget readingCanvas() {
    if (!objectEditing && reading.value == ReadingMode.continuous) {
      return ContinuousPages(
        key: stripViewport,
        sizes: slideSizes,
        page: index,
        enabled: !busy,
        onPageChanged: selectSlide,
        pageBuilder: (_, slide, view) => RepaintBoundary(
          child: slideCanvas(slideIndex: slide, allowEdit: true),
        ),
      );
    }
    return LayoutBuilder(
      builder: (_, box) {
        final viewport = box.biggest;
        final width = math.max(
          1.0,
          math.min(viewport.width - 24, (viewport.height - 24) * pageW / pageH),
        );
        final height = width * pageH / pageW;
        final frame = Rect.fromCenter(
          center: viewport.center(Offset.zero),
          width: width,
          height: height,
        );
        final slide = Center(
          child: SizedBox(
            width: width,
            height: height,
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(color: Colors.black12),
                boxShadow: const [
                  BoxShadow(color: Colors.black26, blurRadius: 8),
                ],
              ),
              child: slideCanvas(),
            ),
          ),
        );
        if (objectEditing) return IgnorePointer(ignoring: busy, child: slide);
        return IgnorePointer(
          ignoring: busy,
          child: PageTurnGesture(
            key: ValueKey(index),
            axis: reading.value.swipeAxis,
            canTurn: (delta) => canTurnAtEdge(
              slideTransform,
              frame,
              viewport,
              reading.value.swipeAxis,
              delta,
            ),
            onTurn: (delta) => selectSlide(index + delta),
            child: InteractiveViewer(
              key: const Key('deck-viewport'),
              transformationController: slideTransform,
              alignment: Alignment.topLeft,
              minScale: 1,
              maxScale: 4,
              child: slide,
            ),
          ),
        );
      },
    );
  }
}


class _SlideShow extends StatefulWidget {
  final bool speaker;
  const _SlideShow({
    required this.speaker,
    required this.slides,
    required this.order,
    required this.first,
    required this.buildSlide,
  });
  final List<Map<String, dynamic>> slides;
  final List<int> order;
  final int first;
  final Widget Function(int, int?) buildSlide;

  @override
  State<_SlideShow> createState() => _SlideShowState();
}

class _SlideShowState extends State<_SlideShow> {
  late int position = widget.first;
  int? previous;
  double drag = 0;
  bool controls = true;

  int step = 0;
  int get count =>
      (widget.slides[widget.order[position]]['entrances'] as List?)?.length ??
      0;

  void advance(int direction) {
    if (direction > 0 && step < count || direction < 0 && step > 0) {
      setState(() => step += direction);
      return;
    }
    go(position + direction);
  }

  void go(int next) {
    if (next < 0 || next >= widget.order.length || next == position) return;
    setState(() {
      previous = widget.order[position];
      step = next < position
          ? (widget.slides[widget.order[next]]["entrances"] as List?)?.length ??
                0
          : 0;
      position = next;
    });
  }

  KeyEventResult keyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowRight:
      case LogicalKeyboardKey.pageDown:
      case LogicalKeyboardKey.space:
        advance(1);
      case LogicalKeyboardKey.arrowLeft:
      case LogicalKeyboardKey.pageUp:
        advance(-1);
      case LogicalKeyboardKey.home:
        go(0);
      case LogicalKeyboardKey.end:
        go(widget.order.length - 1);
      case LogicalKeyboardKey.escape:
        Navigator.of(context).pop();
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Widget speakerFrame(int slide) {
    final notes = widget.slides[slide]['notes'] as String?;
    final next = position + 1;
    return Column(children: [
      Expanded(child: IgnorePointer(child: frame(slide))),
      Expanded(child: Material(
        child: ListView(
          key: ValueKey(('speaker', slide)),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 68),
          children: [
            if (notes == null) const UiText('Заметки недоступны')
            else if (notes.trim().isEmpty) const UiText('Нет заметок')
            else Text(notes),
            if (next < widget.order.length) ...[
              const Divider(),
              const UiText('Следующий слайд'),
              SizedBox(height: 130, child: Center(
                child: IgnorePointer(child: widget.buildSlide(widget.order[next],null)),
              )),
            ],
          ],
        ),
      )),
    ]);
  }

  Widget frame(int slide) {
    final info = widget.slides[slide], effect = info['transition'];
    final current = Center(
      key: ValueKey(('deck-show-slide', slide)),
      child: widget.buildSlide(slide,step),
    );
    if (MediaQuery.disableAnimationsOf(context) ||
        !const {'fade', 'push', 'wipe'}.contains(effect)) {
      return current;
    }
    final ms = (info['durationMs'] as int? ?? 0).clamp(0, 2500);
    final old = previous == null ? null : Center(child: widget.buildSlide(previous!,null));
    return ClipRect(
      child: TweenAnimationBuilder<double>(
        key: ValueKey(slide),
        tween: Tween(begin: 0.0, end: 1.0),
        duration: Duration(milliseconds: ms),
        child: current,
        builder: (_, t, child) => Stack(
          fit: StackFit.expand,
          children: [
            if (t < 1 && old != null)
              FractionalTranslation(
                translation: Offset(effect == 'push' ? -t : 0, 0), child: old,
              ),
            switch (effect) {
              'wipe' => ClipRect(clipper: _Reveal(t), child: child),
              'push' => FractionalTranslation(translation: Offset(1 - t, 0), child: child),
              _ => Opacity(opacity: t, child: child),
            },
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final slide = widget.order[position];
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Focus(
          autofocus: true,
          onKeyEvent: keyEvent,
          child: Stack(
            fit: StackFit.expand,
            children: [
              GestureDetector(
                key: const Key('deck-show'),
                behavior: HitTestBehavior.opaque,
                onTapUp: (d) {
                  final screen = MediaQuery.sizeOf(context);
                  final edges = MediaQuery.paddingOf(context);
                  final x = d.localPosition.dx / (screen.width - edges.horizontal);
                  if (x < 0.3) {
                    advance(-1);
                  } else if (x > 0.7) {
                    advance(1);
                  } else {
                    setState(() => controls = !controls);
                  }
                },
                onHorizontalDragStart: (_) => drag = 0,
                onHorizontalDragUpdate: (d) => drag += d.delta.dx,
                onHorizontalDragEnd: (d) {
                  final dx = drag.abs() >= 24 ? drag : (d.primaryVelocity ?? 0) / 12;
                  if (dx.abs() >= 24) advance(dx < 0 ? 1 : -1);
                },
                child: widget.speaker ? speakerFrame(slide) : IgnorePointer(child: frame(slide)),
              ),
              if (controls)
                Align(
                  alignment: Alignment.bottomCenter,
                  child: Material(
                    borderRadius: BorderRadius.circular(24),
                    color: Colors.black54,
                    textStyle: const TextStyle(color: Colors.white),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          color: Colors.white, disabledColor: Colors.white38,
                          tooltip: tr(context, 'Предыдущий слайд'),
                          onPressed: position > 0 || step > 0 ? () => advance(-1) : null,
                          icon: const Icon(Icons.chevron_left),
                        ),
                        Flexible(child: UiText('Слайд ${slide + 1} из ${widget.slides.length}')),
                        IconButton(
                          color: Colors.white, disabledColor: Colors.white38,
                          tooltip: tr(context, 'Следующий слайд'),
                          onPressed: position + 1 < widget.order.length || step < count ? () => advance(1) : null,
                          icon: const Icon(Icons.chevron_right),
                        ),
                        IconButton(
                          color: Colors.white,
                          tooltip: tr(context, 'Завершить показ'),
                          onPressed: () => Navigator.of(context).pop(),
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Reveal extends CustomClipper<Rect> {
  const _Reveal(this.progress);
  final double progress;
  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, progress * size.width, size.height);
  @override
  bool shouldReclip(_Reveal oldClipper) => oldClipper.progress != progress;
}

// Keep mounted images stable even as thumbnails evict older cache entries.
class _DeckPicture extends StatefulWidget {
  const _DeckPicture({
    required this.source,
    required this.thumbnail,
    required this.load,
  });

  final (List<Map<String, dynamic>>, int, int) source;
  final bool thumbnail;
  final Future<Uint8List?> Function() load;

  @override
  State<_DeckPicture> createState() => _DeckPictureState();
}

class _DeckPictureState extends State<_DeckPicture> {
  late Future<Uint8List?> image = widget.load();

  @override
  void didUpdateWidget(_DeckPicture oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.source != oldWidget.source) image = widget.load();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List?>(
    future: image,
    builder: (context, snapshot) {
      // FutureBuilder can retain the previous file's data during a reload.
      final bytes = snapshot.connectionState == ConnectionState.done
          ? snapshot.data
          : null;
      if (bytes == null) {
        return const Center(
          child: Icon(Icons.image_outlined, color: Colors.black26, size: 18),
        );
      }
      return Image.memory(
        bytes,
        fit: BoxFit.cover,
        cacheWidth: widget.thumbnail ? 256 : 1200,
        gaplessPlayback: false,
        errorBuilder: (_, _, _) => const Center(
          child: Icon(Icons.broken_image_outlined, color: Colors.black26),
        ),
      );
    },
  );
}
