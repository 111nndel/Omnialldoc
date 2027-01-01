import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';

class GridReview extends StatefulWidget {
  const GridReview({
    super.key,
    required this.address,
    required this.onApply,
    this.note,
    this.blocked,
    this.bounds,
    this.rule,
  });

  final String address;
  final String? note, blocked;
  final (int, int)? bounds;
  final Map? rule;
  final ValueChanged<Map<String, dynamic>>? onApply;

  @override
  State<GridReview> createState() => _GridReviewState();
}

class _GridReviewState extends State<GridReview> {
  late String text = widget.note ?? '';
  late String min =
      widget.rule?['min']?.toString() ?? widget.bounds?.$1.toString() ?? '';
  late String max =
      widget.rule?['max']?.toString() ?? widget.bounds?.$2.toString() ?? '';

  late String kind = widget.rule?['kind'] as String? ?? 'whole';
  late String items = (widget.rule?['items'] as List?)?.join('\n') ?? '';

  num? limit(String value) {
    if (kind == 'decimal') {
      final number = double.tryParse(value.trim().replaceAll(',', '.'));
      return number != null && number.isFinite ? number : null;
    }
    final n = int.tryParse(value.trim(), radix: 10);
    if (kind == "length") return n != null && n >= 0 && n <= 32767 ? n : null;
    return n == null || n < -2147483648 || n > 2147483647 ? null : n;
  }

  void submit(Map<String, dynamic> request) {
    FocusManager.instance.primaryFocus?.unfocus();
    widget.onApply?.call(request);
  }

  @override
  Widget build(BuildContext context) {
    final lo = limit(min), hi = limit(max);
    final list = items
        .split('\n')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final listOk =
        list.isNotEmpty &&
        list.join(',').length <= 255 &&
        list.every(
          (e) => !e.startsWith('=') && !e.contains(RegExp(r'[,"\x00-\x1f]')),
        );
    final valid = kind == 'list'
        ? listOk
        : lo != null && hi != null && lo <= hi;
    final changed = kind == 'whole'
        ? (lo, hi) != widget.bounds
        : kind != widget.rule?['kind'] ||
              (kind == 'list'
                  ? list.join('\n') !=
                        (widget.rule?['items'] as List?)?.join('\n')
                  : lo != widget.rule?['min'] || hi != widget.rule?['max']);
    final enabled = widget.blocked == null && widget.onApply != null;
    final note = widget.note != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(widget.address),
        if (widget.blocked != null) UiText(widget.blocked!),
        if (note)
          TextFormField(
            key: const Key('cell-note'),
            initialValue: widget.note,
            readOnly: !enabled,
            maxLength: 4096,
            minLines: 2,
            maxLines: 5,
            decoration: InputDecoration(labelText: tr(context, 'Комментарий')),
            onChanged: (v) => setState(() => text = v),
          )
        else if (widget.blocked == null) ...[
          DropdownButtonFormField<String>(
            key: const Key('validation-kind'),
            initialValue: kind,
            isExpanded: true,
            items: [
              for (final e in const {
                'whole': 'Целые числа',
                'decimal': 'Дробные числа',
                'length': 'Длина текста',
                'list': 'Выпадающий список',
              }.entries)
                DropdownMenuItem(value: e.key, child: UiText(e.value)),
            ],
            onChanged: !enabled
                ? null
                : (v) {
                    if (v != null) setState(() => kind = v);
                  },
          ),
          if (kind == 'list') ...[
            TextFormField(
              key: const Key('validation-list'),
              initialValue: items,
              minLines: 3,
              maxLines: 6,
              enabled: enabled,
              decoration: InputDecoration(
                labelText: tr(context, 'По одному значению на строку'),
              ),
              onChanged: (v) => setState(() => items = v),
            ),
            if (!listOk)
              const UiText('До 255 символов. Без формул, запятых и кавычек.'),
          ] else ...[
            for (final first in [true, false])
              TextFormField(
                initialValue: first ? min : max,
                key: Key(first ? 'integer-min' : 'integer-max'),
                enabled: enabled,
                keyboardType: TextInputType.numberWithOptions(
                  signed: kind != 'length',
                  decimal: kind == 'decimal',
                ),
                decoration: InputDecoration(
                  labelText: tr(context, first ? 'Минимум' : 'Максимум'),
                ),
                onChanged: (v) => setState(() {
                  if (first) {
                    min = v;
                  } else {
                    max = v;
                  }
                }),
              ),
            if (min.isNotEmpty &&
                max.isNotEmpty &&
                (lo == null || hi == null || lo > hi))
              UiText(
                kind == 'whole'
                    ? 'Проверьте границы целых чисел'
                    : kind == 'length'
                    ? 'Допустимая длина от 0 до 32767'
                    : 'Проверьте границы диапазона',
              ),
          ],
        ],
        if (widget.blocked == null) ...[
          FilledButton(
            key: const Key('review-apply'),
            onPressed:
                !enabled ||
                    (note
                        ? text == widget.note ||
                              text.trim().isEmpty ||
                              text.length > 4096
                        : !valid || !changed)
                ? null
                : () => submit(
                    note
                        ? {'action': 'cell_note', 'text': text}
                        : {
                            'action': 'validation',
                            'range': widget.address,
                            if (kind != 'whole') 'kind': kind,
                            if (kind == 'list')
                              'items': list
                            else ...{
                              'min': lo,
                              'max': hi,
                            },
                          },
                  ),
            child: const UiText('Применить'),
          ),
          if (note
              ? widget.note!.isNotEmpty
              : widget.bounds != null || widget.rule != null)
            TextButton(
              onPressed: !enabled
                  ? null
                  : () => submit(
                      note
                          ? {'action': 'cell_note', 'text': ''}
                          : {
                              'action': 'validation',
                              'range': widget.address,
                              'remove': true,
                            },
                    ),
              child: UiText(
                note ? 'Удалить комментарий' : 'Удалить правило для диапазона',
              ),
            ),
        ],
      ],
    );
  }
}
