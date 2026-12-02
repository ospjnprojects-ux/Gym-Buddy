// Golden images of Settings > MENU (ADDENDUM F2), light + dark, real fonts
// (Roboto + Nirmala UI for Telugu) and the REAL bundled assets. Regenerate:
//   flutter test --update-goldens test/menu_golden_test.dart
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/menu/menu_catalog.dart';
import 'package:gymbuddy/menu/menu_screen.dart';

import 'food_ui_fakes.dart' show shotKey, uiApp;
import 'menu_fakes.dart';
import 'today_golden_test.dart' show loadRealFonts;

late Directory _tmp;
late String _photo;

void _size(WidgetTester t, {double h = 780}) {
  t.view.physicalSize = Size(360, h) * 2;
  t.view.devicePixelRatio = 2;
  addTearDown(t.view.reset);
}

String _n(String name, Brightness b) => b == Brightness.dark ? '${name}_dark' : name;

Future<void> _match(String name) => expectLater(find.byKey(shotKey), matchesGoldenFile('goldens/menu_$name.png'));

/// A small drawn 'milk pouch' PNG as the product photo.
Future<String> _drawPhoto(String dir) async {
  final rec = ui.PictureRecorder();
  final c = Canvas(rec);
  c.drawRect(const Rect.fromLTWH(0, 0, 160, 160), Paint()..color = const Color(0xFFEDEAE4));
  c.drawRRect(RRect.fromLTRBR(40, 20, 120, 150, const Radius.circular(18)), Paint()..color = const Color(0xFFFFFFFF));
  c.drawRect(const Rect.fromLTWH(40, 60, 80, 40), Paint()..color = const Color(0xFF1565C0));
  c.drawCircle(const Offset(80, 120), 10, Paint()..color = const Color(0xFFE53935));
  final img = await rec.endRecording().toImage(160, 160);
  final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
  final f = File('$dir/milk.png')..writeAsBytesSync(bytes!.buffer.asUint8List());
  return f.path;
}

/// Lets real file I/O and image decoding finish (Image.file).
Future<void> _settleImages(WidgetTester t) async {
  for (var i = 0; i < 6; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
    await t.pump();
  }
  await t.pumpAndSettle();
}

MenuCatalog _catalog({MenuGroupStore? store}) => fakeCatalog(
  logged: [eaten('Aloo paratha', kcal: 290), eaten('Aloo paratha', date: '2026-11-04'), eaten('Rice')],
  products: [product('8901262010016', 'Aavin Milk', brand: 'Aavin', kcal: 58), product('8901058000016', 'Act II Popcorn')],
  photos: {'8901262010016': _photo},
  store: store,
);

void main() {
  setUpAll(() async {
    await loadRealFonts();
    _tmp = Directory.systemTemp.createTempSync('menu_golden_');
    _photo = await _drawPhoto(_tmp.path);
  });
  tearDownAll(() {
    try {
      _tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  for (final b in Brightness.values) {
    testWidgets('menu list (${b.name})', (tester) async {
      _size(tester);
      await tester.pumpWidget(uiApp(MenuScreen(catalog: _catalog()), brightness: b));
      await tester.pumpAndSettle();
      await _settleImages(tester);
      await _match(_n('list', b));
    });

    testWidgets('dish facts (${b.name})', (tester) async {
      _size(tester, h: 900);
      await tester.pumpWidget(uiApp(MenuScreen(catalog: _catalog()), brightness: b));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('menu-search')), 'pachi pulusu');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('menu-item-dish:pachipulusu')));
      await tester.pumpAndSettle();
      await _match(_n('dish_facts', b));
    });
  }

  testWidgets('search in Telugu with groups chosen (dark)', (tester) async {
    _size(tester);
    final store = MemoryMenuGroupStore({'dish:pappu': 'solid', 'dish:tomato_pappu': 'solid', 'dish:mudda_pappu': 'liquid'});
    await tester.pumpWidget(uiApp(MenuScreen(catalog: _catalog(store: store)), brightness: Brightness.dark));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('menu-search')), 'పప్పు');
    await tester.pumpAndSettle();
    await _match('search_telugu_dark');
  });

  testWidgets('group picker sheet', (tester) async {
    _size(tester);
    final store = MemoryMenuGroupStore({'ingredient:rice': 'solid'});
    await tester.pumpWidget(uiApp(MenuScreen(catalog: _catalog(store: store))));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('menu-search')), 'biyyam');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('menu-group-ingredient:rice')));
    await tester.pumpAndSettle();
    await _match('group_sheet');
  });

  testWidgets('empty group (light)', (tester) async {
    _size(tester);
    await tester.pumpWidget(uiApp(MenuScreen(catalog: _catalog())));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('menu-chip-solid')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('menu-chip-solid')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('menu-empty')), findsOneWidget);
    await _match('empty_group');
  });

  testWidgets('product facts with photo', (tester) async {
    _size(tester, h: 900);
    await tester.pumpWidget(uiApp(MenuScreen(catalog: _catalog())));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('menu-search')), 'aavin');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('menu-item-product:8901262010016')));
    await tester.pumpAndSettle();
    await _settleImages(tester);
    await _match('product_facts');
  });
}
