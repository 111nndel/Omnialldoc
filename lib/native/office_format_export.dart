import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import '../platform/document_files.dart';
import '../workspace/editor_kind.dart';
import 'document_backend.dart';
import 'editor_file_actions.dart';

const _formats = {
  EditorKind.word: ['odt', 'rtf', 'txt', 'md', 'html', 'tex', 'ott', 'fodt'],
  EditorKind.excel: ['csv', 'tsv', 'html'],
  EditorKind.slides: ['deckcraft', 'txt', 'rtf'],
};

String _description(EditorKind kind, String format) => switch (kind) {
  EditorKind.excel when format == 'html' =>
    'Веб-страница с текущим листом. Формулы сохранятся как значения.',
  EditorKind.excel =>
    'Только текущий лист. Сохранятся значения без формул и оформления.',
  EditorKind.slides when format != 'deckcraft' =>
    'Только текст видимых слайдов. Изображения и оформление не сохранятся.',
  EditorKind.slides =>
    'Все слайды, включая скрытые. Оформление может измениться.',
  _ when format == 'txt' => 'Только текст без изображений и оформления.',
  _ => 'Оформление может измениться. Некоторые элементы могут быть потеряны.',
};

String? _preferred(EditorKind kind, String? source) {
  final ext = source?.toLowerCase();
  if (kind == EditorKind.excel && ext == 'txt') return 'tsv';
  return switch (ext) {
    'markdown' => 'md',
    'htm' => 'html',
    'ltx' || 'latex' => 'tex',
    'text' => 'txt',
    'tab' => 'tsv',
    _ => ext,
  };
}

Future<void> exportOfficeFormat(
  BuildContext context, {
  required FormatExportDocuments backend,
  required EditorKind kind,
  required Uint8List bytes,
  required String name,
  required String? sourceExtension,
  String? csvSeparator,
  required DocumentFiles files,
  required ValueChanged<String> notify,
  int sheet = 0,
}) async {
  final formats = _formats[kind];
  if (formats == null) return;
  final preferred = _preferred(kind, sourceExtension);
  var format = formats.contains(preferred) ? preferred! : formats.first;
  var includeDetails = false;
  bool comments() =>
      kind == EditorKind.word && const ['txt', 'md', 'html'].contains(format);
  bool notes() => kind == EditorKind.slides && format == 'txt';
  var separator = const [';', '\t'].contains(csvSeparator)
      ? csvSeparator!
      : ',';
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        title: const UiText('Сохранить в другом формате'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DropdownButtonFormField<String>(
              initialValue: format,
              isExpanded: true,
              decoration: const InputDecoration(label: UiText('Формат файла')),
              items: [
                for (final f in formats)
                  DropdownMenuItem(
                    value: f,
                    child: Text(
                      f == 'deckcraft' ? 'DeckCraft' : f.toUpperCase(),
                    ),
                  ),
              ],
              onChanged: (value) {
                if (value != null && value != format) {
                  update(() {
                    format = value;
                    includeDetails = false;
                  });
                }
              },
            ),
            if (comments() || notes())
              CheckboxListTile(
                value: includeDetails,
                controlAffinity: ListTileControlAffinity.leading,
                contentPadding: EdgeInsets.zero,
                title: notes()
                    ? const UiText('Включить заметки докладчика')
                    : const UiText('Включить комментарии'),
                onChanged: (v) => update(() => includeDetails = v == true),
              ),
            if (format == 'csv') ...[
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: separator,
                isExpanded: true,
                decoration: const InputDecoration(label: UiText('Разделитель')),
                items: const [
                  DropdownMenuItem(value: ',', child: UiText('Запятая')),
                  DropdownMenuItem(
                    value: ';',
                    child: UiText('Точка с запятой'),
                  ),
                  DropdownMenuItem(value: '\t', child: UiText('Табуляция')),
                ],
                onChanged: (value) {
                  if (value != null) update(() => separator = value);
                },
              ),
            ],
            const SizedBox(height: 16),
            UiText(_description(kind, format)),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const UiText('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const UiText('Сохранить копию'),
          ),
        ],
      ),
    ),
  );
  if (!context.mounted || confirmed != true) return;
  final Uint8List output;
  try {
    output = await backend.exportFormat(bytes, {
      'format': format,
      if (kind == EditorKind.excel) 'sheet': sheet,
      if (format == 'csv') 'separator': separator,
      if (includeDetails && comments()) 'comments': true,
      if (includeDetails && notes()) ...{
        'notes': true,
        'notesLabel': tr(context, 'Заметки докладчика'),
      },
    });
    if (output.isEmpty) throw const FormatException('Empty export');
  } catch (error) {
    if (!context.mounted) return;
    notify(switch (error) {
      FormatException(message: 'No visible slides') =>
        'Для экспорта нужен хотя бы один видимый слайд.',
      FormatException(message: 'Invalid export sheet') =>
        'Выберите видимый лист для экспорта.',
      FormatException(message: 'Sheet too large for HTML') =>
        'Для HTML выберите лист с диапазоном до 100 000 ячеек.',
      FormatException(message: 'Empty export') => 'Нет данных для экспорта.',
      FormatException(message: 'Export exceeds import limit') => 'Копия слишком большая для повторного открытия. Выберите другой формат.',
      _ => 'Не удалось создать копию. Исходный файл не изменён.',
    });
    return;
  }
  if (!context.mounted) return;
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  await saveEditorCopy(
    files: files,
    kind: kind,
    bytes: output,
    name: '$stem.$format',
    notify: notify,
    success: 'Копия сохранена',
  );
}
