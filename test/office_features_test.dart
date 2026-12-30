import 'package:artofficecraft_mobile/native/native_word_screen.dart';
import 'package:artofficecraft_mobile/native/picture_panel.dart';
import 'package:artofficecraft_mobile/native/native_grid_screen.dart';
import 'package:artofficecraft_mobile/native/native_deck_screen.dart';
import 'package:artofficecraft_mobile/native/native_pdf_screen.dart';
import 'package:artofficecraft_mobile/native/document_range_panel.dart';
import 'pdf_session_lifetime_test.dart' show MemoryPdfRenderer;
import 'package:artofficecraft_mobile/ui/pdf_viewport.dart';
import 'package:artofficecraft_mobile/ui/editor_tools.dart';
import 'package:artofficecraft_mobile/workspace/editor_launch.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'loaded_editors_test.dart' show setup;
import 'office_features_backend.dart';
import 'document_picker_test.dart' show RecordingDocumentFiles;

class _RejectedLineEditBackend extends FeaturesBackend {
  _RejectedLineEditBackend()
    : super({
        'sheets': [
          {'name': 'Sheet1', 'cells': <String, dynamic>{}},
        ],
      });

  @override
  Future<Uint8List> edit(Uint8List bytes, Map<String, dynamic> request) async {
    final result = await super.edit(bytes, request);
    if (request['action'] == 'line_structure') failInspect = true;
    return result;
  }
}

Future<void> tool(WidgetTester tester, String section, String name) async {
  final panel = tester.widget<EditorToolPanel>(find.byType(EditorToolPanel));
  final i = panel.sections.indexWhere((s) => s.label == section);
  final j = panel.sections[i].tools.indexWhere((t) => t.label == name);
  tester.state<EditorToolPanelState>(find.byType(EditorToolPanel)).openTool(i, [
    j,
  ]);
  await tester.pumpAndSettle();
}

Future<void> press(WidgetTester tester, String label) async {
  await tester.ensureVisible(find.text(label).last);
  await tester.tap(find.text(label).last);
  await tester.pumpAndSettle();
}

Future<void> historyAction(WidgetTester tester, bool undo) async {
  final collapse = find.byTooltip('Свернуть инструменты');
  if (collapse.evaluate().isNotEmpty) {
    await tester.tap(collapse);
    await tester.pumpAndSettle();
  }
  await tester.tap(find.byTooltip(undo ? 'Отменить' : 'Повторить'));
  await tester.pumpAndSettle();
}

