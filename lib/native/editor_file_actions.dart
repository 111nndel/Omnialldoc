import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../platform/document_files.dart';
import '../ui/transient_notice.dart';
import '../workspace/draft_store.dart';
import '../workspace/editor_kind.dart';
import '../workspace/editor_launch.dart';

void editorNotice(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(
    transientNotice(message, duration: const Duration(seconds: 3)),
  );
}

enum EditorExport { pdf, format, share }

Future<void> shareEditorCopy({
  required DocumentFiles files,
  required EditorKind kind,
  required Uint8List bytes,
  required String name,
  required ValueChanged<String> notify,
}) async {
  if (!canShareDocument(files)) return;
  try {
    await (files as ShareDocumentFiles).share(kind: kind, bytes: bytes, name: name);
  } catch (_) {
    notify('Не удалось передать копию. Проверьте свободное место и повторите попытку.');
  }
}

Future<String?> _write(
  DocumentFiles files,
  EditorKind kind,
  Uint8List bytes,
  String name,
  ValueChanged<String> notify,
) async {
  try {
    final path = await files.save(kind: kind, bytes: bytes, name: name);
    return path == null || path.isEmpty ? null : path;
  } catch (_) {
    notify(
      'Не удалось записать файл. Проверьте свободное место и доступ к папке.',
    );
    return null;
  }
}

/// Exporting never changes the active draft, recent files or autosave target.
Future<void> saveEditorCopy({
  required DocumentFiles files,
  required EditorKind kind,
  required Uint8List bytes,
  required String name,
  required ValueChanged<String> notify,
  required String success,
}) async {
  if (await _write(files, kind, bytes, name, notify) != null) notify(success);
}

Future<void> saveEditorAs({
  required DocumentFiles files,
  required EditorKind kind,
  required Uint8List bytes,
  required String name,
  required ValueChanged<String> notify,
  required DraftSession? draft,
  required RememberFile? remember,
  required ValueChanged<String> onSaved,
}) async {
  final path = await _write(files, kind, bytes, name, notify);
  if (path == null) return;
  final String selected;
  try {
    selected = await draft?.savedAs(path, bytes, name) ?? name;
  } catch (_) {
    notify(
      'Копия записана. Не удалось переключить автосохранение на новый файл.',
    );
    return;
  }
  onSaved(selected);
  try {
    await remember?.call(bytes, selected);
  } catch (_) {
    notify('Файл сохранён, но не добавлен в недавние.');
    return;
  }
  notify('Файл сохранён');
}

Future<void> rememberEditorFile(
  RememberFile? remember,
  Uint8List? bytes,
  String name,
  ValueChanged<String> notify,
) async {
  if (bytes == null || remember == null) return;
  try {
    await remember(bytes, name);
  } catch (_) {
    notify(
      'Рабочая копия не добавлена в историю. Выберите «Сохранить как…» в меню файла.',
    );
  }
}
