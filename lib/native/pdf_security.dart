import 'dart:convert';
import 'dart:io';

import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';

const pdfPlatform = MethodChannel('omni/pdf');

Future<Uint8List?> pickSigningIdentity() async {
  if (Platform.isAndroid) {
    try {
      return await pdfPlatform.invokeMethod<Uint8List>('identity');
    } on PlatformException {
      throw const FormatException('Invalid signing identity');
    }
  }
  final file = await FileSelectorPlatform.instance.openFile(
    acceptedTypeGroups: const [
      XTypeGroup(label: 'PKCS #12', extensions: ['p12', 'pfx']),
    ],
  );
  if (file == null) return null;
  final length = await file.length();
  if (length <= 0 || length > 1024 * 1024) {
    throw const FormatException('Invalid signing identity');
  }
  final bytes = await file.readAsBytes();
  if (length != bytes.length) {
    bytes.fillRange(0, bytes.length, 0);
    throw const FormatException('Invalid signing identity');
  }
  return bytes;
}

String pdfDate(DateTime now) {
  final iso = now.toUtc().toIso8601String().substring(0, 19);
  return 'D:${iso.replaceAll(RegExp('[^0-9]'), '')}Z';
}

enum PdfSecret { open, encrypt, sign }

class PdfPasswordDialog extends StatefulWidget {
  const PdfPasswordDialog({super.key, required this.mode, this.wrong = false});
  final PdfSecret mode;
  final bool wrong;
  @override
  State<PdfPasswordDialog> createState() => _PdfPasswordDialogState();
}

class _PdfPasswordDialogState extends State<PdfPasswordDialog> {
  final password = TextEditingController(), repeat = TextEditingController();

  @override
  void dispose() {
    password.dispose();
    repeat.dispose();
    super.dispose();
  }

  Widget field(TextEditingController controller, String label) => TextField(
    controller: controller,
    obscureText: true,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: false,
    autocorrect: false,
    autofocus: controller == password,
    maxLength: widget.mode == PdfSecret.sign ? 256 : 127,
    onChanged: (_) => setState(() {}),
    decoration: InputDecoration(labelText: tr(context, label), counterText: ''),
  );

  @override
  Widget build(BuildContext context) {
    final value = password.text;
    final encrypt = widget.mode == PdfSecret.encrypt;
    final signing = widget.mode == PdfSecret.sign;
    final tooLong = encrypt && utf8.encode(value).length > 127;
    final valid =
        signing ||
        (value.isNotEmpty &&
            (!encrypt ||
                (value.trim().isNotEmpty && !tooLong && value == repeat.text)));
    return AlertDialog(
      scrollable: true,
      title: UiText(
        signing
            ? 'Цифровая подпись'
            : encrypt
            ? 'Пароль и шифрование'
            : 'Пароль PDF',
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (encrypt)
            const UiText(
              'Для открытия копии потребуется пароль. Шифрование AES-256.',
            ),
          if (signing)
            const UiText(
              'Невидимая подпись. Проверяется целостность копии. Доверие и отзыв сертификата не проверяются.',
            ),
          if (widget.wrong) const UiText('Неверный пароль PDF'),
          field(password, signing ? 'Пароль сертификата' : 'Пароль'),
          if (encrypt) field(repeat, 'Повторите пароль'),
          if (tooLong) const UiText('Сократите пароль до 127 байт UTF-8.'),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const UiText('Отмена'),
        ),
        FilledButton(
          key: const Key('pdf-password-ok'),
          onPressed: valid ? () => Navigator.pop(context, value) : null,
          child: UiText(
            signing
                ? 'Подписать копию'
                : encrypt
                ? 'Зашифровать копию'
                : 'Открыть',
          ),
        ),
      ],
    );
  }
}
