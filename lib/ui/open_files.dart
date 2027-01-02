import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import '../workspace/draft_store.dart';
import '../workspace/editor_kind.dart';
import '../workspace/workspace_store.dart';
import 'format_icon.dart';

class EditorWorkspace extends InheritedWidget {
  const EditorWorkspace({
    super.key,
    required super.child,
    required this.store,
    required this.draft,
    required this.switchFile,
    required this.closeFile,
  });
  final WorkspaceStore store;
  final DraftSession draft;
  final VoidCallback closeFile;
  final ValueChanged<WorkspaceFile> switchFile;
  static EditorWorkspace? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<EditorWorkspace>();
  @override
  bool updateShouldNotify(EditorWorkspace oldWidget) =>
      oldWidget.draft != draft;
}

class FavoriteFileButton extends StatelessWidget {
  const FavoriteFileButton({
    super.key,
    required this.store,
    required this.file,
  });
  final WorkspaceStore store;
  final WorkspaceFile file;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tr(
      context,
      file.favorite ? 'Убрать из избранного' : 'В избранное',
    ),
    icon: Icon(
      file.favorite ? Icons.star : Icons.star_border,
      color: file.favorite
          ? const Color(0xffbc8b25)
          : Theme.of(context).colorScheme.onSurfaceVariant,
    ),
    onPressed: () async {
      try {
        await store.toggleFavorite(file);
      } catch (_) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: UiText('Не удалось сохранить избранное.')),
          );
        }
      }
    },
  );
}

class OpenFilesButton extends StatelessWidget {
  const OpenFilesButton({
    super.key,
    required this.store,
    required this.onOpen,
    this.current,
    this.onClose,
    this.enabled = true,
  });
  final WorkspaceStore store;
  final String? current;
  final ValueChanged<WorkspaceFile> onOpen;
  final VoidCallback? onClose;
  final bool enabled;

  Future<void> showFiles(BuildContext context) async {
    final activeId = EditorWorkspace.of(context)?.draft.live?.id ?? current;
    var query = '';
    final searchable = store.files.where((f) => f.open).length > 5;
    final choice = await showModalBottomSheet<Object>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: StatefulBuilder(
          builder: (context, refresh) {
            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * .74,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (searchable)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: TextField(
                          onChanged: (value) =>
                              refresh(() => query = value.toLowerCase().trim()),
                          decoration: InputDecoration(
                            hintText: tr(context, 'Найти вкладку'),
                            prefixIcon: const Icon(Icons.search),
                            isDense: true,
                          ),
                        ),
                      ),
                    if (searchable) const Divider(),
                    Flexible(
                      child: ListenableBuilder(
                        listenable: store,
                        builder: (context, _) {
                          final files = store.files
                              .where(
                                (e) =>
                                    e.open &&
                                    (query.isEmpty ||
                                        e.name.toLowerCase().contains(query)),
                              )
                              .toList();
                          if (files.isEmpty && query.isNotEmpty) {
                            return const Center(
                              child: UiText('Нет подходящих вкладок'),
                            );
                          }
                          return ListView.builder(
                            keyboardDismissBehavior:
                                ScrollViewKeyboardDismissBehavior.onDrag,
                            shrinkWrap: true,
                            itemCount: files.length,
                            itemBuilder: (context, index) {
                              final item = files[index];
                              final active = item.id == activeId;
                              return ListTile(
                                selected: active,
                                minLeadingWidth: 24,
                                horizontalTitleGap: 12,
                                contentPadding: const EdgeInsets.only(
                                  left: 16,
                                  right: 8,
                                ),
                                leading: FormatIcon(
                                  kind: item.kind,
                                  compact: true,
                                ),
                                title: Text(
                                  item.name,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle:
                                    item.kind.extensions.contains(
                                      item.name.split('.').last.toLowerCase(),
                                    )
                                    ? null
                                    : Text(item.kind.formatFor(item.name)),
                                onTap: () => Navigator.pop(context, item),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    FavoriteFileButton(
                                      store: store,
                                      file: item,
                                    ),
                                    IconButton(
                                      tooltip: tr(context, 'Закрыть вкладку'),
                                      icon: const Icon(Icons.close),
                                      onPressed: () async {
                                        if (active) {
                                          Navigator.pop(context, 'close');
                                          return;
                                        }
                                        try {
                                          await store.setTab(
                                            item.id,
                                            open: false,
                                          );
                                          if (context.mounted &&
                                              ModalRoute.isCurrentOf(context) ==
                                                  true &&
                                              !store.files.any(
                                                (file) => file.open,
                                              )) {
                                            Navigator.pop(context);
                                          }
                                        } catch (_) {
                                          if (context.mounted) {
                                            ScaffoldMessenger.of(
                                              context,
                                            ).showSnackBar(
                                              const SnackBar(
                                                content: UiText(
                                                  'Не удалось закрыть вкладку',
                                                ),
                                              ),
                                            );
                                          }
                                        }
                                      },
                                    ),
                                  ],
                                ),
                              );
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
    if (!context.mounted) return;
    if (choice == 'close') onClose?.call();
    if (choice is WorkspaceFile && choice.id != activeId) onOpen(choice);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final count = store.files.where((e) => e.open).length;
      return IconButton(
        tooltip: tr(context, 'Открытые файлы'),
        icon: count == 0
            ? const Icon(Icons.tab_outlined)
            : Semantics(
                value: '$count',
                excludeSemantics: true,
                child: Container(
                  width: 24,
                  height: 24,
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  decoration: BoxDecoration(
                    border: Border.all(
                      color:
                          IconTheme.of(context).color ??
                          Theme.of(context).colorScheme.onSurfaceVariant,
                      width: 1.7,
                    ),
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      count > 99 ? '99+' : '$count',
                      style: Theme.of(context).textTheme.labelLarge!.copyWith(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
        onPressed: enabled && count > 0 ? () => showFiles(context) : null,
      );
    },
  );
}
