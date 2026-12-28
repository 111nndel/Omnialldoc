import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter_file_dialog/flutter_file_dialog.dart';

import '../workspace/editor_kind.dart';
import 'document_origin.dart';

/// Saves an export through the file picker installed for the current platform.
typedef SaveDocumentData = Future<String?> Function({
  required Uint8List bytes,
  required String name,
  required String mimeType,
});

/// An opened file is an app-readable local copy. Null means cancellation;
/// failures throw and must leave the current document and dirty flag intact.
abstract interface class DocumentFiles {
  Future<String?> open(EditorKind kind);
  Future<String?> save({
    required EditorKind kind,
    required Uint8List bytes,
    required String name,
  });
}

/// The sole dependency on the existing Android/iOS file-dialog plugin.
final class MobileDocumentFiles implements DocumentFiles {
  const MobileDocumentFiles();

  @override
  Future<String?> open(EditorKind kind) => pick(kind);

  Future<String?> pick(EditorKind kind, {bool keepUri = false}) =>
      FlutterFileDialog.pickFile(
        params: OpenFileDialogParams(
          copyFileToCacheDir: !keepUri,
          fileExtensionsFilter: kind.extensions,
          mimeTypesFilter: [
            ...kind.openMimeTypes,
            // SAF assigns this to uncommon extensions. The extension filter still applies.
            if (kind != EditorKind.pdf) 'application/octet-stream',
          ],
          allowedUtiTypes: [kind.utiType],
        ),
      );

  @override
  Future<String?> save({
    required EditorKind kind,
    required Uint8List bytes,
    required String name,
  }) async {
    if (!Platform.isAndroid ||
        !name.toLowerCase().endsWith('.${kind.extension}')) {
      return saveData(bytes: bytes, name: name, mimeType: kind.mimeType);
    }
    final uri = await documentChannel.invokeMethod<String>('createUri', {
      'name': name,
      'mime': kind.mimeType,
    });
    if (uri == null) return null;
    final folder = await Directory.systemTemp.createTemp('export-');
    try {
      final file = await File('${folder.path}/copy')
          .writeAsBytes(bytes, flush: true);
      await writeDocument(uri, file, null);
      return uri;
    } finally {
      await folder.delete(recursive: true);
    }
  }

  static Future<String?> saveData({
    required Uint8List bytes,
    required String name,
    required String mimeType,
  }) => FlutterFileDialog.saveFile(
    params: SaveFileDialogParams(
      data: bytes,
      fileName: name,
      mimeTypesFilter: [mimeType],
    ),
  );
}

final class DesktopDocumentFiles implements DocumentFiles {
  const DesktopDocumentFiles();

  @override
  Future<String?> open(EditorKind kind) async {
    final file = await FileSelectorPlatform.instance.openFile(
      acceptedTypeGroups: [XTypeGroup(extensions: kind.extensions)],
    );
    return file?.path;
  }

  @override
  Future<String?> save({
    required EditorKind kind,
    required Uint8List bytes,
    required String name,
  }) => saveData(bytes: bytes, name: name, mimeType: kind.mimeType);

  static Future<String?> saveData({
    required Uint8List bytes,
    required String name,
    required String mimeType,
  }) async {
    final dot = name.lastIndexOf('.');
    final extension = dot < 0 ? null : name.substring(dot + 1);
    final location = await FileSelectorPlatform.instance.getSaveLocation(
      options: SaveDialogOptions(suggestedName: name),
      acceptedTypeGroups: [
        if (extension != null) XTypeGroup(extensions: [extension]),
      ],
    );
    if (location == null) return null;
    final destination = File(location.path);
    // Write beside the selected file, so a failed write or full drive
    // leaves an existing document intact.
    final staging = await destination.parent.createTemp('.omnialldoc-');
    try {
      final pending = File.fromUri(staging.uri.resolve('document'));
      await pending.writeAsBytes(bytes, flush: true);
      await pending.rename(destination.path);
    } finally {
      await staging.delete(recursive: true);
    }
    return destination.path;
  }
}
