// ADDENDUM G1-B UI: the scan tray (known product, never the edit form by
// itself; Edit / Crosscheck at the top; portion chips + custom slider with
// live kcal; Log), the crosscheck page (zoomed photo, highlighted boxes, OCR
// text, parsed value, This is right / Type the real value), the add-food
// sheet (search focused, scanner INSIDE the field, recents, Menu, one tap to
// the portion step, 'Add a new food' last), the Diet round + button and the
// Menu's eat button. No database: every source is a fake.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/diet_screen.dart';
import 'package:gymbuddy/food_flow/add_food_sheet.dart';
import 'package:gymbuddy/food_flow/crosscheck.dart';
import 'package:gymbuddy/food_flow/food_flow.dart';
import 'package:gymbuddy/food_flow/portion_memory.dart';
import 'package:gymbuddy/food_flow/scan_tray.dart';
import 'package:gymbuddy/food_model.dart';
import 'package:gymbuddy/guided_capture.dart' show GuidedResult;
import 'package:gymbuddy/label_read/label_read.dart';
import 'package:gymbuddy/label_ui/label_review.dart' show OcrHighlightPainter, ReviewPhoto;
import 'package:gymbuddy/label_ui/label_store.dart';
import 'package:gymbuddy/label_ui/label_values.dart';
import 'package:gymbuddy/menu/menu_catalog.dart';
import 'package:gymbuddy/menu/menu_screen.dart';
import 'package:gymbuddy/native/native_label.dart' show OcrResult;
import 'package:gymbuddy/product_store.dart';

import 'g1b_model_test.dart' show chips;
import 'label_ui_logic_test.dart' show table;
import 'menu_fakes.dart';
import 'test_support.dart' show settleReal;

void phone(WidgetTester t, {double h = 800}) {
  t.view.physicalSize = Size(360, h) * 2;
  t.view.devicePixelRatio = 2;
  addTearDown(t.view.reset);
}

ChainResult found(OffProduct p) => (status: OffStatus.found, product: p, origin: LookupOrigin.cache);

/// A page with a button that runs [action]; the result lands in [out].
Widget host<T>(Future<T> Function(BuildContext) action, void Function(T) out, {ThemeData? theme}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: theme,
  home: Builder(
    builder: (ctx) => Scaffold(
      body: Center(
        child: TextButton(onPressed: () async => out(await action(ctx)), child: const Text('go')),
      ),
    ),
  ),
);

late Directory tmp;

