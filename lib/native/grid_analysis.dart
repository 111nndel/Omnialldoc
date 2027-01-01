import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import '../ui/grid_plot.dart';
import 'grid_selection.dart';
import 'grid_layout.dart';
import 'grid_window.dart';

class GridAnalysis extends StatefulWidget {
  const GridAnalysis({
    super.key,
    required this.mode,
    required this.initial,
    required this.layout,
    required this.apply,
    this.blocked,
  });
  final String mode;
  final GridSelection initial;
  final GridLayout layout;
  final String? blocked;
  final ValueChanged<Map<String, dynamic>>? apply;

  @override
  State<GridAnalysis> createState() => _GridAnalysisState();
}

class _GridAnalysisState extends State<GridAnalysis> {
  late GridSelection? range = widget.initial;
  String type = 'line', title = '', aggregate = 'sum';
  int group = 0, value = 1;

  Widget choices(
    String label,
    Map<String, String> items,
    String active,
    ValueChanged<String> change,
  ) => Wrap(
    spacing: 8,
    children: [
      for (final entry in items.entries)
        ChoiceChip(
          key: ValueKey((label, entry.key)),
          label: UiText(entry.value),
          selected: active == entry.key,
          onSelected: (_) => setState(() => change(entry.key)),
        ),
    ],
  );

  Widget field(
    GridSelection r,
    String label,
    int current,
    ValueChanged<int> change,
  ) => DropdownButtonFormField<int>(
    key: ValueKey((label, r.address)),
    initialValue: current,
    isExpanded: true,
    menuMaxHeight: 280,
    decoration: InputDecoration(labelText: tr(context, label)),
    items: [
      for (var i = 0; i <= r.endColumn - r.column; i++)
        DropdownMenuItem(value: i, child: Text(gridColumnName(r.column + i))),
    ],
    onChanged: (v) {
      if (v != null) setState(() => change(v));
    },
  );

  @override
  Widget build(BuildContext context) {
    final r = range;
    final layout = widget.layout;
    final mode = widget.mode;
    final enabled = widget.apply != null && widget.blocked == null;
    final valid =
        r != null &&
        r.cellCount <= GridSelection.maxCells &&
        layout.mergesIn(r).isEmpty;
    final kind = choices(
      'plot',
      {'line': 'Линия', 'column': 'Столбцы',
       if (mode == 'chart') ...{
         'bar': 'Полосы', 'area': 'Области',
         'pie': 'Круговая', 'doughnut': 'Кольцевая',
       },
      },
      type,
      (v) => type = v,
    );
    VoidCallback? action(
      String name, [
      Map<String, dynamic> args = const {},
      String? anchor,
    ]) {
      if (!enabled || (anchor == null && !valid)) return null;
      return () => widget.apply!({
        'action': name,
        'range': anchor ?? r!.address,
        ...args,
      });
    }

    final spark =
        valid &&
        r.cellCount > 1 &&
        (r.column == r.endColumn || r.row == r.endRow) &&
        r.endColumn + 1 < gridMaxColumns;
    final chart = valid && r.row < r.endRow && r.endColumn - r.column < 8;
    final pivot =
        valid &&
        r.row < r.endRow &&
        r.column < r.endColumn &&
        r.endColumn - r.column < 256;
    final table =
        valid &&
        r.row < r.endRow &&
        !layout.tables.any(
          (t) =>
              t.row <= r.endRow &&
              t.endRow >= r.row &&
              t.column <= r.endColumn &&
              t.endColumn >= r.column,
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.blocked != null) UiText(widget.blocked!),
        TextFormField(
          key: const Key('analysis-range'),
          initialValue: widget.initial.address,
          decoration: InputDecoration(
            labelText: tr(context, 'Диапазон'),
            hintText: 'A1:B12',
          ),
          textCapitalization: TextCapitalization.characters,
          onChanged: (s) => setState(() {
            range = GridSelection.parse(s);
            group = 0;
            value = 1;
          }),
        ),
        if (!valid) const UiText('Выберите до 4096 ячеек без объединений'),
        if (mode == 'chart') ...[
          if (!chart)
            const UiText('Нужны минимум две строки и до восьми столбцов'),
          TextField(
            maxLength: 128,
            decoration: InputDecoration(
              labelText: tr(context, 'Название диаграммы'),
              counterText: '',
            ),
            onChanged: (v) => title = v,
          ),
          kind,
          FilledButton(
            onPressed: chart
                ? action('chart', {'type': type, 'title': title})
                : null,
            child: const UiText('Вставить диаграмму'),
          ),
          for (final c in layout.charts) ...[
            ListTile(
              title: Text(
                [
                  c['at'],
                  c['title'],
                ].whereType<String>().where((s) => s.isNotEmpty).join(' · '),
              ),
              trailing: IconButton(
                icon: const Icon(Icons.delete_outline),
                tooltip: tr(context, 'Удалить диаграмму'),
                onPressed: action('delete_chart', {
                  'id': c['id'],
                }, c['at'] as String),
              ),
            ),
            if (c['series'] case final List data)
              SizedBox(
                height: 118,
                child: CustomPaint(
                  painter: GridPlot(
                    c['type'] as String,
                    data,
                    Theme.of(context).colorScheme.primary,
                  ),
                ),
              )
            else
              const UiText('Предпросмотр недоступен'),
          ],
        ] else if (mode == 'pivot') ...[
          if (!pivot)
            const UiText(
              'Выберите от 2 до 256 столбцов с заголовками и данными',
            ),
          if (pivot) ...[
            field(r, 'Группировать по', group, (v) => group = v),
            field(r, 'Значения', value, (v) => value = v),
            choices(
              'aggregate',
              {'sum': 'Сумма', 'count': 'Количество', 'average': 'Среднее'},
              aggregate,
              (v) => aggregate = v,
            ),
            FilledButton(
              onPressed: group == value
                  ? null
                  : action('pivot', {
                      'group': group,
                      'valueColumn': value,
                      'function': aggregate,
                    }),
              child: const UiText('Создать на новом листе'),
            ),
          ],
          for (final p in layout.pivots)
            ListTile(
              title: Text(p['name'] as String),
              subtitle: Text(p['at'] as String),
              trailing: IconButton(
                icon: const Icon(Icons.refresh),
                tooltip: tr(context, 'Обновить сводную таблицу'),
                onPressed: action('refresh_pivot', {
                  'id': p['id'],
                }, p['at'] as String),
              ),
            ),
        ] else ...[
          const UiText('В первой строке нужны уникальные текстовые заголовки'),
          FilledButton(
            onPressed: table ? action('table') : null,
            child: const UiText('Создать таблицу'),
          ),
          for (final t in layout.tables.take(64))
            Text(GridSelection(t.row, t.column, t.endRow, t.endColumn).address),
          if (spark) ...[
            Text(
              [
                tr(context, 'Спарклайн'),
                gridColumnName(r.endColumn + 1) + (r.row + 1).toString(),
              ].join(' → '),
            ),
            kind,
            FilledButton(
              onPressed: action('sparkline', {'type': type}),
              child: const UiText('Вставить спарклайн'),
            ),
          ] else
            const UiText(
              'Для спарклайна выберите одну строку или столбец со свободной ячейкой справа',
            ),
          if (r != null &&
              r.cellCount == 1 &&
              layout.sparks.containsKey(r.address.split(':').first))
            OutlinedButton(
              onPressed: action('remove_sparkline'),
              child: const UiText('Удалить спарклайн'),
            ),
        ],
      ],
    );
  }
}
