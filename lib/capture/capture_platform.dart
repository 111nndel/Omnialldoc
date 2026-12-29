import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../platform/desktop_bundle.dart';

const _captureChannel = MethodChannel('omni/capture');

Future<Uint8List?> pickCapturePhoto({int maxPixels = 4000000}) async {
  final selected = isDesktopBundle
      ? await FileSelectorPlatform.instance.openFile(
          acceptedTypeGroups: const [
            XTypeGroup(extensions: ['jpg', 'jpeg', 'png', 'webp', 'bmp']),
          ],
        )
      : await ImagePicker().pickImage(
          source: ImageSource.gallery,
          maxWidth: 2800,
          maxHeight: 2800,
          imageQuality: 94,
        );
  return selected == null ? null : readCapturePhoto(selected, maxPixels: maxPixels);
}

Future<Uint8List?> recoverCapturePhoto() async {
  if (!Platform.isAndroid) return null;
  final data = await ImagePicker().retrieveLostData();
  final files = data.files;
  return files == null || files.isEmpty ? null : readCapturePhoto(files.first);
}

Future<Uint8List> readCameraPhoto(String path) => readCapturePhoto(XFile(path));

Future<Uint8List> readCapturePhoto(XFile file, {int maxPixels = 4000000}) async {
  try {
    if (await file.length() > 24 * 1024 * 1024) {
      throw const FormatException('Выберите фото размером до 24 МБ.');
    }
    final raw = await file.readAsBytes();
    if (raw.isEmpty || raw.length > 24 * 1024 * 1024) {
      throw const FormatException('Не удалось прочитать фото.');
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(raw);
    try {
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      try {
        final width = descriptor.width, height = descriptor.height;
        if (width < 1 || height < 1 || width * height > 50 * 1024 * 1024) {
          throw const FormatException('Разрешение фото слишком большое.');
        }
        final scale = math.min(
          1.0,
          math.min(
            2800 / math.max(width, height),
            math.sqrt(maxPixels / (width * height)),
          ),
        );
        final codec = await descriptor.instantiateCodec(
          targetWidth: math.max(1, (width * scale).floor()),
          targetHeight: math.max(1, (height * scale).floor()),
        );
        try {
          final frame = await codec.getNextFrame();
          try {
            final png = await frame.image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            if (png == null) {
              throw const FormatException('Не удалось прочитать фото.');
            }
            return png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
          } finally {
            frame.image.dispose();
          }
        } finally {
          codec.dispose();
        }
      } finally {
        descriptor.dispose();
      }
    } finally {
      buffer.dispose();
    }
  } finally {
    if (Platform.isAndroid) {
      try {
        await _captureChannel.invokeMethod<void>('releasePhoto', {
          'path': file.path,
        });
      } on PlatformException {
        // The picker cache is reclaimed by Android as needed.
      } on MissingPluginException {
        // No application-owned picker cache in this runner.
      }
    }
  }
}
