import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../l10n/app_strings.dart';
import '../native/djvu_photos.dart';
import '../native/document_backend.dart' show NativeDocumentKind;
import '../platform/application_storage.dart';
import '../platform/bundled_pdf_image_ocr.dart';
import '../platform/desktop_bundle.dart';
import '../platform/document_files.dart';
import '../ui/plain_text_actions.dart';
import '../workspace/editor_kind.dart';
import 'capture_data.dart';
import 'capture_platform.dart';
import 'document_camera.dart';
import 'passport_mrz.dart';
import 'structured_ocr.dart';

class CaptureScreen extends StatefulWidget {
  const CaptureScreen({
    super.key,
    required this.storage,
    required this.openFile,
    this.recoveredPhoto,
    this.recognizePhoto,
    this.saveData = MobileDocumentFiles.saveData,
  });

  final ApplicationStorage storage;
  final Future<void> Function(EditorKind kind, Uint8List bytes, String name)
  openFile;
  final Uint8List? recoveredPhoto;
  final Future<String> Function(Uint8List)? recognizePhoto;
  final SaveDocumentData saveData;

  @override
  State<CaptureScreen> createState() => _CaptureScreenState();
}

class _CaptureScreenState extends State<CaptureScreen> {
  final _text = TextEditingController();
  List<CaptureField> _fields = [];
  Uint8List? _photo;
  String? _status, _error;
  bool _showFields = false, _fieldsComplete = false;
  bool _readingFields = false, _takingPhoto = false;
  late bool _showCamera = !isDesktopBundle && widget.recoveredPhoto == null;
  bool get _busy => _status != null;
  bool get _hasResult => _showFields
      ? _fields.any((field) => field.value.trim().isNotEmpty)
      : _text.text.trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    if (widget.recoveredPhoto case final Uint8List photo) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scan(photo);
      });
    }
  }

  @override
  void dispose() {
    if (_readingFields) closeStructuredOcr().ignore();
    _text.dispose();
    super.dispose();
  }

  Future<void> _run(String status, Future<void> Function() task) async {
    if (_busy) return;
    setState(() {
      _status = status;
      _error = null;
    });
    try {
      await task();
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = switch (error) {
            FormatException(:final message) => message,
            _ => 'Не удалось выполнить действие. Повторите попытку.',
          },
        );
      }
    } finally {
      if (mounted) {
        setState(() => _status = null);
      }
    }
  }

  Future<void> _pick() => _run('Открываем фотографии…', () async {
    final photo = await pickCapturePhoto();
    if (mounted && photo != null) {
      setState(() => _status = 'Распознаём фото…');
      await _recognizePhoto(photo);
    }
  });

  Future<void> _scan(Uint8List photo) =>
      _run('Распознаём фото…', () => _recognizePhoto(photo));

  Future<void> _recognizePhoto(Uint8List photo) async {
    setState(() => _showCamera = false);
    final ocr = bundledPdfImageOcr(widget.storage);
    final read = widget.recognizePhoto ?? ocr.recognizePhoto;
    final text = (await read(photo)).trim();
    if (!mounted) return;
    final passport = looksLikePassport(text);
    var fields = passport ? parsePassportMrz(text) : <CaptureField>[];
    if (passport && fields.isEmpty) {
      try {
        fields = await recognizePassportPhoto(photo, ocr.recognizeMrz);
      } catch (_) {
        // The first OCR pass is still available if MRZ recognition fails.
      }
    }
    if (!mounted) return;
    setState(() {
      _photo = photo;
      _fields = fields;
      // The visual field model has templates for Russian passports only.
      _fieldsComplete = fields.any(
        (field) => field.label == 'Государство выдачи' && field.value != 'RUS',
      );
      _showFields = fields.isNotEmpty;
      _text.text = text;
    });
    if (text.isEmpty && fields.isEmpty) {
      throw const FormatException(
        'Текст не распознан. Попробуйте фото с лучшим освещением.',
      );
    }
    if (passport && !_fieldsComplete) {
      setState(() => _status = 'Распознаём поля…');
      await _readDocumentFields(photo);
    }
  }

  Future<void> _recognizeDocumentFields() async {
    final photo = _photo;
    if (photo == null) return;
    if (_fields.isNotEmpty && !_showFields) {
      setState(() {
        _showFields = true;
        _error = null;
      });
      return;
    }
    await _run('Распознаём поля…', () => _readDocumentFields(photo));
  }

  Future<void> _readDocumentFields(Uint8List photo) async {
    _readingFields = true;
    try {
      final structured = await readStructuredDocument(photo);
      if (!mounted) return;
      if (structured == null || structured.fields.isEmpty) {
        if (_fields.isNotEmpty) {
          setState(() => _fieldsComplete = true);
          return;
        }
        throw const FormatException(
          'Поля не найдены. Можно использовать распознанный текст.',
        );
      }
      if (_fields.isNotEmpty) {
        final internal = _fields.any((field) => field.label == 'Серия');
        final matchingPassport = internal
            ? structured.type.startsWith('INTPASSPORT_')
            : structured.type.startsWith('EXTPASSPORT_') ||
                  structured.type.startsWith('EXTPASSPORTBIO_');
        if (!matchingPassport) {
          throw const FormatException(
            'Тип паспорта не подтверждён. Проверьте распознанные поля.',
          );
        }
      }
      setState(() {
        _fields = completePassportFields(_fields, structured.fields);
        _fieldsComplete = true;
        _showFields = true;
      });
    } on PlatformException {
      if (_fields.isNotEmpty) {
        throw const FormatException(
          'Не удалось дополнить поля. Распознанные данные сохранены на экране.',
        );
      }
      throw const FormatException(
        'Не удалось распознать поля. Можно использовать распознанный текст.',
      );
    } finally {
      _readingFields = false;
    }
  }

  CaptureData get _data => _showFields
      ? CaptureData(
          fields: [
            for (final field in _fields)
              if (field.value.trim().isNotEmpty)
                CaptureField(tr(context, field.label), field.value),
          ],
        )
      : CaptureData(text: _text.text);

  Future<void> _openOffice(EditorKind kind) {
    final name = '${tr(context, 'Результат распознавания')}.${kind.extension}';
    final field = tr(context, 'Поле');
    final value = tr(context, 'Значение');
    return _run('Создаём файл…', () async {
      final bytes = await _data.createOfficeFile(
        kind == EditorKind.word
            ? NativeDocumentKind.word
            : NativeDocumentKind.grid,
        fieldColumn: field,
        valueColumn: value,
      );
      if (mounted) await widget.openFile(kind, bytes, name);
    });
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        children: [
          ListTile(
            title: UiText(
              'Сканирование',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            trailing: IconButton(
              tooltip: tr(context, 'Закрыть'),
              onPressed: () => Navigator.maybePop(context),
              icon: const Icon(Icons.close),
            ),
          ),
          Expanded(child: _showCamera ? _cameraPanel() : _review()),
        ],
      ),
    ),
  );

  Widget _cameraPanel() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
    child: Column(
      children: [
        Expanded(
          child: DocumentCamera(
            onPhoto: _scan,
            enabled: !_busy,
            onTakingChanged: (taking) => setState(() => _takingPhoto = taking),
          ),
        ),
        if (_status case final String status) UiText(status),
        if (_error case final String error) _errorMessage(error),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          children: [
            TextButton.icon(
              onPressed: _busy || _takingPhoto ? null : _pick,
              icon: const Icon(Icons.photo_library_outlined),
              label: const UiText('Выбрать фото'),
            ),
            if (_photo != null)
              TextButton(
                onPressed: _busy || _takingPhoto
                    ? null
                    : () => setState(() => _showCamera = false),
                child: const UiText('К результату'),
              ),
          ],
        ),
      ],
    ),
  );

  Widget _errorMessage(String error) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: UiText(
      error,
      style: TextStyle(color: Theme.of(context).colorScheme.error),
    ),
  );

  Widget _review() => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      if (_photo case final Uint8List photo)
        Image.memory(photo, height: 180, fit: BoxFit.contain, cacheHeight: 480),
      if (!_busy) ...[
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (!isDesktopBundle)
              TextButton.icon(
                onPressed: () => setState(() {
                  _showCamera = true;
                  _error = null;
                }),
                icon: const Icon(Icons.photo_camera_outlined),
                label: const UiText('Открыть камеру'),
              ),
            TextButton.icon(
              onPressed: _pick,
              icon: const Icon(Icons.photo_library_outlined),
              label: const UiText('Выбрать фото'),
            ),
            TextButton.icon(
              onPressed: () async {
                final bytes = await createDjvuPhotos(context, first: _photo);
                if (mounted && bytes != null) {
                  await widget.openFile(EditorKind.djvu, bytes, 'Scan.djvu');
                }
              },
              icon: const Icon(Icons.collections_bookmark_outlined),
              label: const UiText('Создать DjVu из фото'),
            ),
          ],
        ),
      ],
      if (_photo != null) ...[
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: UiText('Текст')),
              ButtonSegment(value: true, label: UiText('Поля документа')),
            ],
            selected: {_showFields},
            onSelectionChanged: _busy
                ? null
                : (selection) {
                    if (selection.single) {
                      _recognizeDocumentFields();
                    } else {
                      setState(() {
                        _showFields = false;
                        _error = null;
                      });
                    }
                  },
          ),
        ),
      ],
      if (_status case final String status) ...[
        const SizedBox(height: 12),
        const LinearProgressIndicator(),
        UiText(status),
      ],
      if (_error case final String error) _errorMessage(error),
      if (_showFields && !_fieldsComplete && !_busy)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: _recognizeDocumentFields,
            child: const UiText('Дополнить поля'),
          ),
        ),
      const SizedBox(height: 16),
      if (_showFields)
        for (final (index, field) in _fields.indexed)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: TextFormField(
              key: ValueKey((index, field.label, _fields)),
              initialValue: field.value,
              readOnly: _busy,
              minLines: 1,
              maxLines: 3,
              maxLength: 4096,
              decoration: InputDecoration(
                labelText: tr(context, field.label),
                counterText: '',
                helperMaxLines: 2,
                helperText: field.needsReview
                    ? tr(context, 'Проверьте распознанное поле')
                    : null,
                border: const OutlineInputBorder(),
              ),
              onChanged: (text) => setState(() {
                _fields[index] = CaptureField(
                  field.label,
                  text,
                  id: field.id,
                  needsReview: field.needsReview,
                );
              }),
            ),
          ),
      if (!_showFields && _photo != null)
        TextField(
          key: const Key('capture-reviewed-text'),
          controller: _text,
          readOnly: _busy,
          minLines: 4,
          maxLines: 12,
          maxLength: 32000,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            labelText: tr(context, 'Распознанный текст'),
            counterText: '',
            border: const OutlineInputBorder(),
          ),
        ),
      const SizedBox(height: 16),
      if (_hasResult) ...[
        PlainTextActions(
          text: () => _data.documentText,
          name: "${tr(context, 'Результат распознавания')}.txt",
          saveData: widget.saveData,
          enabled: !_busy,
        ),
        const SizedBox(height: 12),
      ],
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          OutlinedButton.icon(
            onPressed: _busy || !_hasResult
                ? null
                : () => _openOffice(EditorKind.excel),
            icon: const Icon(Icons.table_chart_outlined),
            label: const UiText('В таблицу'),
          ),
          OutlinedButton(
            onPressed: _busy || !_hasResult
                ? null
                : () => _openOffice(EditorKind.word),
            child: const UiText('В документ'),
          ),
        ],
      ),
    ],
  );
}
