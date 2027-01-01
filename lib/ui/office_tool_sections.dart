import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import 'editor_tools.dart';

const textCaseOptions = [
  ('ВСЕ ПРОПИСНЫЕ', 'upper'),
  ('все строчные', 'lower'),
  ('Каждое Слово С Прописной', 'title'),
  ('Как в предложении', 'sentence'),
  ('Инвертировать регистр', 'toggle'),
];

// Labels and ordering are taken from the approved HTML v1.3.
const officeToolLabels = <String, Map<String, List<String>>>{
  'word': {
    'Главная': [
      'Шрифт и стиль',
      'Ж',
      'К',
      'Ч',
      'Абзац',
      'Список',
      'Цвет текста',
      'Цвет выделения текста',
      'Изменить регистр',
      'Очистить форматирование текста',
      'Убрать лишние пробелы',
    ],
    'Вставка': [
      'Таблица',
      'Изображение',
      'Ссылка',
      'Разрыв страницы',
      'Комментарий',
    ],
    'Макет': ['Поля страницы', 'Отступы', 'Ориентация', 'Размер и колонки'],
    'Ссылки': ['Оглавление', 'Сноска', 'Цитаты и источники'],
    'Рецензирование': [
      'Комментарии',
      'Исправления',
      'Найти и заменить',
      'Сравнение и слияние',
    ],
    'Вид': ['Страница / чтение', 'Масштаб', 'Навигация', 'Все функции'],
  },
  'grid': {
    'Главная': [
      'Формат ячейки',
      'Ж',
      'Заливка',
      'Границы',
      'Копировать',
      'Вставить',
      'Заполнить диапазон',
      'Строки и столбцы',
      'Очистить содержимое',
    ],
    'Вставка': [
      'Диаграмма',
      'Новый лист',
      'Сводная таблица',
      'Таблица и спарклайны',
    ],
    'Формулы': ['ƒx Функции', '∑ Автосумма', 'Пересчитать', 'Итоги диапазона', 'Операции с числами', 'Движок формул'],
    'Данные': [
      'Подбор параметра',
      'Фильтр',
      'Сортировать',
      'Выделить диапазон',
      'Удалить дубликаты',
      'Текст в ячейках',
      'Найти и заменить',
      'Текст по столбцам',
      'Собрать текст по строкам',
      'Проверка данных',
      'Условный формат',
    ],
    'Рецензирование': ['Комментарий', 'Защита и история'],
    'Вид': [
      'Закрепление областей',
      'Масштаб',
      'Управление листами',
      'Все функции',
    ],
  },
  'deck': {
    'Главная': [
      'Новый слайд',
      'Макет',
      'Дублировать',
      'Текст',
      'Дублировать объект',
      'Удалить объект',
      'Найти и заменить',
    ],
    'Вставка': ['Текстовый блок', 'Фигура', 'Изображение', 'Таблицы и медиа'],
    'Дизайн': ['Тема', 'Формат объекта', 'Фон слайда', 'Образцы и размер'],
    'Переходы': ['Переход слайда', 'Просмотр'],
    'Анимация': ['Анимация объекта'],
    'Показ': ['С начала', 'С текущего', 'Скрыть слайд', 'Заметки', 'Режим докладчика'],
    'Вид': ['Порядок слайдов', 'Масштаб', 'Все функции'],
  },
  'djvu': {
    'Чтение': ['Поиск', 'Оглавление', 'Масштаб', 'Режим чтения', 'Читать вслух'],
    'Документ': ['Диапазон страниц', 'Добавить фото', 'Объединить DjVu', 'Название и автор'],
    'Экспорт': [..._pageExport, 'Экспорт в PDF'],
  },
  'pdf': {
    'Чтение': [
      'Поиск',
      'Оглавление',
      'Масштаб',
      'Режим чтения',
      'Читать вслух',
    ],
    'Комментарии': ['Выделить', 'Комментарий', 'Рисование', 'Все комментарии'],
    'Заполнить': ['Поля формы', 'Подпись', 'Отметка'],
    'Страницы': [
      'Нумерация страниц',
      'Водяной знак',
      'Повернуть',
      'Дублировать',
      'Дублировать диапазон страниц',
      'Удалить',
      'Удалить диапазон страниц',
      'Порядок страниц',
      'Сохранить диапазон страниц',
      'Страницы по списку',
      'Объединить PDF',
    ],
    'Изменить': ['Текст PDF', 'Изображения PDF'],
    'Экспорт': _pageExport,
    'Защита': [
      'Пароль и шифрование',
      'Редакция данных',
      'Цифровая подпись',
      'Все функции',
    ],
  },
};

