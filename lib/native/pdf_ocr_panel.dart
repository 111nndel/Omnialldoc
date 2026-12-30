import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import '../platform/document_files.dart';
import '../ui/plain_text_actions.dart';
import 'pdf_page_renderer.dart';
import 'pdf_text_export_dialog.dart' show pdfTextFilename;

class PdfOcrPanel extends StatefulWidget {
  const PdfOcrPanel({
    super.key,
    required this.recognize,
    required this.addLayer,
    this.readOnly = false,
    this.djvuCopy = false,
    required this.filename,
    required this.page,
    required this.saveData,
  });

  final Future<PdfOcrResult> Function()? recognize;
  final ValueChanged<List<PdfOcrWord>>? addLayer;
  final bool readOnly;
  final bool djvuCopy;
  final String filename;
  final int page;
  final SaveDocumentData saveData;

  @override
  State<PdfOcrPanel> createState() => _PdfOcrPanelState();
}

class _PdfOcrPanelState extends State<PdfOcrPanel> {
  bool _running = false, _failed = false;
  PdfOcrResult? _result;

  Future<void> _run(Future<PdfOcrResult> Function() recognize) async {
    setState(() {
      _running = true;
      _failed = false;
      _result = null;
    });
    try {
      final result = await recognize();
      if (mounted) setState(() => _result = result);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final recognize = widget.recognize;
    final result = _result;
    final text = result?.text;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const UiText('Русский и английский · на устройстве'),
        const SizedBox(height: 8),
        FilledButton(
          style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
          onPressed: _running || recognize == null
              ? null
              : () => _run(recognize),
          child: const UiText('Распознать страницу'),
        ),
        if (_running) ...[
          const LinearProgressIndicator(),
          const UiText('Распознаём текст…'),
        ],
        if (_failed) const UiText('Не удалось распознать страницу'),
        if (text != null && text.isEmpty)
          const UiText('На странице не распознан текст'),
        if (text != null && text.isNotEmpty) ...[
          if (!widget.readOnly && result!.words.isNotEmpty)
            FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
              onPressed: widget.addLayer == null
                  ? null
                  : () => widget.addLayer!(result.words),
              child: UiText(widget.djvuCopy ? 'Сохранить DjVu с текстовым слоем' : 'Добавить текстовый слой'),
            )
          else if (!widget.readOnly)
            const UiText('Координаты текста недоступны для сохранения'),
          PlainTextActions(
            text: () => text,
            name: pdfTextFilename(widget.filename, page: widget.page),
            saveData: widget.saveData,
            copyLabel: 'Скопировать распознанный текст',
          ),
          SelectableText(text, key: const Key('pdf-ocr-result')),
        ],
      ],
    );
  }
}
