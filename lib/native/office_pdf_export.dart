import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import '../platform/document_files.dart';
import 'document_backend.dart';
import 'native_pdf_screen.dart';
import 'pdf_export.dart';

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
  final destination = await choosePdfDestination(
    context,
    options: StatefulBuilder(
      builder: (context, update) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (kind == NativeDocumentKind.word)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: comments,
              title: const UiText('Включить комментарии'),
              onChanged: (v) => update(() => comments = v == true),
            ),
          if (kind == NativeDocumentKind.grid) ...[
            PdfChoices<bool>(
              value: all,
              options: const [
                (false, 'Текущий лист'),
                (true, 'Все видимые листы'),
              ],
              onChanged: (v) => update(() => all = v),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: fit,
              title: const UiText('Вписать лист в страницу'),
              onChanged: (v) => update(() => fit = v == true),
            ),
          ],
          if (kind == NativeDocumentKind.deck)
            PdfChoices<String>(
              value: layout,
              options: const [
                ('slides', 'Один слайд на странице'),
                ('notes', 'Слайды с заметками'),
                ('handouts', 'Четыре слайда на странице'),
              ],
              onChanged: (v) => update(() => layout = v),
            ),
        ],
      ),
    ),
  );
  if (!context.mounted || destination == null) return;
  await exportPdfSnapshot(
    context,
    destination: destination,
    name: pdfOutputName(name),
    files: files,
    notify: notify,
    preview: NativePdfScreen.preview,
    generate: () => backend.exportPdf(bytes, {
      if (kind == NativeDocumentKind.word) 'comments': comments,
      if (kind == NativeDocumentKind.grid) ...{
        'sheet': sheet,
        'all': all,
        'fit': fit,
        'name': name,
      },
      if (kind == NativeDocumentKind.deck) 'layout': layout,
    }),
  );
}
