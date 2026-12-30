import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';

enum PdfPen {
  redact('Редакция данных', Color(0xff000000), 1),
  ink('Рисование', Color(0xff0066de), 2),
  highlight('Выделить', Color(0x59fff000), 14),
  signature('Рукописная подпись', Color(0xff000000), 1.5),
  mark('Отметка', Color(0xff0066de), 2);

  const PdfPen(this.title, this.color, this.width);
  final String title;
  final Color color;
  final double width;
}

class PdfDrawing extends StatefulWidget {
  const PdfDrawing({
    super.key,
    required this.pen,
    required this.page,
    required this.render,
  });
  final PdfPen pen;
  final Size page;
  final Future<Uint8List> Function() render;

  @override
  State<PdfDrawing> createState() => _PdfDrawingState();
}

class _PdfDrawingState extends State<PdfDrawing> {
  late final image = widget.render();
  final strokes = <List<Offset>>[];
  final revision = ValueNotifier(0);
  bool pan = false;
  int? pointer;
  int points = 0;
  bool get full => points >= 8192 || strokes.length >= 128;

  @override
  void dispose() {
    revision.dispose();
    super.dispose();
  }

  Offset normalized(Offset at, Size size) => Offset(
    (at.dx / size.width).clamp(0, 1).toDouble(),
    (at.dy / size.height).clamp(0, 1).toDouble(),
  );

  void start(PointerDownEvent event, Size size) {
    if (pointer != null || full) return;
    if (widget.pen == PdfPen.mark) {
      if (points > 8189) return;
      final delta = (12 / widget.page.width).clamp(.004, .1).toDouble();
      final height = (12 / widget.page.height).clamp(.004, .1).toDouble();
      final point = normalized(event.localPosition, size);
      final x = point.dx.clamp(delta, 1 - delta).toDouble();
      final y = point.dy.clamp(height, 1 - height).toDouble();
      strokes.add([
        Offset(x - delta, y),
        Offset(x - delta * .35, y + height * .7),
        Offset(x + delta, y - height),
      ]);
      points += 3;
      revision.value++;
      setState(() {});
      return;
    }
    if (points > 8190) return;
    pointer = event.pointer;
    strokes.add([normalized(event.localPosition, size)]);
    points++;
    setState(() {});
  }

  void move(PointerEvent event, Size size) {
    if (pointer != event.pointer || points >= 8192) return;
    final next = normalized(event.localPosition, size);
    if (strokes.last.last == next) return;
    if (widget.pen == PdfPen.redact && strokes.last.length == 2) {
      strokes.last.last = next;
      revision.value++;
      return;
    }
    strokes.last.add(next);
    points++;
    revision.value++;
  }

  void end(PointerEvent event, Size size) {
    if (pointer != event.pointer) return;
    if (event is PointerUpEvent) move(event, size);
    pointer = null;
    if (strokes.last.length < 2 ||
        event is PointerCancelEvent ||
        (widget.pen == PdfPen.redact &&
            Rect.fromPoints(strokes.last.first, strokes.last.last).isEmpty)) {
      undo();
    } else {
      setState(() {});
    }
  }

  void undo() {
    points -= strokes.removeLast().length;
    revision.value++;
    setState(() {});
  }

  void apply() {
    if (widget.pen == PdfPen.redact) {
      final rects = [
        for (final line in strokes) Rect.fromPoints(line.first, line.last),
      ];
      Navigator.pop(context, {
        'rects': [
          for (final r in rects) [r.left, r.top, r.right, r.bottom],
        ],
      });
      return;
    }
    Navigator.pop(context, {
      'pen': widget.pen.name,
      'strokes': [
        for (final stroke in strokes)
          [
            for (final p in stroke) [p.dx, p.dy],
          ],
      ],
    });
  }

  @override
  Widget build(BuildContext context) {
    final ready = strokes.isNotEmpty && pointer == null;
    return Scaffold(
      appBar: AppBar(
        title: UiText(widget.pen.title),
        actions: [
          IconButton(
            tooltip: tr(context, pan ? 'Рисование' : 'Масштаб'),
            icon: Icon(pan ? Icons.edit_outlined : Icons.pan_tool_outlined),
            onPressed: pointer != null
                ? null
                : () => setState(() => pan = !pan),
          ),
          IconButton(
            tooltip: tr(context, 'Отменить'),
            icon: const Icon(Icons.undo),
            onPressed: ready ? undo : null,
          ),
          IconButton(
            key: const Key('pdf-drawing-apply'),
            tooltip: tr(context, 'Применить'),
            icon: const Icon(Icons.check),
            onPressed: ready ? apply : null,
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (widget.pen == PdfPen.redact)
              const UiText(
                'Выделите прямоугольники. Содержимое этих областей будет удалено из копии. Проверьте копию перед отправкой.',
              ),
            if (widget.pen == PdfPen.signature)
              const UiText('Подпись рисунком без сертификата'),
            if (full || points > (widget.pen == PdfPen.mark ? 8189 : 8190))
              const UiText(
                'Достигнут предел. Примените рисунок или отмените штрих.',
              ),
            Expanded(
              child: FutureBuilder<Uint8List>(
                future: image,
                builder: (_, snapshot) {
                  if (snapshot.hasError) {
                    return const Center(
                      child: UiText('Не удалось загрузить страницу'),
                    );
                  }
                  if (!snapshot.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  return InteractiveViewer(
                    panEnabled: pan,
                    scaleEnabled: pan,
                    maxScale: 6,
                    child: Center(
                      child: AspectRatio(
                        aspectRatio: widget.page.aspectRatio,
                        child: LayoutBuilder(
                          builder: (_, constraints) {
                            final size = constraints.biggest;
                            return Listener(
                              key: const Key('pdf-drawing-canvas'),
                              behavior: HitTestBehavior.opaque,
                              onPointerDown: pan ? null : (e) => start(e, size),
                              onPointerMove: pan ? null : (e) => move(e, size),
                              onPointerUp: pan ? null : (e) => end(e, size),
                              onPointerCancel: pan ? null : (e) => end(e, size),
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  RepaintBoundary(
                                    child: Image.memory(
                                      snapshot.requireData,
                                      fit: BoxFit.fill,
                                    ),
                                  ),
                                  RepaintBoundary(
                                    child: CustomPaint(
                                      painter: _StrokePainter(
                                        widget.pen,
                                        widget.page,
                                        strokes,
                                        revision,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StrokePainter extends CustomPainter {
  _StrokePainter(this.pen, this.page, this.lines, ValueNotifier<int> revision)
    : super(repaint: revision);
  final PdfPen pen;
  final Size page;
  final List<List<Offset>> lines;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = pen.color
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke
      ..strokeWidth = pen.width * size.width / page.width;
    for (final line in lines) {
      if (line.length < 2) continue;
      if (pen == PdfPen.redact) {
        final rect = Rect.fromPoints(
          line.first.scale(size.width, size.height),
          line.last.scale(size.width, size.height),
        );
        canvas.drawRect(rect, paint..style = PaintingStyle.fill);
        continue;
      }
      final path = Path()
        ..moveTo(line.first.dx * size.width, line.first.dy * size.height);
      for (final point in line.skip(1)) {
        path.lineTo(point.dx * size.width, point.dy * size.height);
      }
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(_StrokePainter old) =>
      old.pen != pen || old.page != page || old.lines != lines;
}
