import 'dart:io';
import 'dart:typed_data';

import 'package:artofficecraft_mobile/l10n/app_strings.dart';
import 'package:artofficecraft_mobile/native/native_grid_screen.dart';
import 'package:artofficecraft_mobile/ui/home_screen.dart';
import 'package:artofficecraft_mobile/ui/office_theme.dart';
import 'package:artofficecraft_mobile/workspace/draft_store.dart';
import 'package:artofficecraft_mobile/workspace/editor_kind.dart';
import 'package:artofficecraft_mobile/workspace/workspace_store.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'draft_test_io.dart';

Future<void> reveal(WidgetTester tester, Finder target) async {
  if (target.evaluate().isEmpty) {
    await tester.drag(
      find.byKey(const PageStorageKey('workspace-scroll')),
      const Offset(0, 4000),
    );
    await tester.pumpAndSettle();
  }
  await tester.scrollUntilVisible(
    target,
    250,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
}

Future<void> historyAction(WidgetTester tester, String action) async {
  final menu = find.byTooltip('Действия с недавними');
  await reveal(tester, menu);
  await tester.tap(menu);
  await tester.pumpAndSettle();
  await tester.tap(find.text(action));
  await tester.pumpAndSettle();
}

Future<void> historyTap(
  WidgetTester tester,
  WorkspaceStore store,
  Finder target,
) => waitDraftIO(tester, () async {
  await tester.tap(target);
  // Queue a no-op behind the UI write, without relying on wall-clock sleeps.
  await store.setRecent(const [], true);
});

void main() {
  Future<(WorkspaceStore, DraftStore, WorkspaceFile, WorkspaceFile)> fixture(
    WidgetTester tester, {
    double scale = 1,
    String language = 'ru',
    bool accessible = false,
  }) async {
    final values = (await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp(
        'aoc-history-ui-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final workspace = WorkspaceStore(
        directory: await Directory('${directory.path}/files').create(),
      );
      await workspace.load();
      final word = await workspace.remember(
        EditorKind.word,
        Uint8List.fromList([1]),
        'Plan.docx',
      );
      final grid = await workspace.remember(
        EditorKind.excel,
        Uint8List.fromList([2]),
        'Budget.xlsx',
      );
      await workspace.toggleFavorite(word);
      final drafts = DraftStore(
        directory: Directory('${directory.path}/drafts'),
      );
      await drafts.load();
      await drafts.write(
        id: 'r0123456789abcdef0123456789abcdef',
        kind: EditorKind.word,
        name: 'Draft.docx',
        bytes: Uint8List.fromList([3]),
        editor: {'text': 'Unsaved text'},
      );
      return (workspace, drafts, word, grid);
    }))!;
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: OfficeTheme.build(Brightness.dark),
        locale: Locale(language),
        supportedLocales: const [Locale('ru'), Locale('en')],
        localizationsDelegates: const [
          AppStrings.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(scale),
            accessibleNavigation: accessible,
          ),
          child: child!,
        ),
        home: HomeScreen(workspace: values.$1, drafts: values.$2),
      ),
    );
    await tester.pumpAndSettle();
    return values;
  }

  testWidgets(
    'Clear confirms, can be undone, and retains files, favorites and recovery',
    (tester) async {
      final (store, drafts, word, grid) = await fixture(tester);
      await historyAction(tester, 'Очистить все недавние');
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(store.files.every((f) => f.recent), isTrue);

      await historyAction(tester, 'Очистить все недавние');
      await historyTap(tester, store, find.text('Очистить'));
      await tester.pumpAndSettle();
      expect(store.files.every((f) => !f.recent), isTrue);
      expect(find.text('Plan.docx'), findsNothing);
      expect(find.text('Budget.xlsx'), findsNothing);
      expect(drafts.items, hasLength(1));
      expect(await tester.runAsync(() => store.read(word)), [1]);
      expect(await tester.runAsync(() => store.read(grid)), [2]);
      await historyTap(tester, store, find.text('Отменить'));
      await tester.pumpAndSettle();
      expect(store.files.every((f) => f.recent), isTrue);

      await historyAction(tester, 'Очистить все недавние');
      await historyTap(tester, store, find.text('Очистить'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Файлы'));
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Рабочие копии'));
      expect(find.text('Рабочие копии'), findsOneWidget);
      await reveal(tester, find.text('Plan.docx'));
      await reveal(tester, find.text('Budget.xlsx'));
      await tester.tap(find.byTooltip('Избранное'));
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Plan.docx'));
      expect(find.text('Budget.xlsx'), findsNothing);
      expect(store.files.singleWhere((f) => f.id == word.id).favorite, isTrue);
      expect(drafts.items.single.name, 'Draft.docx');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Selection removes only visible filtered entries and resets on navigation',
    (tester) async {
      final (store, _, word, grid) = await fixture(tester);
      await reveal(tester, find.widgetWithText(ChoiceChip, 'Документ'));
      await tester.tap(find.widgetWithText(ChoiceChip, 'Документ'));
      await tester.pumpAndSettle();
      await historyAction(tester, 'Выбрать документы');
      await reveal(tester, find.byTooltip('Выбрать все'));
      await tester.tap(find.byTooltip('Выбрать все'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('recent-selection-count')))
            .data,
        '1',
      );
      await historyTap(tester, store, find.byTooltip('Убрать из недавних'));
      await tester.pumpAndSettle();
      expect(store.files.singleWhere((f) => f.id == word.id).recent, isFalse);
      expect(store.files.singleWhere((f) => f.id == grid.id).recent, isTrue);

      await reveal(tester, find.widgetWithText(ChoiceChip, 'Все'));
      await tester.tap(find.widgetWithText(ChoiceChip, 'Все'));
      await tester.pumpAndSettle();
      await reveal(tester, find.byKey(ValueKey('workspace-${grid.id}')));
      await tester.longPress(find.text('Budget.xlsx'));
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey('select-${grid.id}')), findsOneWidget);
      await tester.tap(find.byTooltip('Файлы'));
      await tester.pumpAndSettle();
      expect(find.byType(Checkbox), findsNothing);
      expect(store.files.singleWhere((f) => f.id == grid.id).recent, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  for (final accessible in [false, true]) {
    testWidgets(
      'History feedback expires with accessible navigation $accessible',
      (tester) async {
        final (store, _, _, _) = await fixture(
          tester,
          scale: 2,
          accessible: accessible,
        );
        await historyAction(tester, 'Очистить все недавние');
        await historyTap(tester, store, find.text('Очистить'));
        await tester.pumpAndSettle();
        expect(find.text('Убрано из недавних'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pump(const Duration(seconds: 7));
        expect(find.text('Убрано из недавних'), findsOneWidget);
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        expect(find.text('Убрано из недавних'), findsNothing);
        expect(store.files.every((file) => !file.recent), isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'History feedback can be closed without restoring removed entries',
    (tester) async {
      final (store, _, _, _) = await fixture(tester);
      await historyAction(tester, 'Очистить все недавние');
      await historyTap(tester, store, find.text('Очистить'));
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(SnackBar));
      await tester.tap(
        find.byTooltip(MaterialLocalizations.of(context).closeButtonTooltip),
      );
      await tester.pumpAndSettle();
      expect(find.text('Убрано из недавних'), findsNothing);
      expect(store.files.every((file) => !file.recent), isTrue);
    },
  );

  testWidgets(
    'History feedback does not follow a retained document into its editor',
    (tester) async {
      final (store, _, word, grid) = await fixture(tester);
      await historyAction(tester, 'Выбрать документы');
      await reveal(tester, find.byKey(ValueKey('select-${word.id}')));
      await tester.tap(find.byKey(ValueKey('select-${word.id}')));
      await tester.pumpAndSettle();
      await historyTap(tester, store, find.byTooltip('Убрать из недавних'));
      await tester.pumpAndSettle();
      expect(find.text('Убрано из недавних'), findsOneWidget);
      await reveal(tester, find.byKey(ValueKey('workspace-${grid.id}')));
      await tester.tap(find.byKey(ValueKey('workspace-${grid.id}')));
      for (
        var i = 0;
        i < 100 && find.byType(NativeGridScreen).evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(find.byType(NativeGridScreen), findsOneWidget);
      expect(find.text('Убрано из недавних'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Убрано из недавних'), findsNothing);
      expect(store.files.singleWhere((f) => f.id == word.id).recent, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'History feedback replaces queued messages and does not clear later app feedback',
    (tester) async {
      final (store, _, _, _) = await fixture(tester);
      final messenger = ScaffoldMessenger.of(
        tester.element(find.byType(HomeScreen)),
      );
      messenger.showSnackBar(const SnackBar(content: Text('Previous message')));
      messenger.showSnackBar(const SnackBar(content: Text('Queued message')));
      await tester.pumpAndSettle();
      await historyAction(tester, 'Очистить все недавние');
      await historyTap(tester, store, find.text('Очистить'));
      await tester.tap(find.byTooltip('Настройки'));
      await tester.pumpAndSettle();
      expect(find.text('Убрано из недавних'), findsNothing);
      expect(find.text('Previous message'), findsNothing);
      expect(find.text('Queued message'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      messenger.showSnackBar(
        const SnackBar(content: Text('Application feedback')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Настройки'));
      await tester.pumpAndSettle();
      expect(find.text('Application feedback'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final language in ['ru', 'en']) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('History selection fits 320dp at scale $scale in $language', (
        tester,
      ) async {
        await fixture(tester, scale: scale, language: language);
        final menu = find.byTooltip(
          language == 'en' ? 'Recent file actions' : 'Действия с недавними',
        );
        await reveal(tester, menu);
        expect(tester.getSize(menu).width, greaterThanOrEqualTo(48));
        await tester.tap(menu);
        await tester.pumpAndSettle();
        await tester.tap(
          find.text(
            language == 'en' ? 'Select documents' : 'Выбрать документы',
          ),
        );
        await tester.pumpAndSettle();
        final all = find.byTooltip(
          language == 'en' ? 'Select all' : 'Выбрать все',
        );
        await reveal(tester, all);
        await tester.tap(all);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('recent-selection-count')),
              )
              .data,
          '2',
        );
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('recent-selection-count')),
          findsNothing,
        );
        await reveal(tester, menu);
        await tester.tap(menu);
        await tester.pumpAndSettle();
        await tester.tap(
          find.text(
            language == 'en' ? 'Clear all recents' : 'Очистить все недавние',
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.text(
            language == 'en' ? 'Clear all recents?' : 'Очистить все недавние?',
          ),
          findsOneWidget,
        );
        await tester.tap(find.text(language == 'en' ? 'Cancel' : 'Отмена'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }
  }
}
