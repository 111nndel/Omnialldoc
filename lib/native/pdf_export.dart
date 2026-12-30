import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import '../platform/document_files.dart';
import '../workspace/editor_kind.dart';
import '../workspace/editor_launch.dart';
import 'editor_file_actions.dart';

enum PdfDestination { preview, save }

Future<PdfDestination?> choosePdfDestination(
  BuildContext context, {
  required Widget options,
}) => showDialog<PdfDestination>(
  context: context,
  builder: (context) => AlertDialog(
    title: const UiText('Экспорт в PDF'),
    scrollable: true,
    content: options,
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const UiText('Отмена'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context, PdfDestination.preview),
        child: const UiText('Предпросмотр'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, PdfDestination.save),
        child: const UiText('Сохранить PDF'),
      ),
    ],
  ),
);

class PdfChoices<T extends Object> extends StatelessWidget {
  const PdfChoices({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
  });
  final T value;
  final List<(T, String)> options;
  final ValueChanged<T> onChanged;
  @override
  Widget build(BuildContext context) => RadioGroup<T>(
    groupValue: value,
    onChanged: (next) {
      if (next != null && next != value) onChanged(next);
    },
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (id, label) in options)
          RadioListTile<T>(
            contentPadding: EdgeInsets.zero,
            value: id,
            title: UiText(label),
          ),
      ],
    ),
  );
}

typedef PdfSelection = ({PdfDestination destination, int first, int last});

Future<PdfSelection?> chooseDjvuPdf(
  BuildContext context,
  int current,
  int count,
) async {
  var single = false;
  final destination = await choosePdfDestination(
    context,
    options: count == 1
        ? const UiText('Одна страница')
        : StatefulBuilder(
            builder: (_, update) => PdfChoices<bool>(
              value: single,
              options: [
                (false, 'Все страницы (1–$count)'),
                (true, 'Только текущая страница (${current + 1})'),
              ],
              onChanged: (v) => update(() => single = v),
            ),
          ),
  );
  if (destination == null) return null;
  return (
    destination: destination,
    first: single ? current : 0,
    last: single ? current : count - 1,
  );
}

String pdfOutputName(String source, {int? first, int? last}) {
  final dot = source.lastIndexOf('.');
  final stem = dot > 0 ? source.substring(0, dot) : source;
  if (first == null || last == null) return '$stem.pdf';
  return first == last
      ? '$stem-${first + 1}.pdf'
      : '$stem-${first + 1}-${last + 1}.pdf';
}

Future<void> exportPdfSnapshot(
  BuildContext context, {
  required PdfDestination destination,
  required Future<Uint8List> Function() generate,
  required String name,
  required DocumentFiles files,
  required ValueChanged<String> notify,
  required Widget Function(EditorLaunch, DocumentFiles) preview,
}) async {
  final Uint8List output;
  try {
    output = await generate();
    if (output.isEmpty) throw const FormatException();
  } catch (e) {
    if (context.mounted) {
      notify(switch (e) {
        FormatException(message: 'No visible slides') =>
          'Для экспорта нужен хотя бы один видимый слайд.',
        FormatException(message: 'Invalid print sheet') =>
          'Выберите видимый лист для экспорта.',
        FormatException(message: 'Empty or excessive print range') =>
          'Выберите непустой диапазон до 1999 страниц.',
        FormatException(message: 'PDF exceeds size limit') =>
          'PDF больше 64 МиБ. Выберите меньше страниц.',
        FormatException(message: 'Scan cannot fit the print pixel budget') =>
          'Слишком много крупных страниц. Уменьшите диапазон.',
        _ => 'Не удалось создать PDF. Исходный файл не изменён.',
      });
    }
    return;
  }
  if (!context.mounted) return;
  if (destination == PdfDestination.preview) {
    final launch = EditorLaunch(bytes: output, name: name);
    await Navigator.of(context)
        .push<void>(MaterialPageRoute(builder: (_) => preview(launch, files)));
    return;
  }
  await saveEditorCopy(
    files: files,
    kind: EditorKind.pdf,
    bytes: output,
    name: name,
    notify: notify,
    success: 'PDF сохранён',
  );
}
