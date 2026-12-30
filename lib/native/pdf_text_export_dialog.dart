import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import '../platform/document_files.dart';
import '../ui/plain_text_actions.dart';
import 'document_range_panel.dart';
import 'pdf_page_renderer.dart';

String pdfTextFilename(String pdfName, {int? page}) {
  final stem = pdfName.replaceFirst(
    RegExp(r'\.(pdf|djvu?)$', caseSensitive: false),
    '',
  );
  return page == null ? '$stem.txt' : '$stem-page-${page + 1}.txt';
}

class PdfTextExportDialog extends StatefulWidget {
  const PdfTextExportDialog({
    super.key,
    required this.page,
    required this.pageCount,
    required this.filename,
    required this.readPage,
    required this.saveData,
    this.recognizePage,
    this.djvu = false,
  });

  final bool djvu;
  final int page, pageCount;
  final String filename;
  final Future<PdfReadingText> Function(int) readPage;
  final Future<PdfOcrResult> Function(int)? recognizePage;
  final SaveDocumentData saveData;

  @override
  State<PdfTextExportDialog> createState() => _PdfTextExportDialogState();
}

enum _Scope { current, list, all }

class _PdfTextExportDialogState extends State<PdfTextExportDialog> {
  static const _previewLimit = 12000;
  static const _exportLimit = 2 * 1024 * 1024;
  bool _busy = false, _stop = false, _incomplete = false;
  final _input = TextEditingController();
  _Scope _scope = _Scope.current;
  List<int>? _pages;

  // Per dialog only. Never retain images, coordinates, partial or failed OCR.
  final _cache = <int, String>{};
  int _cachedChars = 0;
  static const _cacheLimit = 256 * 1024;
  int _processed = 0;
  String? _result;
  bool _failed = false;

  int get _count => switch (_scope) {
    _Scope.current => 1,
    _Scope.all => widget.pageCount,
    _Scope.list => _pages?.length ?? 0,
  };

  int _pageAt(int i) => switch (_scope) {
    _Scope.current => widget.page,
    _Scope.all => i,
    _Scope.list => _pages![i],
  };

  String get _filename {
    if (_scope == _Scope.all) return pdfTextFilename(widget.filename);
    if (_count == 1) return pdfTextFilename(widget.filename, page: _pageAt(0));
    final name = pdfTextFilename(widget.filename);
    return name.replaceFirst(RegExp(r'\.txt$'), '-pages.txt');
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<PdfReadingText> _read(int page) async {
    final hit = _cache.remove(page);
    if (hit != null) {
      _cache[page] = hit;
      return (text: hit, truncated: false);
    }
    final result = await widget.readPage(page);
    var text = result.text.trim();
    final recognize = widget.recognizePage;
    if (mounted &&
        !_stop &&
        text.isEmpty &&
        !result.truncated &&
        recognize != null) {
      text = (await recognize(page)).text.trim();
    }
    if (mounted &&
        !_stop &&
        !result.truncated &&
        text.isNotEmpty &&
        text.length <= _cacheLimit) {
      while (_cache.length >= 32 || _cachedChars + text.length > _cacheLimit) {
        _cachedChars -= _cache.remove(_cache.keys.first)!.length;
      }
      _cache[page] = text;
      _cachedChars += text.length;
    }
    return (text: text, truncated: result.truncated);
  }

  Future<void> _extract() async {
    if (_busy || _count == 0) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _result = null;
      _failed = false;
      _incomplete = false;
      _busy = true;
      _stop = false;
      _processed = 0;
    });
    final output = StringBuffer();
    var incomplete = false;
    try {
      for (var i = 0; i < _count; i++) {
        if (!mounted || _stop) break;
        final result = await _read(_pageAt(i));
        if (!mounted || _stop) break;
        final text = result.text;
        incomplete |= result.truncated;
        if (text.isNotEmpty) {
          final separator = output.isEmpty ? '' : '\n\n';
          final remaining = _exportLimit - output.length - separator.length;
          if (text.length > remaining) {
            if (remaining > 0) {
              output
                ..write(separator)
                ..write(_prefix(text, remaining));
            }
            incomplete = true;
            break;
          }
          output
            ..write(separator)
            ..write(text);
        }
        setState(() => _processed = i + 1);
      }
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _incomplete = incomplete || _stop || _processed < _count;
          _result = output.toString();
        });
      }
    }
  }

  static String _prefix(String text, int limit) {
    if (text.length <= limit) return text;
    final last = text.codeUnitAt(limit - 1);
    return text.substring(
      0,
      last >= 0xd800 && last <= 0xdbff ? limit - 1 : limit,
    );
  }

  void _setScope(_Scope scope) {
    if (_busy) return;
    setState(() {
      _scope = scope;
      _pages = scope == _Scope.list
          ? parsePageList(_input.text, widget.pageCount)
          : null;
      _result = null;
      _failed = false;
      _incomplete = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    return AlertDialog(
      scrollable: true,
      title: UiText(
        widget.djvu ? 'Извлечь текст из DjVu' : 'Извлечь текст из PDF',
      ),
      content: SizedBox(
        width: 480,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.pageCount > 1)
              Wrap(
                spacing: 8,
                children: [
                  for (final (scope, label) in [
                    (_Scope.current, 'Текущая страница'),
                    (_Scope.all, widget.djvu ? 'Весь документ' : 'Весь PDF'),
                    if (widget.pageCount <= 10000)
                      (_Scope.list, 'Страницы по списку'),
                  ])
                    ChoiceChip(
                      label: UiText(label),
                      selected: scope == _scope,
                      onSelected: _busy
                          ? null
                          : (selected) {
                              if (selected) _setScope(scope);
                            },
                    ),
                ],
              ),
            if (_scope == _Scope.list)
              PageListInput(
                controller: _input,
                count: widget.pageCount,
                enabled: !_busy,
                invalid: _input.text.isNotEmpty && _pages == null,
                onChanged: (_) => _setScope(_Scope.list),
              ),
            if (_busy) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(value: _processed / _count),
              UiText('Обработано $_processed из $_count страниц'),
            ],
            if (_failed)
              UiText(
                'Не удалось извлечь текст со страницы ${_pageAt(_processed) + 1}.',
              ),
            if (result != null) ...[
              const SizedBox(height: 12),
              if (_incomplete && result.isNotEmpty)
                const UiText('Получена часть текста документа.'),
              if (result.isEmpty && !_failed) const UiText('Текст не найден'),
              if (result.isNotEmpty) ...[
                SelectableText(
                  _prefix(result, _previewLimit),
                  key: const Key('pdf-plain-text'),
                ),
                if (result.length > _previewLimit)
                  const UiText('В окне показано начало текста.'),
                const SizedBox(height: 12),
                PlainTextActions(
                  text: () => result,
                  name: _filename,
                  saveData: widget.saveData,
                ),
              ],
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const UiText('Закрыть'),
        ),
        if (_busy)
          TextButton(
            onPressed: _stop ? null : () => setState(() => _stop = true),
            child: const UiText('Остановить'),
          )
        else
          FilledButton(
            onPressed: _count == 0 ? null : _extract,
            child: const UiText('Получить текст'),
          ),
      ],
    );
  }
}
