import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import '../workspace/bookmarks.dart';
import '../workspace/editor_kind.dart';
import '../workspace/live_document.dart';

typedef BookmarkNavigation = ({
  DocumentPlace Function() current,
  ValueChanged<DocumentPlace> jump,
});

Future<void> showDocumentBookmarks(
  BuildContext context,
  LiveDocument document,
  BookmarkNavigation navigation,
) async {
  final id = document.id;
  if (id == null) return;
  final current = navigation.current();
  try {
    final store = await document.store.bookmarksFor(id);
    final items = await store.read();
    if (!context.mounted || id != document.id) return;
    final destination = await showModalBottomSheet<DocumentPlace>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _Bookmarks(store: store, current: current, items: items),
    );
    if (destination != null && context.mounted && id == document.id) {
      navigation.jump(destination);
    }
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: UiText('Не удалось прочитать закладки')),
      );
    }
  }
}

class _Bookmarks extends StatefulWidget {
  const _Bookmarks({
    required this.store,
    required this.current,
    required this.items,
  });
  final BookmarkStore store;
  final DocumentPlace current;
  final List<DocumentBookmark> items;

  @override
  State<_Bookmarks> createState() => _BookmarksState();
}

class _BookmarksState extends State<_Bookmarks> {
  late List<DocumentBookmark> items = widget.items;
  bool saving = false, failed = false;

  String location(DocumentPlace place) => switch (widget.store.kind) {
    EditorKind.excel => '${place.sheet} · ${place.cell}',
    EditorKind.slides => tr(context, 'Слайд ${place.index + 1}'),
    EditorKind.word => tr(context, 'Фрагмент ${place.index + 1}'),
    _ => tr(context, 'Страница ${place.index + 1}'),
  };

  bool here(DocumentPlace place) {
    final current = widget.current;
    if (widget.store.kind == EditorKind.excel) {
      return place.sheet == current.sheet && place.cell == current.cell;
    }
    final tolerance = widget.store.kind == EditorKind.word ? 1.0 : .001;
    return current.index == place.index &&
        (current.offset - place.offset).abs() < tolerance;
  }

  Future<void> save(List<DocumentBookmark> next) async {
    if (saving) return;
    setState(() {
      saving = true;
      failed = false;
    });
    try {
      await widget.store.write(next);
      if (mounted) setState(() => items = next);
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> edit([DocumentBookmark? mark]) async {
    final place = mark?.place ?? widget.current;
    final title = location(place);
    String name = mark?.name ?? '';
    final result = await showDialog<({String name, bool remove})>(
      context: context,
      builder: (context) {
        void finish({bool remove = false}) {
          Navigator.pop(context, (name: name.trim(), remove: remove));
        }

        return AlertDialog(
          scrollable: true,
          title: UiText(
            mark == null ? 'Добавить закладку' : 'Изменить закладку',
          ),
          content: TextFormField(
            autofocus: true,
            key: const Key('bookmark-name'),
            initialValue: name,
            maxLength: 80,
            decoration: InputDecoration(
              labelText: tr(context, 'Название закладки'),
              hintText: title,
              counterText: '',
            ),
            textInputAction: TextInputAction.done,
            onChanged: (value) => name = value,
            onFieldSubmitted: (_) => finish(),
          ),
          actions: [
            if (mark != null)
              TextButton(
                onPressed: () => finish(remove: true),
                child: UiText(
                  'Удалить',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const UiText('Отмена'),
            ),
            FilledButton(
              onPressed: () => finish(),
              child: const UiText('Готово'),
            ),
          ],
        );
      },
    );
    if (!mounted || result == null) return;
    final next = [...items];
    if (mark == null) {
      next.insert(0, (name: result.name, place: place));
    } else if (result.remove) {
      next.remove(mark);
    } else {
      next[next.indexOf(mark)] = (name: result.name, place: place);
    }
    await save(next);
  }

  @override
  Widget build(BuildContext context) {
    final marked = items.any((item) => here(item.place));
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .74,
        ),
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: items.length + 1,
          itemBuilder: (_, index) {
            if (index == 0) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: UiText(
                      'Мои закладки',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  ListTile(
                    key: const Key('bookmark-add'),
                    leading: Icon(
                      marked ? Icons.bookmark : Icons.bookmark_add_outlined,
                    ),
                    title: UiText(
                      marked ? 'Здесь уже есть закладка' : 'Добавить закладку',
                    ),
                    subtitle: Text(location(widget.current)),
                    onTap: saving || marked ? null : () => edit(),
                  ),
                  if (failed)
                    const ListTile(
                      title: UiText('Не удалось сохранить закладки'),
                    ),
                  if (items.isNotEmpty) const Divider(height: 1),
                ],
              );
            }
            final item = items[index - 1];
            final titled = item.name.isNotEmpty;
            return ListTile(
              key: ValueKey(item.place),
              selected: here(item.place),
              leading: const Icon(Icons.bookmark_border),
              title: Text(
                titled ? item.name : location(item.place),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: titled ? Text(location(item.place)) : null,
              onTap: saving ? null : () => Navigator.pop(context, item.place),
              trailing: IconButton(
                tooltip: tr(context, 'Изменить закладку'),
                icon: const Icon(Icons.edit_outlined),
                onPressed: saving ? null : () => edit(item),
              ),
            );
          },
        ),
      ),
    );
  }
}
