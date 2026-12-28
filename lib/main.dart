import 'native/grid_clipboard.dart';
import 'platform/application_storage.dart';
import 'platform/desktop_bundle.dart';
import 'platform/document_files.dart';
import 'native/pdf_page_renderer.dart';

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'l10n/app_strings.dart';
import 'l10n/language_settings.dart';

import 'ui/document_color_settings.dart';
import 'ui/home_screen.dart';
import 'ui/office_theme.dart';
import 'ui/workspace_settings.dart';
import 'ui/theme_settings.dart';
import 'ui/transient_notice.dart';
import 'updates/app_updates.dart';

export 'ui/home_screen.dart' show HomeScreen;
export 'workspace/editor_kind.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerNativeLicenses();
  final ApplicationStorage storage = isDesktopBundle
      ? DirectoryApplicationStorage(
          Directory.fromUri(desktopBundleRoot.resolve('Omnialldoc-data/')),
        )
      : const AndroidApplicationStorage();
  final appearance = ThemeSettings(storage: storage);
  final documentColors = DocumentColorSettings(storage: storage);
  await Future.wait([appearance.load(), documentColors.load()]);
  runApp(
    OmnialldocApp(
      themeSettings: appearance,
      documentColorSettings: documentColors,
      storage: storage,
      files: isDesktopBundle
          ? const DesktopDocumentFiles()
          : const MobileDocumentFiles(),
      saveData: isDesktopBundle
          ? DesktopDocumentFiles.saveData
          : MobileDocumentFiles.saveData,
    ),
  );
  if (Platform.isAndroid || isDesktopBundle) {
    unawaited(removeRetiredModelCache(storage));
  }
}

class OmnialldocApp extends StatefulWidget {
  const OmnialldocApp({
    super.key,
    this.initialLanguage,
    this.themeSettings,
    this.documentColorSettings,
    this.storage = const AndroidApplicationStorage(),
    this.files = const MobileDocumentFiles(),
    this.saveData = MobileDocumentFiles.saveData,
    this.pdfRenderer,
    this.clipboard,
    this.updates,
  });
  final String? initialLanguage;
  final ApplicationStorage storage;
  final DocumentFiles files;
  final SaveDocumentData saveData;
  final PdfPageRenderer? pdfRenderer;
  final GridClipboard? clipboard;
  final AppUpdates? updates;

  /// Owned by the app; main supplies an already loaded preference before paint.
  final ThemeSettings? themeSettings;
  final DocumentColorSettings? documentColorSettings;
  @override
  State<OmnialldocApp> createState() => _OmnialldocAppState();
}

class _OmnialldocAppState extends State<OmnialldocApp>
    with WidgetsBindingObserver {
  late final appearance =
      widget.themeSettings ?? ThemeSettings(storage: widget.storage);
  late final documentColors =
      widget.documentColorSettings ??
      DocumentColorSettings(storage: widget.storage);
  final messenger = GlobalKey<ScaffoldMessengerState>();
  final navigator = GlobalKey<NavigatorState>();
  late final updates = widget.updates ?? AppUpdates(storage: widget.storage);
  int? _notifiedUpdate;
  late final settings = LanguageSettings(
    storage: widget.storage,
    initial: widget.initialLanguage ?? 'system',
  );
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    updates.addListener(_updateReady);
    if (widget.updates == null) unawaited(updates.load());
    if (widget.themeSettings == null) unawaited(appearance.load());
    if (widget.documentColorSettings == null) unawaited(documentColors.load());
    if (widget.initialLanguage == null) unawaited(settings.load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    updates.removeListener(_updateReady);
    if (widget.updates == null) updates.dispose();
    settings.dispose();
    appearance.dispose();
    documentColors.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(updates.automaticCheck());
  }

  void _updateReady() {
    if (updates.phase != UpdatePhase.ready ||
        updates.release?.code == _notifiedUpdate) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          updates.phase != UpdatePhase.ready ||
          updates.release?.code == _notifiedUpdate) {
        return;
      }
      final context = navigator.currentContext;
      if (context == null) return;
      _notifiedUpdate = updates.release!.code;
      messenger.currentState?.showSnackBar(
        transientNotice(
          'Обновление готово к установке',
          duration: const Duration(seconds: 8),
          action: (
            label: 'Открыть',
            onPressed: () {
              navigator.currentState?.push(
                MaterialPageRoute<void>(
                  builder: (_) => Scaffold(
                    appBar: AppBar(title: const UiText('Настройки')),
                    body: WorkspaceSettings(
                      appearance: appearance,
                      updates: updates,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([settings, appearance]),
    builder: (context, _) => LanguageScope(
      settings: settings,
      child: MaterialApp(
        builder: (_, child) =>
            DocumentColorScope(settings: documentColors, child: child!),
        scaffoldMessengerKey: messenger,
        navigatorKey: navigator,
        locale: settings.locale,
        supportedLocales: const [Locale('en'), Locale('ru')],
        localizationsDelegates: const [
          AppStrings.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        debugShowCheckedModeBanner: false,
        title: 'Omnialldoc',
        themeMode: appearance.mode,
        theme: OfficeTheme.build(Brightness.light),
        darkTheme: OfficeTheme.build(Brightness.dark),
        home: HomeScreen(
          updates: updates,
          storage: widget.storage,
          files: widget.files,
          saveData: widget.saveData,
          pdfRenderer: widget.pdfRenderer,
          clipboard: widget.clipboard,
          appearance: appearance,
        ),
      ),
    ),
  );
}
