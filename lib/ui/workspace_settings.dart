import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../capture/structured_ocr.dart';
import '../l10n/app_strings.dart';
import '../l10n/language_settings.dart';
import '../native/native_build_info.dart';
import '../platform/application_storage.dart';
import '../platform/offline_models.dart';
import '../updates/app_updates.dart';
import '../updates/update_source.dart';
import 'document_color_settings.dart';
import 'office_theme.dart';
import 'offline_model_panel.dart';
import 'theme_settings.dart';
import 'transient_notice.dart';
import 'update_panel.dart';

void registerNativeLicenses() {
  LicenseRegistry.addLicense(() async* {
    final models = await loadOfflineModels();
    for (final attribution in models.attributions) {
      for (final notice in attribution.notices) {
        yield LicenseEntryWithLineBreaks([
          attribution.name,
        ], await rootBundle.loadString(notice));
      }
    }
    for (final text in await structuredOcrLicenses()) {
      yield LicenseEntryWithLineBreaks(['Structured document OCR'], text);
    }
    if (Platform.isAndroid) {
      final storage = const AndroidApplicationStorage();
      final workspace = await storage.workspaceDirectory();
      for (final kind in OfflineModelKind.values) {
        final bundled = models.requirePack(kind);
        final installed = await installedOfflineModel(
          workspace,
          kind.id,
          bundled,
        );
        if (installed == null) continue;
        for (final notice in installed.pack.notices) {
          yield LicenseEntryWithLineBreaks([
            installed.pack.name,
          ], await notice.inDirectory(installed.licenses).readAsString());
        }
      }
    }
    final entries = jsonDecode(
      await rootBundle.loadString('assets/legal/rust-licenses.json'),
    ) as List;
    for (final entry in entries) {
      yield LicenseEntryWithLineBreaks(
        ['${entry['name']} ${entry['version']}'],
        (entry['texts'] as List).map((t) => t['text'].toString()).join('\n\n'),
      );
    }
  });
}

class WorkspaceSettings extends StatefulWidget {
  const WorkspaceSettings({
    super.key,
    this.appearance,
    this.updates,
    this.storage,
  });
  final ThemeSettings? appearance;
  final AppUpdates? updates;
  final ApplicationStorage? storage;

  @override
  State<WorkspaceSettings> createState() => _WorkspaceSettingsState();
}

class _WorkspaceSettingsState extends State<WorkspaceSettings> {
  late final info = readNativeBuildInfo();
  late final updates = widget.updates ?? AppUpdates();

  @override
  void initState() {
    super.initState();
    if (widget.updates == null) unawaited(updates.load());
  }

  @override
  void dispose() {
    if (widget.updates == null) updates.dispose();
    super.dispose();
  }

