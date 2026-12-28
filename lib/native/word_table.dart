import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import '../ui/document_colors.dart';

typedef TableCommand = void Function(Map<String, dynamic>);

class WordTableSize extends StatefulWidget {
  const WordTableSize({super.key, required this.insert});
  final TableCommand? insert;

  @override
  State<WordTableSize> createState() => _WordTableSizeState();
}

class _WordTableSizeState extends State<WordTableSize> {
  int rows = 3, columns = 3;
  Widget dimension(
    String label,
    int value,
    int limit,
    ValueChanged<int> change,
  ) => DropdownButtonFormField<int>(
    initialValue: value,
    decoration: InputDecoration(labelText: tr(context, label)),
    items: [
      for (var n = 1; n <= limit; n++)
        DropdownMenuItem(value: n, child: Text('$n')),
    ],
    onChanged: (n) {
      if (n != null) setState(() => change(n));
    },
  );

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Row(
        children: [
          Expanded(child: dimension('Строки', rows, 12, (n) => rows = n)),
          const SizedBox(width: 16),
          Expanded(child: dimension('Столбцы', columns, 8, (n) => columns = n)),
        ],
      ),
      const SizedBox(height: 12),
      FilledButton.icon(
        icon: const Icon(Icons.table_chart_outlined),
        label: const UiText('Вставить таблицу'),
        onPressed: widget.insert == null
            ? null
            : () => widget.insert!({
                'operation': 'insert',
                'rows': rows,
                'columns': columns,
              }),
      ),
    ],
  );
}

class WordTable extends StatelessWidget {
  const WordTable({super.key, required this.block, required this.edit});
  final Map<String, dynamic> block;
  final TableCommand? edit;

  Future<void> openCell(
    BuildContext context,
    int row,
    int column,
    String value,
  ) async {
    String draft = value;
    final actions = {
      'text': 'Изменить текст',
      if (block['addRow'] == true) 'add_row': 'Добавить строку ниже',
      if (block['addColumn'] == true) 'add_column': 'Добавить столбец справа',
      if (block['rows'] > 1) 'delete_row': 'Удалить строку',
      if (block['columns'] > 1) 'delete_column': 'Удалить столбец',
      'delete_table': 'Удалить таблицу',
    };
    var operation = 'text';
    final apply = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, refresh) {
          final deleting = operation.startsWith('delete');
          return AlertDialog(
            scrollable: true,
            title: UiText('Строка ${row + 1}, столбец ${column + 1}'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButton<String>(
                  value: operation,
                  isExpanded: true,
                  itemHeight: null,
                  items: [
                    for (final item in actions.entries)
                      DropdownMenuItem(
                        value: item.key,
                        child: UiText(item.value),
                      ),
                  ],
                  onChanged: draft != value
                      ? null
                      : (key) {
                          if (key != null) refresh(() => operation = key);
                        },
                ),
                if (operation == 'text')
                  TextFormField(
                    initialValue: value,
                    autofocus: true,
                    maxLines: 3,
                    maxLength: 4096,
                    onChanged: (s) => refresh(() => draft = s),
                  ),
                if (deleting)
                  UiText(
                    switch (operation) {
                      'delete_row' => 'Будет удалена вся строка.',
                      'delete_column' => 'Будет удалён весь столбец.',
                      _ => 'Будет удалена вся таблица.',
                    },
                  ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const UiText('Отмена'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: UiText(deleting ? 'Удалить' : 'Готово'),
              ),
            ],
          );
        },
      ),
    );
    if (!context.mounted ||
        apply != true ||
        (operation == 'text' && value == draft)) {
      return;
    }
    edit?.call({
      'operation': operation,
      'row': row,
      'column': column,
      if (operation == 'text') 'text': draft,
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = DocumentColors.of(context);
    final rows = block['cells'] as List?;
    final cols = block['columns'] as int;
    final writable = block['tableEditable'] == true;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!writable || rows == null)
            Text(
              tr(context, 'Таблица ${block['rows']} × $cols · только чтение'),
              style: TextStyle(color: colors.ink),
            ),
          if (rows != null && rows.isNotEmpty && cols > 0)
            LayoutBuilder(
              builder: (context, box) => SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Table(
                  border: TableBorder.all(
                    color: colors.ink.withValues(alpha: 0.5),
                  ),
                  defaultColumnWidth: FixedColumnWidth(
                    (box.maxWidth / cols).clamp(96.0, double.infinity),
                  ),
                  children: [
                    for (var r = 0; r < rows.length; r++)
                      TableRow(
                        children: [
                          for (var c = 0; c < cols; c++)
                            TableCell(
                              verticalAlignment:
                                  TableCellVerticalAlignment.intrinsicHeight,
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: writable && edit != null
                                    ? () => openCell(
                                        context,
                                        r,
                                        c,
                                        rows[r][c] as String,
                                      )
                                    : null,
                                child: Container(
                                  constraints: const BoxConstraints(
                                    minHeight: 48,
                                  ),
                                  padding: const EdgeInsets.all(8),
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    rows[r][c] as String? ?? '',
                                    style: TextStyle(
                                      color: colors.ink,
                                      fontFamily: 'serif',
                                      fontSize: 16,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
