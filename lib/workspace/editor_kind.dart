import 'package:material_ui/material_ui.dart';

enum EditorKind { word, excel, slides, pdf, djvu }

const editableKinds = [
  EditorKind.word,
  EditorKind.excel,
  EditorKind.slides,
  EditorKind.pdf,
];

extension EditorInfo on EditorKind {
  String get title => '${label == 'Таблица' ? 'Книга' : label}.$extension';
  String get label => switch (this) {
    EditorKind.word => 'Документ',
    EditorKind.excel => 'Таблица',
    EditorKind.slides => 'Презентация',
    EditorKind.pdf => 'PDF',
    EditorKind.djvu => 'DjVu',
  };
  String get extension => switch (this) {
    EditorKind.word => 'docx',
    EditorKind.excel => 'xlsx',
    EditorKind.slides => 'pptx',
    EditorKind.pdf => 'pdf',
    EditorKind.djvu => 'djvu',
  };
  String get format =>
      this == EditorKind.djvu ? 'DjVu' : extension.toUpperCase();

  String get openLabel => switch (this) {
    EditorKind.word => 'Открыть документ',
    EditorKind.excel => 'Открыть таблицу',
    EditorKind.slides => 'Открыть презентацию',
    EditorKind.pdf => 'Открыть PDF',
    EditorKind.djvu => 'Открыть DjVu',
  };

  String get openFormats => switch (this) {
    EditorKind.word => 'DOCX, DOC, ODT, RTF, TXT, MD, HTML…',
    EditorKind.excel => 'XLSX, XLS, XLSB, ODS, CSV, TSV…',
    EditorKind.slides => 'PPTX, PPT, PPS, POT, DeckCraft…',
    EditorKind.pdf => 'PDF',
    EditorKind.djvu => 'DJVU, DJV',
  };

  List<String> get extensions => [extension, ...?_imports[this]];
  List<String> get openMimeTypes =>
      {mimeType, for (final ext in extensions) ...?_types[ext]}.toList();

  String? extensionForMime(String? type) {
    if (type == mimeType) return extension;
    if (type == null) return null;
    return extensions
        .where((ext) => _types[ext]?.contains(type) ?? false)
        .firstOrNull;
  }

  String get mimeType => switch (this) {
    EditorKind.word =>
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    EditorKind.excel =>
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    EditorKind.slides => 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    EditorKind.pdf => 'application/pdf',
    EditorKind.djvu => 'image/vnd.djvu',
  };
  String get utiType => switch (this) {
    EditorKind.word => 'org.openxmlformats.wordprocessingml.document',
    EditorKind.excel => 'org.openxmlformats.spreadsheetml.sheet',
    EditorKind.slides => 'org.openxmlformats.presentationml.presentation',
    EditorKind.pdf => 'com.adobe.pdf',
    EditorKind.djvu => 'org.djvu.djvu',
  };
  String get description => switch (this) {
    EditorKind.word => 'Текст и документы',
    EditorKind.excel => 'Данные и формулы',
    EditorKind.slides => 'Слайды и истории',
    EditorKind.pdf => 'Чтение и страницы',
    EditorKind.djvu => 'Сканированные книги',
  };
  IconData get glyph => switch (this) {
    EditorKind.word => Icons.description_outlined,
    EditorKind.excel => Icons.grid_on_outlined,
    EditorKind.slides => Icons.slideshow_outlined,
    EditorKind.pdf => Icons.picture_as_pdf_outlined,
    EditorKind.djvu => Icons.menu_book_outlined,
  };
  Color get tint => switch (this) {
    EditorKind.word => const Color(0xff3565ca),
    EditorKind.excel => const Color(0xff17815c),
    EditorKind.slides => const Color(0xffcc6243),
    EditorKind.pdf => const Color(0xffc94e59),
    EditorKind.djvu => const Color(0xff6750a4),
  };
}

