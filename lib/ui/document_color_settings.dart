import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import '../platform/stored_choice.dart';

class DocumentColorSettings extends StoredChoice<bool> {
  DocumentColorSettings({super.directory, super.storage, super.initial = false})
    : super(
        fileName: 'document-colors.json',
        field: 'dark',
        options: const {'off': false, 'on': true},
      );
}

class DocumentColorScope extends InheritedNotifier<DocumentColorSettings> {
  const DocumentColorScope({
    super.key,
    required DocumentColorSettings settings,
    required super.child,
  }) : super(notifier: settings);

  static DocumentColorSettings? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<DocumentColorScope>()
      ?.notifier;
}

Future<void> selectDarkDocuments(
  BuildContext context,
  DocumentColorSettings settings,
  bool value,
) async {
  final saved = await settings.select(value);
  if (!saved && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: UiText(
          'Не удалось сохранить цвета документов. Повторите выбор.',
        ),
      ),
    );
  }
}
