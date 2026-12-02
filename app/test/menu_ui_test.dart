// Settings > MENU screen (ADDENDUM F2): list + counts, search in English and
// Telugu, group chips (shared HChips row), the group picker (user choice kept,
// 'Back to the default'), facts for every kind and the Settings entry.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/food_ui/facts_screen.dart';
import 'package:gymbuddy/h_chips.dart';
import 'package:gymbuddy/menu/menu_catalog.dart';
import 'package:gymbuddy/menu/menu_entry.dart';
import 'package:gymbuddy/menu/menu_item_screen.dart';
import 'package:gymbuddy/menu/menu_screen.dart';

import 'food_ui_fakes.dart' show uiApp;
import 'menu_fakes.dart';
import 'today_golden_test.dart' show loadRealFonts;

void _size(WidgetTester t) {
  t.view.physicalSize = const Size(360, 780) * 2;
  t.view.devicePixelRatio = 2;
  addTearDown(t.view.reset);
}

Future<void> _search(WidgetTester t, String q) async {
  await t.enterText(find.byKey(const ValueKey('menu-search')), q);
  await t.pumpAndSettle();
}

String _chipText(WidgetTester t, String id) => t
    .widgetList<Text>(find.descendant(of: find.byKey(ValueKey('menu-chip-$id')), matching: find.byType(Text)))
    .map((w) => w.data)
    .join(' ');

