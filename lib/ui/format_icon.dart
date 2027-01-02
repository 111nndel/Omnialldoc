import 'package:material_ui/material_ui.dart';

import '../workspace/editor_kind.dart';

/// The same mark is used on cards, in recent files and in the tab switcher.
class FormatIcon extends StatelessWidget {
  const FormatIcon({super.key, required this.kind, this.compact = false});

  final EditorKind kind;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final color = !compact
        ? Colors.white
        : kind == EditorKind.book &&
              Theme.of(context).brightness == Brightness.dark
        ? const Color(0xffc7b5ae)
        : kind.tint;
    final glyph = switch (kind) {
      EditorKind.book => Icon(Icons.menu_book_rounded, color: color),
      EditorKind.djvu => CustomPaint(
        size: Size.square(compact ? 24 : 30),
        painter: _DjvuMark(color),
      ),
      EditorKind.word => Icon(Icons.description_outlined, color: color),
      EditorKind.excel => Icon(Icons.grid_on_outlined, color: color),
      EditorKind.slides => Icon(Icons.slideshow_outlined, color: color),
      EditorKind.pdf => Icon(Icons.picture_as_pdf_outlined, color: color),
    };
    if (compact) return glyph;
    return QuickAccessIcon(color: kind.tint, child: glyph);
  }
}

class QuickAccessIcon extends StatelessWidget {
  const QuickAccessIcon({super.key, required this.color, required this.child});

  final Color color;
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    width: 44,
    height: 44,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(10),
    ),
    child: child,
  );
}

// Draw the small DJVU label as strokes. It stays readable at icon sizes
// regardless of the user's typeface, locale or text scale.
class _DjvuMark extends CustomPainter {
  const _DjvuMark(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 32, size.height / 32);
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2;
    final page = Path()
      ..moveTo(7, 13)
      ..lineTo(7, 2)
      ..lineTo(21, 2)
      ..lineTo(28, 9)
      ..lineTo(28, 30)
      ..lineTo(7, 30)
      ..lineTo(7, 24)
      ..moveTo(21, 2)
      ..lineTo(21, 9)
      ..lineTo(28, 9);
    canvas.drawPath(page, pen);
    canvas.drawRRect(
      RRect.fromLTRBR(2, 13, 24, 24, const Radius.circular(1)),
      pen..strokeWidth = 1.65,
    );
    final label = Path()
      ..moveTo(4.5, 16)
      ..lineTo(5.5, 16)
      ..quadraticBezierTo(7.5, 16, 7.5, 18.5)
      ..quadraticBezierTo(7.5, 21, 5.5, 21)
      ..lineTo(4.5, 21)
      ..close()
      ..moveTo(11.6, 16)
      ..lineTo(11.6, 19.6)
      ..cubicTo(11.6, 21.3, 9.5, 21.5, 9, 20.2)
      ..moveTo(13.5, 16)
      ..lineTo(15, 21)
      ..lineTo(16.5, 16)
      ..moveTo(18.5, 16)
      ..lineTo(18.5, 19.5)
      ..cubicTo(18.5, 21.6, 21.5, 21.6, 21.5, 19.5)
      ..lineTo(21.5, 16);
    canvas.drawPath(label, pen..strokeWidth = 1.45);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_DjvuMark oldDelegate) => oldDelegate.color != color;
}
