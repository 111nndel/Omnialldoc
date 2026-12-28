import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../l10n/app_strings.dart';
import 'capture_platform.dart';

/// Android camera preview for the scanner sheet. A gallery import is always available.
class DocumentCamera extends StatefulWidget {
  const DocumentCamera({
    super.key,
    required this.onPhoto,
    required this.onTakingChanged,
    required this.enabled,
  });

  final Future<void> Function(Uint8List photo) onPhoto;
  final ValueChanged<bool> onTakingChanged;
  final bool enabled;

  @override
  State<DocumentCamera> createState() => _DocumentCameraState();
}

class _DocumentCameraState extends State<DocumentCamera> {
  static const _camera = MethodChannel('omni/document-camera');
  MethodChannel? _view;
  String? _error;
  bool _permitted = false, _ready = false, _taking = false;

  @override
  void initState() {
    super.initState();
    unawaited(_requestPermission());
  }

  Future<void> _requestPermission() async {
    if (!Platform.isAndroid) {
      _failed('Камера недоступна. Можно выбрать фото.');
      return;
    }
    setState(() => _error = null);
    try {
      final permitted = await _camera.invokeMethod<bool>('permission') ?? false;
      if (!mounted) return;
      if (permitted) {
        setState(() => _permitted = true);
      } else {
        _failed('Разрешите доступ к камере или выберите фото.');
      }
    } catch (_) {
      _failed('Камера недоступна. Можно выбрать фото.');
    }
  }

  Future<void> _prepare(int id) async {
    final view = _view = MethodChannel('omni/document-camera/$id');
    try {
      await view
          .invokeMethod<void>('prepare')
          .timeout(const Duration(seconds: 15));
      if (mounted) setState(() => _ready = true);
    } catch (_) {
      _failed('Камера недоступна. Можно выбрать фото.');
    }
  }

  void _failed(String error) {
    if (mounted) {
      setState(() {
        _error = error;
        _ready = false;
        _permitted = false;
      });
    }
  }

  Future<void> _takePhoto() async {
    setState(() => _taking = true);
    widget.onTakingChanged(true);
    try {
      final path = await _view!.invokeMethod<String>('takePhoto');
      if (path == null) throw StateError('No camera image');
      final photo = await readCameraPhoto(path);
      if (mounted) {
        widget.onTakingChanged(false);
        await widget.onPhoto(photo);
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Не удалось снять документ. Повторите попытку.',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _taking = false);
        widget.onTakingChanged(false);
      }
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Expanded(
        child: Stack(
          alignment: Alignment.center,
          children: [
            if (_permitted)
              const SizedBox.expand(child: ColoredBox(color: Colors.black)),
            if (_permitted)
              Positioned.fill(
                child: AndroidView(
                  viewType: 'omni/document-camera',
                  onPlatformViewCreated: _prepare,
                ),
              ),
            if (!_ready)
              _error != null
                  ? Padding(
                      padding: const EdgeInsets.all(20),
                      child: UiText(_error!, textAlign: TextAlign.center),
                    )
                  : const CircularProgressIndicator(),
          ],
        ),
      ),
      if (_ready && _error != null) UiText(_error!),
      const SizedBox(height: 12),
      if (_ready || _error == null)
        FilledButton.icon(
          onPressed: _ready && !_taking && widget.enabled ? _takePhoto : null,
          icon: const Icon(Icons.document_scanner_outlined),
          label: const UiText('Снять документ'),
        )
      else if (Platform.isAndroid)
        TextButton(
          onPressed: _requestPermission,
          child: const UiText('Открыть камеру'),
        ),
    ],
  );
}