const _pageExport = ['Извлечь текст', 'Скан и OCR', 'Распознать несколько страниц', 'Конвертация'];

/// Shared literal replacement form for a selected range or a presentation.
class WholeWordsOption extends StatelessWidget {
  const WholeWordsOption({super.key, required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => CheckboxListTile(
    contentPadding: EdgeInsets.zero,
    title: const UiText('Только целые слова'),
    value: value,
    onChanged: onChanged == null ? null : (next) => onChanged!(next!),
  );
}

class BatchReplacePanel extends StatefulWidget {
  const BatchReplacePanel({super.key, this.range, required this.onApply});

  final String? range;
  final ValueChanged<Map<String, dynamic>>? onApply;

  @override
  State<BatchReplacePanel> createState() => _BatchReplacePanelState();
}

class _BatchReplacePanelState extends State<BatchReplacePanel> {
  String find = '', replacement = '';
  bool notes = false, allSlides = false, wholeWords = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onApply != null;
    final deck = widget.range == null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!deck) ...[
          Text(widget.range!),
          const UiText('Изменится только видимый текст. Формулы и числа сохранятся.'),
        ],
        const UiText('Учитывается регистр. Пустая замена удалит совпадения.'),
        TextField(
          key: const Key('batch-find'),
          enabled: enabled,
          autocorrect: false,
          maxLength: 256,
          decoration: InputDecoration(labelText: tr(context, 'Найти'), counterText: ''),
          onChanged: (value) => setState(() => find = value),
        ),
        TextField(
          key: const Key('batch-replace'),
          enabled: enabled,
          autocorrect: false,
          maxLength: 4096,
          decoration: InputDecoration(labelText: tr(context, 'Заменить на'), counterText: ''),
          onChanged: (value) => setState(() => replacement = value),
        ),
        WholeWordsOption(
          value: wholeWords,
          onChanged: enabled ? (value) => setState(() => wholeWords = value) : null,
        ),
        if (deck) ...[
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: const UiText('На всех слайдах'),
            value: allSlides,
            onChanged: enabled ? (value) => setState(() => allSlides = value!) : null,
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: const UiText('Включить заметки докладчика'),
            value: notes,
            onChanged: enabled ? (value) => setState(() => notes = value!) : null,
          ),
        ],
        FilledButton.icon(
          onPressed: !enabled || find.isEmpty || find == replacement ? null : () {
            FocusManager.instance.primaryFocus?.unfocus();
            widget.onApply!({
              'find': find, 'replacement': replacement,
              if (wholeWords) 'wholeWords': true,
              if (deck) ...{'notes': notes, 'allSlides': allSlides},
            });
          },
          icon: const Icon(Icons.find_replace),
          label: UiText(!deck ? 'Заменить в диапазоне' :
              allSlides ? 'Заменить в презентации' : 'Заменить на этом слайде'),
        ),
      ],
    );
  }
}

List<EditorSection> officeSections(
  String kind, {
  Map<String, EditorTool> overrides = const {},
  Map<String, List<EditorTool>> leading = const {},
  Set<String> exclude = const {},
}) => [
  for (final entry in officeToolLabels[kind]!.entries)
    EditorSection(entry.key, [
      ...?leading[entry.key],
      for (final label in entry.value)
        if (!exclude.contains(label))
          overrides[label] ??
              (label == 'Все функции'
                  // A fresh widget picks up changed callbacks without discarding the query.
                  ? EditorTool(label, Icons.search, builder: (_) => ToolDirectory())
                  : EditorTool(label, _icon(label), pending: true)),
    ]),
];

IconData _icon(String label) {
  if (label.contains('Шрифт') || label.contains('Текст')) {
    return Icons.text_fields;
  }
  if (label.contains('Масштаб') || label.contains('Поиск')) {
    return Icons.search;
  }
  if (label.contains('Цвет') || label.contains('Заливка')) {
    return Icons.format_color_fill;
  }
  if (label.contains('страниц') || label.contains('Страниц')) {
    return Icons.description_outlined;
  }
  if (label.contains('Комментар')) {
    return Icons.chat_bubble_outline;
  }
  if (label.contains('Сорт') || label.contains('Порядок')) {
    return Icons.sort;
  }
  if (label.contains('Таблиц') || label.contains('ячейк')) {
    return Icons.grid_on;
  }
  return Icons.tune;
}
