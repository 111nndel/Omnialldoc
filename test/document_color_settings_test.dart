import 'dart:io';

import 'package:artofficecraft_mobile/ui/document_color_settings.dart';
import 'package:artofficecraft_mobile/ui/document_colors.dart';
import 'package:artofficecraft_mobile/ui/editor_tools.dart';
import 'package:artofficecraft_mobile/ui/theme_settings.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'draft_test_io.dart';

void main() {
  testWidgets(
    'the editor menu saves document colors separately from the theme',
    (tester) async {
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('aoc-document-colors-'),
      ))!;
      addTearDown(() => dir.delete(recursive: true));
      final theme = ThemeSettings(directory: dir);
      final initial = DocumentColorSettings(directory: dir);
      addTearDown(theme.dispose);
      addTearDown(initial.dispose);
      // Existing installations may already have the dark app theme.
      bool? saved;
      await waitDraftIO(tester, () async {
        saved = await theme.select(ThemeMode.dark);
        await initial.load();
      });
      expect(saved, isTrue);
      const paper = Key('document-paper');
      const option = Key('editor-dark-documents');

      Widget app(DocumentColorSettings colors) => DocumentColorScope(
        settings: colors,
        child: MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            appBar: AppBar(actions: const [EditorFileMenu(busy: false)]),
            body: Builder(
              builder: (context) => ColoredBox(
                key: paper,
                color: DocumentColors.of(context).paper,
              ),
            ),
          ),
        ),
      );

      Color currentPaper() =>
          tester.widget<ColoredBox>(find.byKey(paper)).color;

      await tester.pumpWidget(app(initial));
      expect(currentPaper(), Colors.white);
      expect(
        await tester.runAsync(File('${dir.path}/document-colors.json').exists),
        isFalse,
      );
      await tester.tap(find.byTooltip('Меню файла'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<CheckedPopupMenuItem<Object>>(find.byKey(option)).checked,
        isFalse,
      );
      await tester.tap(find.byKey(option));
      await waitDraftIO(tester, initial.flush);
      await tester.pumpAndSettle();
      expect(currentPaper().computeLuminance(), lessThan(.1));
      expect(theme.mode, ThemeMode.dark);

      final reopened = DocumentColorSettings(directory: dir);
      addTearDown(reopened.dispose);
      await waitDraftIO(tester, reopened.load);
      await tester.pumpWidget(app(reopened));
      expect(currentPaper().computeLuminance(), lessThan(.1));
      await tester.tap(find.byTooltip('Меню файла'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<CheckedPopupMenuItem<Object>>(find.byKey(option)).checked,
        isTrue,
      );
      await tester.tap(find.byKey(option));
      await waitDraftIO(tester, reopened.flush);
      await tester.pumpAndSettle();
      expect(currentPaper(), Colors.white);
      expect(theme.mode, ThemeMode.dark);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
