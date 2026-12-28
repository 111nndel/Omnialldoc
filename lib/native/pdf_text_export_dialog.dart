import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import '../platform/document_files.dart';
import '../ui/plain_text_actions.dart';
import 'pdf_page_renderer.dart';

String pdfTextFilename(String pdfName, {int? page}) {
  final stem = pdfName.replaceFirst(
    RegExp(r'\.(pdf|djvu?)$', caseSensitive: false),
    '',
  );
  return page == null ? '$stem.txt' : '$stem-page-${page + 1}.txt';
}

class PdfTextExportDialog extends StatefulWidget {
  const PdfTextExportDialog({
    super.key,
    required this.page,
    required this.pageCount,
    required this.filename,
    required this.readPage,
    required this.saveData,
    this.recognizePage,
    this.djvu = false,
  });

  final bool djvu;
  final int page, pageCount;
  final String filename;
  final Future<PdfReadingText> Function(int) readPage;
  final Future<PdfOcrResult> Function(int)? recognizePage;
  final SaveDocumentData saveData;

  @override
  State<PdfTextExportDialog> createState() => _PdfTextExportDialogState();
}

class _PdfTextExportDialogState extends State<PdfTextExportDialog> {
  static const _previewLimit = 12000;
  static const _exportLimit = 2 * 1024 * 1024;
  bool _whole = false, _busy = false, _stop = false, _incomplete = false;
  int _processed = 0;
  String? _result;
  bool _failed = false;

  int get _count => _whole ? widget.pageCount : 1;

  Future<void> _extract() async {
    if (_busy) return;
    setState(() {
      _result = null;
      _failed = false;
      _incomplete = false;
      _busy = true;
      _stop = false;
      _processed = 0;
    });
    final first = _whole ? 0 : widget.page;
    final output = StringBuffer();
    var incomplete = false;
    try {
      for (var i = 0; i < _count; i++) {
        if (!mounted || _stop) break;
        final page = first + i;
        final result = await widget.readPage(page);
        if (!mounted || _stop) break;
        var text = result.text.trim();
        incomplete |= result.truncated;
        final recognize = widget.recognizePage;
        if (text.isEmpty && !result.truncated && recognize != null) {
          text = (await recognize(page)).text.trim();
          if (!mounted || _stop) break;
        }
        if (text.isNotEmpty) {
          final separator = output.isEmpty ? '' : '\n\n';
          final remaining = _exportLimit - output.length - separator.length;
          if (text.length > remaining) {
            if (remaining > 0) {
              output
                ..write(separator)
                ..write(_prefix(text, remaining));
            }
            incomplete = true;
            break;
          }
          output
            ..write(separator)
            ..write(text);
        }
        setState(() => _processed = i + 1);
      }
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _incomplete = incomplete || _stop || _processed < _count;
          _result = output.toString();
        });
      }
    }
  }

  static String _prefix(String text, int limit) {
    if (text.length <= limit) return text;
    final last = text.codeUnitAt(limit - 1);
    return text.substring(
      0,
      last >= 0xd800 && last <= 0xdbff ? limit - 1 : limit,
    );
  }

  void _setScope(bool whole) {
    if (_whole == whole) return;
    setState(() {
      _whole = whole;
      _result = null;
      _failed = false;
      _incomplete = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    return AlertDialog(
      scrollable: true,
      title: UiText(widget.djvu ? 'Извлечь текст из DjVu' : 'Извлечь текст из PDF'),
      content: SizedBox(
        width: 480,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.pageCount > 1)
              Wrap(
                spacing: 8,
                children: [
                  for (final (whole, label) in [
                    (false, 'Текущая страница'),
                    (true, widget.djvu ? 'Весь документ' : 'Весь PDF'),
                  ])
                    ChoiceChip(
                      label: UiText(label),
                      selected: whole == _whole,
                      onSelected: _busy ? null : (_) => _setScope(whole),
                    ),
                ],
              ),
            if (_busy) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(value: _processed / _count),
              UiText('Обработано $_processed из $_count страниц'),
            ],
            if (_failed)
              UiText(
                'Не удалось извлечь текст со страницы ${(_whole ? 0 : widget.page) + _processed + 1}.',
              ),
            if (result != null) ...[
              const SizedBox(height: 12),
              if (_incomplete && result.isNotEmpty)
                const UiText('Получена часть текста документа.'),
              if (result.isEmpty && !_failed) const UiText('Текст не найден'),
              if (result.isNotEmpty) ...[
                SelectableText(
                  _prefix(result, _previewLimit),
                  key: const Key('pdf-plain-text'),
                ),
                if (result.length > _previewLimit)
                  const UiText('В окне показано начало текста.'),
                const SizedBox(height: 12),
                PlainTextActions(
                  text: () => result,
                  name: pdfTextFilename(
                    widget.filename,
                    page: _whole ? null : widget.page,
                  ),
                  saveData: widget.saveData,
                ),
              ],
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const UiText('Закрыть'),
        ),
        if (_busy)
          TextButton(
            onPressed: _stop ? null : () => setState(() => _stop = true),
            child: const UiText('Остановить'),
          )
        else
          FilledButton(
            onPressed: _extract,
            child: const UiText('Получить текст'),
          ),
      ],
    );
  }
}
