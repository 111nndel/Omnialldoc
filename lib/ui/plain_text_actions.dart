import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../l10n/app_strings.dart';
import '../platform/document_files.dart';

/// File format and clipboard behavior are shared by photo review and PDF export.
class PlainTextActions extends StatefulWidget {
  const PlainTextActions({
    super.key,
    required this.text,
    required this.name,
    required this.saveData,
    this.enabled = true,
    this.copyLabel = 'Копировать текст',
  });

  final String Function() text;
  final String name, copyLabel;
  final SaveDocumentData saveData;
  final bool enabled;

  @override
  State<PlainTextActions> createState() => _PlainTextActionsState();
}

class _PlainTextActionsState extends State<PlainTextActions> {
  bool _working = false;
  String? _message;
  Timer? _clearMessage;

  @override
  void dispose() {
    _clearMessage?.cancel();
    super.dispose();
  }

  Future<void> _export(bool copy) async {
    if (_working) return;
    _clearMessage?.cancel();
    setState(() {
      _working = true;
      _message = null;
    });
    String? message;
    try {
      final text = widget.text();
      if (text.isEmpty) return;
      if (copy) {
        await Clipboard.setData(ClipboardData(text: text));
        message = 'Текст скопирован';
      } else if (await widget.saveData(
            bytes: utf8.encode(text),
            name: widget.name,
            mimeType: 'text/plain',
          ) !=
          null) {
        message = 'TXT сохранён';
      }
    } catch (_) {
      message = copy
          ? 'Не удалось скопировать текст. Его можно сохранить в TXT.'
          : 'Не удалось сохранить TXT.';
    } finally {
      if (mounted) {
        setState(() {
          _working = false;
          _message = message;
        });
        if (message != null) {
          _clearMessage = Timer(const Duration(seconds: 4), () {
            setState(() => _message = null);
          });
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final available = widget.enabled && !_working;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        FilledButton.icon(
          onPressed: available ? () => _export(true) : null,
          icon: const Icon(Icons.content_copy_outlined),
          label: UiText(widget.copyLabel),
        ),
        OutlinedButton.icon(
          onPressed: available ? () => _export(false) : null,
          icon: const Icon(Icons.save_outlined),
          label: const UiText('Сохранить TXT'),
        ),
        if (_message case final String message)
          Semantics(liveRegion: true, child: UiText(message)),
      ],
    );
  }
}
