import '../capture/capture_platform.dart';
import '../capture/capture_screen.dart';
import '../native/grid_clipboard.dart';
import '../platform/application_storage.dart';
import '../platform/stored_choice.dart';
import '../platform/document_files.dart';
import '../platform/incoming_documents.dart';
import '../native/pdf_page_renderer.dart';
import '../workspace/document_picker.dart';
import '../l10n/app_strings.dart';
import '../workspace/draft_store.dart';
import 'theme_settings.dart';
import 'open_files.dart';
import '../platform/document_origin.dart';
import '../workspace/live_document.dart';
import 'workspace_settings.dart';
import '../updates/app_updates.dart';

import 'dart:io';
import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../native/imported_filename.dart';
import '../native/native_deck_screen.dart';
import '../native/native_grid_screen.dart';
import '../native/native_pdf_screen.dart';
import '../native/native_word_screen.dart';
import '../workspace/editor_kind.dart';
import '../workspace/editor_launch.dart';
import '../workspace/workspace_store.dart';
import 'office_theme.dart';
import 'transient_notice.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    this.appearance,
    this.workspace,
    this.drafts,
    this.storage = const AndroidApplicationStorage(),
    this.files = const MobileDocumentFiles(),
    this.saveData = MobileDocumentFiles.saveData,
    this.pdfRenderer,
    this.clipboard,
    this.incoming,
    this.updates,
  });
  final ThemeSettings? appearance;
  final WorkspaceStore? workspace;
  final DraftStore? drafts;
  final ApplicationStorage storage;
  final DocumentFiles files;
  final SaveDocumentData saveData;
  final PdfPageRenderer? pdfRenderer;
  final GridClipboard? clipboard;
  final IncomingDocuments? incoming;
  final AppUpdates? updates;
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

enum _WorkspaceSection {
  home('Главная', Icons.home_outlined),
  files('Файлы', Icons.folder_outlined),
  favorites('Избранное', Icons.star_border),
  settings('Настройки', Icons.settings_outlined);

  const _WorkspaceSection(this.label, this.icon);
  final String label;
  final IconData icon;
}

enum _FileOrder {
  newest('Сначала новые'),
  oldest('Сначала старые'),
  name('По имени');

  const _FileOrder(this.label);
  final String label;
}

class _HomeScreenState extends State<HomeScreen> {
  late final WorkspaceStore store =
      widget.workspace ?? WorkspaceStore(storage: widget.storage);
  late final recoveryStore =
      widget.drafts ?? DraftStore(storage: widget.storage);
  final search = TextEditingController();
  _WorkspaceSection section = _WorkspaceSection.home;
  EditorKind? filter;
  late final _fileOrder = StoredChoice<_FileOrder>(
    initial: _FileOrder.newest,
    storage: widget.storage,
    fileName: 'file-order.json',
    field: 'order',
    options: {for (final order in _FileOrder.values) order.name: order},
  );
  bool _selecting = false;
  bool _historyBusy = false;
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _historyNotice;
  final _selected = <String>{};
  bool get _showingRecents =>
      section == _WorkspaceSection.home && search.text.trim().isEmpty;
  List<WorkspaceFile> get _visibleFiles {
    final query = search.text.trim().toLowerCase();
    final recents = _showingRecents;
    final ordering =
        section == _WorkspaceSection.files ||
            section == _WorkspaceSection.favorites
        ? _fileOrder.value
        : _FileOrder.newest;
    final files = store.files;
    if (ordering == _FileOrder.newest &&
        section != _WorkspaceSection.favorites &&
        !recents &&
        filter == null &&
        query.isEmpty) {
      return files;
    }
    final ordered = ordering == _FileOrder.oldest ? files.reversed : files;
    final matches = ordered.where(
      (file) =>
          (filter == null || file.kind == filter) &&
          (section != _WorkspaceSection.favorites || file.favorite) &&
          (!recents || file.recent) &&
          (query.isEmpty || file.name.toLowerCase().contains(query)),
    );
    return ordering == _FileOrder.name
        ? _filesByName(matches)
        : matches.toList();
  }

  List<WorkspaceFile> _filesByName(Iterable<WorkspaceFile> files) {
    final names =
        [
          for (final file in files)
            (key: file.name.toLowerCase().replaceAll('ё', 'е'), file: file),
        ]..sort((a, b) {
          final byName = a.key.compareTo(b.key);
          if (byName != 0) return byName;
          final byDate = b.file.modified.compareTo(a.file.modified);
          return byDate != 0 ? byDate : a.file.id.compareTo(b.file.id);
        });
    return names.map((entry) => entry.file).toList();
  }

