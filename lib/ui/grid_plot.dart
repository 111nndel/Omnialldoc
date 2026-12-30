import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// A lightweight preview of a local range. Missing values break a line.
class GridPlot extends CustomPainter {
  const GridPlot(this.kind, this.series, this.color);
  final String kind;
  final List series;
  final Color color;
  static GridPlot? spark(Map? item, Color color) {
    final points = item?['values'];
    return points is List
        ? GridPlot(item!['type'] as String, [points], color)
        : null;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 5 || size.height < 5 || series.isEmpty) return;
    final lines = series.whereType<List>().toList();
    double lo = kind == 'line' ? double.infinity : 0;
    double hi = kind == 'line' ? double.negativeInfinity : 0;
    var count = 0;
    for (final points in lines) {
      count = math.max(count, points.length);
      for (final n in points.whereType<num>()) {
        final v = n.toDouble();
        lo = math.min(lo, v);
        hi = math.max(hi, v);
      }
    }
    if (count == 0 || !lo.isFinite || !(hi - lo).isFinite) return;
    if (kind == 'winLoss') {
      lo = -1;
      hi = 1;
    }
    final area = (Offset.zero & size).deflate(2);
    double y(double value) => hi == lo
        ? area.center.dy
        : area.top + (hi - value) / (hi - lo) * area.height;
    final step = area.width / count;
    final width = .85 * step / lines.length;
    final brush = Paint()
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    if (lo < 0 && hi > 0) {
      brush.color = color.withValues(alpha: .28);
      canvas.drawLine(Offset(area.left, y(0)), Offset(area.right, y(0)), brush);
    }
    const palette = [
      Colors.teal,
      Colors.orange,
      Colors.purple,
      Colors.blue,
      Colors.red,
      Colors.amber,
      Colors.brown,
    ];
    for (final (i, points) in lines.indexed) {
      brush.color = i == 0 ? color : palette[(i - 1) % palette.length];
      Offset? last;
      for (final (j, point) in points.indexed) {
        if (point is! num) {
          last = null;
          continue;
        }
        final n = point.toDouble();
        if (kind == 'line') {
          final x = count == 1
              ? area.center.dx
              : area.left + area.width * j / (count - 1);
          final next = Offset(x, y(n));
          if (last != null) canvas.drawLine(last, next, brush);
          if (count < 42 || last == null) canvas.drawCircle(next, 1.5, brush);
          last = next;
        } else {
          final x = area.left + (j + .075) * step + i * width;
          canvas.drawRect(
            Rect.fromPoints(
              Offset(x, y(0)),
              Offset(x + width, y(kind == 'winLoss' ? n.sign : n)),
            ),
            brush,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(GridPlot oldDelegate) =>
      oldDelegate.kind != kind ||
      oldDelegate.series != series ||
      oldDelegate.color != color;
}
