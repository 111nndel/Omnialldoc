import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:artofficecraft_mobile/native/book_reader.dart';
import 'package:artofficecraft_mobile/native/document_backend.dart';
import 'package:artofficecraft_mobile/native/word_pages.dart';
import 'package:artofficecraft_mobile/native/native_build_info.dart';
import 'package:artofficecraft_mobile/native/native_core_library.dart';
import 'package:artofficecraft_mobile/native/native_pdf_page_renderer.dart';
import 'package:artofficecraft_mobile/native/grid_clipboard.dart';
import 'package:artofficecraft_mobile/native/grid_window.dart';
import 'package:artofficecraft_mobile/platform/system_clipboard.dart';

void check(bool condition, String message) {
  if (!condition) throw StateError(message);
}

/// Compile beside lib/libartoffice_core.so on Linux. No explicit library path
/// and no Flutter runner: exercises the same loader/isolates used by the app.
Future<void> main() async {
  final info = await readNativeBuildInfo();
  check(info?['abi'] == 1, 'Native build info/ABI unavailable');
  {
    // More than the native session cap to catch leaks across tab switches.
    final fb2 = utf8.encode('<FictionBook><body><section><title><p>Sea</p></title>'
        '<p>High tide</p></section></body></FictionBook>');
    for (var i = 0; i < 5; i++) {
      final reader = NativeBookReader();
      try {
        final book = await reader.open(fb2, 'fb2', 'Sea.fb2');
        check(book.chapters.single == 'Sea', 'Missing book section');
        final hit = (await reader.find('TIDE')).single;
        final blocks = await reader.chapter(hit.chapter);
        check(blocks[hit.block].value == 'High tide', 'Book navigation failed');
      } finally {
        await reader.close();
      }
    }
    stdout.writeln('PASS book worker: reopen, search, paragraph lookup');
  }
  {
    // Same two-page synthetic scan as the Android import test.
    final source = base64Decode(
        'QVQmVEZPUk0AAACSREpWTURJUk0AAAAmgQACAAAAPgAAAG7//8iJKoJGiR7qzgE8LbuAzkny'
        '41yENwyy/OlGT1JNAAAAKERKVlVJTkZPAAAACgAgABgYACwBFgBTamJ6AAAACoPptUXlOfmZ'
        'CLxGT1JNAAAAKERKVlVJTkZPAAAACgAgABgYACwBFgBTamJ6AAAACoPptUXlOfmZB+0=',
    );
    final reader = NativePdfPageRenderer(djvu: true);
    final opened = await reader.openInspected(source);
    final original = opened.session;
    check(opened.summary?['pages'][0]['dpi'] == 300, 'Missing DjVu resolution');
    try {
      final result = await reader.djvuCopy(original, {
        'action':'ocr','page':0,
        'words':[{'text':'Поиск','rect':[0.1,0.2,0.5,0.4]}],
      },source:source);
      final copy = await reader.open(result);
      try {
        check((await reader.readText(copy, 0)).text == 'Поиск', 'DjVu text lost');
        final pdf = await reader.djvuCopy(copy, {'page':0});
        check(String.fromCharCodes(pdf.take(5)) == '%PDF-', 'DjVu print failed');
        check((await reader.readText(original, 0)).text.isEmpty, 'DjVu source changed');
      } finally { await reader.close(copy); }
    } finally { await reader.close(original); }
    stdout.writeln('PASS DjVu worker: OCR copy, reopen, PDF export');
  }
  final directory = await Directory.systemTemp.createTemp('aoc-native-worker-');
  try {
    for (final kind in NativeDocumentKind.values) {
      final backend = NativeDocumentBackend.tryOpen(kind);
      if (backend == null) throw StateError('Cannot open ${kind.name}');
      try {
        var rejected = false;
        try {
          await backend.inspect(Uint8List.fromList([1, 2, 3]));
        } on FormatException {
          rejected = true;
        }
        check(rejected, '${kind.name} accepted an invalid document');
        final created = await backend.create('Portable document');
        if (kind != NativeDocumentKind.grid) {
          final image = base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
          );
          final doc = await backend.editAndInspect(created, {
            'action': 'insert_picture', 'png': image, 'widthPercent': 50,
            if (kind == NativeDocumentKind.word) 'block': 0,
            if (kind == NativeDocumentKind.deck) 'slide': 0,
            if (kind == NativeDocumentKind.pdf) 'page': 0,
          });
          final reopened = await backend.inspect(doc.bytes);
          if (kind == NativeDocumentKind.word) {
            final key = reopened['blocks'][1]['picture']['key'];
            check(base64Encode(reopened['pictures'][key]) == base64Encode(image), 'DOCX image lost');
          } else if (kind == NativeDocumentKind.deck) {
            final id = (reopened['slides'][0]['shapes'] as List).last['imageId'] as int;
            check(base64Encode(await (backend as DocumentImages).image(doc.bytes, 0, id)) == base64Encode(image), 'PPTX image lost');
          } else {
            final images = await (backend as PdfImageDocuments).pdfImages(doc.bytes, 0);
            check(images['images'][0]['width'] == 1, 'PDF image lost');
          }
          stdout.writeln('PASS ${kind.name} picture insertion and reopen');
        }
        final request = switch (kind) {
          NativeDocumentKind.word => <String, dynamic>{
            'action': 'paragraph', 'block': 0, 'text': 'Linux edit 😀',
            'spaceBefore': 18, 'spaceAfter': 6,
          },
          NativeDocumentKind.grid => <String, dynamic>{
            'sheet': 0, 'address': 'B2', 'value': '=SUM(12,8)',
          },
          NativeDocumentKind.deck => <String, dynamic>{
            'action': 'add_text', 'slide': 0, 'text': 'Linux edit 😀',
            'format': {'bold': true, 'size': 32, 'color': '#3565CA', 'align': 'right'},
          },
          NativeDocumentKind.pdf => <String, dynamic>{
            'action': 'duplicate', 'page': 0,
          },
        };
        final edited = await backend.editAndInspect(created, request);
        if (kind == NativeDocumentKind.word || kind == NativeDocumentKind.grid) {
          final info = await (backend as DocumentStatistics).statistics(edited.bytes);
          if (kind == NativeDocumentKind.word) {
            check(info['characters'] == 12 && info['withoutSpaces'] == 10,
                'Document statistics do not reflect edits');
          } else {
            check(info['formulas'] == 1, 'Formula count after edit');
          }
        }
        final file = File('${directory.path}/${kind.name}.bin');
        if (kind != NativeDocumentKind.pdf) {
          final format = kind == NativeDocumentKind.grid ? 'csv' : 'txt';
          final output = await (backend as FormatExportDocuments).exportFormat(
            edited.bytes, {'format': format, 'sheet': 0},
          );
          check(utf8.decode(output).trim().isNotEmpty, 'Empty ${kind.name} export');
          final pdf = await (backend as PdfExportDocuments).exportPdf(edited.bytes, {'sheet': 0});
          check(pdf.length > 100 && String.fromCharCodes(pdf.take(5)) == '%PDF-',
              'Invalid print output for ${kind.name}');
        }
        await file.writeAsBytes(edited.bytes, flush: true);
        final preview = await backend.inspect(await file.readAsBytes());
        switch (kind) {
          case NativeDocumentKind.word:
            check((preview['paragraphs'] as List).contains('Linux edit 😀'),
              'Word edit lost');
            final renderer = backend as WordPageDocuments;
            final native = backend as NativeDocumentBackend;
            final page = await renderer.wordPage(edited.bytes, page: 0, block: 0, cursor: 3);
            final transfers = native.inputTransfers;
            check(page.count == 1 && page.image.length > 100, 'Missing print layout');
            final caret = page.caret!;
            final hit = await renderer.wordHit(0, caret[0], (caret[1] + caret[3]) / 2);
            check(hit == (block: 0, cursor: 3, cell: null), 'Printed cursor did not round-trip');
            final moved = await renderer.wordPage(edited.bytes, page: 0, block: 0, cursor: 1);
            check(identical(moved.image, page.image) && moved.caret![0] != caret[0],
                'Moving within a page must update only the caret');
            final changed = await renderer.wordPage(edited.bytes, page: 0,
                block: 0, cursor: 1, draft: 'Updated');
            check(!identical(changed.image, moved.image), 'A changed draft reused a stale image');
            final draft = List.filled(350, 'Long printable paragraph. ').join();
            final expanded = await renderer.wordPage(edited.bytes, page: 0,
                block: 0, cursor: draft.length, draft: draft);
            check(expanded.number > 0 && expanded.number + 1 == expanded.count,
                'Long draft did not carry over to the next page');
            final restored = await renderer.wordPage(edited.bytes, page: expanded.number);
            check(restored.number == 0 && restored.count == 1, 'Draft changed the document');
            check(native.inputTransfers == transfers, 'Re-sent document during pagination');
            await renderer.closeWordPages();
            stdout.writeln('PASS DOCX worker: print layout, hit testing, draft reflow and rollback');
            final paragraph = (preview['blocks'] as List).first as Map;
            check(paragraph['spaceBefore'] == 18 && paragraph['spaceAfter'] == 6,
              'Word paragraph spacing lost after reopen');
            try {
              (edited.preview['blocks'] as List).clear();
              throw StateError('Worker returned mutable preview data');
            } on UnsupportedError {
              // Worker results remain deeply immutable after crossing the isolate.
            }
          case NativeDocumentKind.grid:
            final cells = (preview['sheets'] as List).first['cells'] as Map;
            check(cells['B2']['display'] == '20', 'Grid formula lost');
            final imported = NativeDocumentCall(openNativeCore(), 'ac_office_import')(
              utf8.encode('sep=;\nname;count\n"x,y";2\n'),
              {'source':'csv', 'target':'xlsx', 'includeDelimiter':true},
              maxBytes: 1024 * 1024,
            );
            final separator = String.fromCharCode(imported.last);
            final back = await (backend as FormatExportDocuments).exportFormat(
              Uint8List.sublistView(imported, 0, imported.length - 1),
              {'format':'csv', 'sheet':0, 'separator':separator},
            );
            check(separator == ';' && utf8.decode(back).contains('name;count'),
                'CSV delimiter lost in the working copy');
            const window = GridWindow(0, 0, 0, rows: 4, columns: 4);
            for (var i = 0; i < 3; i++) {
              final view = await backend.inspectGrid(
                edited.bytes,
                window,
                'B2',
              );
              check(
                view['selection']['display'] == '20',
                'Cached Grid formula lost',
              );
            }
            final changed = await backend.editAndInspectGrid(
              edited.bytes,
              {'sheet': 0, 'address': 'B2', 'value': 'Changed'},
              window,
              'B2',
            );
            check(
              changed.preview['selection']['input'] == 'Changed',
              'Grid reader edit is stale',
            );
            check(
              (await backend.inspectGrid(
                    edited.bytes,
                    window,
                    'B2',
                  ))['selection']['display'] ==
                  '20',
              'Grid reader undo is stale',
            );
            final marked = await backend.editAndInspectGrid(changed.bytes, {
              'action': 'conditional', 'sheet': 0, 'address': 'B2', 'range': 'B2:B2',
              'operator': 'ends', 'text': 'GED', 'color': '#FFEB9C',
            }, window, 'B2');
            check(marked.preview['selection']['conditionalFill'] == '#FFEB9C',
                'Text rule did not match the edited value');
            final reopenedRule = await backend.inspectGrid(marked.bytes, window, 'B2');
            check(reopenedRule['layout']['conditional']['B2:B2'][1] == 'GED',
                'Text rule changed after reopening');
            stdout.writeln('PASS XLSX worker: case-insensitive suffix, preview and reopen');
            final clipboard = GridClipboard(_HostClipboard());
            final copied = await backend.copyGrid(edited.bytes, {
              'sheet': 0, 'range': 'B2',
            });
            await clipboard.write(GridClip(edited.bytes, 0, copied));
            final rich = (await clipboard.read())?.rich;
            check(rich != null, 'Portable rich clipboard unavailable');
            final pasted = await backend.pasteGrid(
              created, rich!.source,
              {'sheet': 0, 'address': 'C3', 'sourceSheet': rich.sheet,
                'sourceRange': rich.range.address, 'mode': 'all'},
              GridWindow(0, 0, 0), 'C3',
            );
            final reopened = await backend.inspect(pasted.bytes);
            final pastedCells = (reopened['sheets'] as List).first['cells'] as Map;
            check(pastedCells['C3']['input'] == '=SUM(12,8)' &&
              pastedCells['C3']['display'] == '20', 'Clipboard formula lost');
            clipboard.clearLocal();
            stdout.writeln('PASS grid clipboard: portable session, native copy/paste, reopen');
          case NativeDocumentKind.deck:
            check(jsonEncode(preview).contains('Linux edit 😀'), 'Deck edit lost');
            final style = (preview['slides'][0]['shapes'] as List).last['textStyle'];
            check(style['bold'] == true && style['size'] == 32 &&
                style['color'] == '#3565CA' && style['align'] == 'right',
                'Slide text formatting lost after reopening');
            stdout.writeln('PASS PPTX worker: font, colour and alignment after reopen');
          case NativeDocumentKind.pdf:
            check((preview['pages'] as List).length == 2, 'PDF edit lost');
            final renderer = NativePdfPageRenderer();
            final session = await renderer.open(edited.bytes);
            try {
              final png = await renderer.render(session, 1, width: 600);
              check(png.take(8).join(',') == '137,80,78,71,13,10,26,10' &&
                renderer.nativeRenders == 1,
                'Portable PDF worker raster failed');
            } finally { await renderer.close(session); }
            stdout.writeln('PASS PDF raster: portable worker, real FFI, no OS fallback');
            final encrypted = await backend.edit(edited.bytes, {
              'action': 'encrypt_pdf', 'page': 0, 'password': 'Проверка 42',
            });
            for (final password in [null, 'Incorrect']) {
              try {
                if (password == null) {
                  await renderer.openInspected(encrypted);
                } else {
                  await renderer.openProtected(encrypted, password);
                }
                throw StateError('Unexpected access to protected PDF');
              } on FormatException catch (error) {
                check(error.message == (password == null
                    ? 'PDF password required' : 'Wrong PDF password'),
                    'Unexpected password challenge');
              }
            }
            final opened = await renderer.openProtected(encrypted, 'Проверка 42');
            try {
              check(opened.summary?['encrypted'] == true, 'Missing encryption flag');
              final png = await renderer.render(opened.session, 1, width: 600);
              check(png.length > 24, 'Encrypted page unavailable');
            } finally { await renderer.close(opened.session); }
            stdout.writeln('PASS PDF encrypted copy, password retry and rendering');
        }
        stdout.writeln('PASS ${kind.name}: default loader, worker, edit, reopen');
      } finally {
        await closeDocumentBackend(backend);
      }
    }
  } finally {
    await directory.delete(recursive: true);
  }
}

class _HostClipboard implements SystemClipboard {
  @override
  bool get supportsIdentity => true;
  SystemClipboardContents? value;
  @override
  Future<void> write(SystemClipboardContents contents) async { value = contents; }
  @override
  Future<SystemClipboardContents?> read() async => value;
}
