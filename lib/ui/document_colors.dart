import 'package:material_ui/material_ui.dart';

import 'document_color_settings.dart';

/// Colors for the displayed document, independent of its saved formatting.
final class DocumentColors {
  const DocumentColors._({
    required this.dark,
    required this.paper,
    required this.surround,
    required this.ink,
    required this.rule,
    required this.highlight,
  });

  static const light = DocumentColors._(
    dark: false,
    paper: Colors.white,
    surround: Color(0xffdce1e8),
    ink: Color(0xff27313d),
    rule: Color(0xffe5e9ef),
    highlight: Color(0xffedf2ff),
  );
  static const _dark = DocumentColors._(
    dark: true,
    paper: Color(0xff222936),
    surround: Color(0xff131924),
    ink: Color(0xffe6ebf5),
    rule: Color(0xff414c60),
    highlight: Color(0xff34456b),
  );

  static DocumentColors of(BuildContext context) =>
      DocumentColorScope.maybeOf(context)?.value == true ? _dark : light;

  static Color surroundOf(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
      ? _dark.surround
      : light.surround;

  final bool dark;
  final Color paper, surround, ink, rule, highlight;

  static final _rgb = RegExp(r'^#[0-9a-fA-F]{6}$');
  static Color? explicitRgb(Object? value) =>
      value is String && _rgb.hasMatch(value)
      ? Color(0xff000000 | int.parse(value.substring(1), radix: 16))
      : null;

  Color gridInk(Color? preferred, Color background) => readableInk(
    preferred ?? (dark ? ink : const Color(0xff172634)),
    background,
  );

  Color readableInk(Color preferred, Color background) {
    if (!dark) return preferred;
    final base = background.computeLuminance();
    bool legible(Color color) {
      final text = color.computeLuminance();
      return text < base
          ? (base + .05) >= 4.5 * (text + .05)
          : (text + .05) >= 4.5 * (base + .05);
    }

    if (legible(preferred)) return preferred;
    final target = base < .179 ? Colors.white : Colors.black;
    final mixed = Color.lerp(preferred, target, .72)!;
    return legible(mixed) ? mixed : target;
  }

  TextStyle readableStyle(TextStyle style, {Color? background}) {
    final color = style.color ?? (style.backgroundColor == null ? null : ink);
    return dark && color != null
        ? style.copyWith(
            color: readableInk(
              color,
              style.backgroundColor ?? background ?? paper,
            ),
          )
        : style;
  }

  // On a raster page, map neutral paper to dark and ink to light while
  // retaining part of each channel's difference from the page luminance.
  static const _chroma = .65;
  static const _red = 1.42 * .2126;
  static const _green = 1.42 * .7152;
  static const _blue = 1.42 * .0722;
  static const _pdfFilter = ColorFilter.matrix([
    _chroma - _red,
    -_green,
    -_blue,
    0,
    236,
    -_red,
    _chroma - _green,
    -_blue,
    0,
    236,
    -_red,
    -_green,
    _chroma - _blue,
    0,
    236,
    0,
    0,
    0,
    1,
    0,
  ]);

  Widget pdfRaster(Widget image) =>
      dark ? ColorFiltered(colorFilter: _pdfFilter, child: image) : image;
}
