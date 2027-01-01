import 'dart:io';
import 'dart:typed_data';

/// Closed, app-private copy. The native reader can keep it mapped until close.
class DjvuSnapshot {
  DjvuSnapshot(this._file, this.length);
  static const byteLimit = 64 * 1024 * 1024;
  static const fileLimit = 256 * 1024 * 1024;
  File _file;
  File get file => _file;
  final int length;

  // Move the closed staging file on the same private volume. A mapped inode
  // remains valid after rename, including when a previous copy is replaced.
  Future<void> moveTo(File target) async {
    if (length <= byteLimit ||
        length > fileLimit ||
        await _file.length() != length) {
      throw const FormatException('Invalid DjVu snapshot');
    }
    _file = await _file.rename(target.path);
  }
}

/// A local request to open a document or create an empty file.
class EditorLaunch {
  const EditorLaunch({
    this.bytes,
    this.djvuFile,
    this.name,
    this.create = false,
    this.recovery,
  }) : read = null;

  const EditorLaunch.file({
    required this.name,
    required Future<Uint8List> Function() this.read,
  }) : bytes = null,
       djvuFile = null,
       create = false,
       recovery = null;

  final Future<Uint8List> Function()? read;
  final Uint8List? bytes;
  final DjvuSnapshot? djvuFile;
  final String? name;
  final bool create;
  final Map<String, dynamic>? recovery;

  bool get hasDocument => bytes != null || read != null || djvuFile != null;

  Future<Uint8List> readDocument() async => read?.call() ?? bytes!;
}

typedef RememberFile = Future<void> Function(Uint8List bytes, String filename);