void main() {
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('gb_g1b_ui_');
    ProductStore.dirOverride = tmp.path;
    PortionMemory.instance = PortionMemory(store: MemoryPortionStore());
  });
  tearDown(() {
    ProductStore.dirOverride = null;
    PortionMemory.resetForTests();
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('scan tray', () {
    Future<TrayResult?> Function(BuildContext) tray(
      OffProduct? p, {
      List<String>? edits,
      List<String>? crosschecks,
      PortionMemory? memory,
    }) =>
        (ctx) => showScanTray(
          ctx,
          p?.barcode ?? '123',
          date: '2026-11-07',
          lookup: (_) async =>
              p == null ? (status: OffStatus.notFound, product: null, origin: LookupOrigin.none) : found(p),
          labels: (_) async => null,
          edit: (c, b) async {
            edits?.add(b);
            return null as GuidedResult?;
          },
          crosscheck: (c, prod) async {
            crosschecks?.add(prod.barcode);
            return false;
          },
          memory: memory,
        );

    testWidgets('known product: details, Edit/Crosscheck on top, portion chips, live kcal, Log', (tester) async {
      phone(tester);
      TrayResult? r;
      final edits = <String>[], cross = <String>[];
      final p = chips()..ingredientsText = 'Potato, oil, salt. Contains: milk.';
      await tester.pumpWidget(host((c) => tray(p, edits: edits, crosschecks: cross)(c), (v) => r = v));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('scan-tray')), findsOneWidget);
      expect(find.byKey(const ValueKey('food-name')), findsNothing, reason: 'never the edit form by itself');
      expect(find.byKey(const ValueKey('guided-status')), findsNothing);
      expect(find.text('Masala chips'), findsOneWidget);
      expect(find.text('Pack 52 g'), findsOneWidget);
      expect(find.text('Contains: milk'), findsOneWidget);
      // the top buttons are above the product name
      final edit = tester.getRect(find.byKey(const ValueKey('tray-edit')));
      expect(edit.bottom, lessThan(tester.getRect(find.byKey(const ValueKey('tray-name'))).top));
      expect(tester.getRect(find.byKey(const ValueKey('tray-crosscheck'))).top, edit.top);
      // a 52 g pack starts on Whole pack: 540 kcal/100 g x 0.52
      Text kcal() => tester.widget<Text>(find.byKey(const ValueKey('portion-kcal')));
      expect(kcal().data, '281 kcal');
      await tester.ensureVisible(find.byKey(const ValueKey('portion-half')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('portion-half')));
      await tester.pump();
      expect(kcal().data, '140 kcal');
      await tester.ensureVisible(find.byKey(const ValueKey('portion-quarter')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('portion-quarter')));
      await tester.pump();
      expect(kcal().data, '70 kcal');
      // custom: the slider and the stepper (+5 g)
      await tester.ensureVisible(find.byKey(const ValueKey('portion-custom')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('portion-custom')));
      await tester.pump();
      expect(find.byKey(const ValueKey('portion-slider')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('portion-grams')));
      await tester.tap(find.descendant(of: find.byKey(const ValueKey('portion-grams')), matching: find.byIcon(Icons.add)));
      await tester.pump();
      expect(tester.widget<Text>(find.byKey(const ValueKey('portion-label'))).data, '18 g');
      // the buttons
      await tester.ensureVisible(find.byKey(const ValueKey('tray-edit')));
      await tester.tap(find.byKey(const ValueKey('tray-crosscheck')));
      await tester.pumpAndSettle();
      expect(cross, [p.barcode]);
      await tester.ensureVisible(find.byKey(const ValueKey('portion-half')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('portion-half')));
      await tester.pump();
      await tester.ensureVisible(find.byKey(const ValueKey('tray-log')));
      await tester.tap(find.byKey(const ValueKey('tray-log')));
      await tester.pumpAndSettle();
      final e = (r! as TrayLogged).entry;
      expect(e.calories, 140);
      expect(e.grams, 26);
      expect(e.portion!.kind, 'fraction');
      expect(e.quantity, '1/2 pack (26 g)');
      // remembered for next time
      expect(await PortionMemory.instance.last('barcode:${p.barcode}'), e.portion);
      expect(edits, isEmpty);
    });

    testWidgets('the remembered portion is where the tray starts', (tester) async {
      phone(tester);
      final p = chips();
      await PortionMemory.instance.remember('barcode:${p.barcode}', FoodPortion(kind: 'serving', value: 1, packG: 52));
      await tester.pumpWidget(host((c) => tray(p)(c), (_) {}));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(tester.widget<ChoiceChip>(find.byKey(const ValueKey('portion-serving'))).selected, isTrue);
      expect(tester.widget<Text>(find.byKey(const ValueKey('portion-kcal'))).data, '140 kcal');
    });

    testWidgets('Edit opens the guided capture only when tapped', (tester) async {
      phone(tester);
      final edits = <String>[];
      await tester.pumpWidget(host((c) => tray(chips(), edits: edits)(c), (_) {}));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(edits, isEmpty);
      await tester.tap(find.byKey(const ValueKey('tray-edit')));
      await tester.pumpAndSettle();
      expect(edits, ['8901491101837']);
      expect(find.byKey(const ValueKey('scan-tray')), findsOneWidget, reason: 'back on the tray after editing');
    });

    testWidgets('unknown product or no calories: the tray steps aside for the guided capture', (tester) async {
      phone(tester);
      TrayResult? r;
      await tester.pumpWidget(host((c) => tray(null)(c), (v) => r = v));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(r, isA<TrayUnknown>());
      r = null;
      await tester.pumpWidget(host((c) => tray(OffProduct(barcode: '77', name: 'No kcal'))(c), (v) => r = v));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(r, isA<TrayUnknown>());
    });
  });

  group('crosscheck', () {
    final boxes = table(
      [('Energy', '452 kcal'), ('Protein', '6.2 g'), ('Carbohydrate', '60 g'), ('Fat', '20 g')],
      after: ['Ingredients: Wheat flour, sugar, palm oil.', 'Contains: wheat'],
    );
    OffProduct prod() => OffProduct(
      barcode: '8906144570510',
      name: 'Biscuit',
      kcal100: 452,
      protein100: 6.2,
      carbs100: 60,
      fat100: 20,
      photos: {'nutrition': 'n.jpg'},
    );
    CrosscheckData data(OffProduct p) => CrosscheckData(
      draft: draftFrom(readLabel(boxes), product: p),
      photos: [ReviewPhoto(file: File('${tmp.path}/n.jpg'), ocr: OcrResult(width: 600, height: 800, boxes: boxes))],
      names: const ['8906144570510_nutrition_1.jpg'],
    );

    testWidgets('zooms onto the exact boxes, shows OCR text and parsed value; This is right / Type the real value', (
      tester,
    ) async {
      phone(tester);
      final saved = <OffProduct>[];
      bool? changed;
      await tester.pumpWidget(
        host(
          (c) => showCrosscheck(c, prod(), load: (p) async => data(p), save: (p) async => saved.add(p.copy())),
          (v) => changed = v,
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(find.text('Crosscheck'), findsOneWidget);
      // Energy first: its boxes highlighted, the photo zoomed in
      OcrHighlightPainter painter() =>
          tester.widget<CustomPaint>(find.byKey(const ValueKey('crosscheck-highlight'))).painter! as OcrHighlightPainter;
      expect(painter().selected.map((b) => b.text), containsAll(['Energy', '452 kcal']));
      final zoom = tester.widget<InteractiveViewer>(find.byKey(const ValueKey('crosscheck-photo'))).transformationController!;
      expect(zoom.value.getMaxScaleOnAxis(), greaterThan(1.5));
      expect(tester.widget<Text>(find.byKey(const ValueKey('crosscheck-ocr'))).data, contains('452 kcal'));
      expect(tester.widget<Text>(find.byKey(const ValueKey('crosscheck-parsed'))).data, '452 kcal');
      // This is right -> stored as confirmed, no correction, on to Protein
      await tester.tap(find.byKey(const ValueKey('crosscheck-right')));
      await settleReal(tester, done: () => painter().selected.any((b) => b.text == 'Protein'));
      final rec = await tester.runAsync(() => LabelStore.load('8906144570510'));
      expect(rec!.confirmedValues['energy_kcal'], 452);
      expect(rec.corrections, isEmpty);
      // Type the real value for protein: 6.8
      await tester.tap(find.byKey(const ValueKey('crosscheck-type')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('number-input')), '6.8');
      await tester.tap(find.byKey(const ValueKey('number-ok')));
      await settleReal(tester, done: () => saved.isNotEmpty);
      expect(saved.single.protein100, 6.8);
      expect(saved.single.source, productSourceUser);
      expect(saved.single.shareState, sharePending);
      final rec2 = await tester.runAsync(() => LabelStore.load('8906144570510'));
      expect(rec2!.confirmedValues['protein_g'], 6.8);
      expect(rec2.corrections.single['read'], 6.2);
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(changed, isTrue);
    });

    testWidgets('no label photo: a plain sentence, no buttons', (tester) async {
      phone(tester);
      await tester.pumpWidget(
        host((c) => showCrosscheck(c, OffProduct(barcode: '1', kcal100: 10), load: (_) async => null), (_) {}),
      );
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('crosscheck-empty')), findsOneWidget);
      expect(find.byKey(const ValueKey('crosscheck-right')), findsNothing);
    });
  });

  group('add food', () {
    AddFoodData sample() {
      final p = chips();
      final items = buildMenuItems(
        ingredients: MenuAssets.load().repo.all.take(20),
        products: [p],
        logged: [eaten('Idli', kcal: 180, qty: '3')],
      );
      return AddFoodData(
        recents: [
          FoodEntry(date: '2026-11-06', time: '08:00', name: 'Idli', quantity: '3', calories: 180, carbsG: 36),
          FoodEntry(date: '2026-11-05', time: '13:00', name: 'Curd rice', quantity: '1 bowl', calories: 250),
        ],
        menu: MenuData(groups: [MenuGroup.unsorted], items: items, fileAssignments: const {}, userChoices: const {}),
      );
    }

    testWidgets('search focused, scanner inside the field, recents first, the form last', (tester) async {
      phone(tester);
      AddPick? r;
      await tester.pumpWidget(host((c) => showAddFoodSheet(c, load: () async => sample()), (v) => r = v));
      await tester.tap(find.text('go'));
      await settleReal(tester, done: () => find.byKey(const ValueKey('add-list')).evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      final field = tester.widget<TextField>(find.byKey(const ValueKey('add-search')));
      expect(field.autofocus, isTrue);
      expect(find.descendant(of: find.byKey(const ValueKey('add-search')), matching: find.byKey(const ValueKey('add-scan'))), findsOneWidget);
      expect(find.text('Recent'), findsOneWidget);
      expect(find.byKey(const ValueKey('add-recent-idli')), findsOneWidget);
      // search narrows; 'Add a new food' stays the last row
      await tester.enterText(find.byKey(const ValueKey('add-search')), 'chips');
      await tester.pump();
      expect(find.byKey(const ValueKey('add-menu-product:8901491101837')), findsOneWidget);
      expect(find.byKey(const ValueKey('add-recent-idli')), findsNothing);
      final rows = tester.widgetList<ListTile>(find.descendant(of: find.byKey(const ValueKey('add-list')), matching: find.byType(ListTile)));
      expect(rows.last.key, const ValueKey('add-new'));
      // one tap = a choice for the portion step
      await tester.tap(find.byKey(const ValueKey('add-menu-product:8901491101837')));
      await tester.pumpAndSettle();
      expect((r! as AddPickChoice).choice.packG, 52);
    });

    testWidgets('scanner icon and the form are picks too', (tester) async {
      phone(tester);
      AddPick? r;
      await tester.pumpWidget(host((c) => showAddFoodSheet(c, load: () async => sample()), (v) => r = v));
      await tester.tap(find.text('go'));
      await settleReal(tester, done: () => find.byKey(const ValueKey('add-list')).evaluate().isNotEmpty);
      await tester.tap(find.byKey(const ValueKey('add-scan')));
      await tester.pumpAndSettle();
      expect(r, isA<AddPickScan>());
      await tester.tap(find.text('go'));
      await settleReal(tester, done: () => find.byKey(const ValueKey('add-list')).evaluate().isNotEmpty);
      await tester.enterText(find.byKey(const ValueKey('add-search')), 'Pesarattu');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('add-new')));
      await tester.pumpAndSettle();
      expect((r! as AddPickNew).name, 'Pesarattu');
    });

    testWidgets('a recent food: one tap -> portion step (1x / 2x) -> Log', (tester) async {
      phone(tester);
      FoodEntry? r;
      await tester.pumpWidget(host((c) => openAddFood(c, date: '2026-11-07', load: () async => sample()), (v) => r = v));
      await tester.tap(find.text('go'));
      await settleReal(tester, done: () => find.byKey(const ValueKey('add-list')).evaluate().isNotEmpty);
      await tester.tap(find.byKey(const ValueKey('add-recent-idli')));
      await settleReal(tester, done: () => find.byKey(const ValueKey('portion-log')).evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('portion-title')), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const ValueKey('portion-kcal'))).data, '180 kcal');
      await tester.ensureVisible(find.byKey(const ValueKey('portion-unit-2')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('portion-unit-2')));
      await tester.pump();
      expect(tester.widget<Text>(find.byKey(const ValueKey('portion-kcal'))).data, '360 kcal');
      await tester.tap(find.byKey(const ValueKey('meal-breakfast')));
      await tester.tap(find.byKey(const ValueKey('portion-log')));
      await settleReal(tester, done: () => r != null);
      expect(r!.name, 'Idli');
      expect(r!.calories, 360);
      expect(r!.carbsG, 72);
      expect(r!.meal, 'breakfast');
      expect(r!.date, '2026-11-07');
      expect(r!.portion!.basis, 'perserving');
      expect(await PortionMemory.instance.last('name:idli'), r!.portion);
    });
  });

  testWidgets('Diet: a small round + at the bottom right, no separate scan button ', (tester) async {
    phone(tester);
    await tester.pumpWidget(const MaterialApp(home: DietScreen()));
    await tester.pumpAndSettle();
    final fab = find.byKey(const ValueKey('diet-add'));
    expect(tester.widget(fab), isA<FloatingActionButton>());
    expect(tester.widget<FloatingActionButton>(fab).shape, const CircleBorder());
    final rect = tester.getRect(fab);
    expect(rect.right, greaterThan(300));
    expect(rect.bottom, greaterThan(700));
    expect(rect.width, lessThanOrEqualTo(64));
    expect(find.byTooltip('Scan barcode'), findsNothing);
  });

  testWidgets('Menu rows link to the same eat (portion) sheet', (tester) async {
    phone(tester);
    final cat = fakeCatalog(products: [product('8901491101837', 'Masala chips', kcal: 540)]);
    await tester.pumpWidget(MaterialApp(home: MenuScreen(catalog: cat, recents: () async => const [])));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('menu-search')), 'masala chips');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('menu-eat-product:8901491101837')));
    await settleReal(tester, done: () => find.byKey(const ValueKey('portion-log')).evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('portion-title')), findsOneWidget);
    expect(find.text('Masala chips'), findsWidgets);
  });
}
