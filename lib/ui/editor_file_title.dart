import '../workspace/editor_kind.dart';
import '../l10n/app_strings.dart';
import 'open_files.dart';

import 'package:material_ui/material_ui.dart';

double editorToolbarHeight(BuildContext context) =>
    (MediaQuery.textScalerOf(context).scale(31) + 12)
        .clamp(72.0, 144.0)
        .toDouble();

/// Readable document identity shared by all editors.
class EditorFileTitle extends StatelessWidget {
  const EditorFileTitle({
    super.key,
    required this.filename,
    required this.status,
    required this.color,
    this.showSaveStatus = true,
  });
  final String filename, status;
  final Color color;
  final bool showSaveStatus;
  @override
  Widget build(BuildContext context) {
    final session = showSaveStatus ? EditorWorkspace.of(context)?.draft : null;
    final label = session != null && session.status.isNotEmpty
        ? '${session.kind.format}${tr(context, session.status)}'
        : status;
    return Row(
      children: [
        Container(
          width: 4,
          height: 36,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(4),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                filename,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 3),
              UiText(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
