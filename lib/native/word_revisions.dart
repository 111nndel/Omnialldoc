import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';

typedef RevisionRequest = void Function(Map<String, dynamic> request);

class WordRevisions extends StatelessWidget {
  const WordRevisions({
    super.key,
    required this.blocks,
    required this.tracking,
    required this.apply,
    required this.jump,
  });
  final List<Map<String, dynamic>> blocks;
  final bool tracking;
  final RevisionRequest? apply;
  final ValueChanged<int> jump;
  @override
  Widget build(BuildContext context) {
    final pending = blocks.where((b) => b['revised'] == true);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const UiText('Записывать исправления'),
          value: tracking,
          onChanged: apply == null
              ? null
              : (v) => apply!({'action': 'track_changes', 'enabled': v}),
        ),
        if (tracking)
          const UiText(
            'Коснитесь абзаца и измените текст. Перед повторной правкой этого абзаца примите или отклоните изменения.',
          ),
        if (pending.isEmpty) const UiText('Нет текстовых исправлений'),
        for (final b in pending.take(64)) ...[
          ListTile(
            title: Text('${tr(context, 'Абзац')} ${(b['block'] as int) + 1}'),
            trailing: const Icon(Icons.my_location),
            onTap: () => jump(b['block'] as int),
          ),
          for (final insert in [false, true])
            if ((b['runs'] as List).any(
              (r) => r[insert ? 'inserted' : 'deleted'] == true,
            ))
              Text(
                [
                  insert ? '+' : '−',
                  (b['runs'] as List)
                      .where((r) => r[insert ? 'inserted' : 'deleted'] == true)
                      .map((r) => r['text'])
                      .join(' … '),
                ].join(' '),
              ),
          if (b['canResolve'] != true)
            const UiText('Сложные исправления доступны только для просмотра')
          else
            Wrap(
              spacing: 8,
              children: [
                for (final yes in [true, false])
                  FilledButton.tonal(
                    onPressed: apply == null
                        ? null
                        : () => apply!({
                            'action': 'resolve_revision',
                            'block': b['block'],
                            'accept': yes,
                          }),
                    child: UiText(yes ? 'Принять' : 'Отклонить'),
                  ),
              ],
            ),
        ],
        if (pending.length > 64)
          const UiText('Показаны первые 64 абзаца с исправлениями'),
      ],
    );
  }
}

/// Compare corresponding body paragraphs. Every proposed replacement needs
/// explicit selection and includes the original text for a stale-snapshot check.
class WordComparison extends StatefulWidget {
  const WordComparison({
    super.key,
    required this.current,
    required this.pick,
    required this.apply,
  });
  final List<Map<String, dynamic>> current;
  final Future<List<Map>?> Function()? pick;
  final RevisionRequest? apply;
  @override
  State<WordComparison> createState() => _WordComparisonState();
}

class _WordComparisonState extends State<WordComparison> {
  final changes = <Map<String, dynamic>>[];
  final selected = <int>{};
  String? notice;
  int page = 0, skipped = 0;
  bool loading = false;
  static const perPage = 12;
  Future<void> compare() async {
    setState(() => loading = true);
    try {
      final incoming = await widget.pick!();
      if (!mounted || incoming == null) return;
      changes.clear();
      selected.clear();
      page = 0;
      skipped = 0;
      final original = widget.current;
      if (original.length != incoming.length ||
          original.asMap().entries.any(
            (e) =>
                e.value.containsKey('cells') !=
                    incoming[e.key].containsKey('cells') ||
                e.value['block'] != incoming[e.key]['block'],
          )) {
        notice = 'Структура документов различается. Выберите версию с тем же порядком абзацев и таблиц.';
        return;
      }
      for (var i = 0; i < original.length; i++) {
        final a = original[i], b = incoming[i];
        if (a.containsKey('cells')) continue;
        if (a['text'] == b['text']) continue;
        if (a['trackable'] != true ||
            b['trackable'] != true ||
            b['text'] is! String) {
          skipped++;
          continue;
        }
        changes.add({
          'block': a['block'],
          'before': a['text'],
          'text': b['text'],
        });
      }
      notice = changes.isEmpty ? 'Нет различий в доступном тексте' : null;
    } catch (_) {
      if (mounted) notice = 'Не удалось сравнить документы';
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final batch = [for (final i in selected) changes[i]];
    final oversized =
        batch.length > 128 || utf8.encode(jsonEncode(batch)).length > 3500000;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const UiText(
          'Сравнивается текст абзацев по порядку. Таблицы, рисунки и оформление не переносятся.',
        ),
        FilledButton.tonal(
          onPressed: loading || widget.pick == null ? null : compare,
          child: const UiText('Выбрать вторую версию'),
        ),
        if (loading) const LinearProgressIndicator(),
        if (notice != null) UiText(notice!),
        if (skipped > 0)
          Text('${tr(context, 'Пропущено сложных абзацев')} $skipped'),
        for (final (i, change)
            in changes.indexed.skip(page * perPage).take(perPage))
          CheckboxListTile(
            controlAffinity: ListTileControlAffinity.leading,
            contentPadding: EdgeInsets.zero,
            value: selected.contains(i),
            title: Text(
              '${tr(context, 'Абзац')} ${(change['block'] as int) + 1}',
            ),
            subtitle: Text('− ${change['before']}\n+ ${change['text']}'),
            onChanged: loading
                ? null
                : (v) => setState(() {
                    if (v == true) {
                      selected.add(i);
                    } else {
                      selected.remove(i);
                    }
                  }),
          ),
        if (changes.length > perPage)
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              IconButton(
                onPressed: page == 0 ? null : () => setState(() => page--),
                icon: const Icon(Icons.chevron_left),
                tooltip: tr(context, 'Назад'),
              ),
              Text('${page + 1} / ${(changes.length / perPage).ceil()}'),
              IconButton(
                onPressed: (page + 1) * perPage >= changes.length
                    ? null
                    : () => setState(() => page++),
                icon: const Icon(Icons.chevron_right),
                tooltip: tr(context, 'Далее'),
              ),
            ],
          ),
        if (oversized) const UiText('Выберите меньше абзацев'),
        if (changes.isNotEmpty)
          FilledButton(
            onPressed:
                loading || widget.apply == null || batch.isEmpty || oversized
                ? null
                : () => widget.apply!({
                    'action': 'merge_text',
                    'changes': batch,
                    'date': DateTime.now().toUtc().toIso8601String(),
                  }),
            child: const UiText('Внести выбранное как исправления'),
          ),
      ],
    );
  }
}
