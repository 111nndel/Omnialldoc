import 'package:artofficecraft_mobile/ui/editor_tools.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

EditorToolPanel panel(WidgetTester tester) =>
    tester.widget<EditorToolPanel>(find.byType(EditorToolPanel));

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
  tester.state<EditorToolPanelState>(find.byType(EditorToolPanel)).openTool(
    i,
    path,
  );
  await tester.pumpAndSettle();
}

Future<void> collapse(WidgetTester tester) async {
  FocusManager.instance.primaryFocus?.unfocus();
  final button = find.byTooltip('Свернуть инструменты');
  if (button.evaluate().isNotEmpty) await tester.tap(button);
  await tester.pumpAndSettle();
}
