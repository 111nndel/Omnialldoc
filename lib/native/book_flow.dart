part of 'book_screen.dart';

typedef _Place = ({int chapter, int block});

// Hold sections around the viewport and coalesce concurrent reads. The
// flow only needs section boundaries to scroll back to evicted text.
class _BookChapters {
  _BookChapters(this.reader);
  final BookReader reader;
  final _loaded = <int, List<BookBlock>>{};
  final _pending = <int, Future<List<BookBlock>>>{};
  int _count = 0;
  int? cachedLength(int index) => _loaded[index]?.length;

  List<BookBlock>? get(int index) {
    final hit = _loaded.remove(index);
    if (hit != null) _loaded[index] = hit;
    return hit;
  }

  Future<List<BookBlock>> read(int index) async {
    final hit = get(index);
    if (hit != null) return hit;
    return _pending.putIfAbsent(index, () async {
      try {
        final blocks = await reader.chapter(index);
        if (blocks.isEmpty) throw const FormatException();
        _loaded[index] = blocks;
        _count += blocks.length;
        while (_loaded.length > 1 && (_loaded.length > 128 || _count > 2000)) {
          _count -= _loaded.remove(_loaded.keys.first)!.length;
        }
        return blocks;
      } finally {
        _pending.remove(index);
      }
    });
  }
}

/// One scroll origin per explicit jump. A short dedication flows directly
/// into the following chapter. Scrolling up prepends text above the same
/// origin without shifting the current paragraph or measuring the whole book.
class _BookFlow extends StatefulWidget {
  const _BookFlow({
    super.key,
    required this.start,
    required this.chapters,
    required this.count,
    required this.onVisible,
    required this.render,
    required this.onTap,
  });
  final _Place start;
  final _BookChapters chapters;
  final int count;
  final ValueChanged<_Place> onVisible;
  final Widget Function(_Place, BookBlock) render;
  final VoidCallback onTap;
  @override
  State<_BookFlow> createState() => _BookFlowState();
}

class _BookFlowState extends State<_BookFlow> {
  // Signed row numbers on either side of the jump target, which is row zero.
  final starts = SplayTreeMap<int, int>();
  late int first = widget.start.chapter, last = widget.start.chapter;
  late int lower = -widget.start.block;
  late int upper;
  final loading = <int>{}, errors = <int>{};
  final viewport = GlobalKey();
  final keys = <int, GlobalKey>{};
  bool scheduled = false;

  @override
  void initState() {
    super.initState();
    starts[lower] = first;
    upper = lower + widget.chapters.get(first)!.length;
    // Reuse neighbouring rows immediately when the user adjusts a slider.
    for (final step in [-1, 1]) {
      var index = widget.start.chapter;
      while (true) {
        index += step;
        final length = widget.chapters.cachedLength(index);
        if (length == null) break;
        _extend(index, length);
      }
    }
  }

  void _extend(int chapter, int length) {
    if (chapter < first) {
      lower -= length;
      first = chapter;
      starts[lower] = first;
    } else if (chapter > last) {
      last = chapter;
      starts[upper] = last;
      upper += length;
    }
  }

  _Place _place(int row) {
    final start = starts.lastKeyBefore(row + 1)!;
    return (chapter: starts[start]!, block: row - start);
  }

  Future<void> _load(int chapter) async {
    if (!loading.add(chapter)) return;
    try {
      final blocks = await widget.chapters.read(chapter);
      if (!mounted) return;
      setState(() => _extend(chapter, blocks.length));
      _measure();
    } catch (_) {
      if (mounted) setState(() => errors.add(chapter));
    } finally {
      loading.remove(chapter);
    }
  }

  Widget _row(int row) {
    final place = row < lower
        ? (chapter: first - 1, block: 0)
        : row >= upper
        ? (chapter: last + 1, block: 0)
        : _place(row);
    final index = place.chapter;
    if (errors.contains(index)) {
      return TextButton(
        onPressed: () => setState(() => errors.remove(index)),
        child: const UiText('Не удалось прочитать раздел. Повторить'),
      );
    }
    final content = row < lower || row >= upper
        ? null
        : widget.chapters.get(index);
    if (content == null) {
      unawaited(_load(index));
      return const SizedBox(
        height: 80,
        child: Center(child: CircularProgressIndicator()),
      );
    }
    return KeyedSubtree(
      key: keys.putIfAbsent(row, GlobalKey.new),
      child: widget.render(place, content[place.block]),
    );
  }

  // Inspect mounted rows only, including after an image finishes decoding.
  bool _measure([Notification? event]) {
    if (scheduled) return false;
    scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      scheduled = false;
      if (!mounted) return;
      final box = viewport.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) return;
      keys.removeWhere((_, key) => key.currentContext == null);
      int? top;
      for (final entry in keys.entries) {
        final child =
            entry.value.currentContext?.findRenderObject() as RenderBox?;
        if (child == null || !child.attached || !child.hasSize) continue;
        final y = child.localToGlobal(Offset.zero, ancestor: box).dy;
        if (y + child.size.height > 1 &&
            y < box.size.height &&
            (top == null || entry.key < top)) {
          top = entry.key;
        }
      }
      if (top != null) widget.onVisible(_place(top));
    });
    return false;
  }

  @override
  Widget build(BuildContext context) {
    const center = ValueKey('book-start');
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      child: ColoredBox(
        key: viewport,
        color: DocumentColors.of(context).paper,
        child: NotificationListener<ScrollMetricsNotification>(
          onNotification: _measure,
          child: NotificationListener<ScrollNotification>(
            onNotification: _measure,
            child: CustomScrollView(
              primary: false,
              center: center,
              slivers: [
                SliverList.builder(
                  itemCount: -lower + (first > 0 ? 1 : 0),
                  itemBuilder: (_, i) => _row(-i - 1),
                ),
                SliverList.builder(
                  key: center,
                  itemCount: upper + (last + 1 < widget.count ? 1 : 0),
                  itemBuilder: (_, i) => _row(i),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
