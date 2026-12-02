// Golden images of the G1-B food flow, light + dark, real fonts: the scan
// tray of a known product (clean picture, per 100 / per pack, allergens,
// portion chips, Log), the crosscheck page on a RECORDED label (the photo is
// drawn from the recorded OCR boxes, so the highlight sits on real
// positions), the add-food sheet and the portion step of a drink (ml = g,
// approximate). Regenerate:
//   flutter test --update-goldens test/g1b_golden_test.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/food_flow/add_food_sheet.dart';
import 'package:gymbuddy/food_flow/crosscheck.dart';
import 'package:gymbuddy/food_flow/portion.dart';
import 'package:gymbuddy/food_flow/portion_memory.dart';
import 'package:gymbuddy/food_flow/portion_step.dart';
import 'package:gymbuddy/food_flow/scan_tray.dart';
import 'package:gymbuddy/food_model.dart';
import 'package:gymbuddy/label_read/label_read.dart';
import 'package:gymbuddy/label_ui/label_review.dart' show ReviewPhoto;
import 'package:gymbuddy/label_ui/label_values.dart';
import 'package:gymbuddy/menu/menu_catalog.dart';
import 'package:gymbuddy/product_store.dart';

import 'g1b_model_test.dart' show chips;
import 'label_ui_logic_test.dart' show recordedOcr;
import 'label_ui_widget_test.dart' show precacheImages, renderCutout, renderLabelPhoto;
import 'menu_fakes.dart';
import 'today_fakes.dart' show goldenTheme;
import 'today_golden_test.dart' show loadRealFonts;

late Directory tmp;

void phone(WidgetTester t, {double h = 800}) {
  t.view.physicalSize = Size(360, h) * 2;
  t.view.devicePixelRatio = 2;
  addTearDown(t.view.reset);
}

Widget host(Brightness b, Future<void> Function(BuildContext) open) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: goldenTheme(b),
  home: Builder(
    builder: (ctx) => Scaffold(
      body: Center(child: TextButton(onPressed: () => open(ctx), child: const Text('go'))),
    ),
  ),
);

void main() {
  setUpAll(loadRealFonts);
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('gb_g1b_g_');
    ProductStore.dirOverride = tmp.path;
    PortionMemory.instance = PortionMemory(store: MemoryPortionStore());
    foodFlowClock = () => DateTime(2026, 11, 7, 13, 5); // lunch
  });
  tearDown(() {
    ProductStore.dirOverride = null;
    PortionMemory.resetForTests();
    foodFlowClock = DateTime.now;
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  for (final b in Brightness.values) {
    final suffix = b == Brightness.dark ? '_dark' : '';

    testWidgets('scan tray of a known product (${b.name})', (tester) async {
      phone(tester, h: 860);
      File('${tmp.path}/p.jpg').writeAsBytesSync([0]);
      File('${tmp.path}/p_clean.webp').writeAsBytesSync((await tester.runAsync(renderCutout))!);
      final p = chips()
        ..photos['product'] = 'p.jpg'
        ..ingredientsText = 'Potato, palm oil, spices, salt. Contains: milk.';
      await tester.pumpWidget(
        host(
          b,
          (c) => showScanTray(
            c,
            p.barcode,
            date: '2026-11-07',
            lookup: (_) async => (status: OffStatus.found, product: p, origin: LookupOrigin.cache),
            labels: (_) async => null,
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      await precacheImages(tester);
      await tester.pumpAndSettle();
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/g1b_tray$suffix.png'));
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets('crosscheck on a recorded label (${b.name})', (tester) async {
      phone(tester);
      final ocr = recordedOcr('8906144570510_nutrition');
      final file = File('${tmp.path}/n.png');
      file.writeAsBytesSync((await tester.runAsync(() => renderLabelPhoto(ocr)))!);
      final p = OffProduct(
        barcode: '8906144570510',
        name: 'Coolberg Cranberry',
        kcal100: 36.8,
        carbs100: 9.2,
        protein100: 0,
        fat100: 0,
        photos: {'nutrition': 'n.png'},
      );
      final data = CrosscheckData(
        draft: draftFrom(readLabel(ocr.boxes), product: p),
        photos: [ReviewPhoto(file: file, ocr: ocr)],
        names: const ['8906144570510_nutrition_1.png'],
      );
      await tester.pumpWidget(host(b, (c) => showCrosscheck(c, p, load: (_) async => data)));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      await precacheImages(tester);
      await tester.pumpAndSettle();
      await expectLater(find.byType(CrosscheckScreen), matchesGoldenFile('goldens/g1b_crosscheck$suffix.png'));
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets('add-food sheet (${b.name})', (tester) async {
      phone(tester);
      final items = buildMenuItems(
        ingredients: MenuAssets.load().repo.all.take(12),
        products: [chips()],
        logged: [eaten('Idli', kcal: 180, qty: '3')],
      );
      final data = AddFoodData(
        recents: [
          FoodEntry(date: '2026-11-06', time: '08:00', name: 'Idli', quantity: '3', calories: 180),
          FoodEntry(date: '2026-11-05', time: '13:00', name: 'Curd rice', quantity: '1 bowl', calories: 250),
        ],
        menu: MenuData(groups: [MenuGroup.unsorted], items: items, fileAssignments: const {}, userChoices: const {}),
      );
      await tester.pumpWidget(host(b, (c) => showAddFoodSheet(c, load: () async => data)));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/g1b_add$suffix.png'));
    });

    testWidgets('portion step of a drink, custom amount (${b.name})', (tester) async {
      phone(tester, h: 700);
      final drink = OffProduct(
        barcode: '8906144570510',
        name: 'Coolberg Cranberry',
        kcal100: 36.8,
        carbs100: 9.2,
        protein100: 0,
        fat100: 0,
        packG: 330,
        packUnit: 'ml',
        more: {'sugars': 9, 'salt': 0.01},
      );
      final c = FoodChoice.product(drink);
      await PortionMemory.instance.remember(c.memoryKey, gramsPortion(c, 250));
      await tester.pumpWidget(host(b, (ctx) => showPortionSheet(ctx, c, date: '2026-11-07')));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/g1b_portion$suffix.png'));
    });
  }
}
