import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../capture/capture_platform.dart';
import '../l10n/app_strings.dart';

typedef PictureEdit = Future<void> Function(Map<String, dynamic> request);

/// Decode in the picker before handing the result to the document worker.
/// The PNG and its base64 wrapper must fit the 4 MiB native command limit.
Future<Uint8List?> _pick() => pickCapturePhoto(maxPixels: 680000);

class PicturePanel extends StatefulWidget {
  const PicturePanel({
    super.key,
    required this.apply,
    this.listImages,
    this.pick = _pick,
  });

  final PictureEdit? apply;
  final Future<Map<String, dynamic>> Function()? listImages;
  final Future<Uint8List?> Function() pick;

  @override
  State<PicturePanel> createState() => _PicturePanelState();
}

class _PicturePanelState extends State<PicturePanel> {
  int width = 50;
  bool picking = false;
  Future<Map<String, dynamic>>? images;
  String? error;

  Future<void> choose([int? replacement]) async {
    if (picking || widget.apply == null) return;
    setState(() {
      picking = true;
      error = null;
    });
    try {
      final image = await widget.pick();
      if (!mounted || image == null || widget.apply == null) return;
      if (image.length > 3000000 || image.isEmpty) {
        setState(() => error = 'Не удалось подготовить изображение');
        return;
      }
      await widget.apply!({
        'action': replacement == null ? 'insert_picture' : 'edit_picture',
        'widthPercent': width,
        'png': image,
        if (replacement != null) ...{
          'operation': 'replace',
          'image': replacement,
        },
      });
    } catch (e) {
      if (mounted) {
        setState(
          () => error = e is FormatException
              ? e.message
              : 'Не удалось подготовить изображение',
        );
      }
    } finally {
      if (mounted) setState(() => picking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = !picking && widget.apply != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const UiText('Ширина изображения'),
        Wrap(
          spacing: 6,
          children: [
            for (final n in [25, 50, 75, 100])
              ChoiceChip(
                label: Text('$n%'),
                selected: n == width,
                onSelected: enabled ? (_) => setState(() => width = n) : null,
              ),
          ],
        ),
        FilledButton.icon(
          key: const Key('choose-picture'),
          icon: const Icon(Icons.add_photo_alternate_outlined),
          onPressed: enabled ? () => choose() : null,
          label: const UiText('Вставить изображение'),
        ),
        if (error != null) UiText(error!),
        if (widget.listImages != null)
          if (images == null)
            TextButton(
              onPressed: enabled
                  ? () {
                      final loading = widget.listImages!();
                      setState(() {
                        images = loading;
                      });
                    }
                  : null,
              child: const UiText('Изображения на странице'),
            )
          else
            FutureBuilder<Map<String, dynamic>>(
              future: images,
              builder: (_, snapshot) {
                if (snapshot.hasError) {
                  return const UiText('Не удалось получить изображения');
                }
                if (!snapshot.hasData) {
                  return const LinearProgressIndicator();
                }
                final result = snapshot.requireData;
                final list = result['images'] as List;
                return Column(
                  children: [
                    if (list.isEmpty)
                      const UiText('Нет отдельных растровых изображений'),
                    for (final item in list)
                      ListTile(
                        title: Text(
                          '#${item['id'] + 1}  ·  ${item['width']} × ${item['height']}',
                        ),
                        trailing: PopupMenuButton<String>(
                          enabled: enabled,
                          onSelected: (operation) async {
                            final id = item['id'] as int;
                            if (operation == 'replace') {
                              await choose(id);
                              return;
                            }
                            if (operation == 'delete') {
                              final ok = await showDialog<bool>(
                                context: context,
                                builder: (ctx) => AlertDialog(
                                  title: const UiText('Удалить изображение?'),
                                  actions: [
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.pop(ctx, false),
                                      child: const UiText('Отмена'),
                                    ),
                                    FilledButton(
                                      onPressed: () => Navigator.pop(ctx, true),
                                      child: const UiText('Удалить'),
                                    ),
                                  ],
                                ),
                              );
                              if (!mounted || ok != true) return;
                            }
                            await widget.apply?.call({
                              'action': 'edit_picture',
                              'image': id,
                              'operation': operation,
                            });
                          },
                          itemBuilder: (_) => const [
                            PopupMenuItem(
                              value: 'turn',
                              child: UiText('Повернуть на 90°'),
                            ),
                            PopupMenuItem(
                              value: 'replace',
                              child: UiText('Заменить изображение'),
                            ),
                            PopupMenuItem(
                              value: 'delete',
                              child: UiText('Удалить'),
                            ),
                          ],
                        ),
                      ),
                    if (result['limited'] == true)
                      const UiText('Показаны первые 128 изображений'),
                  ],
                );
              },
            ),
      ],
    );
  }
}
