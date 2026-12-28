import 'package:material_ui/material_ui.dart';
import 'package:flutter_file_dialog/flutter_file_dialog.dart';

import '../l10n/app_strings.dart';
import '../platform/application_storage.dart';
import '../platform/offline_models.dart';

class OfflineModelPanel extends StatefulWidget {
  const OfflineModelPanel({super.key, required this.storage});
  final AndroidApplicationStorage storage;

  @override
  State<OfflineModelPanel> createState() => _OfflineModelPanelState();
}

class _OfflineModelPanelState extends State<OfflineModelPanel> {
  late var _models = _readModels();
  bool _working = false;
  String? _notice;

  Future<List<({String id, String label, String name, bool imported})>>
  _readModels() async {
    final catalog = await loadOfflineModels();
    final workspace = await widget.storage.workspaceDirectory();
    final result = <({String id, String label, String name, bool imported})>[];
    for (final kind in OfflineModelKind.values) {
      final bundled = catalog.requirePack(kind);
      final selected = await installedOfflineModel(workspace, kind.id, bundled);
      result.add((
        id: kind.id,
        label: switch (kind) {
          OfflineModelKind.paddle => 'Текст на фото и сканах',
          OfflineModelKind.russianDocs => 'Поля паспорта',
          OfflineModelKind.dictation => 'Диктовка',
        },
        name: selected?.pack.name ?? bundled.name,
        imported: selected != null,
      ));
    }
    return result;
  }

  Future<void> _change(String? restore) async {
    if (_working) return;
    setState(() {
      _working = true;
      _notice = null;
    });
    try {
      if (restore != null) {
        await widget.storage.restoreBundledModel(restore);
        _notice = 'Выбрана встроенная модель.';
      } else {
        final path = await FlutterFileDialog.pickFile(
          params: const OpenFileDialogParams(
            fileExtensionsFilter: ['zip'],
            mimeTypesFilter: ['application/zip', 'application/octet-stream'],
          ),
        );
        if (path == null) return;
        await widget.storage.installModelPack(path);
        _notice = 'Пакет модели установлен.';
      }
      if (mounted) _models = _readModels();
    } catch (_) {
      _notice = restore == null
          ? 'Не удалось установить пакет. Проверьте подпись, совместимость и свободное место.'
          : 'Не удалось выбрать встроенную модель.';
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      FutureBuilder(
        future: _models,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return const ListTile(
              title: UiText('Не удалось прочитать список моделей.'),
            );
          }
          return Column(
            children: [
              for (final model in snapshot.data ?? [])
                ListTile(
                  title: UiText(model.label),
                  subtitle: Text(model.name),
                  trailing: model.imported
                      ? IconButton(
                          onPressed: _working ? null : () => _change(model.id),
                          tooltip: tr(context, 'Вернуть встроенную модель'),
                          icon: const Icon(Icons.restore),
                        )
                      : null,
                ),
            ],
          );
        },
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: OutlinedButton.icon(
          onPressed: _working ? null : () => _change(null),
          icon: const Icon(Icons.file_open_outlined),
          label: const UiText('Установить пакет из файла'),
        ),
      ),
      if (_working) const LinearProgressIndicator(),
      if (_notice case final String notice)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: UiText(notice),
        ),
    ],
  );
}
