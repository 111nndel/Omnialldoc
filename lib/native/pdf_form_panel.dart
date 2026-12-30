import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';

class PdfFormPanel extends StatefulWidget {
  const PdfFormPanel({
    super.key,
    required this.form,
    required this.currentPage,
    required this.onJump,
    required this.apply,
  });
  final Map form;
  final int currentPage;
  final ValueChanged<int>? onJump;
  final ValueChanged<List<Map<String, dynamic>>>? apply;
  @override
  State<PdfFormPanel> createState() => _PdfFormPanelState();
}

class _PdfFormPanelState extends State<PdfFormPanel> {
  final draft = <String, Object>{};
  late final fields = (widget.form['items'] as List? ?? const [])
      .whereType<Map>()
      .toList();
  static const chunk = 12;
  late int start =
      fields
          .indexWhere((f) => f['page'] == widget.currentPage)
          .clamp(0, fields.length) ~/
      chunk *
      chunk;

  Widget input(Map f) {
    final name = f['name'] as String;
    final page = f['page'] as int;
    final enabled = widget.apply != null;
    final current = draft[name] ?? f['current'];
    void update(Object value) {
      setState(() {
        if (value == f['current']) {
          draft.remove(name);
        } else {
          draft[name] = value;
        }
      });
    }

    final key = ValueKey(('pdf-field', name));
    final options = f['options'] as List? ?? const [];
    return Column(
      key: ValueKey(name),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
            ),
            TextButton(
              onPressed: widget.onJump == null
                  ? null
                  : () => widget.onJump!(page),
              child: Text([tr(context, 'Страница'), page + 1].join(' ')),
            ),
          ],
        ),
        if (f['kind'] == 'text')
          TextFormField(
            key: key,
            initialValue: current as String?,
            enabled: enabled,
            maxLength: f['limit'] as int?,
            minLines: 1,
            maxLines: f['multiline'] == true ? 4 : 1,
            decoration: InputDecoration(
              hintText: tr(context, 'Введите значение'),
              counterText: '',
            ),
            onChanged: update,
          )
        else if (f['kind'] == 'check')
          CheckboxListTile(
            key: key,
            contentPadding: EdgeInsets.zero,
            title: const UiText('Отметить'),
            value: current == true,
            onChanged: enabled ? (v) => update(v == true) : null,
          )
        else
          DropdownButtonFormField<int>(
            key: key,
            initialValue: current as int?,
            isExpanded: true,
            menuMaxHeight: 240,
            hint: const UiText('Выберите вариант'),
            items: [
              for (final (i, label) in options.indexed)
                DropdownMenuItem(
                  value: i,
                  child: Text(
                    label.toString(),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: enabled
                ? (v) {
                    if (v != null) update(v);
                  }
                : null,
          ),
        if (f['undrawn'] == true)
          const UiText(
            'Значение сохранено. Шрифт формы не отображает часть символов.',
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.form['blocked'] != null) {
      return UiText(switch (widget.form['blocked']) {
        'signed' => 'Заполнение может нарушить цифровую подпись',
        'restricted' => 'Заполнение запрещено в этом PDF',
        _ => 'Эта форма требует неподдерживаемых сценариев или XFA',
      });
    }
    if (fields.isEmpty) {
      return const UiText('Нет полей, доступных для заполнения');
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.form['limited'] == true)
          const UiText('Показана часть полей формы'),
        for (final f in fields.skip(start).take(chunk)) input(f),
        if (fields.length > chunk)
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              IconButton(
                icon: const Icon(Icons.chevron_left),
                onPressed: start == 0
                    ? null
                    : () => setState(() => start -= chunk),
              ),
              Text(
                [
                  start ~/ chunk + 1,
                  (fields.length / chunk).ceil(),
                ].join(' / '),
              ),
              IconButton(
                icon: const Icon(Icons.chevron_right),
                onPressed: start + chunk >= fields.length
                    ? null
                    : () => setState(() => start += chunk),
              ),
            ],
          ),
        const SizedBox(height: 8),
        FilledButton(
          onPressed: widget.apply == null || draft.isEmpty
              ? null
              : () {
                  FocusManager.instance.primaryFocus?.unfocus();
                  widget.apply!([
                    for (final e in draft.entries)
                      {'name': e.key, 'value': e.value},
                  ]);
                },
          child: const UiText('Применить к форме'),
        ),
      ],
    );
  }
}
