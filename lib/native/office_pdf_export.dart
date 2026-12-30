import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import '../platform/document_files.dart';
import '../workspace/editor_kind.dart';
import '../workspace/editor_launch.dart';
import 'document_backend.dart';
import 'native_pdf_screen.dart';

/// Always print the editor's current snapshot, including unsaved edits. A PDF
/// copy must not replace its source in the draft store or reset undo history.
Future<void> exportOfficePdf(
  BuildContext context, {
  required PdfExportDocuments backend,
  required NativeDocumentKind kind,
  required Uint8List bytes,
  required String name,
  required DocumentFiles files,
  required ValueChanged<String> notify,
  int sheet = 0,
}) async {
  bool comments = false, all = false, fit = false;
  String layout = 'slides';
  final preview = await showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        title: const UiText('Экспорт в PDF'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (kind == NativeDocumentKind.word)
              CheckboxListTile(
                value: comments,
                title: const UiText('Включить комментарии'),
                onChanged: (v) => update(() => comments = v == true),
              ),
            if (kind == NativeDocumentKind.grid) ...[
              SwitchListTile(
                value: all,
                title: UiText(all ? 'Все видимые листы' : 'Текущий лист'),
                onChanged: (v) => update(() => all = v),
              ),
              CheckboxListTile(
                value: fit,
                title: const UiText('Вписать лист в страницу'),
                onChanged: (v) => update(() => fit = v == true),
              ),
            ],
            if (kind == NativeDocumentKind.deck)
              for (final (id, label) in const [
                ('slides', 'Один слайд на странице'),
                ('notes', 'Слайды с заметками'),
                ('handouts', 'Четыре слайда на странице'),
              ])
                ListTile(
                  leading: Icon(
                    layout == id
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                  ),
                  title: UiText(label),
                  selected: layout == id,
                  onTap: () => update(() => layout = id),
                ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const UiText('Отмена'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const UiText('Предпросмотр'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, false),
            child: const UiText('Сохранить PDF'),
          ),
        ],
      ),
    ),
  );
  if (!context.mounted || preview == null) return;
  final output = await backend.exportPdf(bytes, {
    if (kind == NativeDocumentKind.word) 'comments': comments,
    if (kind == NativeDocumentKind.grid) ...{
      'sheet': sheet,
      'all': all,
      'fit': fit,
      'name': name,
    },
    if (kind == NativeDocumentKind.deck) 'layout': layout,
  });
  if (!context.mounted) return;
  final pdfName = '${name.replaceFirst(RegExp(r'\.[^.]+$'), '')}.pdf';
  if (preview) {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => NativePdfScreen(
          previewOnly: true,
          files: files,
          launch: EditorLaunch(bytes: output, name: pdfName),
        ),
      ),
    );
  } else {
    final path = await files.save(
      kind: EditorKind.pdf,
      bytes: output,
      name: pdfName,
    );
    if (path != null && context.mounted) notify('PDF сохранён');
  }
}
