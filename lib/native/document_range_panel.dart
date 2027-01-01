import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../l10n/app_strings.dart';

typedef DocumentRangeAction = ({
  String label,
  IconData icon,
  void Function(int first, int last)? onPressed,
});

class DocumentRangePanel extends StatefulWidget {
  const DocumentRangePanel({
    super.key,
    required this.current,
    this.initialLast,
    this.slides = false,
    this.move,
    this.options,
    this.disabled = false,
    required this.count,
    this.actions = const [],
  });

  final int current;
  final int? initialLast;
  final Widget? options;
  final bool slides;
  final bool disabled;
  final void Function(int first, int last, int to)? move;
  final int count;
  final List<DocumentRangeAction> actions;

  @override
  State<DocumentRangePanel> createState() => _DocumentRangePanelState();
}

class _DocumentRangePanelState extends State<DocumentRangePanel> {
  final destination = TextEditingController();
  List<DocumentRangeAction> get actions {
    final move = widget.move;
    if (move == null) return widget.actions;
    return [
      (
        label: widget.slides ? 'Переместить слайды' : 'Переместить страницы',
        icon: Icons.swap_vert,
        onPressed: widget.disabled
            ? null
            : (int first, int last) {
                final to = int.parse(destination.text) - 1;
                if (first != to) move(first, last, to);
              },
      ),
    ];
  }

  final form = GlobalKey<FormState>();
  late final first = TextEditingController(text: '${widget.current + 1}');
  late final last = TextEditingController(
    text: '${(widget.initialLast ?? widget.current) + 1}',
  );

  @override
  void dispose() {
    destination.dispose();
    first.dispose();
    last.dispose();
    super.dispose();
  }

  void apply(void Function(int first, int last) onPressed) {
    if (!form.currentState!.validate()) return;
    FocusManager.instance.primaryFocus?.unfocus();
    onPressed(int.parse(first.text) - 1, int.parse(last.text) - 1);
  }

  Widget pageField(TextEditingController controller, String label, Key key) =>
      TextFormField(
        key: key,
        controller: controller,
        enabled: actions.any((action) => action.onPressed != null),
        keyboardType: TextInputType.number,
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(5),
        ],
        decoration: InputDecoration(
          labelText: tr(context, label),
          helperText: '1–${widget.count}',
          errorMaxLines: 3,
        ),
        validator: (text) {
          final page = int.tryParse(text ?? '');
          if (page == null || page < 1 || page > widget.count) {
            return tr(context, 'Введите число от 1 до ${widget.count}');
          }
          if (identical(controller, last) &&
              page < (int.tryParse(first.text) ?? 0)) {
            return tr(
              context,
              widget.slides
                  ? 'Последний слайд должен быть не раньше первого'
                  : 'Последняя страница должна быть не раньше первой',
            );
          }
          if (identical(controller, destination)) {
            final limit =
                widget.count -
                (int.tryParse(last.text) ?? 1) +
                (int.tryParse(first.text) ?? 1);
            if (limit > 0 && page > limit) {
              return tr(context, 'Введите число от 1 до $limit');
            }
          }
          return null;
        },
      );

  Widget button(DocumentRangeAction action, {required bool primary}) {
    final callback = action.onPressed;
    final onPressed = callback == null ? null : () => apply(callback);
    final icon = Icon(action.icon);
    final label = UiText(action.label);
    return primary
        ? FilledButton.icon(onPressed: onPressed, icon: icon, label: label)
        : OutlinedButton.icon(onPressed: onPressed, icon: icon, label: label);
  }

  @override
  Widget build(BuildContext context) {
    final choices = actions;
    return Form(
      key: form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          pageField(
            first,
            widget.slides
                ? 'Первый слайд диапазона'
                : 'Первая страница диапазона',
            widget.slides
                ? const Key('deck-range-first')
                : const Key('pdf-range-first'),
          ),
          const SizedBox(height: 8),
          pageField(
            last,
            widget.slides
                ? 'Последний слайд диапазона'
                : 'Последняя страница диапазона',
            widget.slides
                ? const Key('deck-range-last')
                : const Key('pdf-range-last'),
          ),
          if (widget.options != null) ...[
            const SizedBox(height: 8),
            widget.options!,
          ],
          if (widget.move != null) ...[
            const SizedBox(height: 8),
            pageField(
              destination,
              widget.slides
                  ? 'Новая позиция первого слайда'
                  : 'Новая позиция первой страницы',
              widget.slides
                  ? const Key('deck-target-slide')
                  : const Key('pdf-target-page'),
            ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (var i = 0; i < choices.length; i++)
                button(choices[i], primary: i == choices.length - 1),
            ],
          ),
        ],
      ),
    );
  }
}