void main() {
  for (final (kind, pending) in {
    'word': <String>{},
    'grid': <String>{},
    'deck': <String>{},
    'pdf': {
      'Читать вслух',
      'Пароль и шифрование',
      'Редакция данных',
      'Цифровая подпись',
    },
  }.entries.map((item) => (item.key, item.value))) {
    testWidgets('$kind pending commands and picture history', (tester) async {
      final backend = FeaturesBackend(switch (kind) {
        'word' => {
          'paragraphs': ['Title'],
          'tables': 0,
          'blocks': [
            {'block': 0, 'text': 'Title', 'editable': true},
          ],
        },
        'grid' => {
          'sheets': [
            {'name': 'Sheet1', 'cells': <String, dynamic>{}},
          ],
        },
        'deck' => {
          'slides': [
            {'id': 0, 'shapes': [], 'notes': ''},
          ],
        },
        _ => {
          'pages': [
            {'index': 0, 'width': 595, 'height': 842, 'rotation': 0},
          ],
        },
      });
      final launch = EditorLaunch(bytes: await backend.create());
      await setup(tester, const Size(393, 873), 1, switch (kind) {
        'word' => NativeWordScreen(backend: backend, launch: launch),
        'grid' => NativeGridScreen(backend: backend, launch: launch),
        'deck' => NativeDeckScreen(backend: backend, launch: launch),
        _ => NativePdfScreen(
          backend: backend,
          renderer: MemoryPdfRenderer(),
          launch: launch,
        ),
      });
      final panel = tester.widget<EditorToolPanel>(
        find.byType(EditorToolPanel),
      );
      expect({
        for (final s in panel.sections)
          for (final t in s.tools)
            if (t.pending) t.label,
      }, pending);
      if (kind == 'grid') return;
      if (kind == 'pdf') {
        await tool(tester, 'Изменить', 'Изображения PDF');
      } else {
        await tool(tester, 'Вставка', 'Изображение');
      }
      final image = tester.widget<PicturePanel>(find.byType(PicturePanel));
      await image.apply!({
        'action': 'insert_picture',
        'widthPercent': 50,
        'png': Uint8List(1),
      });
      await tester.pumpAndSettle();
      expect(backend.viewed!['hasPicture'], true);
      await historyAction(tester, true);
      expect(backend.viewed!['hasPicture'], isNull);
    });
  }

  testWidgets('XLSX freezes the first row and restores the original split', (
    tester,
  ) async {
    final backend = FeaturesBackend({
      'sheets': [
        {'name': 'Data', 'cells': <String, dynamic>{}},
      ],
    });
    await setup(
      tester,
      const Size(393, 873),
      1,
      NativeGridScreen(
        backend: backend,
        launch: EditorLaunch(bytes: await backend.create()),
      ),
    );
    await tool(tester, 'Вид', 'Закрепление областей');
    await press(tester, 'Закрепить верхнюю строку');
    expect(backend.viewed!['layout']['freeze'], [1, 0]);
    await historyAction(tester, true);
    expect(backend.viewed!['layout'], isNull);
  });

  testWidgets(
    'PPTX applies a layout to this slide and resizes the deck with undo',
    (tester) async {
      final backend = FeaturesBackend({
        'slides': [
          {'id': 0, 'layout': 10, 'shapes': [], 'notes': ''},
        ],
        'layouts': [
          {'id': 10, 'name': 'Title'},
          {'id': 11, 'name': 'Second layout'},
        ],
        'width': 960,
        'height': 540,
      });
      await setup(
        tester,
        const Size(393, 873),
        1,
        NativeDeckScreen(
          backend: backend,
          launch: EditorLaunch(bytes: await backend.create()),
        ),
      );
      await tool(tester, 'Дизайн', 'Образцы и размер');
      await press(tester, 'Second layout');
      expect(backend.viewed!['slides'][0]['layout'], 11);
      await press(tester, '4:3');
      expect(backend.viewed!['width'], 720);
      await historyAction(tester, true);
      expect(backend.viewed!['width'], 960);
      await historyAction(tester, true);
      expect(backend.viewed!['slides'][0]['layout'], 10);
    },
  );

  testWidgets('DOCX references use the selected paragraph and share undo', (
    tester,
  ) async {
    final backend = FeaturesBackend({
      'paragraphs': ['Title'],
      'tables': 0,
      'blocks': [
        {'block': 0, 'text': 'Title', 'editable': true, 'outlineLevel': 0},
      ],
    });
    await setup(
      tester,
      const Size(393, 873),
      1,
      NativeWordScreen(
        backend: backend,
        launch: EditorLaunch(bytes: await backend.create()),
      ),
    );
    await tool(tester, 'Вставка', 'Комментарий');
    final field = find.byKey(const Key('word-reference-text'));
    await tester.enterText(field, 'Вопрос');
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(FilledButton).last);
    await tester.tap(find.byType(FilledButton).last);
    await tester.pumpAndSettle();
    expect(backend.requests.last, containsPair('block', 0));
    await tool(tester, 'Рецензирование', 'Комментарии');
    expect(find.text('Вопрос'), findsOneWidget);
    await press(tester, 'Завершить обсуждение');
    expect(backend.viewed!['review']['comments'][0]['resolved'], true);
    await historyAction(tester, true);
    expect(backend.viewed!['review']['comments'][0]['resolved'], isNull);
    await tool(tester, 'Ссылки', 'Сноска');
    await tester.enterText(field, 'Источник');
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(FilledButton).last);
    await tester.tap(find.byType(FilledButton).last);
    await tester.pumpAndSettle();
    expect(backend.requests.last['action'], 'footnote');
    await historyAction(tester, true);
    await tool(tester, 'Ссылки', 'Цитаты и источники');
    await tester.enterText(find.byKey(const Key('word-source-title')), 'Книга');
    await tester.pumpAndSettle();
    await press(tester, 'Добавить источник и цитату');
    expect(backend.requests.last['action'], 'cite');
    expect(backend.requests.last['block'], 0);
    await tool(tester, 'Ссылки', 'Цитаты и источники');
    await press(tester, 'Книга');
    expect(backend.requests.last['tag'], 'Ref1');
    await historyAction(tester, true);
    await historyAction(tester, true);
    await tool(tester, 'Ссылки', 'Оглавление');
    await press(tester, 'Вставить оглавление в начало');
    expect(backend.viewed!['review']['hasToc'], true);
    await historyAction(tester, true);
    expect(backend.viewed!['review']['hasToc'], isNull);
  });

  testWidgets('XLSX inserts share range validation and undo', (tester) async {
    final backend = FeaturesBackend({
      'sheets': [
        {'name': 'Sheet1', 'cells': <String, dynamic>{}},
      ],
    });
    await setup(tester, const Size(393, 873), 1, NativeGridScreen(
      backend:backend,launch:EditorLaunch(bytes:await backend.create()),
    ));
    for (final (label, address, button, action) in [
      ('Диаграмма','A1:B5','Вставить диаграмму','chart'),
      ('Таблица и спарклайны','B2:B5','Вставить спарклайн','sparkline'),
      ('Таблица и спарклайны','A1:B5','Создать таблицу','table'),
      ('Сводная таблица','A1:B5','Создать на новом листе','pivot'),
    ]) {
      await tool(tester, 'Вставка', label);
      final field = find.byKey(const Key('analysis-range'));
      await tester.enterText(field, 'B1:B9000');
      await tester.pumpAndSettle();
      expect(find.text('Выберите до 4096 ячеек без объединений'), findsOneWidget);
      await tester.enterText(field,address);
      await tester.pumpAndSettle();
      await press(tester,button);
      expect(backend.requests.last['action'],action);
      expect(backend.requests.last['range'],address);
      expect(backend.viewed!['inserted'],action);
      await historyAction(tester,true);
      expect(backend.viewed!['inserted'],isNull);
      expect(backend.viewed!['sheets'],hasLength(1));
    }
  });

  testWidgets('Sheet protection requires matching passwords and refreshes the panel', (
    tester,
  ) async {
    final backend = FeaturesBackend({
      'sheets': [
        {'name': 'Sheet1', 'cells': <String, dynamic>{}},
      ],
    });
    await setup(
      tester,
      const Size(393, 873),
      1,
      NativeGridScreen(
        backend: backend,
        launch: EditorLaunch(bytes: await backend.create()),
      ),
    );
    await tool(tester, 'Рецензирование', 'Защита и история');
    Future<void> enter(String label) async {
      await tester.enterText(find.byKey(ValueKey(label)), 'abc');
      await tester.pumpAndSettle();
    }
    await enter('Пароль листа (необязательно)');
    await press(tester, 'Защитить лист');
    expect(backend.requests, isEmpty);
    await enter('Повторите пароль');
    await press(tester, 'Защитить лист');
    expect(backend.viewed!['sheets'][0]['sheetProtected'], true);
    await tool(tester, 'Рецензирование', 'Защита и история');
    await enter('Пароль листа');
    await press(tester, 'Снять защиту листа');
    expect(backend.viewed!['sheets'][0]['sheetProtected'], false);
    expect(backend.requests.last['password'], 'abc');
  });

  testWidgets('Grid rules accept decimal commas and reuse undo', (
    tester,
  ) async {
    final backend = FeaturesBackend({
      'sheets': [
        {'name': 'Sheet1', 'cells': <String, dynamic>{}},
      ],
    });
    await setup(
      tester,
      const Size(393, 873),
      1,
      NativeGridScreen(
        backend: backend,
        launch: EditorLaunch(bytes: await backend.create()),
      ),
    );
    await tool(tester, 'Формулы', 'Движок формул');
    await press(tester, 'Итерационные вычисления');
    await tester.enterText(find.byKey(const Key('iterations')), '42');
    await tester.enterText(find.byKey(const Key('change')), '0,004');
    await tester.pumpAndSettle();
    await press(tester, 'Применить и пересчитать книгу');
    expect(backend.requests.last['iterative'], true);
    expect(backend.requests.last['iterations'], 42);
    expect(backend.requests.last['change'], 0.004);
    await tool(tester, 'Данные', 'Условный формат');
    await press(tester, 'Меньше');
    await tester.enterText(find.byKey(const Key('threshold')), '-2,5');
    await tester.pumpAndSettle();
    await press(tester, 'Применить');
    expect(backend.requests.last, {
      'sheet': 0,
      'address': 'A1',
      'range': 'A1:A1',
      'action': 'conditional',
      'operator': 'lt',
      'threshold': -2.5,
      'color': '#C6EFCE',
    });
    await historyAction(tester, true);
    await tool(tester, 'Данные', 'Условный формат');
    expect(find.text('Удалить правило для диапазона'), findsNothing);
  });

  testWidgets('Command search opens Word page options and view changes stay local', (tester) async {
    final backend = FeaturesBackend({
      'paragraphs': ['Text'], 'tables': 0,
      'blocks': [{'block': 0, 'text': 'Text', 'editable': true}],
    });
    await setup(tester, const Size(393, 873), 1, NativeWordScreen(
      backend: backend, launch: EditorLaunch(bytes: await backend.create()),
    ));
    await tool(tester, 'Вид', 'Все функции');
    await tester.enterText(find.byKey(const Key('tool-search')), 'ориент');
    await tester.pumpAndSettle();
    await press(tester, 'Ориентация');
    await press(tester, 'Альбомная');
    expect(backend.requests.single, {'action':'page_setup','option':'orientation','value':true});
    await historyAction(tester,true);
    await tool(tester, 'Вид', 'Страница / чтение');
    await press(tester, 'Чтение');
    expect(find.byType(SelectionArea), findsOneWidget);
    await tool(tester, 'Вид', 'Масштаб');
    await press(tester, '150%');
    await tester.tap(find.byKey(const ValueKey(('word-paragraph', 0))));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('word-inline-input')), findsNothing);
    expect(backend.requests,hasLength(1));
  });

  testWidgets('Cell notes use the selection and validation rejects reversed limits', (tester) async {
    final backend = FeaturesBackend({
      'sheets': [{'name': 'Бюджет', 'cells': <String, dynamic>{}}],
      'layout': {'integerRules': {'A1:A1':[2,9]}},
    });
    await setup(tester, const Size(393, 873), 1, NativeGridScreen(
      backend: backend, launch: EditorLaunch(bytes: await backend.create()),
    ));
    await tool(tester,'Рецензирование','Комментарий');
    await tester.enterText(find.byKey(const Key('cell-note')), 'Итог');
    await tester.pumpAndSettle();
    await press(tester, 'Применить');
    expect(backend.requests.single, {'sheet':0,'address':'A1','action':'cell_note','text':'Итог'});
    await tool(tester,'Данные','Проверка данных');
    expect(find.text('2'), findsWidgets);
    expect(find.text('Удалить правило для диапазона'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(const Key('review-apply'))).onPressed, isNull);
    await tester.enterText(find.byKey(const Key('integer-min')), '10');
    await tester.enterText(find.byKey(const Key('integer-max')), '3');
    await tester.pumpAndSettle();
    expect(find.text('Проверьте границы целых чисел'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('integer-max')), '12');
    await tester.pumpAndSettle();
    await press(tester, 'Применить');
    expect(backend.requests.last, {'sheet':0,'address':'A1','action':'validation',
      'range':'A1:A1','min':10,'max':12});
  });

  testWidgets('Apply PDF form fields as one undoable change', (tester) async {
    final backend = FeaturesBackend({
      'pages': [{'index': 0, 'width': 595, 'height': 842, 'rotation': 0}],
      'form': {'items': [
        {'name':'User','page':0,'kind':'text','current':'','limit':12},
        {'name':'Check','page':0,'kind':'check','current':false},
      ]},
    });
    await setup(tester, const Size(393, 873), 1, NativePdfScreen(
      backend:backend, renderer:MemoryPdfRenderer(),
      launch:EditorLaunch(bytes:await backend.create(),name:'Form.pdf'),
    ));
    await tool(tester, 'Заполнить','Поля формы');
    await tester.enterText(find.byKey(const ValueKey(('pdf-field','User'))), 'Анна');
    await tester.pumpAndSettle();
    await press(tester,'Отметить');
    await press(tester,'Применить к форме');
    expect(backend.requests.single['action'],'fill_form');
    expect(backend.viewed!['form']['items'][0]['current'],'Анна');
    expect(backend.viewed!['form']['items'][1]['current'],true);
    await historyAction(tester,true);
    expect(backend.viewed!['form']['items'][0]['current'],'');
    expect(backend.viewed!['form']['items'][1]['current'],false);
  });

  testWidgets('PDF strokes normalize the visible page and apply as one edit', (tester) async {
    final backend = FeaturesBackend({
      'pages': [{'index': 0, 'width': 842, 'height': 595, 'rotation': 90}],
    });
    await setup(tester, const Size(393, 873), 1, NativePdfScreen(
      backend: backend, renderer: MemoryPdfRenderer(),
      launch: EditorLaunch(bytes: await backend.create(), name: 'Book.pdf'),
    ));
    final panel = tester.widget<EditorToolPanel>(find.byType(EditorToolPanel));
    panel.sections.firstWhere((s) => s.label == 'Комментарии').tools
        .firstWhere((t) => t.label == 'Рисование').onPressed!();
    await tester.pumpAndSettle();
    final canvas = find.byKey(const Key('pdf-drawing-canvas'));
    await tester.drag(canvas,const Offset(85,10));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Отменить').last);
    await tester.pumpAndSettle();
    await tester.drag(canvas,const Offset(-75,17));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pdf-drawing-apply')));
    await tester.pumpAndSettle();
    final request = backend.requests.single;
    expect(request['action'],'draw');
    expect(request['drawing']['pen'],'ink');
    final stroke = (request['drawing']['strokes'] as List).single as List;
    expect(stroke.first[0],closeTo(.5,.001));
    expect(stroke.last[0],lessThan(.5));
    await historyAction(tester,true);
  });


  testWidgets('Insert and edit a presentation table then undo the change', (tester) async {
    final backend = FeaturesBackend({
      'width': 960, 'height': 540,
      'slides': [{'id': 0, 'shapes': [], 'entrances': []}],
    });
    await setup(tester, const Size(393, 873), 1, NativeDeckScreen(
      backend: backend, launch: EditorLaunch(bytes: await backend.create()),
    ));
    await tool(tester, 'Вставка', 'Таблицы и медиа');
    await tester.enterText(find.byKey(const ValueKey('deck-cell-null-0-0')), 'Цена');
    await tester.pumpAndSettle();
    await press(tester, 'Вставить таблицу');
    expect(backend.requests.last['cells'][0][0], 'Цена');
    await tool(tester, 'Вставка', 'Таблицы и медиа');
    await tester.enterText(find.byKey(const ValueKey('deck-cell-87-0-0')), 'Стоимость');
    await tester.pumpAndSettle();
    await press(tester, 'Обновить таблицу');
    expect(backend.requests.last['shape'], 87);
    expect(backend.requests.last['cells'][0][0], 'Стоимость');
    await historyAction(tester, true);
    expect(backend.viewed!['slides'][0]['shapes'][0]['table']['cells'][0][0], 'Цена');
  });

  testWidgets(
    'Theme and entrance use history and the first click reveals the shape',
    (tester) async {
      final backend = FeaturesBackend({
        'width': 960,
        'height': 540,
        'themes': [
          {
            'name': 'Harbor',
            'colors': ['#1B7FA6'],
            'font': 'Open Sans',
          },
        ],
        'slides': [
          for (var i = 0; i < 2; ++i) {'id': i, 'shapes': [], 'entrances': []},
        ],
      });
      await setup(
        tester,
        const Size(393, 873),
        1,
        NativeDeckScreen(
          backend: backend,
          launch: EditorLaunch(bytes: await backend.create()),
        ),
      );
      await tool(tester, 'Дизайн', 'Тема');
      await press(tester, 'Harbor');
      expect(backend.requests.single, {
        'slide': 0,
        'action': 'slide_theme',
        'theme': 'Harbor',
      });
      await tool(tester, 'Вставка', 'Фигура');
      await press(tester, 'Овал');
      await tool(tester, 'Анимация', 'Анимация объекта');
      await press(tester, 'Плавное появление');
      expect(backend.requests.last, {
        'slide': 0,
        'shape': 42,
        'action': 'object_animation',
        'effect': 'fade',
      });
      final panel = tester.widget<EditorToolPanel>(
        find.byType(EditorToolPanel),
      );
      panel.sections
          .firstWhere((s) => s.label == 'Показ')
          .tools
          .firstWhere((t) => t.label == 'С начала')
          .onPressed!();
      await tester.pumpAndSettle();
      final effect = find.byKey(const Key('deck-entrance-0-42'));
      expect(effect, findsOneWidget);
      final fade = find.descendant(of: effect, matching: find.byType(Opacity));
      expect(tester.widget<Opacity>(fade.first).opacity, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(tester.widget<Opacity>(fade.first).opacity, 1);
      expect(
        find.byKey(const ValueKey(('deck-show-slide', 0))),
        findsOneWidget,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey(('deck-show-slide', 1))),
        findsOneWidget,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await historyAction(tester, true);
      expect(backend.viewed!['slides'][0]['entrances'], isEmpty);
      expect(backend.viewed!['slides'][0]['theme'], 'Harbor');
    },
  );

  testWidgets('Slide show skips hidden slides, handles swipes and exits to the editor', (tester) async {
    final backend = FeaturesBackend({
      'width': 960, 'height': 540,
      'slides': [
        for (var i = 0; i < 3; i++)
          {'id': i, 'shapes': [], 'hidden': i == 1, 'notes':'Note $i'},
      ],
    });
    await setup(tester, const Size(393, 873), 1, NativeDeckScreen(
      backend: backend, launch: EditorLaunch(bytes: await backend.create()),
    ));
    await tool(tester, 'Переходы', 'Переход слайда');
    await press(tester, 'Плавное появление');
    await press(tester, 'Все слайды');
    expect(backend.requests.single, {
      'action': 'slide_transition', 'slide': 0, 'through': 2, 'effect': 'fade',
    });
    Future<void> command(String name) async {
      final panel = tester.widget<EditorToolPanel>(find.byType(EditorToolPanel));
      panel.sections.firstWhere((s) => s.label == 'Показ')
          .tools.firstWhere((t) => t.label == name).onPressed!();
      await tester.pumpAndSettle();
    }
    await command('С начала');
    final show = find.byKey(const Key('deck-show'));
    Finder frame(int index) => find.byKey(ValueKey(('deck-show-slide', index)));
    expect(frame(0), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(frame(2), findsOneWidget);
    await tester.drag(show, const Offset(180, 0));
    await tester.pumpAndSettle();
    expect(frame(0), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(show, findsNothing);
    await command('Режим докладчика');
    expect(find.text('Note 0'), findsOneWidget);
    expect(find.text('Следующий слайд'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.text('Note 2'), findsOneWidget);
    expect(find.text('Следующий слайд'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(backend.requests, hasLength(1));
    await command('Скрыть слайд');
    expect(backend.requests.last, {'action': 'slide_visibility', 'slide': 0, 'hidden': true});
    await command('С текущего');
    expect(frame(2), findsOneWidget);
    await tester.tap(find.byTooltip('Завершить показ'));
    await tester.pumpAndSettle();
    await historyAction(tester, true);
    expect(backend.viewed!['slides'][0]['hidden'], isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Word web links respect backward selections after an emoji', (tester) async {
    const text = '😀До После';
    final backend = FeaturesBackend({
      'paragraphs': [text], 'tables': 0,
      'blocks': [{'block': 0, 'text': text, 'editable': true}],
    });
    await setup(tester, const Size(393, 873), 1, NativeWordScreen(
      backend: backend, launch: EditorLaunch(bytes: await backend.create()),
    ));
    await tester.tap(find.byKey(const ValueKey(('word-paragraph', 0))));
    await tester.pumpAndSettle();
    final input = tester.widget<TextField>(find.byKey(const Key('word-inline-input')));
    input.controller!.selection = const TextSelection(baseOffset: 4, extentOffset: 2);
    await tester.pumpAndSettle();
    await tool(tester, 'Вставка', 'Ссылка');
    final field = find.byKey(const Key('word-link'));
    await tester.enterText(field, 'file:///tmp/private');
    await tester.pumpAndSettle();
    expect(find.text('Укажите веб-адрес с https:// или http://'), findsOneWidget);
    await tester.enterText(field, 'https://example.org/page');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await press(tester, 'Сохранить ссылку');
    expect(backend.requests.single, {
      'action': 'paragraph', 'block': 0, 'start': 2, 'end': 4,
      'char': {'link': 'https://example.org/page'},
    });
    expect(tester.takeException(), isNull);
  });

  for (final allowed in [true, false]) {
    testWidgets('Current PDF page PNG uses the open session with copy permission $allowed', (tester) async {
      final backend = FeaturesBackend({
        'canCopy': allowed,
        'pages': [{'index': 0, 'width': 595, 'height': 842, 'rotation': 0}],
      });
      final renderer = MemoryPdfRenderer();
      final saved = <String>[];
      await setup(tester, const Size(393, 873), 1, NativePdfScreen(
        backend: backend, renderer: renderer,
        saveData: ({required bytes, required name, required mimeType}) async {
          expect(mimeType, 'image/png');
          expect(bytes, renderer.image);
          saved.add(name);
          return name;
        },
        launch: EditorLaunch(bytes: await backend.create(), name: 'Book.pdf'),
      ));
      await tool(tester, 'Экспорт', 'Конвертация');
      const label = 'PNG шириной до 1600 пикселей';
      if (allowed) {
        await press(tester, label);
        expect(saved, ['Book-1.png']);
      } else {
        expect(find.text(label), findsNothing);
        expect(find.text('Для этого PDF недоступно копирование страниц.'), findsOneWidget);
        expect(saved, isEmpty);
      }
      expect(renderer.opened, 1);
      expect(backend.requests, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  test('PDF page lists allow descending intervals and reject ambiguous input', () {
    expect(parsePageList('5, 2–4; 8 - 6, 1', 8), [4, 1, 2, 3, 7, 6, 5, 0]);
    expect(parsePageList('10000-1', 10000), hasLength(10000));
    for (final invalid in ['', '1,', '0', '1.2', '2-5,3', '-1', '1-9', '2--3', '1,1']) {
      expect(parsePageList(invalid, 8), isNull, reason: invalid);
    }
  });

  testWidgets('Export selected PDF pages without changing the document', (tester) async {
    final backend = FeaturesBackend({
      'pages': [
        for (var i = 0; i < 5; i++)
          {'index': i, 'width': 595, 'height': 842, 'rotation': 0},
      ],
    });
    final files = RecordingDocumentFiles();
    await setup(tester, const Size(393, 873), 1, NativePdfScreen(
      backend: backend, files: files, renderer: MemoryPdfRenderer(),
      launch: EditorLaunch(bytes: await backend.create(), name: 'Book.pdf'),
    ));
    await tool(tester, 'Страницы', 'Страницы по списку');
    final field = find.byKey(const Key('pdf-export-list'));
    await tester.enterText(field, '2, 2-4');
    await tester.pumpAndSettle();
    await press(tester, 'Сохранить выбранные страницы');
    expect(backend.requests, isEmpty);
    await tester.enterText(field, '5, 3-1');
    await tester.pumpAndSettle();
    await press(tester, 'Сохранить выбранные страницы');
    expect(backend.requests.single, {
      'action': 'extract_pages', 'page': 4, 'pages': [4, 2, 1, 0],
    });
    expect(files.name, 'Book-selection.pdf');
    expect(tester.widget<EditorToolPanel>(find.byType(EditorToolPanel)).undo, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Page list rotation and confirmed deletion have separate undo steps', (tester) async {
    final backend = FeaturesBackend({
      'pages': [
        for (var i = 0; i < 5; i++)
          {'index': i, 'width': 595, 'height': 842, 'rotation': 0},
      ],
    });
    await setup(tester, const Size(393, 873), 1, NativePdfScreen(
      backend: backend, renderer: MemoryPdfRenderer(),
      launch: EditorLaunch(bytes: await backend.create(), name: 'Book.pdf'),
    ));
    Future<void> pages(String command) async {
      await tool(tester, 'Страницы', 'Страницы по списку');
      await tester.enterText(find.byKey(const Key('pdf-export-list')), '5, 3-2');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await press(tester, command);
    }
    await pages('Повернуть на 180°');
    expect(backend.requests.single, {'action':'rotate_180','page':4,'pages':[4,2,1]});
    final list = backend.viewed!['pages'] as List;
    expect(list.map((item) => item['rotation']), [0,180,180,0,180]);
    await pages('Удалить выбранные страницы');
    expect(backend.requests, hasLength(1));
    expect(find.text('Удалить выбранные страницы (3)?'), findsOneWidget);
    await press(tester, 'Удалить');
    expect((backend.viewed!['pages'] as List).map((item) => item['index']), [0,3]);
    await historyAction(tester, true);
    expect(backend.viewed!['pages'], hasLength(5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Slide replacement defaults to one slide and includes notes only by choice', (tester) async {
    final backend = FeaturesBackend({
      'width': 960, 'height': 540,
      'slides': [for (var i = 0; i < 3; i++) {'id': i, 'shapes': []}],
    });
    await setup(tester, const Size(393, 873), 1, NativeDeckScreen(
      backend: backend, launch: EditorLaunch(bytes: await backend.create()),
    ));
    await tool(tester, 'Главная', 'Найти и заменить');
    await tester.enterText(find.byKey(const Key('batch-find')), 'До');
    await tester.enterText(find.byKey(const Key('batch-replace')), 'После');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(find.text('Заменить на этом слайде'), findsOneWidget);
    await press(tester, 'Только целые слова');
    await press(tester, 'На всех слайдах');
    await press(tester, 'Включить заметки докладчика');
    await press(tester, 'Заменить в презентации');
    expect(backend.requests.single, {
      'action':'replace_text', 'slide':0, 'through':2, 'notes':true,
      'find':'До', 'replacement':'После', 'wholeWords':true,
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('Slide range copies and reversals are independently undoable', (tester) async {
    final backend = FeaturesBackend({
      'width': 960, 'height': 540,
      'slides': [for (var i = 0; i < 3; i++) {'id': i, 'shapes': []}],
    });
    await setup(tester, const Size(393, 873), 1, NativeDeckScreen(
      backend: backend, launch: EditorLaunch(bytes: await backend.create()),
    ));
    Future<void> apply(String command) async {
      await tool(tester, 'Вид', 'Порядок слайдов');
      await press(tester, 'Копирование и разворот диапазона');
      await tester.enterText(find.byKey(const Key('deck-range-first')), '1');
      await tester.enterText(find.byKey(const Key('deck-range-last')), '2');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      final button = find.text(command);
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      expect(button.hitTestable(), findsOneWidget);
      await tester.tap(button);
      await tester.pumpAndSettle();
    }
    Iterable ids() => (backend.viewed!['slides'] as List).map((s) => s['id']);
    await apply('Дублировать слайды');
    expect(ids(), [0,1,0,1,2]);
    await apply('Обратный порядок слайдов');
    expect(ids(), [1,0,0,1,2]);
    await historyAction(tester, true);
    expect(ids(), [0,1,0,1,2]);
    await historyAction(tester, true);
    expect(ids(), [0,1,2]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Word moves a paragraph and restores it with undo', (tester) async {
    final backend = FeaturesBackend({
      'tables': 0,
      'paragraphs': ['One', 'Two'],
      'blocks': [
        {'block': 0, 'text': 'One', 'editable': true},
        {'block': 1, 'text': 'Two', 'editable': true},
      ],
    });
    await setup(tester, const Size(393, 873), 1, NativeWordScreen(
      backend: backend, launch: EditorLaunch(bytes: await backend.create()),
    ));
    await tool(tester, 'Главная', 'Абзац');
    await press(tester, 'Переместить абзац ниже');
    expect(backend.requests.single, {'action': 'paragraph_down', 'block': 0});
    expect(backend.viewed!['blocks'][0]['text'], 'Two');
    await historyAction(tester, true);
    expect(backend.viewed!['blocks'][0]['text'], 'One');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Move a slide range to its final position as one edit', (tester) async {
    final backend = FeaturesBackend({
      'width': 960, 'height': 540,
      'slides': [for (var i = 0; i < 4; i++) {'id': i, 'shapes': []}],
    });
    await setup(tester, const Size(393,873), 1, NativeDeckScreen(
      backend: backend, launch: EditorLaunch(bytes: await backend.create()),
    ));
    await tool(tester, 'Вид', 'Порядок слайдов');
    await press(tester, 'Переместить слайд или диапазон');
    await tester.enterText(find.byKey(const Key('deck-range-last')), '2');
    await tester.enterText(find.byKey(const Key('deck-target-slide')), '4');
    await press(tester, 'Переместить слайды');
    expect(backend.requests, isEmpty);
    await tester.enterText(find.byKey(const Key('deck-target-slide')), '3');
    await press(tester, 'Переместить слайды');
    expect(backend.requests.single, {'action':'move_slide', 'slide':0, 'through':1, 'to':2});
    expect((backend.viewed!['slides'] as List).map((s) => s['id']), [2,3,0,1]);
    await historyAction(tester, true);
    expect((backend.viewed!['slides'] as List).map((s) => s['id']), [0,1,2,3]);
  });

  testWidgets('Duplex PDF scans reject odd ranges and accept reversed backs', (tester) async {
    final backend = FeaturesBackend({
      'pages': [
        for (var i = 0; i < 6; i++)
          {'index': i, 'width': 595, 'height': 842, 'rotation': 0},
      ],
    });
    await setup(tester, const Size(393,873), 1, NativePdfScreen(
      backend: backend, renderer: MemoryPdfRenderer(),
      launch: EditorLaunch(bytes: await backend.create(), name: 'Scan.pdf'),
    ));
    await tool(tester, 'Страницы', 'Порядок страниц');
    await press(tester, 'Собрать двусторонний скан');
    await tester.enterText(find.byKey(const Key('pdf-range-last')), '5');
    await press(tester, 'Обороты по порядку (2, 4, 6)');
    expect(backend.requests, isEmpty);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('pdf-range-last')), '6');
    await press(tester, 'Обороты в обратном порядке (6, 4, 2)');
    expect(backend.requests.single, {
      'action':'collate_scans', 'page':0, 'through':5, 'reverseBacks':true,
    });
  });

  testWidgets('Word inserts after the active paragraph and edits a table cell', (tester) async {
    final backend = FeaturesBackend({
      'paragraphs':['Title'], 'tables':1, 'blocks':[
        {'block':0,'editable':true,'text':'Title'},
        {'block':1,'editable':false,'text':'','tableEditable':true,
         'rows':1,'columns':2,'cells':[['Имя','Контакт']]},
      ],
    });
    await setup(tester, const Size(393,873), 1, NativeWordScreen(
      backend:backend, launch:EditorLaunch(bytes:await backend.create()),
    ));
    await press(tester,'Контакт');
    await tester.enterText(find.byType(TextFormField),'Телефон');
    await tester.pumpAndSettle();
    await press(tester,'Готово');
    expect(backend.requests.single,{'action':'table','operation':'text','block':1,
      'row':0,'column':1,'text':'Телефон'});
    await tool(tester,'Вставка','Вставить таблицу');
    await press(tester,'Вставить таблицу');
    expect(backend.requests.last,{'action':'table','operation':'insert','block':0,
      'rows':3,'columns':3});
    await historyAction(tester,true);
    expect(tester.takeException(),isNull);
  });

  testWidgets('Split at a UTF-16 caret, join and undo keep the caret and text', (tester) async {
    const text = '😀ДоПосле';
    final backend = FeaturesBackend({
      'paragraphs': [text], 'tables': 0,
      'blocks': [{'block': 0, 'text': text, 'editable': true}],
    });
    await setup(tester, const Size(393, 873), 1, NativeWordScreen(
      backend: backend, launch: EditorLaunch(bytes: await backend.create()),
    ));
    Future<void> chooseFirst() async {
      final first = find.byKey(const ValueKey(('word-paragraph', 0)));
      expect(first.hitTestable(), findsOneWidget);
      await tester.tap(first);
      await tester.pumpAndSettle();
    }
    TextEditingController input() => tester.widget<TextField>(
      find.byKey(const Key('word-inline-input')),
    ).controller!;
    await chooseFirst();
    input().selection = const TextSelection.collapsed(offset: 4);
    await tester.pumpAndSettle();
    await tool(tester, 'Главная', 'Абзац');
    await press(tester, 'Разделить абзац по курсору');
    expect(backend.viewed!['paragraphs'], ['😀До', 'После']);
    expect(input().selection.start, 0);
    await chooseFirst();
    await tool(tester, 'Главная', 'Абзац');
    await press(tester, 'Соединить со следующим абзацем');
    expect(backend.viewed!['paragraphs'], [text]);
    expect(input().selection.start, 4);
    await historyAction(tester, true);
    expect(backend.viewed!['paragraphs'], ['😀До', 'После']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Word case targets a backward UTF-16 selection', (tester) async {
    const text = '😀До После';
    final backend = FeaturesBackend({
      'paragraphs': [text],
      'tables': 0,
      'blocks': [
        {'block': 0, 'text': text, 'editable': true},
      ],
    });
    await setup(tester, const Size(393, 873), 1, NativeWordScreen(
      backend: backend,
      launch: EditorLaunch(bytes: await backend.create()),
    ));
    await tester.tap(find.byKey(const ValueKey(('word-paragraph', 0))));
    await tester.pumpAndSettle();
    final input = tester.widget<TextField>(find.byKey(const Key('word-inline-input')));
    input.controller!.selection = const TextSelection(baseOffset: 4, extentOffset: 2);
    await tester.pumpAndSettle();
    await tool(tester, 'Главная', 'Изменить регистр');
    await press(tester, 'ВСЕ ПРОПИСНЫЕ');
    expect(backend.requests.single, {
      'action': 'paragraph', 'block': 0, 'case': 'upper', 'start': 2, 'end': 4,
    });
    await tool(tester, 'Главная', 'Изменить регистр');
    await press(tester, 'Как в предложении');
    expect(backend.requests.last['case'], 'sentence');
    final home = tester.widget<EditorToolPanel>(find.byType(EditorToolPanel))
        .sections.firstWhere((s) => s.label == 'Главная');
    home.tools.firstWhere((t) => t.label == 'Убрать лишние пробелы').onPressed!();
    await tester.pumpAndSettle();
    expect(backend.requests.last['case'], 'spaces');
    expect(tester.takeException(), isNull);
  });

  testWidgets('PDF odd and even export keep original page numbers and leave history empty', (tester) async {
    final backend = FeaturesBackend({
      'pages': [
        for (var i = 0; i < 4; i++)
          {'index': i, 'width': 595, 'height': 842, 'rotation': 0},
      ],
    });
    final files = RecordingDocumentFiles();
    await setup(tester, const Size(393, 873), 1.6, NativePdfScreen(
      backend: backend, files: files, renderer: MemoryPdfRenderer(),
      launch: EditorLaunch(bytes: await backend.create(), name: 'Book.pdf'),
    ));
    await tool(tester, 'Страницы', 'Сохранить диапазон страниц');
    await press(tester, 'Сохранить чётные страницы');
    expect(find.text('В диапазоне нет страниц выбранной чётности'), findsOneWidget);
    expect(backend.requests, isEmpty);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('pdf-range-first')), '2');
    await tester.enterText(find.byKey(const Key('pdf-range-last')), '4');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    for (final (label, subset) in const [
      ('Сохранить чётные страницы', 'even'),
      ('Сохранить нечётные страницы', 'odd'),
      ('Сохранить в обратном порядке', 'reverse'),
    ]) {
      await press(tester, label);
      expect(backend.requests.last, {
        'action': 'extract_pages', 'page': 1, 'through': 3, 'subset': subset,
      });
      expect(files.name, 'Book-2-4-$subset.pdf');
    }
    expect(tester.widget<EditorToolPanel>(find.byType(EditorToolPanel)).undo, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Worksheet appearance can be edited and undone', (tester) async {
    final backend = FeaturesBackend({
      'sheets': [
        {'name': 'Бюджет', 'cells': <String, dynamic>{}},
      ],
    });
    await setup(
      tester,
      const Size(393, 873),
      1.6,
      NativeGridScreen(
        backend: backend,
        launch: EditorLaunch(bytes: await backend.create()),
      ),
    );
    final panel = find.byType(EditorToolPanel);
    final sections = tester.widget<EditorToolPanel>(panel).sections;
    tester.state<EditorToolPanelState>(panel)
        .openTool(sections.indexWhere((section) => section.label == 'Вид'), []);
    await tester.pumpAndSettle();
    await press(tester, 'Скрыть линии сетки');
    expect(backend.viewed!['layout']['showGridlines'], false);
    expect(find.text('Показать линии сетки'), findsOneWidget);

    await tool(tester, 'Вид', 'Управление листами');
    await press(tester, 'Цвет вкладки листа');
    await press(tester, 'Синий');
    expect(backend.viewed!['sheets'][0]['tabColor'], '#3565CA');
    await tester.tap(find.byTooltip('Свернуть инструменты'));
    await tester.pumpAndSettle();
    final marker = find.byKey(const ValueKey('grid-sheet-tab-color-0'));
    expect(marker, findsOneWidget);
    await historyAction(tester, true);
    expect(marker, findsNothing);
    expect(backend.viewed!['layout']['showGridlines'], false);
    await historyAction(tester, true);
    expect(backend.viewed!['layout'], isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Word lazily mounts paragraphs and finds a match near the end', (
    tester,
  ) async {
    const count = 4747;
    final lines = List.generate(count, (index) => 'Абзац ${index + 1}');
    final backend = FeaturesBackend({
      'paragraphs': lines,
      'tables': 0,
      'blocks': [
        for (var i = 0; i < count; i++)
          {'block': i, 'text': lines[i], 'editable': true},
      ],
    });
    await setup(
      tester,
      const Size(393, 873),
      1,
      NativeWordScreen(
        backend: backend,
        launch: EditorLaunch(bytes: await backend.create()),
      ),
    );
    final paragraphs = find.byWidgetPredicate(
      (widget) => switch (widget.key) {
        ValueKey(value: ('word-paragraph', int _)) => true,
        _ => false,
      },
    );
    expect(paragraphs.evaluate().length, lessThan(60));
    expect(
      find.byKey(const ValueKey(('word-paragraph', count - 1))),
      findsNothing,
    );
    await tool(tester, 'Рецензирование', 'Найти и заменить');
    await tester.enterText(
      find.byKey(const Key('word-find-input')),
      lines.last,
    );
    await tester.pumpAndSettle();
    await press(tester, 'Следующее совпадение');
    final field = tester.widget<TextField>(
      find.byKey(const Key('word-inline-input')),
    );
    expect(field.controller!.text, lines.last);
    expect(field.controller!.selection.start, 0);
    expect(field.controller!.selection.end, lines.last.length);
    expect(paragraphs.evaluate().length, lessThan(60));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Whole-line delete confirms exact selection and a failed preview leaves the pending edit undoable',
    (tester) async {
      final backend = _RejectedLineEditBackend();
      await setup(
        tester,
        const Size(320, 800),
        1.6,
        NativeGridScreen(
          backend: backend,
          launch: EditorLaunch(bytes: await backend.create()),
        ),
      );
      await tool(tester, 'Данные', 'Выделить диапазон');
      await tester.enterText(
        find.byKey(const Key('grid-range-input')),
        'A1:B2',
      );
      await press(tester, 'Выделить ячейки');
      final formula = find.descendant(
        of: find.byKey(const Key('formula-input')),
        matching: find.byType(TextField),
      );
      await tester.enterText(formula, 'Draft');
      await tool(tester, 'Главная', 'Строки и столбцы');
      await press(tester, 'Удалить строки');
      expect(find.text('Будут удалены строки 1–2 целиком.'), findsOneWidget);
      expect(backend.requests, isEmpty);
      tester.state<EditorToolPanelState>(find.byType(EditorToolPanel)).back();
      await tester.pumpAndSettle();
      expect(backend.requests, isEmpty);
      await press(tester, 'Удалить строки');
      await press(tester, 'Удалить');
      expect(backend.requests, hasLength(2));
      expect(backend.requests.first['value'], 'Draft');
      expect(backend.requests.last, {
        'action': 'line_structure',
        'sheet': 0,
        'address': 'A1',
        'axis': 'rows',
        'operation': 'delete',
        'start': 0,
        'count': 2,
      });
      expect(tester.widget<TextField>(formula).controller!.text, 'Draft');
      await historyAction(tester, true);
      expect(tester.widget<TextField>(formula).controller!.text, '');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Word replacement is one undo step, supports Unicode and preserves state on failure',
    (tester) async {
      final backend = FeaturesBackend({
        'paragraphs': ['До cat 😀 cat'],
        'tables': 0,
        'blocks': [
          {
            'block': 0,
            'text': 'До cat 😀 cat',
            'editable': true,
            'runs': [
              {'text': 'До cat 😀 cat'},
            ],
          },
        ],
      });
      await setup(
        tester,
        const Size(320, 800),
        1.6,
        NativeWordScreen(
          backend: backend,
          launch: EditorLaunch(bytes: await backend.create()),
        ),
      );
      await tool(tester, 'Рецензирование', 'Найти и заменить');
      await tester.enterText(find.byKey(const Key('word-find-input')), 'cat');
      await tester.enterText(
        find.byKey(const Key('word-replace-input')),
        'кот',
      );
      await press(tester, 'Только целые слова');
      await press(tester, 'Заменить все');
      expect(backend.requests.last['wholeWords'], isTrue);
      expect(backend.requests.last['action'], 'replace_all');
      expect(backend.viewed!['paragraphs'], ['До кот 😀 кот']);
      await historyAction(tester, true);
      expect(backend.viewed!['paragraphs'], ['До cat 😀 cat']);
      await historyAction(tester, false);
      expect(backend.viewed!['paragraphs'], ['До кот 😀 кот']);
      await tool(tester, 'Рецензирование', 'Найти и заменить');
      await tester.enterText(find.byKey(const Key('word-find-input')), 'кот');
      backend.failEdit = true;
      await press(tester, 'Заменить все');
      expect(backend.viewed!['paragraphs'], ['До кот 😀 кот']);
      expect(
        tester.widget<EditorToolPanel>(find.byType(EditorToolPanel)).undo,
        isNotNull,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'New sheet and pending input share one undo step; reopening uses saved active sheet',
    (tester) async {
      final backend = FeaturesBackend({
        'sheets': [
          {'name': 'Sheet1', 'cells': <String, dynamic>{}},
        ],
      });
      final initial = await backend.create();
      await setup(
        tester,
        const Size(393, 873),
        1,
        NativeGridScreen(
          backend: backend,
          launch: EditorLaunch(bytes: initial),
        ),
      );
      final formula = find.descendant(
        of: find.byKey(const Key('formula-input')),
        matching: find.byType(TextField),
      );
      await tester.enterText(formula, 'Keep A1');
      await tool(tester, 'Вставка', 'Новый лист');
      await tester.enterText(find.byKey(const Key('new-sheet-name')), 'Расчёт');
      await press(tester, 'Создать лист');
      expect(backend.viewed!['sheets'], hasLength(2));
      expect(backend.viewed!['sheets'][0]['cells']['A1']['input'], 'Keep A1');
      expect(tester.widget<TextField>(formula).controller!.text, '');
      await historyAction(tester, true);
      expect(backend.viewed!['sheets'], hasLength(1));
      expect(tester.widget<TextField>(formula).controller!.text, '');
      await historyAction(tester, false);
      expect(backend.viewed!['sheets'], hasLength(2));
      final saved = backend.encode(backend.viewed!);
      await tester.pumpWidget(const SizedBox.shrink());
      await setup(
        tester,
        const Size(393, 873),
        1,
        NativeGridScreen(
          backend: backend,
          launch: EditorLaunch(bytes: saved),
        ),
      );
      expect(tester.widget<TextField>(formula).controller!.text, '');
      expect(backend.viewed!['activeSheet'], 1);
      expect(backend.decode(initial)['sheets'], hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('An inserted oval is selected and supports undo and redo', (
    tester,
  ) async {
    final backend = FeaturesBackend({
      'width': 960,
      'height': 540,
      'slides': [
        {'id': 0, 'shapes': []},
      ],
    });
    await setup(
      tester,
      const Size(360, 740),
      1.6,
      NativeDeckScreen(
        backend: backend,
        launch: EditorLaunch(bytes: await backend.create()),
      ),
    );
    await tool(tester, 'Вставка', 'Фигура');
    await press(tester, 'Овал');
    expect(backend.requests.single, {
      'action': 'add_shape',
      'slide': 0,
      'preset': 'ellipse',
    });
    final oval = find.byKey(const ValueKey('deck-object-0-42'));
    expect(oval, findsOneWidget);
    expect(find.byKey(const Key('deck-object-resize')), findsOneWidget);
    await tool(tester, 'Дизайн', 'Заливка фигуры');
    await press(tester, 'Синий');
    expect(backend.viewed!['slides'][0]['shapes'][0]['fillRgb'], '#3565CA');
    tester.state<EditorToolPanelState>(find.byType(EditorToolPanel)).openTool(0, []);
    await tester.pumpAndSettle();
    await press(tester, 'Дублировать объект');
    expect(backend.requests.last, {'action': 'duplicate_shape', 'slide': 0, 'shape': 42});
    final duplicate = find.byKey(const ValueKey('deck-object-0-43'));
    expect(duplicate, findsOneWidget);
    tester.state<EditorToolPanelState>(find.byType(EditorToolPanel)).openTool(0, []);
    await tester.pumpAndSettle();
    await press(tester, 'Удалить объект');
    await press(tester, 'Удалить');
    expect(duplicate, findsNothing);
    expect(oval, findsOneWidget);
    await historyAction(tester, true);
    expect(duplicate, findsOneWidget);
    await tool(tester,'Дизайн','Фон слайда');
    await press(tester,'Синий');
    expect(backend.requests.last,{'action':'slide_background','slide':0,'color':'#3565CA'});
    await historyAction(tester, true);
    await historyAction(tester, true);
    expect(find.byKey(const ValueKey('deck-object-0-43')), findsNothing);
    await historyAction(tester, true);
    expect(backend.viewed!['slides'][0]['shapes'][0]['fillRgb'], '#CC6243');
    await historyAction(tester, true);
    expect(oval, findsNothing);
    await historyAction(tester, false);
    expect(oval, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Slide reorder is reversible and failed restore leaves history available for retry',
    (tester) async {
      final backend = FeaturesBackend({
        'width': 960,
        'height': 540,
        'slides': [
          for (var i = 0; i < 3; i++)
            {
              'index': i,
              'id': i,
              'title': 'Slide $i',
              'shapes': [
                {
                  'id': i + 1,
                  'text': 'Content $i',
                  'editableText': true,
                  'rect': {'x': 30, 'y': 30, 'w': 500, 'h': 100},
                },
              ],
            },
        ],
      });
      await setup(
        tester,
        const Size(393, 873),
        1,
        NativeDeckScreen(
          backend: backend,
          launch: EditorLaunch(bytes: await backend.create()),
        ),
      );
      await tool(tester, 'Вид', 'Порядок слайдов');
      await press(tester, 'В конец');
      expect((backend.viewed!['slides'] as List).map((s) => s['id']), [
        1,
        2,
        0,
      ]);
      backend.failInspect = true;
      await historyAction(tester, true);
      expect(
        tester.widget<EditorToolPanel>(find.byType(EditorToolPanel)).undo,
        isNotNull,
      );
      await historyAction(tester, true);
      expect((backend.viewed!['slides'] as List).map((s) => s['id']), [
        0,
        1,
        2,
      ]);
      await historyAction(tester, false);
      expect((backend.viewed!['slides'] as List).map((s) => s['id']), [
        1,
        2,
        0,
      ]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Moving a slide commits an earlier text draft without changing the slide being moved',
    (tester) async {
      final backend = FeaturesBackend({
        'width': 960,
        'height': 540,
        'slides': [
          for (var i = 0; i < 3; i++)
            {
              'id': i,
              'shapes': [
                {
                  'id': i + 1,
                  'text': 'Content $i',
                  'editableText': true,
                  'rect': {'x': 30, 'y': 30, 'w': 500, 'h': 100},
                },
              ],
            },
        ],
      });
      await setup(
        tester,
        const Size(393, 873),
        1,
        NativeDeckScreen(
          backend: backend,
          launch: EditorLaunch(bytes: await backend.create()),
        ),
      );
      await tool(tester, 'Главная', 'Текстовые объекты');
      await press(tester, 'Content 0');
      await tester.enterText(
        find.byKey(const Key('deck-text-input')),
        'Updated first slide',
      );
      await tester.tap(find.byTooltip('Свернуть инструменты'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2'));
      await tester.pumpAndSettle();
      await tool(tester, 'Вид', 'Порядок слайдов');
      await press(tester, 'В конец');
      expect(backend.requests.last['action'], 'move_slide');
      expect(backend.requests.last['slide'], 1);
      expect((backend.viewed!['slides'] as List).map((s) => s['id']), [
        0,
        2,
        1,
      ]);
      expect(
        backend.viewed!['slides'][0]['shapes'][0]['text'],
        'Updated first slide',
      );
      await historyAction(tester, true);
      expect((backend.viewed!['slides'] as List).map((s) => s['id']), [
        0,
        1,
        2,
      ]);
      await historyAction(tester, true);
      expect(backend.viewed!['slides'][0]['shapes'][0]['text'], 'Content 0');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('PDF page-range deletion confirms the range and supports undo', (
    tester,
  ) async {
    final backend = FeaturesBackend({
      'pages': [
        for (var i = 0; i < 4; i++)
          {'index': i, 'width': 595, 'height': 842, 'rotation': 0},
      ],
    });
    await setup(
      tester,
      const Size(393, 873),
      1.6,
      NativePdfScreen(
        backend: backend,
        renderer: MemoryPdfRenderer(),
        launch: EditorLaunch(bytes: await backend.create()),
      ),
    );
    await tool(tester, 'Страницы', 'Удалить диапазон страниц');
    final first = find.byKey(const Key('pdf-range-first'));
    final last = find.byKey(const Key('pdf-range-last'));
    await tester.enterText(first, '2');
    await tester.enterText(last, '3');
    await press(tester, 'Удалить выбранные страницы');
    expect(find.text('Удалить страницы 2–3?'), findsOneWidget);
    await press(tester, 'Отмена');
    expect(backend.requests, isEmpty);
    await press(tester, 'Удалить выбранные страницы');
    await press(tester, 'Удалить');
    expect(backend.requests.single, {'action': 'delete', 'page': 1, 'through': 2});
    expect((backend.viewed!['pages'] as List).map((page) => page['index']), [0, 3]);
    await historyAction(tester, true);
    expect(backend.viewed!['pages'], hasLength(4));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'PDF rotation uses displayed dimensions once and renderer failures do not consume undo',
    (tester) async {
      final renderer = MemoryPdfRenderer();
      final backend = FeaturesBackend({
        'pages': [
          for (var i = 0; i < 3; i++)
            {'index': i, 'width': 595, 'height': 842, 'rotation': 0},
        ],
      });
      await setup(
        tester,
        const Size(393, 873),
        1,
        NativePdfScreen(
          backend: backend,
          renderer: renderer,
          launch: EditorLaunch(bytes: await backend.create()),
        ),
      );
      await tool(tester, 'Страницы', 'Повернуть');
      await press(tester, 'Повернуть на 180°');
      expect(backend.viewed!['pages'][0]['rotation'], 180);
      expect(tester.widget<PdfViewport>(find.byType(PdfViewport)).pageWidth, 595);
      await historyAction(tester, true);
      await tool(tester, 'Страницы', 'Повернуть');
      await press(tester, 'Повернуть вправо');
      final page = tester.widget<PdfViewport>(find.byType(PdfViewport));
      expect(page.pageWidth, 842);
      expect(page.pageHeight, 595);
      renderer.failNextOpen = true;
      await historyAction(tester, true);
      expect(
        tester.widget<PdfViewport>(find.byType(PdfViewport)).pageWidth,
        842,
      );
      expect(
        tester.widget<EditorToolPanel>(find.byType(EditorToolPanel)).undo,
        isNotNull,
      );
      await historyAction(tester, true);
      expect(
        tester.widget<PdfViewport>(find.byType(PdfViewport)).pageWidth,
        595,
      );
      await historyAction(tester, false);
      expect(
        tester.widget<PdfViewport>(find.byType(PdfViewport)).pageWidth,
        842,
      );
      await tool(tester, 'Страницы', 'Порядок страниц');
      await press(tester, 'Переместить страницу или диапазон');
      await tester.enterText(find.byKey(const Key('pdf-target-page')), '3');
      await tester.enterText(find.byKey(const Key('pdf-range-last')), '2');
      await press(tester, 'Переместить страницы');
      expect(backend.requests.last['action'], isNot('move_to'));
      await tester.enterText(find.byKey(const Key('pdf-range-last')), '1');
      await press(tester, 'Переместить страницы');
      expect(backend.viewed!['pages'][2]['rotation'], 90);
      expect(tester.takeException(), isNull);
    },
  );
}
