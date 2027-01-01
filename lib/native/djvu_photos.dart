import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../capture/capture_platform.dart';
import '../l10n/app_strings.dart';
import 'native_pdf_page_renderer.dart';
import 'pdf_page_renderer.dart';

Future<Uint8List?> createDjvuPhotos(BuildContext context, {Uint8List? first}) =>
    showDialog<Uint8List>(
      context: context,
      barrierDismissible: false,
      builder: (_) => DjvuPhotos(first: first),
    );

class DjvuPhotos extends StatefulWidget {
  const DjvuPhotos({
    super.key,
    this.first,
    this.pick = pickCapturePhoto,
    this.encode,
  });
  final Uint8List? first;
  final Future<Uint8List?> Function() pick;
  final Future<Uint8List> Function(List<Uint8List>, {bool bundle})? encode;
  @override
  State<DjvuPhotos> createState() => _DjvuPhotosState();
}

class _DjvuPhotosState extends State<DjvuPhotos> {
  final renderer = NativePdfPageRenderer(djvu: true);
  final pages = <Uint8List>[];
  bool busy = false;
  String? error;
  int size = 0;
  @override
  void initState() {
    super.initState();
    if (widget.first != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) add(widget.first);
      });
    }
  }

  Future<void> add([Uint8List? source]) async {
    if (busy || pages.length >= 32) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final png = source ?? await widget.pick();
      if (!mounted || png == null) return;
      final data = await (widget.encode ?? renderer.encodeDjvu)([
        png,
      ], bundle: false);
      if (!mounted) return;
      if (size + data.length > maxPdfDocumentBytes - 65536) {
        error = 'Книга слишком большая. Удалите несколько страниц.';
        return;
      }
      size += data.length;
      pages.add(data);
    } catch (_) {
      error = 'Не удалось подготовить изображение';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> finish() async {
    if (busy || pages.isEmpty) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final output = pages.length == 1
          ? pages.first
          : await (widget.encode ?? renderer.encodeDjvu)(pages, bundle: true);
      if (mounted) Navigator.pop(context, output);
    } catch (_) {
      if (mounted) {
        setState(() {
          busy = false;
          error = 'Не удалось создать DjVu';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const UiText('Создать DjVu из фото'),
    scrollable: true,
    content: SizedBox(
      width: 360,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const UiText('Добавляйте фото в порядке страниц. До 32 страниц.'),
          const SizedBox(height: 8),
          Row(
            children: [
              const Expanded(child: UiText('Страницы')),
              Text('${pages.length} / 32'),
            ],
          ),
          if (busy) const LinearProgressIndicator(),
          if (error != null) UiText(error!),
          OutlinedButton.icon(
            icon: const Icon(Icons.add_photo_alternate_outlined),
            label: const UiText('Добавить фото'),
            onPressed: busy || pages.length >= 32 ? null : () => add(),
          ),
          if (pages.isNotEmpty)
            TextButton(
              onPressed: busy
                  ? null
                  : () => setState(() {
                      size -= pages.removeLast().length;
                      error = null;
                    }),
              child: const UiText('Убрать последнюю страницу'),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const UiText('Отмена'),
      ),
      FilledButton(
        onPressed: busy || pages.isEmpty ? null : finish,
        child: const UiText('Создать DjVu'),
      ),
    ],
  );
}