// A type can have several importers when a user explicitly picks an editor.
// External intents prefer the first matching kind (e.g. plain text opens in Word).
const _imports = <EditorKind, List<String>>{
  EditorKind.word: [
    'doc',
    'dot',
    'docm',
    'dotx',
    'dotm',
    'odt',
    'ott',
    'fodt',
    'rtf',
    'txt',
    'text',
    'md',
    'markdown',
    'html',
    'htm',
    'xhtml',
    'mht',
    'mhtml',
    'tex',
    'ltx',
    'latex',
    'xml',
    'json',
  ],
  EditorKind.excel: [
    'xls',
    'xlt',
    'xlsb',
    'xlsm',
    'xltx',
    'xltm',
    'ods',
    'csv',
    'tsv',
    'tab',
    'slk',
    'scjson',
    'json',
    'txt',
    'html',
    'htm',
  ],
  EditorKind.slides: [
    'ppt',
    'pot',
    'pps',
    'pptm',
    'ppsm',
    'ppsx',
    'potm',
    'potx',
    'deckcraft',
    'txt',
    'rtf',
    'md',
    'markdown',
  ],
  EditorKind.djvu: ['djv'],
};

const _types = <String, List<String>>{
  'doc': ['application/msword', 'application/vnd.ms-word'],
  'dot': ['application/msword'],
  'docm': ['application/vnd.ms-word.document.macroenabled.12'],
  'dotx': [
    'application/vnd.openxmlformats-officedocument.wordprocessingml.template',
  ],
  'dotm': ['application/vnd.ms-word.template.macroenabled.12'],
  'odt': ['application/vnd.oasis.opendocument.text'],
  'ott': ['application/vnd.oasis.opendocument.text-template'],
  'fodt': ['application/vnd.oasis.opendocument.text-flat-xml'],
  'rtf': ['application/rtf', 'text/rtf'],
  'txt': ['text/plain'],
  'md': ['text/markdown', 'text/x-markdown'],
  'html': ['text/html'],
  'xhtml': ['application/xhtml+xml'],
  'mht': ['multipart/related', 'application/x-mimearchive', 'message/rfc822'],
  'tex': ['application/x-tex', 'text/x-tex', 'application/x-latex'],
  'xml': ['application/xml', 'text/xml'],
  'json': ['application/json'],
  'xls': ['application/vnd.ms-excel', 'application/x-msexcel'],
  'xlt': ['application/vnd.ms-excel'],
  'xlsb': ['application/vnd.ms-excel.sheet.binary.macroenabled.12'],
  'xlsm': ['application/vnd.ms-excel.sheet.macroenabled.12'],
  'xltx': [
    'application/vnd.openxmlformats-officedocument.spreadsheetml.template',
  ],
  'xltm': ['application/vnd.ms-excel.template.macroenabled.12'],
  'ods': ['application/vnd.oasis.opendocument.spreadsheet'],
  'csv': ['text/csv', 'application/csv', 'text/comma-separated-values'],
  'tsv': ['text/tab-separated-values'],
  'slk': ['text/spreadsheet', 'application/x-sylk'],
  'ppt': ['application/vnd.ms-powerpoint', 'application/mspowerpoint'],
  'pptm': ['application/vnd.ms-powerpoint.presentation.macroenabled.12'],
  'ppsm': ['application/vnd.ms-powerpoint.slideshow.macroenabled.12'],
  'ppsx': [
    'application/vnd.openxmlformats-officedocument.presentationml.slideshow',
  ],
  'potm': ['application/vnd.ms-powerpoint.template.macroenabled.12'],
  'potx': [
    'application/vnd.openxmlformats-officedocument.presentationml.template',
  ],
  'deckcraft': [
    'application/vnd.storyteller.deckcraft+zip',
    'application/vnd.storyteller.slidecraft+zip',
  ],
  'djvu': [
    'image/x-djvu',
    'image/x.djvu',
    'application/djvu',
    'application/x-djvu',
    'application/vnd.djvu',
  ],
};
