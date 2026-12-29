import 'package:artofficecraft_mobile/native/unsaved_changes_guard.dart';
import 'package:artofficecraft_mobile/ui/editor_tools.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

EditorToolPanel panel(WidgetTester tester) =>
    tester.widget<EditorToolPanel>(find.byType(EditorToolPanel));

/// Native reads can finish after the first idle frame. Wait for the loaded
/// editor and its initial operation, including draft restoration, to settle.
Future<void> waitForEditor(WidgetTester tester) async {
  final panel = find.byType(EditorToolPanel);
  final guard = find.ancestor(
    of: panel,
    matching: find.byType(UnsavedChangesGuard),
  );
  for (var i = 0; i < 240; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (find.byType(EditorLoadError).evaluate().isNotEmpty) break;
    if (guard.evaluate().isNotEmpty &&
        !tester.widget<UnsavedChangesGuard>(guard).busy) {
      await tester.pumpAndSettle();
      return;
    }
  }
  final labels = tester
      .widgetList<Text>(find.byType(Text))
      .take(12)
      .map((text) => text.data ?? '')
      .join(' | ');
  fail('Editor did not become ready. Visible text: $labels');
}

Future<void> tool(
  WidgetTester tester,
  String section,
  String name, {
  String? child,
}) async {
  final sections = panel(tester).sections;
  final i = sections.indexWhere((s) => s.label == section);
  expect(i, greaterThanOrEqualTo(0), reason: section);
  final tools = sections[i].tools;
  final j = tools.indexWhere((t) => t.label == name);
  expect(j, greaterThanOrEqualTo(0), reason: '$section → $name');
  final path = [j];
  if (child != null) {
    final k = tools[j].children?.indexWhere((t) => t.label == child) ?? -1;
    expect(k, greaterThanOrEqualTo(0), reason: '$section → $name → $child');
    path.add(k);
  }
  tester
      .state<EditorToolPanelState>(find.byType(EditorToolPanel))
      .openTool(i, path);
  await tester.pumpAndSettle();
}

Future<void> collapse(WidgetTester tester) async {
  FocusManager.instance.primaryFocus?.unfocus();
  final button = find.byTooltip('Свернуть инструменты');
  if (button.evaluate().isNotEmpty) await tester.tap(button);
  await tester.pumpAndSettle();
}
