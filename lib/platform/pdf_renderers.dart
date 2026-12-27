import 'dart:io';

import '../native/pdf_page_renderer.dart';
import '../native/native_pdf_page_renderer.dart';
import 'bundled_pdf_image_ocr.dart';
import 'application_storage.dart';
import 'desktop_bundle.dart';

PdfPageRenderer createPdfPageRenderer({
  bool djvu = false,
  ApplicationStorage storage = const AndroidApplicationStorage(),
}) => NativePdfPageRenderer(
  djvu: djvu,
  recognizeImage: Platform.isAndroid || isDesktopBundle
      ? bundledPdfImageOcr(storage).recognize
      : null,
);
