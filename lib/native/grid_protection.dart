import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import 'document_history.dart';

class GridProtection extends StatefulWidget {
  const GridProtection({
    super.key,
    required this.locked,
    required this.needsPassword,
    required this.history,
    required this.onRestore,
    required this.onChange,
    this.reason,
  });
  final bool locked, needsPassword;
  final DocumentHistory history;
  final String? reason;
  final void Function(bool undo, int steps)? onRestore;
  final ValueChanged<String>? onChange;
  @override
  State<GridProtection> createState() => _GridProtectionState();
}

class _GridProtectionState extends State<GridProtection> {
  final password = TextEditingController(), repeat = TextEditingController();
  @override
  void dispose() {
    password.dispose();
    repeat.dispose();
    super.dispose();
  }

  Widget secret(TextEditingController ctl, String label) => TextField(
    key: ValueKey(label),
    controller: ctl,
    obscureText: true,
    enableSuggestions: false,
    autocorrect: false,
    maxLength: 255,
    enabled: widget.onChange != null,
    decoration: InputDecoration(labelText: tr(context, label), counterText: ''),
    onChanged: (_) => setState(() {}),
  );

  @override
  Widget build(BuildContext context) {
    final enable =
        widget.onChange != null &&
        (widget.locked
            ? !widget.needsPassword || password.text.isNotEmpty
            : password.text == repeat.text);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.reason != null)
          UiText(widget.reason!)
        else ...[
          if (!widget.locked || widget.needsPassword)
            secret(
              password,
              widget.locked ? 'Пароль листа' : 'Пароль листа (необязательно)',
            ),
          if (!widget.locked &&
              (password.text.isNotEmpty || repeat.text.isNotEmpty))
            secret(repeat, 'Повторите пароль'),
          if (!widget.locked)
            const UiText(
              'Защита листа ограничивает редактирование. Содержимое файла остаётся доступным для чтения.',
            ),
          if (widget.history.retainedSteps > 0)
            const UiText('Смена защиты очистит историю отмены.'),
          FilledButton(
            onPressed: !enable
                ? null
                : () {
                    final value = password.text;
                    password.clear();
                    repeat.clear();
                    FocusManager.instance.primaryFocus?.unfocus();
                    widget.onChange!(value);
                  },
            child: UiText(
              widget.locked ? 'Снять защиту листа' : 'Защитить лист',
            ),
          ),
        ],
        if (widget.history.retainedSteps == 0)
          const UiText('История изменений пока пуста'),
        for (final undo in [true, false])
          for (final (index, label) in widget.history.labels(undo).indexed)
            ListTile(
              leading: Icon(undo ? Icons.undo : Icons.redo),
              title: Text(
                [
                  tr(context, undo ? 'Отменить' : 'Повторить'),
                  index + 1,
                ].join(' × '),
              ),
              subtitle: label == null
                  ? null
                  : Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
              onTap: widget.onRestore == null
                  ? null
                  : () => widget.onRestore!(undo, index + 1),
            ),
      ],
    );
  }
}
