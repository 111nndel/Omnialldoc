import 'package:artofficecraft_mobile/ui/editor_tools.dart';
import 'package:artofficecraft_mobile/ui/office_tool_sections.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'Command search follows the active selection without losing the query',
    (tester) async {
      final current = ValueNotifier(1);
      addTearDown(current.dispose);
      final calls = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            bottomNavigationBar: ValueListenableBuilder<int>(
              valueListenable: current,
              builder: (_, slide, child) => EditorToolPanel(
                color: Colors.blue,
                sections: officeSections(
                  'deck',
                  overrides: {
                    'Скрыть слайд': EditorTool(
                      'Скрыть слайд',
                      Icons.visibility_off,
                      onPressed: slide == 0 ? null : () => calls.add(slide),
                    ),
                  },
                ),
              ),
            ),
          ),
        ),
      );
      final state = tester.state<EditorToolPanelState>(
        find.byType(EditorToolPanel),
      );
      final sections = state.widget.sections;
      final view = sections.indexWhere((s) => s.label == 'Вид');
      state.openTool(view, [
        sections[view].tools.indexWhere((t) => t.label == 'Все функции'),
      ]);
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('tool-search')), 'скры');
      await tester.pumpAndSettle();
      current.value = 2;
      await tester.pumpAndSettle();
      await tester.tap(find.text('Скрыть слайд'));
      await tester.pumpAndSettle();
      expect(calls, [2]);
      current.value = 0;
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ListTile>(find.widgetWithText(ListTile, 'Скрыть слайд'))
            .enabled,
        isFalse,
      );
    },
  );
}
