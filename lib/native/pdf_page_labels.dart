import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import 'document_range_panel.dart';

class PdfPageLabels extends StatefulWidget {
  const PdfPageLabels({
    super.key,
    required this.count,
    required this.watermark,
    required this.onApply,
  });

  final int count;
  final bool watermark;
  final void Function(int first, int last, Map<String, dynamic> options)?
  onApply;

  @override
  State<PdfPageLabels> createState() => _PdfPageLabelsState();
}

class _PdfPageLabelsState extends State<PdfPageLabels> {
  String start = '', text = '', vertical = 'bottom', horizontal = 'Center';
  int size = 10, opacity = 25;
  bool diagonal = true;

  bool get enabled => widget.onApply != null;

  Widget choices(
    Map<String, String> labels,
    String selected,
    ValueChanged<String> select,
  ) => Wrap(
    spacing: 6,
    children: [
      for (final entry in labels.entries)
        ChoiceChip(
          key: Key('pdf-label-${entry.key}'),
          selected: selected == entry.key,
          label: UiText(entry.value),
          onSelected: enabled ? (_) => setState(() => select(entry.key)) : null,
        ),
    ],
  );

  Widget numberingOptions(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      TextFormField(
        key: const Key('pdf-label-start'),
        enabled: enabled,
        keyboardType: TextInputType.number,
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(5),
        ],
        decoration: InputDecoration(
          labelText: tr(context, 'Начать с номера'),
          helperText: tr(context, 'Пусто — по порядку страниц в файле'),
          helperMaxLines: 3,
          errorMaxLines: 3,
        ),
        validator: (value) =>
            value != null && value.isNotEmpty && (int.tryParse(value) ?? 0) < 1
            ? tr(context, 'Введите число от 1 до 99999')
            : null,
        onChanged: (v) => start = v,
      ),
      const SizedBox(height: 8),
      choices(
        const {'top': 'Сверху', 'bottom': 'Снизу'},
        vertical,
        (v) => vertical = v,
      ),
      choices(
        const {'Left': 'Слева', 'Center': 'По центру', 'Right': 'Справа'},
        horizontal,
        (v) => horizontal = v,
      ),
      Wrap(
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          const UiText('Размер шрифта, pt'),
          DropdownButton<int>(
            key: const Key('pdf-number-size'),
            value: size,
            items: [
              for (final n in [8, 10, 12, 14, 16, 18])
                DropdownMenuItem(value: n, child: Text('$n')),
            ],
            onChanged: enabled
                ? (n) {
                    if (n != null) setState(() => size = n);
                  }
                : null,
          ),
        ],
      ),
    ],
  );

  Widget watermarkOptions(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      TextFormField(
        key: const Key('pdf-watermark-text'),
        enabled: enabled,
        maxLength: 80,
        decoration: InputDecoration(
          labelText: tr(context, 'Текст водяного знака'),
          errorMaxLines: 3,
        ),
        validator: (value) {
          final input = value?.trim() ?? '';
          if (input.isEmpty ||
              input.length > 80 ||
              RegExp(r'[\x00-\x1f\x7f-\x9f]').hasMatch(input)) {
            return tr(context, 'Введите от 1 до 80 символов в одну строку.');
          }
          return null;
        },
        onChanged: (v) => text = v.trim(),
      ),
      UiText('Непрозрачность — $opacity%'),
      Slider(
        key: const Key('pdf-watermark-opacity'),
        min: 5,
        max: 80,
        divisions: 15,
        value: opacity.toDouble(),
        label: '$opacity%',
        onChanged: enabled ? (v) => setState(() => opacity = v.round()) : null,
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        key: const Key('pdf-watermark-angle'),
        title: const UiText('По диагонали'),
        value: diagonal,
        onChanged: enabled ? (v) => setState(() => diagonal = v) : null,
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => DocumentRangePanel(
    current: 0,
    initialLast: widget.count - 1,
    count: widget.count,
    options: widget.watermark
        ? watermarkOptions(context)
        : numberingOptions(context),
    actions: [
      (
        label: widget.watermark ? 'Добавить водяной знак' : 'Добавить номера',
        icon: widget.watermark
            ? Icons.branding_watermark_outlined
            : Icons.format_list_numbered,
        onPressed: !enabled
            ? null
            : (first, last) => widget.onApply!(
                first,
                last,
                widget.watermark
                    ? {'text': text, 'opacity': opacity, 'diagonal': diagonal}
                    : {
                        'position': '$vertical$horizontal',
                        'size': size,
                        if (start.isNotEmpty) 'startNumber': int.parse(start),
                      },
              ),
      ),
    ],
  );
}
