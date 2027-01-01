import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import 'document_range_panel.dart';
import 'pdf_page_renderer.dart';

/// Keep a single raster in flight. Only the confirmed layers reach the editor.
class PageOcrBatch extends StatefulWidget {
  const PageOcrBatch({
    super.key,
    required this.page,
    required this.count,
    required this.djvu,
    required this.read,
    required this.recognize,
  });
  final int page, count;
  final bool djvu;
  final Future<PdfReadingText> Function(int) read;
  final Future<PdfOcrResult> Function(int) recognize;
  @override
  State<PageOcrBatch> createState() => _PageOcrBatchState();
}

class _PageOcrBatchState extends State<PageOcrBatch> {
  final changes = <Map<String, dynamic>>[];
  bool running = false, finished = false;
  int current = 0, total = 0;
  String? error;

  Future<void> scan(int start, int end) async {
    if (running) return;
    if (end - start >= 16) {
      setState(() => error = 'Выберите до 16 страниц за один раз.');
      return;
    }
    setState(() {
      changes.clear();
      error = null;
      running = true;
      current = 0;
      total = end - start + 1;
    });
    try {
      var bytes = 0;
      for (var i = start; i <= end; i++) {
        final existing = await widget.read(i);
        if (!mounted) return;
        if (!existing.truncated && existing.text.trim().isEmpty) {
          final result = await widget.recognize(i);
          if (!mounted) return;
          if (result.words.isNotEmpty) {
            final change = {
              'page': i,
              'words': [
                for (final w in result.words) {'text': w.text, 'rect': w.rect},
              ],
            };
            bytes += utf8.encode(jsonEncode(change)).length;
            if (bytes > (widget.djvu ? 1000000 : 4000000)) {
              setState(
                () => error = 'Слишком много текста. Выберите меньше страниц.',
              );
              return;
            }
            changes.add(change);
          }
        }
        setState(() => current++);
      }
      setState(() => finished = true);
    } catch (_) {
      if (mounted) setState(() => error = 'Не удалось распознать страницу');
    } finally {
      if (mounted) setState(() => running = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const UiText('Распознать несколько страниц'),
    scrollable: true,
    content: SizedBox(
      width: 360,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const UiText(
            'До 16 страниц. Пропускаем страницы с текстом и пустые результаты.',
          ),
          if (running) ...[
            LinearProgressIndicator(value: current / total),
            Text('$current / $total'),
          ] else if (finished) ...[
            if (changes.isEmpty)
              const UiText('Нет новых текстовых слоёв')
            else ...[
              const UiText('Добавить текст на страницы'),
              Text(changes.map((c) => c['page'] + 1).join(', ')),
            ],
          ] else ...[
            DocumentRangePanel(
              current: widget.page,
              count: widget.count,
              initialLast: (widget.page + 15).clamp(0, widget.count - 1),
              actions: [
                (
                  label: 'Распознать',
                  icon: Icons.document_scanner_outlined,
                  onPressed: scan,
                ),
              ],
            ),
            if (error != null) UiText(error!),
          ],
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const UiText('Отмена'),
      ),
      if (finished && changes.isNotEmpty)
        FilledButton(
          onPressed: () => Navigator.pop(context, changes),
          child: UiText(widget.djvu ? 'Сохранить копию' : 'Применить'),
        ),
    ],
  );
}
