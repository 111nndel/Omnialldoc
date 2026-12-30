import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import '../ui/document_colors.dart';

class GridRules extends StatefulWidget {
  const GridRules({
    super.key,
    this.address,
    this.rule,
    this.calculation = const {},
    this.blocked,
    required this.onApply,
  });

  final String? address, blocked;
  final Map<String, dynamic> calculation;
  final (String, double, String)? rule;
  final ValueChanged<Map<String, dynamic>>? onApply;

  @override
  State<GridRules> createState() => _GridRulesState();
}

class _GridRulesState extends State<GridRules> {
  late bool iterative = widget.calculation['iterative'] == true;
  late String iterations = (widget.calculation['iterations'] ?? 100).toString();
  late String change = (widget.calculation['change'] ?? 0.001).toString();
  late String operator = widget.rule?.$1 ?? 'gt';
  late String threshold = widget.rule?.$2.toString() ?? '';
  late String color = widget.rule?.$3 ?? '#C6EFCE';

  void apply(Map<String, dynamic> request) {
    FocusManager.instance.primaryFocus?.unfocus();
    widget.onApply?.call(request);
  }

  Widget number(
    String key,
    String label,
    String initial,
    ValueChanged<String> save,
  ) => TextFormField(
    key: Key(key),
    initialValue: initial,
    enabled: widget.onApply != null,
    keyboardType: TextInputType.numberWithOptions(
      signed: key == 'threshold',
      decimal: key != 'iterations',
    ),
    decoration: InputDecoration(labelText: tr(context, label)),
    onChanged: (value) => setState(() => save(value)),
  );

  @override
  Widget build(BuildContext context) {
    if (widget.blocked != null) return UiText(widget.blocked!);
    final enabled = widget.onApply != null;
    if (widget.address == null) {
      final count = int.tryParse(iterations, radix: 10);
      final delta = double.tryParse(change.replaceAll(',', '.'));
      final valid =
          count != null &&
          count >= 1 &&
          count <= 1000 &&
          delta != null &&
          delta.isFinite &&
          delta >= 0;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const UiText('Итерационные вычисления'),
            value: iterative,
            onChanged: enabled ? (v) => setState(() => iterative = v) : null,
          ),
          number(
            'iterations',
            'Число итераций (1–1000)',
            iterations,
            (v) => iterations = v,
          ),
          number('change', 'Максимальное изменение', change, (v) => change = v),
          FilledButton(
            onPressed: !valid || !enabled
                ? null
                : () => apply({
                    'action': 'calc_settings',
                    'iterative': iterative,
                    'iterations': count,
                    'change': delta,
                  }),
            child: const UiText('Применить и пересчитать книгу'),
          ),
        ],
      );
    }
    final value = double.tryParse(threshold.replaceAll(',', '.'));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(widget.address!),
        Wrap(
          spacing: 6,
          children: [
            for (final (op, label) in [
              ('gt', 'Больше'),
              ('lt', 'Меньше'),
              ('eq', 'Равно'),
            ])
              ChoiceChip(
                label: UiText(label),
                selected: operator == op,
                onSelected: enabled
                    ? (_) => setState(() => operator = op)
                    : null,
              ),
          ],
        ),
        number('threshold', 'Порог', threshold, (v) => threshold = v),
        Wrap(
          spacing: 4,
          children: [
            for (final (rgb, name) in [
              ('#C6EFCE', 'Зелёный'),
              ('#FFC7CE', 'Красный'),
              ('#FFEB9C', 'Жёлтый'),
              ('#BDD7EE', 'Синий'),
            ])
              ChoiceChip(
                selected: color == rgb,
                label: UiText(name),
                avatar: CircleAvatar(
                  backgroundColor: DocumentColors.explicitRgb(rgb),
                ),
                onSelected: enabled ? (_) => setState(() => color = rgb) : null,
              ),
          ],
        ),
        FilledButton(
          onPressed: !enabled || value == null || !value.isFinite
              ? null
              : () => apply({
                  'action': 'conditional',
                  'range': widget.address,
                  'operator': operator,
                  'threshold': value,
                  'color': color,
                }),
          child: const UiText('Применить'),
        ),
        if (widget.rule != null)
          TextButton(
            onPressed: enabled
                ? () => apply({
                    'action': 'conditional',
                    'range': widget.address,
                    'remove': true,
                  })
                : null,
            child: const UiText('Удалить правило для диапазона'),
          ),
      ],
    );
  }
}
