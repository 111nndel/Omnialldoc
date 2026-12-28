import '../workspace/editor_kind.dart';
import '../l10n/app_strings.dart';
import 'open_files.dart';

import 'package:material_ui/material_ui.dart';

/// Readable document identity shared by all four native format screens.
class EditorFileTitle extends StatelessWidget {
  const EditorFileTitle({
    super.key,
    required this.filename,
    required this.status,
    required this.color,
  });
  final String filename, status;
  final Color color;
  @override
  Widget build(BuildContext context) {
    final session = EditorWorkspace.of(context)?.draft;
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
