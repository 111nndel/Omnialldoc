import 'package:material_ui/material_ui.dart';

enum EditorKind { word, excel, slides, pdf, djvu, book }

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
    EditorKind.book => 'Книга',
  };
  String get extension => switch (this) {
    EditorKind.word => 'docx',
    EditorKind.excel => 'xlsx',
    EditorKind.slides => 'pptx',
    EditorKind.pdf => 'pdf',
    EditorKind.djvu => 'djvu',
    EditorKind.book => 'epub',
  };
  String get format =>
      this == EditorKind.djvu ? 'DjVu' : extension.toUpperCase();

  String get openLabel => switch (this) {
    EditorKind.word => 'Открыть документ',
    EditorKind.excel => 'Открыть таблицу',
    EditorKind.slides => 'Открыть презентацию',
    EditorKind.pdf => 'Открыть PDF',
    EditorKind.djvu => 'Открыть DjVu',
    EditorKind.book => 'Открыть книгу',
  };

  String get openFormats => switch (this) {
    EditorKind.word => 'DOCX, DOC, ODT, RTF, TXT, MD, HTML…',
    EditorKind.excel => 'XLSX, XLS, XLSB, ODS, CSV, TSV…',
    EditorKind.slides => 'PPTX, PPT, PPS, POT, DeckCraft…',
    EditorKind.pdf => 'PDF',
    EditorKind.djvu => 'DJVU, DJV',
    EditorKind.book =>
      'EPUB, KEPUB, FB2, FB2.ZIP, MOBI, AZW, AZW3, KFX, LIT, CBZ',
  };

  List<String> get extensions => [extension, ...?_imports[this]];
  List<String> get openMimeTypes =>
      {mimeType, for (final ext in extensions) ...?_types[ext]}.toList();

  String suffixFor(String name) {
    if (this != EditorKind.book) return extension;
    final lower = name.toLowerCase();
    return extensions.where((ext) => lower.endsWith('.$ext')).firstOrNull ??
        extension;
  }

  String formatFor(String name) =>
      this == EditorKind.book ? suffixFor(name).toUpperCase() : format;
  bool get reader => this == EditorKind.djvu || this == EditorKind.book;

  String mimeForSave(String name) {
    final ext = this == EditorKind.book
        ? suffixFor(name)
        : name.split('.').last.toLowerCase();
    return extensions.contains(ext) ? _types[ext]?.first ?? mimeType : mimeType;
  }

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
    EditorKind.book => 'application/epub+zip',
  };
  String get utiType => switch (this) {
    EditorKind.word => 'org.openxmlformats.wordprocessingml.document',
    EditorKind.excel => 'org.openxmlformats.spreadsheetml.sheet',
    EditorKind.slides => 'org.openxmlformats.presentationml.presentation',
    EditorKind.pdf => 'com.adobe.pdf',
    EditorKind.djvu => 'org.djvu.djvu',
    EditorKind.book => 'org.idpf.epub-container',
  };
  Color get tint => switch (this) {
    EditorKind.word => const Color(0xff3565ca),
    EditorKind.excel => const Color(0xff17815c),
    EditorKind.slides => const Color(0xffcc6243),
    EditorKind.pdf => const Color(0xffc94e59),
    EditorKind.djvu => const Color(0xff6750a4),
    EditorKind.book => const Color(0xff796b67),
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
  EditorKind.book: [
    'kepub',
    'fb2',
    'fb2.zip',
    'mobi',
    'azw',
    'azw3',
    'kfx',
    'lit',
    'cbz',
  ],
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
  'kepub': ['application/x-kobo-epub+zip'],
  'fb2': [
    'application/x-fictionbook+xml',
    'application/fb2+xml',
    'application/x-fb2',
  ],
  'fb2.zip': [
    'application/x-zip-compressed-fb2',
    'application/x-fictionbook+zip',
  ],
  'mobi': ['application/x-mobipocket-ebook'],
  'azw': ['application/vnd.amazon.ebook'],
  'azw3': ['application/x-mobi8-ebook', 'application/vnd.amazon.mobi8-ebook'],
  'kfx': ['application/vnd.amazon.kfx'],
  'lit': ['application/x-ms-reader'],
  'cbz': ['application/vnd.comicbook+zip', 'application/x-cbz'],
  'djvu': [
    'image/x-djvu',
    'image/x.djvu',
    'application/djvu',
    'application/x-djvu',
    'application/vnd.djvu',
  ],
};
