import 'dart:convert';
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

/// Sharing always stages the current working format. No provider URI or
/// original document is ever granted to the receiving app.
abstract interface class ShareDocumentFiles {
  bool get supportsSharing;
  Future<void> share({
    required EditorKind kind,
    required Uint8List bytes,
    required String name,
  });
}

bool canShareDocument(DocumentFiles files) =>
    files is ShareDocumentFiles &&
    (files as ShareDocumentFiles).supportsSharing;

String sharedFilename(String name, EditorKind kind) {
  final leaf = name.split(RegExp(r'[/\\]')).last.trim();
  final ext = kind.suffixFor(leaf);
  final dot = ext == 'fb2.zip' ? leaf.length - ext.length - 1 : leaf.lastIndexOf('.');
  final stem = (dot < 0 ? leaf : leaf.substring(0, dot))
      .replaceAll(
        RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069:*?"<>|]'),
        '_',
      )
      .replaceAll(RegExp(r'^[. ]+|[. ]+$'), '');
  // Leave room for the extension even with long, multi-byte provider names.
  final result = StringBuffer();
  var remaining = 240;
  for (final rune in stem.runes) {
    final ch = String.fromCharCode(rune);
    remaining -= utf8.encode(ch).length;
    if (remaining < 0) break;
    result.write(ch);
  }
  return '${result.isEmpty ? 'Document' : result}.$ext';
}

/// The sole dependency on the existing Android/iOS file-dialog plugin.
final class MobileDocumentFiles implements DocumentFiles, ShareDocumentFiles {
  const MobileDocumentFiles();

  @override
  bool get supportsSharing => Platform.isAndroid;

  @override
  Future<void> share({
    required EditorKind kind,
    required Uint8List bytes,
    required String name,
  }) async {
    if (bytes.isEmpty || bytes.length > 64 * 1024 * 1024) {
      throw const FormatException('Invalid document size');
    }
    await _share(kind, name, (file) => file.writeAsBytes(bytes, flush: true));
  }

  Future<void> shareDjvuFile(File source, String name) =>
      _share(EditorKind.djvu, name, (file) => source.copy(file.path));

  Future<void> _share(
    EditorKind kind,
    String name,
    Future<File> Function(File) write,
  ) async {
    final root = await documentChannel.invokeMethod<String>('shareDirectory');
    if (root == null || root.isEmpty) throw const FileSystemException();
    final directory = await Directory(root).createTemp('copy-');
    try {
      final file = File('${directory.path}/${sharedFilename(name, kind)}');
      await write(file);
      await documentChannel.invokeMethod<void>('shareFile', {
        'path': file.path,
        'mime': kind == EditorKind.book ? kind.mimeForSave(name) : kind.mimeType,
      });
    } catch (_) {
      await directory.delete(recursive: true);
      rethrow;
    }
  }

  @override
  Future<String?> open(EditorKind kind) => pick(kind);

  Future<String?> pick(EditorKind kind, {bool keepUri = false}) =>
      FlutterFileDialog.pickFile(
        params: OpenFileDialogParams(
          copyFileToCacheDir: !keepUri,
          fileExtensionsFilter: [...kind.extensions, if (kind == EditorKind.book) 'zip'],
          mimeTypesFilter: [
            ...kind.openMimeTypes,
            if (kind == EditorKind.book) ...['application/zip','application/xml','text/xml'],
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
    if (!Platform.isAndroid) {
      return saveData(
        bytes: bytes,
        name: name,
        mimeType: kind.mimeForSave(name),
      );
    }
    final uri = await documentChannel.invokeMethod<String>('createUri', {
      'name': name,
      'mime': kind.mimeForSave(name),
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
  }) => saveData(bytes: bytes, name: name, mimeType: kind.mimeForSave(name));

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
