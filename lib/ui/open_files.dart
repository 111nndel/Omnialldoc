import 'package:flutter/material.dart';

import '../l10n/app_strings.dart';
import '../workspace/draft_store.dart';
import '../workspace/editor_kind.dart';
import '../workspace/workspace_store.dart';

class EditorWorkspace extends InheritedWidget {
  const EditorWorkspace({
    super.key,
    required super.child,
    required this.store,
    required this.draft,
    required this.pick,
    required this.pickAny,
    required this.create,
    required this.switchFile,
    required this.closeFile,
  });
  final WorkspaceStore store;
  final DraftSession draft;
  final VoidCallback pick, pickAny, create, closeFile;
  final ValueChanged<WorkspaceFile> switchFile;
  static EditorWorkspace? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<EditorWorkspace>();
  @override
  bool updateShouldNotify(EditorWorkspace oldWidget) =>
      oldWidget.draft != draft;
}

class OpenFilesButton extends StatelessWidget {
  const OpenFilesButton({
    super.key,
    required this.store,
    required this.onOpen,
    required this.onPick,
    this.current,
    this.onClose,
    this.enabled = true,
  });
  final WorkspaceStore store;
  final String? current;
  final ValueChanged<WorkspaceFile> onOpen;
  final VoidCallback onPick;
  final VoidCallback? onClose;
  final bool enabled;

  Future<void> showFiles(BuildContext context) async {
    final activeId = EditorWorkspace.of(context)?.draft.live?.id ?? current;
    final choice = await showModalBottomSheet<Object>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .74,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Row(
                  children: [
                    Expanded(
                      child: UiText(
                        'Открытые файлы',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                    IconButton(
                      tooltip: tr(context, 'Открыть файл с устройства'),
                      icon: const Icon(Icons.create_new_folder_outlined),
                      onPressed: () => Navigator.pop(context, 'pick'),
                    ),
                  ],
                ),
              ),
              const Divider(),
              Flexible(
                child: ListenableBuilder(
                  listenable: store,
                  builder: (context, _) {
                    final files = store.files.where((e) => e.open).toList();
                    return ListView.builder(
                      shrinkWrap: true,
                      itemCount: files.length,
                      itemBuilder: (context, index) {
                        final item = files[index];
                        final active = item.id == activeId;
                        return ListTile(
                          selected: active,
                          leading: Icon(item.kind.glyph, color: item.kind.tint),
                          title: Text(
                            item.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(item.kind.format),
                          onTap: () => Navigator.pop(context, item),
                          trailing: IconButton(
                            tooltip: tr(context, 'Закрыть вкладку'),
                            icon: const Icon(Icons.close),
                            onPressed: () async {
                              if (active) {
                                Navigator.pop(context, 'close');
                                return;
                              }
                              try {
                                await store.setTab(item.id, open: false);
                              } catch (_) {
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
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
                        );
                      },
                    );
                  },
                ),
              ),
              ListTile(
                leading: const Icon(Icons.folder_open_outlined),
                title: const UiText('Открыть файл с устройства'),
                onTap: () => Navigator.pop(context, 'pick'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!context.mounted) return;
    if (choice == 'pick') onPick();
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
        icon: Badge.count(
          count: count,
          isLabelVisible: count > 0,
          child: const Icon(Icons.tab_outlined),
        ),
        onPressed: enabled ? () => showFiles(context) : null,
      );
    },
  );
}
