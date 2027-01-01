import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import '../ui/document_colors.dart';
import 'grid_layout.dart';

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
  final GridCondition? rule;
  final ValueChanged<Map<String, dynamic>>? onApply;

  @override
  State<GridRules> createState() => _GridRulesState();
}

class _GridRulesState extends State<GridRules> {
  late bool iterative = widget.calculation['iterative'] == true;
  late String iterations = (widget.calculation['iterations'] ?? 100).toString();
  late String change = (widget.calculation['change'] ?? 0.001).toString();
  static const numbers = {
    'gt': 'Больше',
    'lt': 'Меньше',
    'eq': 'Равно',
    'ne': 'Не равно',
    'ge': 'Не меньше',
    'le': 'Не больше',
    'between': 'В диапазоне',
    'outside': 'Вне диапазона',
  };
  static const strings = {
    'contains': 'Содержит',
    'notContains': 'Не содержит',
    'starts': 'Начинается с',
    'ends': 'Заканчивается на',
  };
  late String operator = widget.rule?.op ?? 'gt';
  late String threshold = widget.rule?.threshold?.toString() ?? '';
  late String upper = widget.rule?.upper?.toString() ?? '';
  late String text = widget.rule?.text ?? '';
  late String color = widget.rule?.color ?? '#C6EFCE';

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
      signed: key == 'threshold' || key == 'upper',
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
    final value = double.tryParse(threshold.trim().replaceAll(',', '.'));
    final high = double.tryParse(upper.trim().replaceAll(',', '.'));
    final numeric = numbers.containsKey(operator);
    final pair = operator == 'between' || operator == 'outside';
    final literal = strings.containsKey(operator);
    final reversed = pair && value != null && high != null && high < value;
    final valid = numeric
        ? value != null &&
              value.isFinite &&
              (!pair || high != null && high.isFinite && !reversed)
        : !literal || text.trim().isNotEmpty && text.length <= 255;
    final options = numeric ? numbers : strings;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(widget.address!),
        Wrap(
          spacing: 6,
          children: [
            for (final (label, op, active) in [
              ('Числа', 'gt', numeric),
              ('Текст', 'contains', literal),
              ('Ошибки', 'error', operator == 'error'),
            ])
              ChoiceChip(
                key: Key('condition-group-$op'),
                label: UiText(label),
                selected: active,
                onSelected: enabled
                    ? (_) {
                        if (!active) setState(() => operator = op);
                      }
                    : null,
              ),
          ],
        ),
        if (numeric || literal)
          Wrap(
            spacing: 6,
            children: [
              for (final entry in options.entries)
                ChoiceChip(
                  key: Key('condition-${entry.key}'),
                  label: UiText(entry.value),
                  selected: operator == entry.key,
                  onSelected: enabled
                      ? (_) => setState(() => operator = entry.key)
                      : null,
                ),
            ],
          ),
        if (numeric)
          number(
            'threshold',
            pair ? 'От' : 'Порог',
            threshold,
            (v) => threshold = v,
          ),
        if (pair) ...[
          number('upper', 'До', upper, (v) => upper = v),
          UiText(
            reversed
                ? 'Верхняя граница меньше нижней.'
                : operator == 'between'
                ? 'Границы входят в диапазон.'
                : 'Границы не подсвечиваются.',
          ),
        ],
        if (literal)
          TextFormField(
            key: const Key('condition-text'),
            enabled: enabled,
            initialValue: text,
            maxLength: 255,
            decoration: InputDecoration(
              labelText: tr(context, 'Текст без учёта регистра'),
            ),
            onChanged: (v) => setState(() => text = v),
          ),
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
          onPressed: !enabled || !valid
              ? null
              : () => apply({
                  'action': 'conditional',
                  'range': widget.address,
                  'operator': operator,
                  if (numeric) 'threshold': value,
                  if (pair) 'upper': high,
                  if (literal) 'text': text,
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
