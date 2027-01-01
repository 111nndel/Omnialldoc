import 'package:material_ui/material_ui.dart';

import '../ui/document_colors.dart';

/// A bounded paragraph draft. Typing changes spans locally. Only a commit updates the file.
class WordInlineController extends TextEditingController {
  List<TextStyle> _styles = [];
  TextStyle _emptyStyle = const TextStyle();
  String _previous = '';

  static Color? textColor(Object? value) => DocumentColors.explicitRgb(value);

  static TextStyle runStyle(Map run) => TextStyle(
    color: run['deleted']==true ? const Color(0xffbf3030)
        : run['inserted']==true ? const Color(0xff138143)
        : textColor(run['color']) ??
        (run['link'] == null ? null : const Color(0xff2468bf)),
    backgroundColor: textColor(run['highlight']),
    fontWeight: run['bold'] == true ? FontWeight.bold : FontWeight.normal,
    fontStyle: run['italic'] == true ? FontStyle.italic : FontStyle.normal,
    decoration: TextDecoration.combine([
      if (run['inserted']==true || run['underline'] == true || run['link'] != null) TextDecoration.underline,
      if (run['deleted']==true || run['strike'] == true) TextDecoration.lineThrough,
    ]),
    fontSize: ((run['size'] as num?)?.toDouble() ?? 12) * 1.33,
  );

  void load(Map<String, dynamic> block, {TextSelection? selection}) {
    final content = block['text']?.toString() ?? '';
    _emptyStyle = block['emptyStyle'] is Map
        ? runStyle(block['emptyStyle'] as Map)
        : const TextStyle();
    _styles = [
      for (final run in block['runs'] as List? ?? [])
        ...List.filled(
          (run['text']?.toString() ?? '').length,
          runStyle(run as Map),
        ),
    ];
    if (_styles.length > content.length) {
      _styles = _styles.sublist(0, content.length);
    }
    while (_styles.length < content.length) {
      _styles.add(const TextStyle());
    }
    _previous = content;
    value = TextEditingValue(
      text: content,
      selection: selection != null && selection.isValid
          ? TextSelection(
              baseOffset: selection.baseOffset.clamp(0, content.length),
              extentOffset: selection.extentOffset.clamp(0, content.length),
            )
          : TextSelection.collapsed(offset: content.length),
    );
  }

  void _syncStyles() {
    if (_previous == text) return;
    var prefix = 0;
    while (prefix < _previous.length &&
        prefix < text.length &&
        _previous.codeUnitAt(prefix) == text.codeUnitAt(prefix)) {
      prefix++;
    }
    if (prefix > 0 &&
        prefix < text.length &&
        text.codeUnitAt(prefix) >= 0xDC00 &&
        text.codeUnitAt(prefix) <= 0xDFFF) {
      prefix--;
    }
    var suffix = 0;
    while (suffix < _previous.length - prefix &&
        suffix < text.length - prefix &&
        _previous.codeUnitAt(_previous.length - 1 - suffix) ==
            text.codeUnitAt(text.length - 1 - suffix)) {
      suffix++;
    }
    if (suffix > 0 &&
        text.codeUnitAt(text.length - suffix) >= 0xDC00 &&
        text.codeUnitAt(text.length - suffix) <= 0xDFFF) {
      suffix--;
    }
    final inherited = _styles.isEmpty
        ? _emptyStyle
        : _styles[prefix.clamp(0, _styles.length - 1)];
    _styles = [
      ..._styles.take(prefix),
      ...List.filled(text.length - prefix - suffix, inherited),
      ..._styles.skip(_previous.length - suffix),
    ];
    _previous = text;
  }

  bool propertyAtSelection(String key) {
    _syncStyles();
    final offset = selection.isValid ? selection.start : 0;
    final style = _styles.isEmpty
        ? _emptyStyle
        : _styles[offset.clamp(0, _styles.length - 1)];
    return switch (key) {
      'bold' => style.fontWeight == FontWeight.bold,
      'italic' => style.fontStyle == FontStyle.italic,
      'underline' =>
        style.decoration?.contains(TextDecoration.underline) ?? false,
      'strike' =>
        style.decoration?.contains(TextDecoration.lineThrough) ?? false,
      _ => false,
    };
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    _syncStyles();
    final colors = DocumentColors.of(context);
    final children = <TextSpan>[];
    var start = 0;
    while (start < text.length) {
      var end = start + 1;
      final composing =
          withComposing &&
          value.composing.isValid &&
          start >= value.composing.start &&
          start < value.composing.end;
      while (end < text.length &&
          _styles[end] == _styles[start] &&
          composing ==
              (withComposing &&
                  value.composing.isValid &&
                  end >= value.composing.start &&
                  end < value.composing.end)) {
        end++;
      }
      final display = colors.readableStyle(_styles[start]);
      children.add(
        TextSpan(
          text: text.substring(start, end),
          style: composing
              ? display.copyWith(
                  decoration: TextDecoration.combine([
                    ?display.decoration,
                    TextDecoration.underline,
                  ]),
                )
              : display,
        ),
      );
      start = end;
    }
    return TextSpan(
      style: text.isEmpty
          ? colors.readableStyle(style?.merge(_emptyStyle) ?? _emptyStyle)
          : style,
      children: children,
    );
  }
}
