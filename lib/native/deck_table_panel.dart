import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';

class DeckTablePanel extends StatefulWidget {
  const DeckTablePanel({
    super.key,
    required this.shapes,
    required this.selected,
    required this.apply,
    required this.canAdd,
    required this.pictures,
  });
  final List shapes;
  final int? selected;
  final bool canAdd;
  final ValueChanged<Map<String, dynamic>>? apply;
  final Widget? pictures;
  @override
  State<DeckTablePanel> createState() => _DeckTablePanelState();
}

class _DeckTablePanelState extends State<DeckTablePanel> {
  int rows = 3, cols = 2;
  Map? target;
  final edits = <(int, int), String>{};
  Iterable<Map> get tables =>
      widget.shapes.whereType<Map>().where((s) => s['table'] is Map);

  @override
  void initState() {
    super.initState();
    select(tables.where((s) => s['id'] == widget.selected).firstOrNull);
  }

  void select(Map? shape) {
    target = shape;
    edits.clear();
    final grid = target?['table']['cells'] as List?;
    rows = grid?.length ?? 3;
    cols = grid?.first.length as int? ?? 2;
  }

  String value(int r, int c) =>
      edits[(r, c)] ?? target?['table']['cells'][r][c] as String? ?? '';
  Widget count(String name, int n, int max, ValueChanged<int> update) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      UiText(name),
      const SizedBox(width: 8),
      DropdownButton<int>(
        value: n,
        items: [
          for (var i = 1; i <= max; i++)
            DropdownMenuItem(value: i, child: Text(i.toString())),
        ],
        onChanged: widget.apply == null
            ? null
            : (i) {
                if (i != null) setState(() => update(i));
              },
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final add = target == null;
    final ready =
        widget.apply != null && (add ? widget.canAdd : edits.isNotEmpty);
    var size = 0;
    for (var r = 0; r < rows; r++) {
      for (var c = 0; c < cols; c++) {
        final length = utf8.encode(value(r, c)).length;
        size += length > 1024 ? 65537 : length + 4;
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (tables.isNotEmpty)
          Wrap(
            spacing: 6,
            children: [
              for (final shape in [null, ...tables])
                ChoiceChip(
                  label: shape == null
                      ? const UiText('Новая таблица')
                      : Text(
                          shape['name']?.toString() ?? shape['id'].toString(),
                        ),
                  selected: shape == target,
                  onSelected: widget.apply == null
                      ? null
                      : (_) {
                          if (shape != target) setState(() => select(shape));
                        },
                ),
            ],
          ),
        if (add)
          Wrap(
            spacing: 18,
            children: [
              count('Строки', rows, 12, (v) => rows = v),
              count('Столбцы', cols, 8, (v) => cols = v),
            ],
          ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Column(
            children: [
              for (var r = 0; r < rows; r++)
                Row(
                  children: [
                    for (var c = 0; c < cols; c++)
                      SizedBox(
                        width: 142,
                        child: Padding(
                          padding: const EdgeInsets.all(3),
                          child: TextFormField(
                            key: ValueKey(
                              ['deck-cell', target?['id'], r, c].join('-'),
                            ),
                            initialValue: value(r, c),
                            enabled: widget.apply != null,
                            maxLength: 256,
                            textInputAction: TextInputAction.next,
                            decoration: InputDecoration(
                              labelText:
                                  String.fromCharCode(65 + c) +
                                  (r + 1).toString(),
                              counterText: '',
                              border: const OutlineInputBorder(),
                              isDense: true,
                            ),
                            onChanged: (text) => setState(() {
                              final original =
                                  target?['table']['cells'][r][c] ?? '';
                              if (text == original) {
                                edits.remove((r, c));
                              } else {
                                edits[(r, c)] = text;
                              }
                            }),
                          ),
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
        if (size > 65536) const UiText('Слишком много текста в таблице'),
        FilledButton(
          onPressed: !ready || size > 65536
              ? null
              : () {
                  FocusManager.instance.primaryFocus?.unfocus();
                  widget.apply!({
                    'action': add ? 'add_table' : 'edit_table',
                    if (!add) 'shape': target!['id'],
                    'cells': List.generate(
                      rows,
                      (r) => List.generate(cols, (c) => value(r, c)),
                    ),
                  });
                },
          child: UiText(add ? 'Вставить таблицу' : 'Обновить таблицу'),
        ),
        if (widget.pictures != null) ...[
          const UiText('Изображения из презентации'),
          widget.pictures!,
        ],
      ],
    );
  }
}

// A single paint pass keeps thumbnails independent of the number of cells.
class DeckTablePreview extends CustomPainter {
  const DeckTablePreview(this.table, this.ink);
  final Map table;
  final Color ink;
  @override
  void paint(Canvas canvas, Size size) {
    final rows = table['cells'] as List;
    final widths = (table['widths'] as List).cast<num>();
    final heights = (table['heights'] as List).cast<num>();
    final dx = size.width / widths.reduce((a, b) => a + b);
    final dy = size.height / heights.reduce((a, b) => a + b);
    final line = Paint()
      ..color = ink.withValues(alpha: .5)
      ..style = PaintingStyle.stroke
      ..strokeWidth = .5;
    final shade = Paint()..color = ink.withValues(alpha: .09);
    final header = Paint()..color = const Color(0xff315f99);
    var y = 0.0;
    for (var r = 0; r < rows.length; r++) {
      final h = dy * heights[r];
      final first = r == 0 && table['header'] == true;
      var x = 0.0;
      for (var c = 0; c < widths.length; c++) {
        final w = dx * widths[c];
        final rect = Rect.fromLTWH(x, y, w, h);
        if (first) {
          canvas.drawRect(rect, header);
        } else if (r.isOdd && table['banded'] == true) {
          canvas.drawRect(rect, shade);
        }
        canvas.drawRect(rect, line);
        final label = rows[r][c] as String;
        if (label.isNotEmpty && w > 7 && h > 4) {
          final text = TextPainter(
            text: TextSpan(
              text: label,
              style: TextStyle(
                fontSize: (h * .48).clamp(3.0, 18.0),
                color: first ? Colors.white : ink,
              ),
            ),
            maxLines: 1,
            ellipsis: '…',
            textDirection: TextDirection.ltr,
          )..layout(maxWidth: w - 6);
          canvas.save();
          canvas.clipRect(rect);
          text.paint(canvas, Offset(x + 3, y + (h - text.height) / 2));
          canvas.restore();
          text.dispose();
        }
        x += w;
      }
      y += h;
    }
  }

  @override
  bool shouldRepaint(DeckTablePreview old) =>
      old.table != table || old.ink != ink;
}