  Future<void> saveTheme(ThemeSettings appearance, ThemeMode mode) async {
    final saved = await appearance.select(mode);
    if (!saved && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: UiText('Не удалось сохранить тему. Повторите выбор.'),
        ),
      );
    }
  }

  Future<void> copyBuildInfo(String details) async {
    var message = 'Сведения о сборке скопированы';
    try {
      await Clipboard.setData(ClipboardData(text: details));
    } on PlatformException {
      message = 'Не удалось скопировать сведения о сборке';
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(transientNotice(message));
    }
  }

  @override
  Widget build(BuildContext context) {
    final appearance = widget.appearance;
    final language = LanguageScope.maybeOf(context);
    final colors = DocumentColorScope.maybeOf(context);
    final theme = Theme.of(context);
    final iconSize = OfficeTheme.toolbarIconSize(context);
    return ListView(
      key: const PageStorageKey('settings-scroll'),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        if (appearance != null || language != null || colors != null) ...[
          _SettingsSection(
            title: 'Внешний вид и язык',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (appearance != null)
                  ListenableBuilder(
                    listenable: appearance,
                    builder: (_, _) => _choice(
                      DropdownButtonFormField<ThemeMode>(
                        key: ValueKey(('app-theme', appearance.mode)),
                        initialValue: appearance.mode,
                        isExpanded: true,
                        decoration: InputDecoration(
                          labelText: tr(context, 'Тема приложения'),
                        ),
                        items: [
                          for (final mode in ThemeMode.values)
                            DropdownMenuItem(
                              value: mode,
                              child: UiText(switch (mode) {
                                ThemeMode.system => 'Как в системе',
                                ThemeMode.light => 'Светлая',
                                ThemeMode.dark => 'Тёмная',
                              }),
                            ),
                        ],
                        onChanged: (mode) {
                          if (mode != null) {
                            unawaited(saveTheme(appearance, mode));
                          }
                        },
                      ),
                    ),
                  ),
                if (language != null)
                  _choice(
                    DropdownButtonFormField<String>(
                      key: const Key('app-language'),
                      initialValue: language.language,
                      isExpanded: true,
                      decoration: InputDecoration(
                        labelText: tr(context, 'Язык / Language'),
                      ),
                      items: const [
                        DropdownMenuItem(
                          value: 'system',
                          child: UiText('Системный язык'),
                        ),
                        DropdownMenuItem(value: 'ru', child: Text('Русский')),
                        DropdownMenuItem(value: 'en', child: Text('English')),
                      ],
                      onChanged: (value) async {
                        if (value == null) return;
                        final saved = await language.select(value);
                        if (!saved && context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: UiText(
                                'Язык изменён только для этого сеанса: настройку не удалось сохранить.',
                              ),
                            ),
                          );
                        }
                      },
                    ),
                  ),
                if (colors != null)
                  SwitchListTile(
                    key: const Key('dark-documents'),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 4,
                    ),
                    title: const UiText('Тёмные документы'),
                    subtitle: const UiText(
                      'Меняет цвета при просмотре Word, Excel, PowerPoint, PDF и DjVu.',
                    ),
                    value: colors.value,
                    onChanged: (value) =>
                        selectDarkDocuments(context, colors, value),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 20),
        ],
        if (widget.storage is! DirectoryApplicationStorage)
          _SettingsSection(
            title: 'Обновления приложения',
            child: UpdatePanel(updates: updates),
          ),
        if (widget.storage case final AndroidApplicationStorage storage) ...[
          const SizedBox(height: 20),
          _SettingsSection(
            title: 'Офлайн-модели',
            child: OfflineModelPanel(storage: storage),
          ),
        ],
        const SizedBox(height: 20),
        _SettingsSection(
          title: 'О проекте',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ListTile(
                leading: Icon(Icons.description_outlined, size: iconSize),
                title: const UiText('Лицензии и авторские права'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => showLicensePage(
                  context: context,
                  applicationName: 'Omnialldoc',
                  applicationVersion: appBuildName,
                ),
              ),
              const Divider(height: 1),
              ExpansionTile(
                key: const PageStorageKey('settings-engine-details'),
                leading: Icon(Icons.code, size: iconSize),
                title: const UiText('Исходники и движки'),
                shape: const Border(),
                childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                expandedCrossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SelectionArea(
                    child: Text('https://github.com/$updateRepository'),
                  ),
                  const SizedBox(height: 12),
                  const UiText(
                    'Автосохранение обновляет исходные файлы DOCX, XLSX, PPTX и PDF, если есть право записи. '
                    'Новые документы и правки в импортированных копиях хранятся в приложении. Выберите «Сохранить как…», чтобы задать файл для следующих правок.',
                  ),
                  const SizedBox(height: 12),
                  Builder(
                    builder: (context) => FutureBuilder<Map<String, dynamic>?>(
                      future: info,
                      builder: (context, snapshot) {
                        if (snapshot.hasError) {
                          return const UiText(
                            'Не удалось прочитать версии нативных движков этой сборки.',
                          );
                        }
                        if (snapshot.connectionState != ConnectionState.done) {
                          return const LinearProgressIndicator();
                        }
                        final data = snapshot.data;
                        if (data == null) {
                          return const UiText(
                            'Нативное ядро этой сборки недоступно.',
                          );
                        }
                        final engines = data['engines'];
                        final core = tr(
                          context,
                          'Нативное ядро ${data['coreVersion']} · ABI ${data['abi']}',
                        );
                        final sources = [
                          if (engines is Map)
                            for (final entry in engines.entries)
                              if (entry.value case final Map engine)
                                '${entry.key} ${engine['tag']}\n${engine['commit']}\n${engine['repo']}',
                        ];
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(core, style: theme.textTheme.titleSmall),
                            const SizedBox(height: 12),
                            OutlinedButton.icon(
                              icon: const Icon(Icons.copy_outlined),
                              label: const UiText(
                                'Скопировать сведения о сборке',
                              ),
                              onPressed: () => copyBuildInfo(
                                [
                                  'Omnialldoc ${appBuildName ?? 'dev'}',
                                  core,
                                  ...sources,
                                ].join('\n\n'),
                              ),
                            ),
                            SelectionArea(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  for (final source in sources)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 12),
                                      child: Text(source),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 12),
                  const UiText(
                    'Движки обновляются вместе с приложением. Версии и исходные коммиты указаны выше.',
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _choice(Widget field) =>
      Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 0), child: field);
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
          child: UiText(title, style: theme.textTheme.titleMedium),
        ),
        Material(
          color: theme.colorScheme.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: theme.colorScheme.outlineVariant),
          ),
          clipBehavior: Clip.antiAlias,
          child: child,
        ),
      ],
    );
  }
}
