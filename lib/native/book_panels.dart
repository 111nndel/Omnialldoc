part of 'book_screen.dart';

String _label(BuildContext context, BookInfo info, int i) {
  final name = info.chapters[i];
  return name.isEmpty || RegExp(r'^(Section|Chapter) \d+$').hasMatch(name)
      ? tr(context, 'Раздел ${i + 1}')
      : RegExp(r'^Page \d+$').hasMatch(name)
      ? tr(context, 'Страница ${i + 1}')
      : name;
}

extension _Panels on _BookScreenState {
  bool get _comic => _BookScreenState.kind.suffixFor(filename) == 'cbz';
  String get _contentsLabel => _comic ? 'Страницы' : 'Оглавление';

  Widget _controls() {
    final chapter = current.chapter;
    final progress = '${chapter + 1} / ${info!.chapters.length}';
    final tint = Theme.of(context).brightness == Brightness.dark
        ? const Color(0xffcbbab4)
        : _BookScreenState.kind.tint;
    return EditorToolPanel(
      key: panel,
      color: tint,
      onExpandedChanged: _expanded,
      undo: undo.isEmpty ? null : () => _restore(undo, redo),
      redo: redo.isEmpty ? null : () => _restore(redo, undo),
      sections: [
        EditorSection('Чтение', [
          EditorTool(
            _contentsLabel,
            Icons.toc_rounded,
            inline: true,
            builder: (context) => ListTile(
              leading: Icon(Icons.toc_rounded, color: tint),
              title: UiText(_contentsLabel),
              subtitle: Text(
                _comic
                    ? progress
                    : '$progress · ${_label(context, info!, chapter)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: loading ? null : _contents,
            ),
          ),
          if (!_comic) ...[
            EditorTool(
              'Найти в книге',
              Icons.search,
              builder: (_) => _Search(
                reader: reader,
                info: info!,
                onHit: (hit) =>
                    _go(hit.chapter, block: hit.block, highlight: true),
              ),
            ),
            EditorTool(
              'Вид текста',
              Icons.text_fields_rounded,
              builder: (_) => _appearance(),
            ),
          ],
        ]),
      ],
    );
  }

  Future<void> _contents() async {
    final chapter = current.chapter;
    final scroll = ScrollController(initialScrollOffset: chapter * 64);
    final index = await showModalBottomSheet<int>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => FractionallySizedBox(
        heightFactor: .78,
        child: Column(
          children: [
            UiText(
              _contentsLabel,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 20),
            ),
            Expanded(
              child: ListView.builder(
                controller: scroll,
                itemExtent: 64,
                itemCount: info!.chapters.length,
                itemBuilder: (context, i) => ListTile(
                  selected: chapter == i,
                  leading: Text('${i + 1}'),
                  title: Text(
                    _label(context, info!, i),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => Navigator.pop(context, i),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    scroll.dispose();
    if (index != null && mounted) await _go(index);
  }

  Widget _appearance() {
    Widget setting(
      String label,
      double value,
      double min,
      double max,
      int divisions,
      ValueChanged<double> update,
    ) => Row(
      children: [
        Expanded(child: UiText(label)),
        Expanded(
          child: Slider(
            value: value,
            min: min,
            max: max,
            divisions: divisions,
            label: value.toStringAsFixed(max == 2 ? 1 : 0),
            onChangeStart: (_) => beforeDrag = style,
            onChanged: (v) => _reflow(() => update(v)),
            onChangeEnd: (_) => _finishDrag(),
          ),
        ),
      ],
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        setting('Размер шрифта', size, 14, 34, 20, (v) => size = v),
        setting('Межстрочный интервал', leading, 1.1, 2, 9, (v) => leading = v),
        setting('Поля страницы', margin, 4, 44, 20, (v) => margin = v),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const UiText('Шрифт с засечками'),
          value: serif,
          onChanged: (v) => _reflow(() {
            final previous = style;
            serif = v;
            _record(previous);
          }),
        ),
      ],
    );
  }
}

class _Search extends StatefulWidget {
  const _Search({
    required this.reader,
    required this.info,
    required this.onHit,
  });
  final ValueChanged<BookHit> onHit;
  final BookReader reader;
  final BookInfo info;

  @override
  State<_Search> createState() => _SearchState();
}

class _SearchState extends State<_Search> {
  final query = TextEditingController();
  List<BookHit>? hits;
  int limit = 10;
  bool busy = false, failed = false;
  @override
  void dispose() {
    query.dispose();
    super.dispose();
  }

  Future<void> search() async {
    if (busy || query.text.trim().isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() {
      busy = true;
      failed = false;
      hits = null;
      limit = 10;
    });
    try {
      final result = await widget.reader.find(query.text.trim());
      if (mounted) setState(() => hits = result);
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = hits;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: query,
          maxLength: 100,
          readOnly: busy,
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => search(),
          onChanged: (_) {
            if (hits != null || failed) {
              setState(() {
                hits = null;
                failed = false;
              });
            }
          },
          decoration: InputDecoration(
            labelText: tr(context, 'Найти в книге'),
            counterText: '',
            suffixIcon: IconButton(
              icon: const Icon(Icons.search),
              tooltip: tr(context, 'Найти'),
              onPressed: search,
            ),
          ),
        ),
        if (busy) const LinearProgressIndicator(),
        if (failed || items?.isEmpty == true || (items?.length ?? 0) > 100)
          UiText(
            failed
                ? 'Не удалось выполнить поиск'
                : items!.isEmpty
                ? 'Ничего не найдено'
                : 'Показаны первые 100 совпадений',
          ),
        if (items != null) ...[
          for (final hit in items.take(limit))
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(_label(context, widget.info, hit.chapter)),
              subtitle: Text(hit.snippet),
              onTap: () => widget.onHit(hit),
            ),
          if (items.length > limit && limit < 100)
            TextButton(
              onPressed: () => setState(() => limit += 10),
              child: const UiText('Ещё совпадения'),
            ),
        ],
      ],
    );
  }
}

class _Illustration extends StatefulWidget {
  const _Illustration({
    this.previousHeight,
    required this.reader,
    required this.chapter,
    required this.block,
  });
  final BookReader reader;
  final int chapter, block;
  final double? previousHeight;
  @override
  State<_Illustration> createState() => _IllustrationState();
}

class _IllustrationState extends State<_Illustration> {
  late final bytes = widget.reader.image(widget.chapter, widget.block);

  @override
  Widget build(BuildContext context) {
    final unavailable = Center(
      child: Text(
        tr(context, 'Изображение недоступно'),
        style: TextStyle(color: DocumentColors.of(context).ink),
      ),
    );
    return FutureBuilder<Uint8List>(
      future: bytes,
      builder: (context, result) {
        if (result.hasError) return unavailable;
        if (!result.hasData) {
          return SizedBox(
            height: widget.previousHeight ?? 160,
            child: const Center(child: CircularProgressIndicator()),
          );
        }
        final picture = Image(
          image: ResizeImage(
            MemoryImage(result.data!),
            width: 1800,
            height: 2400,
            policy: ResizeImagePolicy.fit,
          ),
          fit: BoxFit.contain,
          frameBuilder: (_, child, frame, _) => frame == null
              ? SizedBox(height: widget.previousHeight ?? 160)
              : child,
          semanticLabel: tr(context, 'Изображение'),
          errorBuilder: (_, _, _) => unavailable,
        );
        return GestureDetector(
          onTap: () => showDialog<void>(
            context: context,
            builder: (context) => Dialog.fullscreen(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  InteractiveViewer(maxScale: 5, child: picture),
                  const Align(
                    alignment: Alignment.topRight,
                    child: SafeArea(child: CloseButton()),
                  ),
                ],
              ),
            ),
          ),
          child: picture,
        );
      },
    );
  }
}
