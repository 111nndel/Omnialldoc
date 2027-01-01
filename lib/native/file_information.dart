import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';

/// Keys are UI labels. Values may be user-authored text, even when they match
/// a catalog entry. Keep them out of the translation lookup.
Map<String, Object> textDetails(Map<String, dynamic> counts) => {
  'Слов': counts['words'],
  'Знаков с пробелами': counts['characters'],
  'Знаков без пробелов': counts['withoutSpaces'],
  'Абзацев': counts['paragraphs'],
};

Map<String, Object> sheetDetails(Map<String, dynamic> counts) => {
  'Листов в книге': counts['sheets'],
  'Текущий лист': counts['sheet'],
  if (counts['range'] case String bounds) 'Диапазон данных': bounds,
  'Заполненных ячеек': counts['cells'],
  'Из них с формулами': counts['formulas'],
};

Map<String, Object> slideDetails(List<Map<String, dynamic>> slides) => {
  'Слайдов': slides.length,
  'Скрытых слайдов': slides.where((s) => s['hidden'] == true).length,
  'Слайдов с заметками': slides.where((s) => s['hasNotes'] == true).length,
};

Map<String, Object> pageDetails(
  BuildContext context, {
  required List<Map<String, dynamic>> pages,
  required int selected,
  required bool djvu,
  required String title,
  required String author,
  required bool encrypted,
  required bool signed,
  required bool canCopy,
  required String? searchable,
}) {
  final page = pages[selected];
  final width = page['width'] as num?;
  final height = page['height'] as num?;
  final scale = djvu ? 1 : 25.4 / 72;
  final unit = tr(context, djvu ? 'пикс.' : 'мм');
  String yesNo(bool value) => tr(context, value ? 'Да' : 'Нет');
  return {
    if (title.trim().isNotEmpty) 'Название': title,
    if (author.trim().isNotEmpty) 'Автор': author,
    'Страниц': pages.length,
    'Текущая страница': selected + 1,
    if (width != null && height != null && width.isFinite && height.isFinite)
      'Размер страницы':
          '${(width * scale).round()} × ${(height * scale).round()} $unit',
    if (searchable != null)
      'Текст для поиска на странице': tr(context, searchable),
    if (djvu && page['dpi'] is int && page['dpi'] > 1)
      'Разрешение': '${page['dpi']} dpi',
    if (!djvu) ...{
      'Шифрование': yesNo(encrypted),
      'Есть цифровая подпись': yesNo(signed),
      'Копирование разрешено': yesNo(canCopy),
    },
  };
}

Future<void> showFileInformation(
  BuildContext context, {
  required String name,
  required int bytes,
  required Map<String, Object> details,
  String? importedExtension,
}) async {
  final fields = {
    'Имя файла': name,
    if (importedExtension != null)
      'Исходный формат': importedExtension.toUpperCase(),
    'Размер в байтах': bytes.toString().replaceAllMapped(
      RegExp(r'\d(?=(\d{3})+$)'),
      (m) => '${m[0]}\u202f',
    ),
    ...details,
  };
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const UiText('Сведения о файле'),
      scrollable: true,
      content: SelectionArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final entry in fields.entries)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  spacing: 12,
                  runSpacing: 2,
                  children: [
                    UiText(
                      entry.key,
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                    Text(
                      entry.value.toString(),
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const UiText('Закрыть'),
        ),
      ],
    ),
  );
}
