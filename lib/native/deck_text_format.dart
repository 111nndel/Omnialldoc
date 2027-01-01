import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import '../ui/document_colors.dart';
import '../ui/editor_tools.dart' show officeColors;

Map selectedDeckStyle(Map base, TextRange selection) {
  final runs = base['runs'];
  if (runs is! List) return base;
  Map? common;
  var start = 0;
  for (final entry in runs) {
    if (entry case [int end, Map props]) {
      if (end > selection.start && start < selection.end && start < end) {
        common ??= Map.of(props);
        common.removeWhere((k, v) => props[k] != v);
      }
      start = end;
    }
  }
  return common ?? base;
}

/// Formatting is a patch, so changing one attribute of a mixed block never
/// replaces its other attributes or freezes an inherited theme colour.
class DeckTextFormat extends StatelessWidget {
  const DeckTextFormat({
    super.key,
    required this.base,
    required this.patch,
    required this.onChange,
    this.selected = false,
  });

  final Map base, patch;
  final bool selected;
  final ValueChanged<Map<String, dynamic>>? onChange;

  void change(String key, Object value) {
    final next = Map<String, dynamic>.from(patch);
    if (value == base[key] || value == next[key]) {
      next.remove(key);
    } else {
      next[key] = value;
    }
    onChange?.call(next);
  }

  @override
  Widget build(BuildContext context) {
    final current = {...base, ...patch};
    final size = (current['size'] as num?)?.toDouble();
    final sizes = <double>{
      6,
      8,
      10,
      12,
      14,
      16,
      18,
      20,
      24,
      28,
      32,
      36,
      40,
      44,
      48,
      54,
      60,
      72,
      96,
      120,
      144,
      if (size != null && size.isFinite && size >= 6 && size <= 144) size,
    }.toList()..sort();
    final enabled = onChange != null;

    Widget toggle(
      String key,
      String title,
      IconData icon, {
      String? alignment,
    }) {
      final picked = alignment == null
          ? current[key] == true
          : current[key] == alignment;
      return IconButton(
        key: Key('deck-format-${alignment ?? key}'),
        isSelected: picked,
        tooltip: tr(context, title),
        icon: Icon(icon),
        style: IconButton.styleFrom(
          backgroundColor: picked
              ? Theme.of(context).colorScheme.secondaryContainer
              : null,
        ),
        onPressed: enabled ? () => change(key, alignment ?? !picked) : null,
      );
    }

    return ExpansionTile(
      key: const Key('deck-format'),
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 8),
      onExpansionChanged: (open) {
        if (open) FocusManager.instance.primaryFocus?.unfocus();
      },
      title: UiText(
        selected ? 'Оформление выделения' : 'Оформление всего блока',
      ),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (selected && patch.isNotEmpty)
          const UiText(
            'Примените или отмените оформление, чтобы продолжить ввод.',
          ),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            toggle('bold', 'Жирный', Icons.format_bold),
            toggle('italic', 'Курсив', Icons.format_italic),
            toggle('underline', 'Подчеркнуть', Icons.format_underlined),
            SizedBox(
              width: 118,
              child: DropdownButton<double>(
                key: const Key('deck-font-size'),
                isExpanded: true,
                hint: const UiText('Размер'),
                value: sizes.contains(size) ? size : null,
                items: [
                  for (final n in sizes)
                    DropdownMenuItem(
                      value: n,
                      child: Text('${n == n.round() ? n.toInt() : n} pt'),
                    ),
                ],
                onChanged: enabled
                    ? (n) {
                        if (n != null) change('size', n);
                      }
                    : null,
              ),
            ),
          ],
        ),
        Wrap(
          children: [
            toggle(
              'align',
              'По левому краю',
              Icons.format_align_left,
              alignment: 'left',
            ),
            toggle(
              'align',
              'По центру',
              Icons.format_align_center,
              alignment: 'center',
            ),
            toggle(
              'align',
              'По правому краю',
              Icons.format_align_right,
              alignment: 'right',
            ),
            toggle(
              'align',
              'По ширине',
              Icons.format_align_justify,
              alignment: 'justify',
            ),
          ],
        ),
        const UiText('Цвет текста'),
        Wrap(
          children: [
            for (final (label, rgb) in officeColors)
              IconButton(
                key: Key('deck-color-$rgb'),
                tooltip: tr(context, label),
                isSelected: current['color'] == rgb,
                onPressed: enabled ? () => change('color', rgb) : null,
                icon: Container(
                  height: 28,
                  width: 28,
                  decoration: BoxDecoration(
                    color: DocumentColors.explicitRgb(rgb),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: Theme.of(context).colorScheme.outline,
                    ),
                  ),
                  child: current['color'] == rgb
                      ? Icon(
                          Icons.check,
                          size: 18,
                          color:
                              DocumentColors.explicitRgb(rgb)!
                                      .computeLuminance() <
                                  .35
                              ? Colors.white
                              : Colors.black,
                        )
                      : null,
                ),
              ),
          ],
        ),
        if (patch.isNotEmpty)
          TextButton(
            onPressed: enabled ? () => onChange!({}) : null,
            child: const UiText('Отменить оформление'),
          ),
      ],
    );
  }
}

