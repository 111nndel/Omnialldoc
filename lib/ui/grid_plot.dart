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
    if (lo < 0 &&
        hi > 0 &&
        (kind == 'line' ||
            kind == 'column' ||
            kind == 'area' ||
            kind == 'winLoss')) {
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
    if (kind == 'pie' || kind == 'doughnut') {
      final radius = area.shortestSide / 2;
      final rings = kind == 'pie' ? 1 : lines.length;
      for (var k = 0; k < rings; k++) {
        final points = lines[k];
        final sum = points.whereType<num>().fold(0.0, (v, n) => v + n.abs());
        if (!sum.isFinite || sum == 0) continue;
        final pie = kind == 'pie';
        final thickness = radius * .62 / rings;
        final rect = Rect.fromCircle(
          center: area.center,
          radius: pie ? radius : radius - (k + .5) * thickness,
        );
        brush
          ..strokeCap = StrokeCap.butt
          ..style = pie ? PaintingStyle.fill : PaintingStyle.stroke
          ..strokeWidth = thickness;
        var start = -math.pi / 2;
        for (final (i, n) in points.indexed) {
          if (n is! num || n == 0) continue;
          brush.color = i == 0 ? color : palette[(i - 1) % palette.length];
          final arc = n.abs() / sum * math.pi * 2;
          canvas.drawArc(rect, start, arc, pie, brush);
          start += arc;
        }
      }
      return;
    }
    for (final (i, points) in lines.indexed) {
      brush.color = i == 0 ? color : palette[(i - 1) % palette.length];
      Offset? last;
      for (final (j, point) in points.indexed) {
        if (point is! num) {
          last = null;
          continue;
        }
        final n = point.toDouble();
        if (kind == 'bar') {
          final slot = area.height / count;
          final thickness = slot * .85 / lines.length;
          final top = area.top + (j + .075) * slot + i * thickness;
          double x(double v) => hi == lo
              ? area.left
              : area.left + (v - lo) / (hi - lo) * area.width;
          canvas.drawRect(
            Rect.fromPoints(Offset(x(0), top), Offset(x(n), top + thickness)),
            brush,
          );
        } else if (kind == 'line' || kind == 'area') {
          final x = count == 1
              ? area.center.dx
              : area.left + area.width * j / (count - 1);
          final next = Offset(x, y(n));
          if (last != null) {
            if (kind == 'area') {
              canvas.drawPath(
                Path()
                  ..moveTo(last.dx, y(0))
                  ..lineTo(last.dx, last.dy)
                  ..lineTo(next.dx, next.dy)
                  ..lineTo(next.dx, y(0))
                  ..close(),
                Paint()..color = brush.color.withValues(alpha: .28),
              );
            }
            canvas.drawLine(last, next, brush);
          }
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
