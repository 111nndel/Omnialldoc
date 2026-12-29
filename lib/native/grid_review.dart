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
  });

  final String address;
  final String? note, blocked;
  final (int, int)? bounds;
  final ValueChanged<Map<String, dynamic>>? onApply;

  @override
  State<GridReview> createState() => _GridReviewState();
}

class _GridReviewState extends State<GridReview> {
  late String text = widget.note ?? '';
  late String min = widget.bounds?.$1.toString() ?? '';
  late String max = widget.bounds?.$2.toString() ?? '';

  int? limit(String value) {
    final n = int.tryParse(value.trim(), radix: 10);
    return n == null || n < -2147483648 || n > 2147483647 ? null : n;
  }

  void submit(Map<String, dynamic> request) {
    FocusManager.instance.primaryFocus?.unfocus();
    widget.onApply?.call(request);
  }

  @override
  Widget build(BuildContext context) {
    final lo = limit(min), hi = limit(max);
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
          const UiText('Ввод целых чисел в диапазоне'),
          for (final first in [true, false])
            TextFormField(
              initialValue: first ? min : max,
              key: Key(first ? 'integer-min' : 'integer-max'),
              enabled: enabled,
              keyboardType: const TextInputType.numberWithOptions(signed: true),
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
            const UiText('Проверьте границы целых чисел'),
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
                        : lo == null ||
                              hi == null ||
                              lo > hi ||
                              (lo, hi) == widget.bounds)
                ? null
                : () => submit(
                    note
                        ? {'action': 'cell_note', 'text': text}
                        : {
                            'action': 'validation',
                            'range': widget.address,
                            'min': lo,
                            'max': hi,
                          },
                  ),
            child: const UiText('Применить'),
          ),
          if (note ? widget.note!.isNotEmpty : widget.bounds != null)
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