/// One preview for editing, thumbnails and the slide show. Offsets in mixed
/// runs are UTF-16 boundaries supplied by the native document reader.
class DeckStyledText extends StatelessWidget {
  const DeckStyledText({
    super.key,
    required this.text,
    required this.base,
    required this.patch,
    required this.scale,
    required this.colors,
    required this.ink,
    required this.surface,
    this.range,
  });
  final String text;
  final TextRange? range;
  final Map base, patch;
  final double scale;
  final DocumentColors colors;
  final Color ink, surface;

  TextStyle _style(Map original, {bool apply = true}) {
    final style = {...original, if (apply) ...patch};
    final rgb = DocumentColors.explicitRgb(style['color']);
    final pt = (style['size'] as num?)?.toDouble() ?? 19;
    return TextStyle(
      fontSize: (pt * scale).clamp(1.0, 512.0).toDouble(),
      color: rgb == null ? ink : colors.readableInk(rgb, surface),
      fontWeight: style['bold'] == true ? FontWeight.bold : FontWeight.normal,
      fontStyle: style['italic'] == true ? FontStyle.italic : FontStyle.normal,
      decoration: style['underline'] == true
          ? TextDecoration.underline
          : TextDecoration.none,
    );
  }

  List<InlineSpan>? _runs() {
    final runs =
        base['runs'] ??
        (range == null
            ? null
            : [
                [text.length, base],
              ]);
    if (runs is! List || runs.isEmpty) return null;
    final result = <InlineSpan>[];
    var start = 0;
    for (final item in runs) {
      if (item case [int end, Map props]
          when end >= start && end <= text.length) {
        if (end > start) {
          final a = range?.start.clamp(start, end) ?? start;
          final b = range?.end.clamp(start, end) ?? end;
          void piece(int from, int to, bool apply) {
            if (to > from) {
              result.add(
                TextSpan(
                  text: text.substring(from, to),
                  style: _style(props, apply: apply),
                ),
              );
            }
          }

          piece(start, a, false);
          piece(a, b, true);
          piece(b, end, false);
        }
        start = end;
      } else {
        return null;
      }
    }
    return start == text.length ? result : null;
  }

  @override
  Widget build(BuildContext context) {
    final align = switch (patch['align'] ?? base['align']) {
      'center' => TextAlign.center,
      'right' => TextAlign.right,
      'justify' => TextAlign.justify,
      _ => TextAlign.left,
    };
    final spans = _runs();
    return spans == null
        ? Text(
            text,
            style: _style(base),
            textAlign: align,
            overflow: TextOverflow.clip,
            textScaler: TextScaler.noScaling,
          )
        : Text.rich(
            TextSpan(children: spans),
            textAlign: align,
            overflow: TextOverflow.clip,
            textScaler: TextScaler.noScaling,
          );
  }
}
