import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:artofficecraft_mobile/main.dart';

void main() {
  testWidgets('One scanner tap opens the capture sheet over Home', (
    tester,
  ) async {
    await tester.pumpWidget(const OmnialldocApp(initialLanguage: 'ru'));
    await tester.tap(find.byTooltip('Распознавание'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.text('Сканирование'), findsOneWidget);
    expect(find.text('Omnialldoc'), findsOneWidget);
    expect(find.text('Выбрать фото'), findsOneWidget);
    expect(find.text('Сохранить HTML'), findsNothing);
    await tester.tap(find.byTooltip('Закрыть'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('Omnialldoc'), findsOneWidget);
  });

  testWidgets('Home shows four editors and opens spreadsheet', (tester) async {
    await tester.pumpWidget(const OmnialldocApp(initialLanguage: 'ru'));
    expect(find.text('Omnialldoc'), findsOneWidget);
    expect(find.text('Таблица'), findsOneWidget);
    await tester.tap(find.text('Таблица'));
    await tester.pumpAndSettle();
    expect(find.text('Книга.xlsx'), findsOneWidget);
    expect(find.text('Rust недоступен'), findsOneWidget);
    expect(find.byTooltip('Меню файла'), findsOneWidget);
  });
}