void main() {
  // Real fonts: the test font (Ahem) is much wider than Roboto and would make
  // the existing fact page overflow at phone width.
  setUpAll(loadRealFonts);

  testWidgets('lists every source with counts; chips in one HChips row; all Unsorted', (tester) async {
    _size(tester);
    await tester.pumpWidget(
      uiApp(MenuScreen(catalog: fakeCatalog(logged: [eaten('Eggs')], products: [product('8901262010016', 'Amul Taaza')]))),
    );
    await tester.pumpAndSettle();
    expect(find.text('209 foods · 184 ingredients · 23 dishes to define · 1 logged · 1 products'), findsOneWidget);
    expect(find.byType(HChips), findsOneWidget);
    expect(find.descendant(of: find.byType(HChips), matching: find.byType(ChoiceChip)), findsNWidgets(7));
    expect(_chipText(tester, 'all'), 'All 209');
    expect(_chipText(tester, 'unsorted'), contains('Unsorted'));
    expect(_chipText(tester, 'unsorted'), endsWith('209'));
    expect(_chipText(tester, 'solid'), endsWith('0'));
    // The search field and chips sit below the list (thumb zone).
    expect(tester.getTopLeft(find.byKey(const ValueKey('menu-search'))).dy, greaterThan(600));
    expect(tester.getTopLeft(find.byType(HChips)).dy, greaterThan(tester.getTopLeft(find.byKey(const ValueKey('menu-list'))).dy));
  });

  testWidgets('search in English, Telugu script and transliteration; empty group message', (tester) async {
    _size(tester);
    await tester.pumpWidget(uiApp(MenuScreen(catalog: fakeCatalog())));
    await tester.pumpAndSettle();
    await _search(tester, 'దోసె');
    expect(find.byKey(const ValueKey('menu-item-dish:dosa')), findsOneWidget);
    await _search(tester, 'biyyam');
    expect(find.byKey(const ValueKey('menu-item-ingredient:rice')), findsOneWidget);
    expect(find.textContaining('బియ్యం  biyyam'), findsOneWidget);
    expect(_chipText(tester, 'all'), 'All 2'); // rice (biyyam) + sago (saggubiyyam)
    await _search(tester, 'qqqq');
    expect(find.text('No food matches. Try English, Telugu or the transliteration.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('menu-search-clear')));
    await tester.pumpAndSettle();
    // The chip row scrolls sideways: bring the chip into view first.
    await tester.ensureVisible(find.byKey(const ValueKey('menu-chip-solid')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('menu-chip-solid')));
    await tester.pumpAndSettle();
    expect(find.text('Nothing in Solid yet. Tap the group on any food to move it here.'), findsOneWidget);
  });

  testWidgets('the group button moves an item; the choice is stored; Back to the default', (tester) async {
    _size(tester);
    final store = MemoryMenuGroupStore();
    await tester.pumpWidget(uiApp(MenuScreen(catalog: fakeCatalog(store: store))));
    await tester.pumpAndSettle();
    await _search(tester, 'biyyam');
    final button = find.byKey(const ValueKey('menu-group-ingredient:rice'));
    expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('menu-group-sheet')), findsOneWidget);
    expect(find.byKey(const ValueKey('menu-pick-default')), findsNothing); // nothing chosen yet
    await tester.tap(find.byKey(const ValueKey('menu-pick-liquid')));
    await tester.pumpAndSettle();
    expect(store.data, {'ingredient:rice': 'liquid'});
    expect(find.descendant(of: button, matching: find.text('Liquid')), findsOneWidget);
    expect(_chipText(tester, 'liquid'), endsWith('1'));

    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('menu-pick-default')));
    await tester.pumpAndSettle();
    expect(store.data, isEmpty);
    expect(find.descendant(of: button, matching: find.text('Unsorted')), findsOneWidget);
  });

  testWidgets('tapping an ingredient opens its existing fact page', (tester) async {
    _size(tester);
    await tester.pumpWidget(uiApp(MenuScreen(catalog: fakeCatalog())));
    await tester.pumpAndSettle();
    await _search(tester, 'biyyam');
    await tester.tap(find.text('Rice'));
    await tester.pumpAndSettle();
    expect(find.byType(FactDetailScreen), findsOneWidget);
    expect(find.byKey(const ValueKey('fact-telugu')), findsOneWidget);
  });

  testWidgets('a dish opens its facts: draft recipe, key ingredients link to their facts, change group', (tester) async {
    _size(tester);
    final store = MemoryMenuGroupStore();
    await tester.pumpWidget(uiApp(MenuScreen(catalog: fakeCatalog(store: store))));
    await tester.pumpAndSettle();
    await _search(tester, 'pachi pulusu');
    await tester.tap(find.byKey(const ValueKey('menu-item-dish:pachipulusu')));
    await tester.pumpAndSettle();
    expect(find.byType(MenuItemFactsScreen), findsOneWidget);
    expect(find.byKey(const ValueKey('menu-facts-recipe')), findsOneWidget);
    expect(find.byKey(const ValueKey('menu-facts-draft')), findsOneWidget);
    expect(find.text('పచ్చిపులుసు'), findsOneWidget);

    await tester.scrollUntilVisible(find.byKey(const ValueKey('menu-facts-change-group')), 200);
    await tester.ensureVisible(find.byKey(const ValueKey('menu-facts-change-group')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('menu-facts-change-group')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('menu-pick-sweet')));
    await tester.pumpAndSettle();
    expect(store.data, {'dish:pachipulusu': 'sweet'});
    expect(find.descendant(of: find.byKey(const ValueKey('menu-facts-group')), matching: find.textContaining('Sweet')), findsOneWidget);

    await tester.scrollUntilVisible(find.byKey(const ValueKey('menu-facts-ing-tamarind')), -200);
    await tester.ensureVisible(find.byKey(const ValueKey('menu-facts-ing-tamarind')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('menu-facts-ing-tamarind')));
    await tester.pumpAndSettle();
    expect(find.byType(FactDetailScreen), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    // Back on the list: the row shows the new group.
    expect(
      find.descendant(of: find.byKey(const ValueKey('menu-group-dish:pachipulusu')), matching: find.text('Sweet')),
      findsOneWidget,
    );
  });

  testWidgets('a logged food and a scanned product open their facts', (tester) async {
    _size(tester);
    await tester.pumpWidget(
      uiApp(
        MenuScreen(
          catalog: fakeCatalog(
            logged: [eaten('Eggs', qty: '2 pieces', kcal: 150), eaten('Eggs', date: '2026-11-01')],
            products: [product('8901262010016', 'Amul Taaza', brand: 'Amul', kcal: 58)],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _search(tester, 'eggs');
    expect(find.text('Logged food · 2x'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('menu-item-food:eggs')));
    await tester.pumpAndSettle();
    expect(find.text('2 times in Diet'), findsOneWidget);
    expect(find.text('2026-11-03'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await _search(tester, 'amul');
    await tester.tap(find.byKey(const ValueKey('menu-item-product:8901262010016')));
    await tester.pumpAndSettle();
    expect(find.text('8901262010016'), findsOneWidget);
    expect(find.textContaining('Energy 58 kcal'), findsOneWidget);
  });

  testWidgets('a product photo that cannot be read falls back to the icon', (tester) async {
    _size(tester);
    await tester.pumpWidget(
      uiApp(
        MenuScreen(
          catalog: fakeCatalog(products: [product('8901262010016', 'Amul Taaza')], photos: {'8901262010016': '/no/such/file.jpg'}),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _search(tester, 'amul');
    expect(find.byKey(const ValueKey('menu-photo-8901262010016')), findsOneWidget);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byIcon(Icons.qr_code_2), findsOneWidget);
  });

  testWidgets('a broken source shows a plain problem line, the rest still lists', (tester) async {
    _size(tester);
    await tester.pumpWidget(uiApp(MenuScreen(catalog: fakeCatalog(loggedFails: true))));
    await tester.pumpAndSettle();
    expect(find.text('Your logged foods could not be read.'), findsOneWidget);
    expect(find.textContaining('207 foods'), findsOneWidget);
  });

  testWidgets('Settings has a Menu entry that opens the Menu', (tester) async {
    await tester.pumpWidget(uiApp(const Scaffold(body: MenuSettingsEntry())));
    expect(find.text('Menu'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('settings-menu')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(MenuScreen), findsOneWidget);
    // The Settings list holds the entry (one line in screens.dart).
    expect(File('lib/screens.dart').readAsStringSync(), contains('const MenuSettingsEntry()'));
  });

  test('lib/menu: no Wrap chip groups, no haptics', () {
    for (final f in Directory('lib/menu').listSync().whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final s = f.readAsStringSync();
      expect(RegExp(r'\bWrap\(').hasMatch(s), isFalse, reason: f.path);
      expect(RegExp(r'HapticFeedback|Haptics\.|vibrate').hasMatch(s), isFalse, reason: f.path);
    }
  });
}
