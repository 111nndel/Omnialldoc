import 'dart:isolate';
import 'dart:typed_data';

import '../workspace/editor_kind.dart';
import 'native_core_library.dart';

const _maxBytes = 64 * 1024 * 1024;
const importNotice =
    'Открыта редактируемая копия. Оформление может измениться, макросы не переносятся.';

typedef OfficeCopy = ({Uint8List bytes, String name, bool converted});

Future<OfficeCopy> prepareOfficeCopy(
  EditorKind kind,
  Uint8List bytes,
  String name, {
  String? libraryPath,
}) async {
  if (bytes.isEmpty || bytes.length > _maxBytes) {
    throw const FormatException('Invalid document size');
  }
  final dot = name.lastIndexOf('.');
  var source = dot < 0 ? kind.extension : name.substring(dot + 1).toLowerCase();
  final target = kind.extension;
  if (kind == EditorKind.djvu || kind == EditorKind.pdf) {
    throw ArgumentError.value(kind, 'kind');
  }
  // Some providers drop the original suffix when making the SAF cache copy.
  if (source == target &&
      bytes.length >= 8 &&
      ByteData.sublistView(bytes).getUint32(0) == 0xd0cf11e0 &&
      ByteData.sublistView(bytes).getUint32(4) == 0xa1b11ae1) {
    source = target.substring(0, 3);
  }
  if (source == target) return (bytes: bytes, name: name, converted: false);
  if (!kind.extensions.contains(source)) {
    throw const FormatException('Unsupported import');
  }
  final transfer = TransferableTypedData.fromList([bytes]);
  final output = await Isolate.run(() {
    final convert = NativeDocumentCall(
      openNativeCore(libraryPath: libraryPath),
      'ac_office_import',
    );
    return convert(transfer.materialize().asUint8List(), {
      'target': target,
      'source': source,
    }, maxBytes: _maxBytes);
  });
  final stem = dot > 0 ? name.substring(0, dot) : kind.label;
  return (bytes: output, name: '$stem.$target', converted: true);
}
