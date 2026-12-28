import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import '../native/unsaved_changes_guard.dart';
import '../workspace/editor_kind.dart';
import '../workspace/editor_launch.dart';
import 'editor_file_title.dart';
import 'office_theme.dart';
import 'open_files.dart';

/// Record the intent synchronously, before the first route frame. The actual
/// operation can use inherited services once the editor has been mounted.
mixin EditorStartup<T extends StatefulWidget> on State<T> {
  EditorLaunch? _opening;

  void startEditor(
    EditorLaunch? request, {
    required Future<void> Function(EditorLaunch) open,
    Future<void> Function()? create,
  }) {
    if (request == null ||
        (!request.hasDocument && (!request.create || create == null))) {
      return;
    }
    _opening = request;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      try {
        if (request.hasDocument) {
          await open(request);
        } else {
          await create!();
        }
      } finally {
        if (mounted) setState(() => _opening = null);
      }
    });
  }

  /// Display content as soon as the engine hands it over, even if the
  /// workspace is still registering the file or preparing its local copy.
  Widget? startupView(EditorKind kind, {required bool loaded}) {
    final request = _opening;
    if (request == null || loaded) return null;
    final name = request.name;
    return UnsavedChangesGuard(
      busy: true,
      dirty: false,
      child: Scaffold(
        appBar: AppBar(
          toolbarHeight: editorToolbarHeight(context),
          // Reserve the normal actions, including Word dictation, so long
          // names do not visibly reflow as the document becomes available.
          actions: [
            if (kind == EditorKind.word)
              const SizedBox(width: OfficeTheme.touch),
            if (EditorWorkspace.of(context) != null)
              const SizedBox(width: OfficeTheme.touch),
            const SizedBox(width: OfficeTheme.touch),
          ],
          title: EditorFileTitle(
            filename: name != null && name.isNotEmpty
                ? name
                : tr(context, kind.label),
            status: request.recovery != null
                ? 'Восстановление черновика…'
                : request.hasDocument
                ? 'Открытие файла…'
                : 'Создание файла…',
            color: kind.tint,
            showSaveStatus: false,
          ),
        ),
        body: const _OpeningProgress(),
      ),
    );
  }
}

/// Fast opens need no spinner. This timer never delays the file operation.
class _OpeningProgress extends StatefulWidget {
  const _OpeningProgress();

  @override
  State<_OpeningProgress> createState() => _OpeningProgressState();
}

class _OpeningProgressState extends State<_OpeningProgress> {
  late final Timer timer;
  bool visible = false;

  @override
  void initState() {
    super.initState();
    timer = Timer(const Duration(milliseconds: 220), () {
      setState(() => visible = true);
    });
  }

  @override
  void dispose() {
    timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => visible
      ? const Center(child: CircularProgressIndicator())
      : const SizedBox.shrink();
}