/// Parse one-based page numbers into a bounded, ordered list of distinct indices.
/// Descending intervals are useful for scans loaded in reverse order.
List<int>? parsePageList(String input, int count) {
  if (input.isEmpty || input.length > 4096 || count < 1 || count > 10000) {
    return null;
  }
  final result = <int>{};
  final interval = RegExp(r'^([0-9]{1,5})(?:\s*[-–—]\s*([0-9]{1,5}))?$');
  for (final part in input.split(RegExp('[,;]'))) {
    final match = interval.firstMatch(part.trim());
    if (match == null) return null;
    final start = int.parse(match[1]!);
    final end = int.parse(match[2] ?? match[1]!);
    if (start < 1 || end < 1 || start > count || end > count) return null;
    final step = end < start ? -1 : 1;
    for (var page = start; ; page += step) {
      if (!result.add(page - 1)) return null;
      if (page == end) break;
    }
  }
  return result.toList(growable: false);
}

class PdfPageListPanel extends StatefulWidget {
  const PdfPageListPanel({
    super.key,
    required this.count,
    required this.actions,
  });

  final int count;
  final List<({String label, IconData icon, ValueChanged<List<int>>? apply})>
  actions;

  @override
  State<PdfPageListPanel> createState() => _PdfPageListPanelState();
}

class _PdfPageListPanelState extends State<PdfPageListPanel> {
  String input = '';

  @override
  Widget build(BuildContext context) {
    final selection = parsePageList(input, widget.count);
    final enabled = widget.actions.any((item) => item.apply != null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PageListInput(
          count: widget.count,
          enabled: enabled,
          invalid: input.isNotEmpty && selection == null,
          onChanged: (value) => setState(() => input = value),
        ),
        const SizedBox(height: 8),
        if (selection != null) UiText('Выбрано страниц: ${selection.length}'),
        for (final action in widget.actions)
          FilledButton.tonalIcon(
            onPressed: selection == null || action.apply == null
                ? null
                : () {
                    FocusManager.instance.primaryFocus?.unfocus();
                    action.apply!(selection);
                  },
            icon: Icon(action.icon),
            label: UiText(action.label),
          ),
      ],
    );
  }
}

class PageListInput extends StatelessWidget {
  const PageListInput({
    super.key,
    required this.count,
    required this.enabled,
    required this.invalid,
    required this.onChanged,
    this.controller,
  });

  final int count;
  final bool enabled, invalid;
  final ValueChanged<String> onChanged;
  final TextEditingController? controller;

  @override
  Widget build(BuildContext context) => TextField(
    key: const Key('pdf-export-list'),
    controller: controller,
    enabled: enabled,
    autocorrect: false,
    maxLines: 3,
    minLines: 1,
    maxLength: 4096,
    decoration: InputDecoration(
      labelText: tr(context, 'Страницы в нужном порядке'),
      hintText: '1, 3-5, 9-7',
      helperText: '1–$count',
      errorMaxLines: 3,
      errorText: !invalid
          ? null
          : tr(context, 'Проверьте номера, границы диапазонов и повторы.'),
      counterText: '',
    ),
    onChanged: onChanged,
  );
}
