import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';

class WordReferences extends StatefulWidget {
  const WordReferences({
    super.key,
    required this.mode,
    required this.review,
    required this.onJump,
    required this.apply,
    this.selection,
  });

  final String mode;
  final Map<String, dynamic> review;
  final TextSelection? selection;
  final void Function(int block) onJump;
  final Future<void> Function(Map<String, dynamic>)? apply;

  @override
  State<WordReferences> createState() => _WordReferencesState();
}

class _WordReferencesState extends State<WordReferences> {
  final draft = TextEditingController();
  // Moving focus to the note must not discard the original selection.
  late final selection = widget.selection;
  int? replying;

  @override
  void dispose() {
    draft.dispose();
    super.dispose();
  }

  Widget form(String action, String label) {
    final range = selection;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const Key('word-reference-text'),
          controller: draft,
          minLines: 1,
          maxLines: 4,
          maxLength: 4096,
          decoration: InputDecoration(labelText: tr(context, label)),
        ),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: draft,
          builder: (_, value, _) => FilledButton(
            onPressed:
                value.text.trim().isEmpty ||
                    value.text.length > 4096 ||
                    widget.apply == null
                ? null
                : () => widget.apply!({
                    'action': action,
                    'text': value.text.trim(),
                    'date': DateTime.now().toUtc().toIso8601String(),
                    if (action == 'reply_comment')
                      'id': replying
                    else if (range != null &&
                        range.isValid &&
                        (!range.isCollapsed || action == 'footnote')) ...{
                      'start': range.start,
                      'end': range.end,
                    },
                  }),
            child: UiText(label),
          ),
        ),
      ],
    );
  }

  String author = '';
  String year = '';
  String title = '';

  Widget citations() {
    final sources = (widget.review['sources'] as List? ?? const [])
        .whereType<Map>();
    final range = selection;
    final apply = widget.apply;
    void cite(Map<String, dynamic> source) {
      apply?.call({
        'action': 'cite',
        ...source,
        if (range != null && range.isValid) ...{
          'start': range.start,
          'end': range.end,
        },
      });
    }

    Widget input(String key, String label, ValueChanged<String> onChanged) =>
        TextField(
          key: Key('word-source-$key'),
          maxLength: key == 'year' ? 4 : 256,
          keyboardType: key == 'year'
              ? TextInputType.number
              : TextInputType.text,
          decoration: InputDecoration(
            labelText: tr(context, label),
            counterText: '',
          ),
          onChanged: (v) => setState(() => onChanged(v.trim())),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (apply == null) const UiText('Выберите редактируемый абзац'),
        for (final s in sources)
          ListTile(
            title: Text(
              s['title'] as String? ?? '',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              [
                s['author'],
                s['year'],
              ].whereType<String>().where((s) => s.isNotEmpty).join(', '),
            ),
            trailing: const Icon(Icons.format_quote),
            enabled: apply != null && s['usable'] == true,
            onTap: () => cite({'tag': s['tag']}),
          ),
        if (widget.review['moreSources'] == true)
          const UiText('Список ограничен первыми 256 записями'),
        if (apply != null) ...[
          input('title', 'Название книги', (s) => title = s),
          input('author', 'Автор', (s) => author = s),
          input('year', 'Год издания', (s) => year = s),
          FilledButton(
            onPressed:
                title.isEmpty ||
                    (year.isNotEmpty && !RegExp(r'^[0-9]{4}$').hasMatch(year))
                ? null
                : () => cite({'title': title, 'author': author, 'year': year}),
            child: const UiText('Добавить источник и цитату'),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.mode == 'cite') return citations();
    if (widget.mode == 'add_comment') {
      return widget.apply == null
          ? const UiText('Выберите редактируемый абзац')
          : form(widget.mode, 'Добавить комментарий');
    }
    final threads = widget.mode == 'comments';
    final rows =
        (widget.review[threads ? 'comments' : 'footnotes'] as List? ?? const [])
            .whereType<Map>();
    final groups = <int, List<Map>>{};
    final roots = <Map>[];
    final ids = {for (final row in rows) row['id']};
    for (final row in rows) {
      final parent = row['parent'];
      if (parent is int && ids.contains(parent)) {
        (groups[parent] ??= []).add(row);
      } else {
        roots.add(row);
      }
    }
    Widget entry(Map item) {
      final anchor = item['block'];
      final author = item['author'] as String?;
      return ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(item['text'] as String? ?? ''),
        subtitle: author == null || author.isEmpty ? null : Text(author),
        trailing: anchor is int ? const Icon(Icons.arrow_forward) : null,
        onTap: anchor is int ? () => widget.onJump(anchor) : null,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!threads)
          if (widget.apply == null)
            const UiText('Выберите редактируемый абзац')
          else
            form(widget.mode, 'Вставить сноску'),
        if (threads && roots.isEmpty) const UiText('Нет комментариев'),
        if (widget.review['more'] == true)
          const UiText('Список ограничен первыми 256 записями'),
        for (final row in roots) ...[
          entry(row),
          if (threads) ...[
            for (final reply in groups[row['id']] ?? const <Map>[])
              Padding(
                padding: const EdgeInsets.only(left: 20),
                child: entry(reply),
              ),
            if (row['resolved'] == true) const UiText('Обсуждение завершено'),
            if (widget.apply != null && row['parent'] == null)
              Wrap(
                children: [
                  if (row['resolved'] != true)
                    TextButton(
                      onPressed: () => setState(() {
                        draft.clear();
                        replying = replying == row['id']
                            ? null
                            : row['id'] as int;
                      }),
                      child: UiText(
                        replying == row['id'] ? 'Отмена' : 'Ответить',
                      ),
                    ),
                  TextButton(
                    onPressed: () => widget.apply!({
                      'action': 'resolve_comment',
                      'id': row['id'],
                      'resolved': row['resolved'] != true,
                    }),
                    child: UiText(
                      row['resolved'] == true
                          ? 'Возобновить'
                          : 'Завершить обсуждение',
                    ),
                  ),
                ],
              ),
            if (replying == row['id'] && replying != null)
              form('reply_comment', 'Отправить ответ'),
          ],
          const Divider(),
        ],
      ],
    );
  }
}
