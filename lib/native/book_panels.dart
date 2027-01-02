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
  Future<void> _contents() async {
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
            const UiText(
              'Оглавление',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 20),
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

  Future<void> _search() async {
    final hit = await showModalBottomSheet<BookHit>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) => _Search(reader: reader, info: info!),
    );
    if (hit != null && mounted) {
      await _go(hit.chapter, block: hit.block, highlight: true);
    }
  }

  Future<void> _appearance() async {
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => StatefulBuilder(
        builder: (context, refresh) {
          void change(VoidCallback apply) {
            if (!mounted) return;
            _reflow(apply);
            refresh(() {});
          }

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
                  onChanged: (v) => change(() => update(v)),
                ),
              ),
            ],
          );
          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const UiText(
                    'Вид текста',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 20),
                  ),
                  setting('Размер шрифта', size, 14, 34, 20, (v) => size = v),
                  setting(
                    'Межстрочный интервал',
                    leading,
                    1.1,
                    2,
                    9,
                    (v) => leading = v,
                  ),
                  setting(
                    'Поля страницы',
                    margin,
                    4,
                    44,
                    20,
                    (v) => margin = v,
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const UiText('Шрифт с засечками'),
                    value: serif,
                    onChanged: (v) => change(() => serif = v),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _Search extends StatefulWidget {
  const _Search({required this.reader, required this.info});
  final BookReader reader;
  final BookInfo info;

  @override
  State<_Search> createState() => _SearchState();
}

class _SearchState extends State<_Search> {
  final query = TextEditingController();
  List<BookHit>? hits;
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
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: FractionallySizedBox(
        heightFactor: .82,
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: TextField(
                  autofocus: true,
                  controller: query,
                  maxLength: 100,
                  readOnly: busy,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => search(),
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
              ),
            ),
            if (busy)
              const SliverToBoxAdapter(child: LinearProgressIndicator()),
            if (failed || items?.isEmpty == true || (items?.length ?? 0) > 100)
              SliverToBoxAdapter(
                child: Center(
                  child: UiText(
                    failed
                        ? 'Не удалось выполнить поиск'
                        : items!.isEmpty
                        ? 'Ничего не найдено'
                        : 'Показаны первые 100 совпадений',
                  ),
                ),
              ),
            if (items != null)
              SliverList.builder(
                itemCount: items.length.clamp(0, 100),
                itemBuilder: (context, i) {
                  final hit = items[i];
                  return ListTile(
                    title: Text(_label(context, widget.info, hit.chapter)),
                    subtitle: Text(hit.snippet),
                    onTap: () => Navigator.pop(context, hit),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }
}

class _Illustration extends StatefulWidget {
  const _Illustration({
    required this.reader,
    required this.chapter,
    required this.block,
  });
  final BookReader reader;
  final int chapter, block;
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
          return const SizedBox(
            height: 160,
            child: Center(child: CircularProgressIndicator()),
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
