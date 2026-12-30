import 'package:material_ui/material_ui.dart';

import 'document_colors.dart';
import 'grid_plot.dart';

import '../native/grid_layout.dart';
import '../native/grid_window.dart';

/// The same editable sheet at reduced zoom, with visible empty cells and exact
/// native records. Painting avoids thousands of tiny widget layouts.
class GridCellsPainter extends CustomPainter {
  GridCellsPainter(
    this.layout,
    this.cells,
    this.selected, {
    required this.viewport,
    required this.scale,
    this.colors = DocumentColors.light,
    GridAxis? rows,
    GridAxis? columns,
  }) : rows = rows ?? layout.rows,
       columns = columns ?? layout.columns;
  final Rect viewport;
  final double scale;
  final DocumentColors colors;
  final GridLayout layout;
  final GridAxis rows, columns;
  final Map<String, dynamic> cells;
  final String selected;

  Rect cellRect(int row, int column) =>
      _cellRect(row, column, layout.mergeAt(row, column));

  Rect _cellRect(int row, int column, GridMerge? merge) {
    return Rect.fromLTRB(
      columns.offset(merge?.column ?? column),
      rows.offset(merge?.row ?? row),
      columns.offset((merge?.endColumn ?? column) + 1),
      rows.offset((merge?.endRow ?? row) + 1),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final fill = Paint(), line = Paint()..style = PaintingStyle.stroke;
    final text = TextPainter(textDirection: TextDirection.ltr);
    canvas.save();
    canvas.translate(-viewport.left, -viewport.top);
    canvas.clipRect(viewport);
    canvas.drawRect(viewport, Paint()..color = colors.paper);
    if (layout.showGridlines) {
      final grid = Paint()
        ..color = colors.rule
        ..strokeWidth = .7 / scale;
      for (final row in rows.visible(
        viewport.top,
        viewport.bottom,
        buffer: 0,
      )) {
        final y = rows.offset(row);
        canvas.drawLine(
          Offset(viewport.left, y),
          Offset(viewport.right, y),
          grid,
        );
      }
      for (final column in columns.visible(
        viewport.left,
        viewport.right,
        buffer: 0,
      )) {
        final x = columns.offset(column);
        canvas.drawLine(
          Offset(x, viewport.top),
          Offset(x, viewport.bottom),
          grid,
        );
      }
    }
    // Clear interior gridlines of merges, including empty merge anchors.
    final visibleMerges = layout.mergesIn(
      GridBounds(
        rows.indexAt(viewport.top),
        columns.indexAt(viewport.left),
        rows.indexAt(viewport.bottom),
        columns.indexAt(viewport.right),
      ),
    );
    for (final merge in visibleMerges) {
      final rect = _cellRect(merge.row, merge.column, merge);
      if (!rect.overlaps(viewport)) continue;
      canvas.drawRect(rect, Paint()..color = colors.paper);
      if (layout.showGridlines) {
        canvas.drawRect(
          rect,
          Paint()
            ..color = colors.rule
            ..style = PaintingStyle.stroke
            ..strokeWidth = .7 / scale,
        );
      }
    }
    try {
      for (final entry in cells.entries) {
        final at = gridAddress(entry.key);
        if (at == null || entry.value is! Map) continue;
        final merge = layout.mergeAt(at.row, at.column);
        if (merge != null &&
            (at.row != merge.row || at.column != merge.column)) {
          continue;
        }
        final item = entry.value as Map;
        final rect = _cellRect(at.row, at.column, merge);
        if (rect.isEmpty || !rect.overlaps(viewport)) continue;
        final style = item['style'] as Map? ?? const {};
        fill.color = DocumentColors.explicitRgb(style['fill']) ?? colors.paper;
        canvas.drawRect(rect, fill);
        final borders = style['borders'] as Map? ?? const {};
        for (final edge in ['left', 'right', 'top', 'bottom']) {
          final border = borders[edge] as Map? ?? const {};
          final width = (border['width'] as num?)?.toDouble() ?? 0;
          if (width <= 0 && !layout.showGridlines) continue;
          line.color = width > 0
              ? DocumentColors.explicitRgb(border['color']) ??
                    (colors.dark ? colors.ink : Colors.black)
              : colors.rule;
          line.strokeWidth = width > 0 ? width.clamp(.3, 6).toDouble() : .7;
          final (a, b) = switch (edge) {
            'left' => (rect.topLeft, rect.bottomLeft),
            'right' => (rect.topRight, rect.bottomRight),
            'top' => (rect.topLeft, rect.topRight),
            _ => (rect.bottomLeft, rect.bottomRight),
          };
          canvas.drawLine(a, b, line);
        }
        final value = item['display']?.toString() ?? '';
        if (value.isEmpty || rect.width <= 6) continue;
        final numeric = item['numeric'] == true;
        final align = switch (style['align']) {
          'center' => TextAlign.center,
          'right' => TextAlign.right,
          'left' => TextAlign.left,
          _ => numeric ? TextAlign.right : TextAlign.left,
        };
        text.textAlign = align;
        text.maxLines = style['wrap'] == true ? null : 1;
        text.text = TextSpan(
          text: value,
          style: TextStyle(
            fontSize: ((style['fontSize'] as num?)?.toDouble() ?? 12) * 4 / 3,
            height: 1.1,
            color: colors.gridInk(
              DocumentColors.explicitRgb(style['color']),
              fill.color,
            ),
            fontFamily: style['fontName'] as String?,
            fontWeight: style['bold'] == true
                ? FontWeight.bold
                : FontWeight.normal,
            fontStyle: style['italic'] == true
                ? FontStyle.italic
                : FontStyle.normal,
            decoration: TextDecoration.combine([
              if (style['underline'] == true) TextDecoration.underline,
              if (style['strike'] == true) TextDecoration.lineThrough,
            ]),
          ),
        );
        final indent = ((style['indent'] as num?)?.toDouble() ?? 0) * 8;
        final available = rect.width - 6 - indent;
        if (available <= 0) continue;
        text.layout(
          maxWidth: style['wrap'] == true ? available : double.infinity,
        );
        final shrink =
            style['shrink'] == true &&
                style['wrap'] != true &&
                text.width > available
            ? available / text.width
            : 1.0;
        final width = text.width * shrink, height = text.height * shrink;
        final x =
            rect.left +
            3 +
            indent +
            (align == TextAlign.right
                ? available - width
                : align == TextAlign.center
                ? (available - width) / 2
                : 0);
        final y =
            rect.top +
            switch (style['verticalAlign']) {
              'top' => 0.0,
              'bottom' => rect.height - height,
              _ => (rect.height - height) / 2,
            };
        canvas.save();
        canvas.clipRect(rect.deflate(1));
        canvas.translate(x, y);
        canvas.scale(shrink);
        text.paint(canvas, Offset.zero);
        canvas.restore();
      }
      for (final entry in layout.sparks.entries) {
        final at = gridAddress(entry.key);
        if (at == null || (cells[entry.key]?['display'] ?? '') != '') continue;
        final rect = cellRect(at.row, at.column);
        if (rect.isEmpty || !rect.overlaps(viewport)) continue;
        final plot = GridPlot.spark(entry.value, colors.ink);
        if (plot == null) continue;
        canvas.save();
        canvas.translate(rect.left, rect.top);
        plot.paint(canvas, rect.size);
        canvas.restore();
      }
      final at = gridAddress(selected);
      if (at != null) {
        line
          ..color = const Color(0xff188458)
          ..strokeWidth = 2;
        canvas.drawRect(cellRect(at.row, at.column), line);
      }
    } finally {
      text.dispose();
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(GridCellsPainter old) =>
      !identical(layout, old.layout) ||
      !identical(rows, old.rows) ||
      !identical(columns, old.columns) ||
      !identical(cells, old.cells) ||
      selected != old.selected ||
      colors != old.colors ||
      viewport != old.viewport ||
      scale != old.scale;
}