  int _editors = 0;
  bool Function(Future<void> Function())? _switchActive;
  bool get opening => _editors > 0;
  late final incoming = widget.incoming ?? AndroidIncomingDocuments();
  @override
  void initState() {
    super.initState();
    _fileOrder.addListener(refresh);
    unawaited(_fileOrder.load());
    store.addListener(refresh);
    recoveryStore.addListener(refresh);
    final ready = Future.wait([
      if (!recoveryStore.loaded) recoveryStore.load(),
      if (!store.loaded) store.load(),
    ]);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_recoverCapture(ready));
      incoming.start(
        (document) async {
          await ready;
          if (!mounted) return;
          Future<void> incomingFile() => open(
            document.kind,external:true,origin:document.source,writable:document.writable,
            launch: EditorLaunch(bytes: document.bytes, name: document.name),
          );
          if(_switchActive?.call(incomingFile)!=true) unawaited(incomingFile());
        },
        (_) => message(
          'Не удалось открыть файл. Проверьте формат и размер (до 64 МБ).',
        ),
      );
    });
  }

  void refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    incoming.dispose();
    _fileOrder.dispose();
    store.removeListener(refresh);
    recoveryStore.removeListener(refresh);
    if (widget.drafts == null) recoveryStore.dispose();
    if (widget.workspace == null) store.dispose();
    search.dispose();
    super.dispose();
  }

  void message(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: UiText(text)));
    }
  }

  void _dismissHistoryNotice() {
    if (_historyNotice == null) return;
    _historyNotice = null;
    ScaffoldMessenger.of(context).removeCurrentSnackBar();
  }

  Future<void> open(
    EditorKind kind, {
    EditorLaunch? launch,
    WorkspaceFile? entry,
    DraftInfo? recovered,
    bool external = false,
    String? origin,
    bool writable = false,
  }) async {
    if (opening && !external) return;
    setState(() => _editors++);
    DraftSession? session;
    RecoveredDraft? saved;
    Future<void> Function()? next;
    bool closeTab = false;
    try {
      if (recovered != null) {
        saved = await recoveryStore.read(recovered.id);
        launch = EditorLaunch(
          bytes: saved.bytes,
          name: saved.info.name,
          recovery: saved.editor,
        );
      }
      if (entry != null) {
        launch = EditorLaunch.file(
          name: entry.name,
          read: () => store.read(entry),
        );
      }
      if (!mounted) return;
      final earlier = entry ?? store.bySource(origin,kind) ?? store.find(saved?.info.workspaceId);
      final canonical = launch?.name?.toLowerCase().endsWith('.${kind.extension}') ?? false;
      final live = LiveDocument(store,kind,id:earlier?.id,
        source:origin ?? entry?.source,
        writable:writable && canonical && kind != EditorKind.djvu,
        onDetached:()=>message('Исходник изменился или недоступен. Правки сохранены в приложении.'));
      live.position=earlier?.position ?? const {};
      session = DraftSession(
        recoveryStore, kind, recovered:saved,workspaceId:live.id,
        live:live,delay:const Duration(milliseconds:180),
        onError:()=>message('Не удалось сохранить изменения. Сохраните копию через меню файла.'),
      );
      void documentChanged() {
        // Brand new documents have no external destination until Save As.
        live.source=null;
        live.writable=false;
        live.id=null;
        session?.workspaceId=null;
      }
      Future<void> remember(Uint8List bytes,String name) async {
        if(live.ready)return;
        // A provider can give a binary Office file a modern extension.
        // Never send converted bytes back to the original container.
        if (launch?.name != name) live.writable=false;
        await live.start(bytes,name,existing:entry);
        session?.workspaceId=live.id;
      }

      final screen = switch (kind) {
        EditorKind.word => NativeWordScreen(
          storage: widget.storage,
          launch: launch,
          onRemember: remember,
          onDocumentChanged: documentChanged,
          draft: session,
          files: widget.files,
        ),
        EditorKind.excel => NativeGridScreen(
          clipboard: widget.clipboard,
          launch: launch,
          onRemember: remember,
          onDocumentChanged: documentChanged,
          draft: session,
          files: widget.files,
        ),
        EditorKind.slides => NativeDeckScreen(
          storage: widget.storage,
          launch: launch,
          onRemember: remember,
          onDocumentChanged: documentChanged,
          draft: session,
          files: widget.files,
        ),
        EditorKind.djvu => NativePdfScreen(
          djvu: true,
          draft: session,
          storage: widget.storage,
          launch: launch,
          onRemember: remember,
          onDocumentChanged: documentChanged,
          files: widget.files,
          saveData: widget.saveData,
        ),
        EditorKind.pdf => NativePdfScreen(
          storage: widget.storage,
          renderer: widget.pdfRenderer,
          launch: launch,
          onRemember: remember,
          onDocumentChanged: documentChanged,
          draft: session,
          files: widget.files,
          saveData: widget.saveData,
        ),
      };
      final current=session;
      void leave({Future<void> Function()? then,bool close=false}) {
        if (!mounted) return;
        next=then;
        closeTab=close;
        Navigator.of(context).maybePop();
      }
      void replace(Future<void> Function() task)=>leave(then:task);
      final route=MaterialPageRoute<void>(builder:(editorContext)=>EditorWorkspace(
        store:store,draft:current,
        pick:()=>pickFile(kind,replace:replace),
        pickAny:()=>chooseKind(replace:replace),
        create:()=>leave(then:()=>open(kind,launch:const EditorLaunch(create:true))),
        closeFile:()=>leave(close:true),
        switchFile:(file)=>leave(then:()=>open(file.kind,entry:store.find(file.id)??file)),
        child:screen,
      ));
      _dismissHistoryNotice();
      if (!mounted)return;
      final previousSwitch=_switchActive;
      _switchActive=(task){
        if(!route.isCurrent || !live.ready)return false;
        replace(task);
        return true;
      };
      await Navigator.of(context).push(route);
      _switchActive=previousSwitch;
      await route.completed;
      await current.close();
      if(closeTab && live.id!=null)await store.setTab(live.id!,open:false);
    } catch (_) {
      message(
        'Не удалось открыть рабочую копию. Попробуйте открыть исходный файл с устройства.',
      );
    } finally {
      await session?.close();
      if (mounted) setState(() => _editors--);
    }
    if(mounted && next!=null)await next!();
  }

  List<Widget> recoveryWidgets() => [
    if (recoveryStore.error != null)
      Padding(
        padding: const EdgeInsets.only(top: 12),
        child: UiText(recoveryStore.error!),
      ),
    if (recoveryStore.items.isNotEmpty) ...[
      const SizedBox(height: 20),
      const UiText(
        'Восстановить работу',
        style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
      ),
      const SizedBox(height: 12),
      for (final item in recoveryStore.items)
        Card(
          elevation: 0,
          child: ListTile(
            key: ValueKey('recovery-${item.id}'),
            minTileHeight: 76,
            leading: FormatIcon(kind: item.kind),
            title: Text(
              item.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: const UiText(
              'Локальный черновик · коснитесь, чтобы продолжить',
            ),
            onTap: opening ? null : () => open(item.kind, recovered: item),
            trailing: PopupMenuButton<String>(
              tooltip: tr(context, 'Действия с черновиком'),
              enabled: !opening,
              itemBuilder: (_) => [
                const PopupMenuItem(
                  value: 'delete',
                  child: UiText('Удалить черновик'),
                ),
              ],
              onSelected: (_) => deleteDraft(item),
            ),
          ),
        ),
    ],
  ];
  Future<void> deleteDraft(DraftInfo info) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const UiText('Удалить черновик?'),
        content: UiText(
          'Несохранённый ввод «${info.name}» будет удалён. Исходный файл останется на месте.',
        ),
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
    if (yes == true) {
      try {
        await recoveryStore.remove(info.id);
      } catch (_) {
        message('Не удалось удалить черновик.');
      }
    }
  }

  Future<void> chooseKind({void Function(Future<void> Function())? replace}) async {
    final kind = await showModalBottomSheet<EditorKind>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .8,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                UiText(
                  'Какой файл открыть?',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 16),
                for (final k in EditorKind.values)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      minTileHeight: 68,
                      leading: FormatIcon(kind: k),
                      title: UiText(k.label),
                      subtitle: UiText(k.openFormats),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => Navigator.pop(context, k),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    if (kind == null || !mounted) return;
    await pickFile(kind,replace:replace);
  }

  Future<void> pickFile(EditorKind kind,{void Function(Future<void> Function())? replace}) async {
    Future<void> deliver(Future<void> Function() task)async{
      if(replace!=null){replace(task);}else{await task();}
    }
    try {
      final service=widget.files;
      if (Platform.isAndroid && service is MobileDocumentFiles) {
        final uri=await service.pick(kind,keepUri:true);
        if(uri==null||!mounted)return;
        final item=await documentChannel.invokeMapMethod<String,dynamic>('openUri',{'uri':uri});
        if(item==null)return;
        final path=item['path'] as String;
        late final Uint8List bytes;
        try { bytes=await File(path).readAsBytes(); }
        finally {await documentChannel.invokeMethod<void>('release',{'path':path});}
        if(!mounted)return;
        final raw=item['name'] as String;
        final name=pickedFilename(raw,kind);
        await deliver(()=>open(kind,origin:uri,writable:item['writable']==true && raw==name,
            launch:EditorLaunch(bytes:bytes,name:name)));
        return;
      }
      final path = await pickDocument(kind, files: widget.files);
      if (path == null || !mounted) return;
      final file = File(path);
      if (await file.length() > 64 * 1024 * 1024) {
        message('Для этой версии выберите файл до 64 МБ.');
        return;
      }
      if (mounted) {
        await deliver(()=>open(
          kind,
          origin:service is DesktopDocumentFiles ? file.absolute.path : null,
          writable:service is DesktopDocumentFiles,
          launch: EditorLaunch.file(
            name: pickedFilename(path, kind),
            read: file.readAsBytes,
          ),
        ));
      }
    } catch (_) {
      message('Не удалось прочитать выбранный файл.');
    }
  }

  Future<void> _recoverCapture(Future<List<void>> ready) async {
    try {
      final photo = await recoverCapturePhoto();
      if (photo == null) return;
      await ready;
      if (mounted) await _openCapture(photo: photo);
    } catch (_) {
      message('Не удалось восстановить выбранное фото.');
    }
  }

  bool _captureOpen = false;

  Future<void> _openCapture({Uint8List? photo}) async {
    if (_captureOpen || opening) return;
    _captureOpen = true;
    _dismissHistoryNotice();
    ({EditorKind kind, Uint8List bytes, String name})? output;
    try {
      output = await showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        isDismissible: false,
        enableDrag: false,
        builder: (context) => FractionallySizedBox(
          heightFactor: .94,
          child: CaptureScreen(
            storage: widget.storage,
            recoveredPhoto: photo,
            saveData: widget.saveData,
            openFile: (kind, bytes, name) async {
              Navigator.pop(context, (kind: kind, bytes: bytes, name: name));
            },
          ),
        ),
      );
    } finally {
      _captureOpen = false;
    }
    if (mounted && output != null) {
      await open(output.kind, launch: EditorLaunch(bytes: output.bytes, name: output.name));
    }
  }

  void _endSelection() {
    _selecting = false;
    _selected.clear();
  }

  void selectSection(_WorkspaceSection value) {
    if (section != value) _dismissHistoryNotice();
    setState(() {
      section = value;
      _endSelection();
    });
  }

  void _toggleSelection(String id) => setState(() {
    _selecting = true;
    if (!_selected.add(id)) _selected.remove(id);
  });

  Future<void> _clearRecents() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const UiText('Очистить все недавние?'),
        scrollable: true,
        content: const UiText(
          'Записи исчезнут с главной страницы. Рабочие копии останутся во вкладке «Файлы». Избранное и черновики сохранятся.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const UiText('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const UiText('Очистить'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await _removeRecents(store.files.where((f) => f.recent).map((f) => f.id));
    }
  }

  Future<void> _removeRecents(Iterable<String> ids) async {
    if (_historyBusy) return;
    setState(() => _historyBusy = true);
    try {
      final removed = await store.setRecent(ids, false);
      if (!mounted) return;
      setState(_endSelection);
      if (removed.isNotEmpty &&
          _showingRecents &&
          ModalRoute.of(context)?.isCurrent != false) {
        final messenger = ScaffoldMessenger.of(context);
        messenger
          ..clearSnackBars()
          ..removeCurrentSnackBar();
        final notice = messenger.showSnackBar(
          transientNotice(
            'Убрано из недавних',
            duration: const Duration(seconds: 8),
            action: (label: 'Отменить', onPressed: () => _undoHistory(removed)),
          ),
        );
        _historyNotice = notice;
        unawaited(
          notice.closed.then((_) {
            if (mounted && identical(_historyNotice, notice)) {
              setState(() => _historyNotice = null);
            }
          }),
        );
      }
    } catch (_) {
      message('Не удалось изменить список недавних. Попробуйте ещё раз.');
    } finally {
      if (mounted) setState(() => _historyBusy = false);
    }
  }

  Future<void> _undoHistory(Set<String> ids) async {
    if (_historyBusy) return;
    setState(() => _historyBusy = true);
    try {
      await store.setRecent(ids, true);
    } catch (_) {
      message('Не удалось изменить список недавних. Попробуйте ещё раз.');
    } finally {
      if (mounted) setState(() => _historyBusy = false);
    }
  }

  Widget _fileHeader(bool searching) => Row(
    children: [
      Expanded(
        child: UiText(
          searching
              ? 'Результаты поиска'
              : section == _WorkspaceSection.favorites
              ? 'Избранное'
              : section == _WorkspaceSection.files
              ? 'Рабочие копии'
              : 'Недавние файлы',
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
        ),
      ),
      if (section == _WorkspaceSection.files ||
          section == _WorkspaceSection.favorites)
        PopupMenuButton<_FileOrder>(
          tooltip: tr(context, 'Сортировка файлов'),
          icon: const Icon(Icons.sort),
          enabled: store.loaded && store.files.isNotEmpty,
          initialValue: _fileOrder.value,
          onSelected: (order) async {
            if (!await _fileOrder.select(order)) {
              message('Не удалось сохранить сортировку. Повторите выбор.');
            }
          },
          itemBuilder: (_) => [
            for (final order in _FileOrder.values)
              CheckedPopupMenuItem(
                value: order,
                checked: order == _fileOrder.value,
                child: UiText(order.label),
              ),
          ],
        ),
      if (_showingRecents)
        PopupMenuButton<String>(
          tooltip: tr(context, 'Действия с недавними'),
          enabled:
              !_historyBusy &&
              !opening &&
              store.loaded &&
              store.error == null &&
              store.files.any((f) => f.recent),
          onSelected: (action) {
            if (action == 'clear') {
              _clearRecents();
            } else {
              setState(() {
                _endSelection();
                _selecting = true;
              });
            }
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'select', child: UiText('Выбрать документы')),
            PopupMenuItem(
              value: 'clear',
              child: UiText('Очистить все недавние'),
            ),
          ],
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final searching = search.text.trim().isNotEmpty;
    final colors = Theme.of(context).colorScheme;
    final settings = section == _WorkspaceSection.settings;
    return PopScope(
      canPop: !_selecting && !settings,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_selecting) {
          setState(_endSelection);
        } else if (settings) {
          selectSection(_WorkspaceSection.home);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          titleSpacing: 16,
          title: _selecting
              ? Semantics(
                  label: tr(context, 'Выбрано: ${_selected.length}'),
                  excludeSemantics: true,
                  child: Text(
                    '${_selected.length}',
                    key: const ValueKey('recent-selection-count'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                )
              : section != _WorkspaceSection.home
              ? UiText(section.label)
              : Row(
                  children: [
                    Image.asset(
                      'assets/branding/artofficecraft.png',
                      width: 40,
                      height: 40,
                      excludeFromSemantics: true,
                    ),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: UiText(
                        'Omnialldoc',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -.5,
                        ),
                      ),
                    ),
                  ],
                ),
          actions: [
            if (!_selecting && store.files.any((f)=>f.open))
              OpenFilesButton(store:store,enabled:!opening,onPick:chooseKind,
                onOpen:(file)=>open(file.kind,entry:file)),
            if (_selecting) ...[
              IconButton(
                tooltip: tr(context, 'Отмена выбора'),
                onPressed: _historyBusy ? null : () => setState(_endSelection),
                icon: const Icon(Icons.close),
              ),
              IconButton(
                tooltip: tr(context, 'Выбрать все'),
                onPressed: _historyBusy
                    ? null
                    : () => setState(() {
                        _selected.addAll(_visibleFiles.map((f) => f.id));
                      }),
                icon: const Icon(Icons.select_all),
              ),
              IconButton(
                tooltip: tr(context, 'Убрать из недавних'),
                onPressed: _historyBusy || _selected.isEmpty
                    ? null
                    : () => _removeRecents(_selected),
                icon: const Icon(Icons.playlist_remove),
              ),
            ],
            const SizedBox(width: 8),
          ],
        ),
        body: Row(
          children: [
            if (wide)
              SizedBox(
                width: 224,
                child: ColoredBox(
                  color: colors.surface,
                  child: ListView(
                    padding: const EdgeInsets.all(12),
                    children: [
                      for (final destination in _WorkspaceSection.values)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: ListTile(
                            minTileHeight: 56,
                            selected: section == destination,
                            selectedTileColor: colors.primaryContainer,
                            selectedColor: colors.onPrimaryContainer,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            leading: Icon(
                              destination.icon,
                              size: OfficeTheme.toolbarIconSize(context),
                            ),
                            title: UiText(destination.label),
                            onTap: () => selectSection(destination),
                          ),
                        ),
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        onPressed: opening ? null : _openCapture,
                        icon: const Icon(Icons.document_scanner_outlined),
                        label: const UiText('Распознавание'),
                      ),
                    ],
                  ),
                ),
              ),
            Expanded(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: settings ? 720 : 1100),
                  child: settings
                      ? WorkspaceSettings(
                          appearance: widget.appearance,
                          updates: widget.updates,
                          storage: widget.storage,
                        )
                      : CustomScrollView(
                          key: const PageStorageKey('workspace-scroll'),
                          slivers: [
                            SliverPadding(
                              padding: EdgeInsets.all(wide ? 32 : 20),
                              sliver: SliverMainAxisGroup(
                                slivers: [
                                  SliverList.list(
                                    children: _workspaceHeader(searching),
                                  ),
                                  _fileList(colors, searching),
                                  SliverList.list(
                                    children: _workspaceFooter(colors),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                ),
              ),
            ),
          ],
        ),
        bottomNavigationBar: wide ? null : bottomNav(context),
      ),
    );
  }

  List<Widget> _workspaceHeader(bool searching) => [
    TextField(
      controller: search,
      onChanged: (_) => setState(_endSelection),
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: tr(context, 'Найти файл'),
        prefixIcon: const Icon(Icons.search),
        suffixIcon: search.text.isEmpty
            ? null
            : IconButton(
                tooltip: tr(context, 'Очистить поиск'),
                onPressed: () => setState(() {
                  search.clear();
                  _endSelection();
                }),
                icon: const Icon(Icons.close),
              ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide.none,
        ),
      ),
    ),
    if (section == _WorkspaceSection.home && !searching) ...recoveryWidgets(),
    const SizedBox(height: 24),
    if (!searching && section == _WorkspaceSection.home) ...[
      const UiText(
        'Быстрый доступ',
        style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
      ),
      const SizedBox(height: 12),
      LayoutBuilder(
        builder: (context, constraints) {
          final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
          final width = constraints.maxWidth;
          final columns = width >= 940 * scale ? 5 : width >= 300 && scale <= 1.35 ? 2 : 1;
          const gap = 10.0;
          final cell = (width - gap * (columns - 1)) / columns;
          return Wrap(
            spacing: gap,
            runSpacing: gap,
            children: [
              for (final kind in EditorKind.values)
                SizedBox(
                  width: columns == 2 && kind == EditorKind.djvu ? width : cell,
                  child: _EditorCard(
                    key: ValueKey('quick-${kind.name}'),
                    kind: kind,
                    horizontal: columns == 1 || (columns == 2 && kind == EditorKind.djvu),
                    enabled: !opening,
                    onTap: kind == EditorKind.djvu
                        ? () => pickFile(kind)
                        : () => open(kind, launch: const EditorLaunch(create: true)),
                  ),
                ),
            ],
          );
        },
      ),
      const SizedBox(height: 28),
    ],
    _fileHeader(searching),
    const SizedBox(height: 10),
    Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        onPressed: opening ? null : chooseKind,
        icon: const Icon(Icons.folder_open_outlined),
        label: const UiText('Открыть файл с устройства'),
      ),
    ),
    const SizedBox(height: 12),
    Wrap(
      spacing: 6,
      runSpacing: 4,
      children: [
        for (final k in <EditorKind?>[null, ...EditorKind.values])
          ChoiceChip(
            label: UiText(k?.label ?? 'Все'),
            showCheckmark: false,
            selected: filter == k,
            onSelected: (_) => setState(() {
              filter = k;
              _endSelection();
            }),
          ),
      ],
    ),
    const SizedBox(height: 16),
  ];

  List<Widget> _workspaceFooter(ColorScheme colors) => [
    if (store.error != null)
      Padding(
        padding: const EdgeInsets.only(top: 12),
        child: UiText(
          store.error!,
          style: TextStyle(fontSize: 14, color: colors.error),
        ),
      ),
    // Keep the last file reachable while the undo notice overlays the list.
    if (_historyNotice != null)
      SizedBox(height: OfficeTheme.touch + MediaQuery.textScalerOf(context).scale(36)),
  ];

  Widget _fileList(ColorScheme colors, bool searching) {
    if (!store.loaded) {
      return const SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: UiText('Загрузка файлов…', textAlign: TextAlign.center),
        ),
      );
    }
    final files = _visibleFiles;
    if (files.isNotEmpty) {
      return SliverList.builder(
        itemCount: files.length,
        findChildIndexCallback: (key) {
          final id = (key as ValueKey<String>).value.substring(
            'workspace-'.length,
          );
          final index = files.indexWhere((file) => file.id == id);
          return index < 0 ? null : index;
        },
        itemBuilder: (context, index) => _fileCard(files[index], colors),
      );
    }
    return SliverToBoxAdapter(
      child: Container(
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          children: [
            Icon(
              section == _WorkspaceSection.favorites
                  ? Icons.star_border
                  : Icons.folder_open_outlined,
              size: 36,
              color: colors.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            UiText(
              searching
                  ? 'Файлы не найдены'
                  : section == _WorkspaceSection.favorites
                  ? 'Здесь будут избранные файлы'
                  : _showingRecents
                  ? 'Недавних файлов пока нет'
                  : 'Ваш первый файл появится здесь',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            UiText(
              section == _WorkspaceSection.favorites
                  ? 'Нажмите звёздочку рядом с нужным файлом.'
                  : _showingRecents
                  ? 'Рабочие копии доступны во вкладке «Файлы».'
                  : 'Откройте документ с устройства или сохраните новый.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 15, color: colors.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }

  Widget _fileCard(WorkspaceFile file, ColorScheme colors) => Card(
    key: ValueKey('workspace-${file.id}'),
    margin: const EdgeInsets.only(bottom: 10),
    elevation: 0,
    color: colors.surface,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    child: Row(
      children: [
        Expanded(
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: opening || _historyBusy
                ? null
                : () {
                    if (_selecting) {
                      _toggleSelection(file.id);
                    } else {
                      open(file.kind, entry: file);
                    }
                  },
            onLongPress: !_showingRecents || opening || _historyBusy
                ? null
                : () => _toggleSelection(file.id),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 18, 4, 18),
              child: Row(
                children: [
                  FormatIcon(kind: file.kind),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          file.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        UiText(
                          '${file.kind.format} · ${file.modified.day}.${file.modified.month} · рабочая копия',
                          style: TextStyle(
                            fontSize: 14,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (_selecting)
          SizedBox(
            width: 48,
            height: 48,
            child: Checkbox(
              key: ValueKey('select-${file.id}'),
              semanticLabel: file.name,
              value: _selected.contains(file.id),
              onChanged: _historyBusy ? null : (_) => _toggleSelection(file.id),
            ),
          )
        else
          FavoriteFileButton(store: store, file: file),
        const SizedBox(width: 4),
      ],
    ),
  );

  Widget bottomNav(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final iconSize = OfficeTheme.toolbarIconSize(context);
    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    final labelStyle = theme.textTheme.labelSmall!.copyWith(
      fontSize: 12,
      fontWeight: MediaQuery.boldTextOf(context)
          ? FontWeight.w700
          : FontWeight.w600,
      letterSpacing: 0,
      height: 1.15,
    );
    return Material(
      color: colors.surface,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: colors.outlineVariant)),
        ),
        child: SafeArea(
          top: false,
          minimum: const EdgeInsets.fromLTRB(4, 6, 4, 8),
          child: LayoutBuilder(
            builder: (context, constraints) {
              const createWidth = OfficeTheme.touch + 4;
              const labelPadding = 4.0;
              final labelWidth =
                  (constraints.maxWidth - createWidth) /
                      _WorkspaceSection.values.length -
                  2 * labelPadding;
              final labels = {
                for (final item in _WorkspaceSection.values)
                  item: tr(context, item.label),
              };
              final showLabels = _WorkspaceSection.values.every((item) {
                final painter = TextPainter(
                  text: TextSpan(text: labels[item], style: labelStyle),
                  textDirection: textDirection,
                  textScaler: textScaler,
                  locale: locale,
                  maxLines: 1,
                )..layout();
                final fits = painter.width <= labelWidth;
                painter.dispose();
                return fits;
              });
              Widget destination(_WorkspaceSection item) {
                final selected = item == section;
                final label = labels[item]!;
                return Expanded(
                  child: Semantics(
                    label: label,
                    selected: selected,
                    button: true,
                    onTap: () => selectSection(item),
                    excludeSemantics: true,
                    child: Tooltip(
                      message: label,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(14),
                        splashFactory: NoSplash.splashFactory,
                        overlayColor: OfficeTheme.toolbarFeedback(
                          colors.onSurface,
                        ),
                        onTap: () => selectSection(item),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              height: OfficeTheme.touch,
                              child: Center(
                                child: Ink(
                                  width: iconSize + 18,
                                  height: iconSize + 8,
                                  decoration: BoxDecoration(
                                    color: selected
                                        ? colors.primaryContainer
                                        : null,
                                    borderRadius: BorderRadius.circular(24),
                                  ),
                                  child: Center(
                                    child: Icon(
                                      item.icon,
                                      size: iconSize,
                                      color: selected
                                          ? colors.onPrimaryContainer
                                          : colors.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            if (showLabels)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: labelPadding,
                                ),
                                child: RichText(
                                  textAlign: TextAlign.center,
                                  textScaler: textScaler,
                                  locale: locale,
                                  maxLines: 1,
                                  softWrap: false,
                                  text: TextSpan(
                                    text: label,
                                    style: labelStyle.copyWith(
                                      color: selected
                                          ? colors.onSurface
                                          : colors.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              }

              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  destination(_WorkspaceSection.home),
                  destination(_WorkspaceSection.files),
                  SizedBox(
                    width: createWidth,
                    height: OfficeTheme.touch,
                    child: Center(
                      child: IconButton.filled(
                        tooltip: tr(context, 'Распознавание'),
                        onPressed: opening ? null : _openCapture,
                        style:
                            IconButton.styleFrom(
                              backgroundColor: OfficeTheme.primary,
                              foregroundColor: Colors.white,
                              minimumSize: const Size.square(OfficeTheme.touch),
                              padding: EdgeInsets.zero,
                              iconSize: iconSize,
                              splashFactory: NoSplash.splashFactory,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ).copyWith(
                              overlayColor: OfficeTheme.toolbarFeedback(
                                Colors.white,
                              ),
                            ),
                        icon: const Icon(Icons.document_scanner_outlined),
                      ),
                    ),
                  ),
                  destination(_WorkspaceSection.favorites),
                  destination(_WorkspaceSection.settings),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class FormatIcon extends StatelessWidget {
  const FormatIcon({super.key, required this.kind});
  final EditorKind kind;
  @override
  Widget build(BuildContext context) => Container(
    width: 44,
    height: 44,
    decoration: BoxDecoration(
      color: kind.tint,
      borderRadius: BorderRadius.circular(10),
    ),
    child: Icon(kind.glyph, color: Colors.white, size: 24),
  );
}

class _EditorCard extends StatelessWidget {
  const _EditorCard({
    super.key,
    required this.kind,
    required this.onTap,
    required this.enabled,
    required this.horizontal,
  });
  final EditorKind kind;
  final VoidCallback onTap;
  final bool enabled, horizontal;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final book = kind == EditorKind.djvu;
    final icon = FormatIcon(kind: kind);
    final action = Icon(
      book ? Icons.folder_open_outlined : Icons.add,
      color: colors.onSurfaceVariant,
      size: 22,
    );
    final label = UiText(
      kind.label,
      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
    );
    return Material(
      color: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: horizontal
              ? Row(children: [
                  icon,
                  const SizedBox(width: 14),
                  Expanded(child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      label,
                      UiText(book ? 'Открыть книгу' : kind.description,
                          style: TextStyle(color: colors.onSurfaceVariant)),
                    ],
                  )),
                  action,
                ])
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [icon, const Spacer(), action]),
                    const SizedBox(height: 10),
                    SizedBox(
                      height: MediaQuery.textScalerOf(context).scale(17) * 1.55,
                      width: double.infinity,
                      child: FittedBox(
                        alignment: Alignment.centerLeft,
                        fit: BoxFit.scaleDown,
                        child: label,
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}
