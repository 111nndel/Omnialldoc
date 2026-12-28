import 'package:artofficecraft_mobile/platform/application_storage.dart';

import 'dart:convert';
import 'dart:io';

import 'package:artofficecraft_mobile/main.dart';
import 'package:artofficecraft_mobile/ui/office_theme.dart';
import 'package:artofficecraft_mobile/workspace/draft_store.dart';
import 'package:artofficecraft_mobile/workspace/workspace_store.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Navigation icons grow together and labels keep their space', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(560, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: OfficeTheme.build(Brightness.dark),
        home: const HomeScreen(),
      ),
    );
    const destinations = {
      'Главная': Icons.home_outlined,
      'Файлы': Icons.folder_outlined,
      'Избранное': Icons.star_border,
      'Настройки': Icons.settings_outlined,
      'Распознавание': Icons.document_scanner_outlined,
    };
    void checkIcons(double size) {
      double? center;
      for (final MapEntry(:key, :value) in destinations.entries) {
        final icon = find.descendant(
          of: find.byTooltip(key),
          matching: find.byIcon(value),
        );
        expect(tester.getSize(icon).width, size);
        center ??= tester.getCenter(icon).dy;
        expect(tester.getCenter(icon).dy, center);
        expect(
          tester.getSize(find.byTooltip(key)).height,
          greaterThanOrEqualTo(52),
        );
      }
    }

    checkIcons(28);
    final favorites = find.text('Избранное', findRichText: true);
    expect(favorites, findsOneWidget);
    final settingsLabel = find.text('Настройки', findRichText: true);
    expect(
      tester.getRect(settingsLabel).left - tester.getRect(favorites).right,
      greaterThanOrEqualTo(8),
    );

    tester.view.physicalSize = const Size(320, 640);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    await tester.pumpAndSettle();
    checkIcons(38);
    expect(favorites, findsNothing);
    await tester.tap(find.byTooltip('Настройки'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('Settings scroll position stays separate from engine expansion', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 500);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    await tester.pumpWidget(MaterialApp(home: const HomeScreen()));
    await tester.tap(find.byTooltip('Настройки'));
    await tester.pumpAndSettle();
    final engines = find.text('Исходники и движки');
    final scroll = find.byType(Scrollable);
    await tester.scrollUntilVisible(engines, 150, scrollable: scroll);
    await tester.pumpAndSettle();
    final offset = tester.state<ScrollableState>(scroll).position.pixels;
    expect(offset, greaterThan(0));
    await tester.tap(find.byTooltip('Главная'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Настройки'));
    await tester.pumpAndSettle();
    expect(
      tester.state<ScrollableState>(scroll).position.pixels,
      closeTo(offset, 1),
    );
    expect(engines, findsOneWidget);
    expect(find.byType(ErrorWidget), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(engines);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.text('https://github.com/111nndel/Omnialldoc'),
      findsOneWidget,
    );
    expect(scroll, findsOneWidget);
    expect(find.byType(ErrorWidget), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Compact home labels are truthful on a 320 dp phone', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(MaterialApp(home: const HomeScreen()));
    expect(find.text('Быстрый доступ'), findsOneWidget);
    expect(find.byTooltip('Шаблоны'), findsNothing);
    await tester.tap(find.byTooltip('Настройки'));
    await tester.pumpAndSettle();
    expect(find.text('Обновления приложения'), findsOneWidget);
    expect(find.text('Быстрый доступ'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.byTooltip('Главная'));
    await tester.pumpAndSettle();
    expect(find.text('Быстрый доступ'), findsOneWidget);
    expect(find.text('Шаблоны'), findsNothing);
    await tester.tap(find.byTooltip('Файлы'));
    await tester.pumpAndSettle();
    expect(find.text('План проекта'), findsNothing);
    expect(find.text('Рабочие пространства'), findsNothing);
    expect(find.textContaining('Настоящие файлы Office ещё'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Long file lists build nearby cards and sort filtered results', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync('aoc-file-order-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final copies = [
      for (var i = 1; i <= 200; i++)
        WorkspaceFile(
          id: 'f$i',
          name: switch (i) {
            1 => 'План Я.xlsx',
            200 => 'план А.xlsx',
            _ => 'Книга $i.xlsx',
          },
          kind: EditorKind.excel,
          modified: DateTime.utc(2026, 1, 1).add(Duration(days: i)),
          favorite: i == 1 || i == 200,
        ),
    ];
    final (files, drafts) = (await tester.runAsync(() async {
      final files = WorkspaceStore(directory: directory);
      final drafts = DraftStore(
        directory: Directory('${directory.path}/drafts'),
      );
      for (final copy in copies) {
        File('${directory.path}/${copy.id}.xlsx').writeAsBytesSync([1]);
      }
      File('${directory.path}/index.json').writeAsStringSync(
        jsonEncode(copies.map((copy) => copy.toJson()).toList()),
      );
      await files.load();
      await drafts.load();
      return (files, drafts);
    }))!;
    addTearDown(files.dispose);
    addTearDown(drafts.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: HomeScreen(
          storage: DirectoryApplicationStorage(directory),
          workspace: files,
          drafts: drafts,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Файлы'));
    await tester.pumpAndSettle();

    final allCards = find.byWidgetPredicate(
      (widget) =>
          widget is Card && widget.key.toString().contains('workspace-f'),
    );
    final firstCard = find.byKey(const ValueKey('workspace-f200'));
    await tester.scrollUntilVisible(
      firstCard,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(allCards.evaluate().length, inInclusiveRange(1, 29));
    expect(find.byKey(const ValueKey('workspace-f1')), findsNothing);
    await tester.drag(
      find.byKey(const PageStorageKey('workspace-scroll')),
      const Offset(0, 1800),
    );
    await tester.pumpAndSettle();

    final search = find.byType(TextField);
    await tester.enterText(search, 'ПЛАН');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    final newName = find.text('план А.xlsx'),
        oldName = find.text('План Я.xlsx');
    Future<void> sort(String label) async {
      await tester.tap(find.byTooltip('Сортировка файлов'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.ancestor(
          of: find.text(label),
          matching: find.byWidgetPredicate((w) => w is CheckedPopupMenuItem),
        ),
      );
      await tester.pumpAndSettle();
    }

    await sort('Сначала старые');
    expect(
      tester.getTopLeft(oldName).dy,
      lessThan(tester.getTopLeft(newName).dy),
    );
    await sort('По имени');
    expect(
      tester.getTopLeft(newName).dy,
      lessThan(tester.getTopLeft(oldName).dy),
    );
    await tester.tap(find.byTooltip('Избранное'));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(newName).dy,
      lessThan(tester.getTopLeft(oldName).dy),
    );
    expect(tester.takeException(), isNull);
  });
}
