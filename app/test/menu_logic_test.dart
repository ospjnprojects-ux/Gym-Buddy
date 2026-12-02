// Settings > MENU logic (ADDENDUM F2): the two data files, the item list from
// every source, group resolution (user > file > unsorted), search, counts,
// tolerance of missing/broken data and the per-user store with migrations.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/db.dart' show Scope;
import 'package:gymbuddy/food_model.dart';
import 'package:gymbuddy/menu/menu_catalog.dart';
import 'package:gymbuddy/product_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'menu_fakes.dart';

void main() {
  late MenuAssets a;
  setUpAll(() => a = MenuAssets.load());

  group('menu_groups.json', () {
    test('the shipped file: unsorted first, then solid, liquid, sweet, sugar, junk food; Telugu names', () {
      final g = parseMenuGroups(a.texts[menuGroupsAsset]);
      expect(g.map((x) => x.id), ['unsorted', 'solid', 'liquid', 'sweet', 'sugar', 'junk_food']);
      expect(g.map((x) => x.nameEn), ['Unsorted', 'Solid', 'Liquid', 'Sweet', 'Sugar', 'Junk food']);
      expect(g.every((x) => x.nameTe.isNotEmpty), isTrue);
    });

    test('missing, broken or empty file -> only Unsorted, never throws', () {
      for (final t in [null, '', '{', '[]', '{"groups": 5}', '42']) {
        final g = parseMenuGroups(t);
        expect(g.single.id, unsortedGroupId, reason: '$t');
      }
    });

    test('bad rows skipped, duplicates keep the first, unsorted added, order by sort then file', () {
      final g = parseMenuGroups(
        jsonEncode([
          {'id': 'Junk Food', 'name_en': 'Junk', 'sort': 5},
          {'name_en': 'no id'},
          'not a row',
          {'id': 'junk_food', 'name_en': 'Second junk'},
          {'id': 'drinks'}, // no name, no sort -> after the sorted ones
          {'id': 'fruit', 'name_en': 'Fruit', 'sort': 1},
        ]),
      );
      expect(g.map((x) => x.id), ['unsorted', 'fruit', 'junk_food', 'drinks']);
      expect(g[2].nameEn, 'Junk');
      expect(g[3].nameEn, 'drinks');
    });
  });

  group('menu_assignments.json', () {
    test('the shipped file is empty (nothing classified yet)', () {
      expect(parseMenuAssignments(a.texts[menuAssignmentsAsset]), isEmpty);
    });

    test('wrapped or flat; notes, odd values and broken text are ignored', () {
      expect(parseMenuAssignments('{"assignments": {"dish:pappu": "Solid", "x": 3, "_n": "s"}}'), {'dish:pappu': 'solid'});
      expect(parseMenuAssignments('{"rice": "junk food", "_about": "x", "version": 1}'), {'rice': 'junk_food'});
      for (final t in [null, '', '[1]', '{bad', '"s"']) {
        expect(parseMenuAssignments(t), isEmpty);
      }
    });
  });

  group('items from every source', () {
    test('shipped assets only: every ingredient and every to-define dish (drafts), all Unsorted', () async {
      final d = await fakeCatalog().load();
      expect(a.ingredients, 184);
      expect(a.dishes, 23);
      expect(d.items, hasLength(184 + 23));
      expect(d.kindCounts(), {MenuKind.ingredient: 184, MenuKind.dish: 23, MenuKind.logged: 0, MenuKind.product: 0});
      expect(d.items.where((i) => i.kind == MenuKind.dish).every((i) => i.draft), isTrue);
      expect(d.items.where((i) => i.kind == MenuKind.ingredient).any((i) => i.draft), isFalse);
      expect(d.counts(), {'unsorted': 207, 'solid': 0, 'liquid': 0, 'sweet': 0, 'sugar': 0, 'junk_food': 0});
      expect(d.problems, isEmpty);
      // alphabetical by English name
      final names = d.items.map((i) => i.nameEn.toLowerCase()).toList();
      expect(names, [...names]..sort());
      // ids are namespaced
      expect(d.hasItem('ingredient:rice'), isTrue);
      expect(d.hasItem('dish:pachipulusu'), isTrue);
    });

    test('logged foods fold by name; a known name or a scanned barcode counts on that item', () async {
      final d = await fakeCatalog(
        logged: [
          eaten('Eggs', time: '08:00'),
          eaten(' eggs ', date: '2026-11-04', qty: '2 pieces', kcal: 150),
          eaten('Rice'), // = ingredient Rice
          eaten('dose'), // = dish Dosa by transliteration
          eaten('Amul Taaza', barcode: '8901262010016'), // = scanned product
          eaten('రాగి జావ'), // typed in Telugu
          eaten(''), // nameless: ignored
          eaten('Deleted thing')..deleted = true,
        ],
        products: [product('8901262010016', 'Amul Taaza', brand: 'Amul', kcal: 58), product('8900000000017', '')],
      ).load();
      expect(d.kindCounts()[MenuKind.logged], 2);
      expect(d.kindCounts()[MenuKind.product], 2);
      expect(d.items, hasLength(184 + 23 + 2 + 2));
      MenuItem item(String id) => d.items.firstWhere((i) => i.id == id);
      final eggs = item('food:eggs');
      expect(eggs.loggedCount, 2);
      expect((eggs.payload as LoggedFood).lastDate, '2026-11-04');
      expect((eggs.payload as LoggedFood).lastQuantity, '2 pieces');
      expect(item('ingredient:rice').loggedCount, 1);
      expect(item('dish:dosa').loggedCount, 1);
      expect(item('product:8901262010016').loggedCount, 1);
      expect(item('product:8901262010016').nameEn, 'Amul Taaza - Amul');
      expect(item('product:8900000000017').nameEn, 'Barcode 8900000000017');
      final te = item('food:రాగి జావ');
      expect(te.hasTelugu, isTrue);
      expect(d.hasItem('food:deleted thing'), isFalse);
    });

    test('a failing source only adds a problem line; the rest still shows', () async {
      final d = await fakeCatalog(loggedFails: true, override: {dishesAsset: null}).load();
      expect(d.kindCounts()[MenuKind.ingredient], 184);
      expect(d.kindCounts()[MenuKind.dish], 0);
      expect(d.problems, ['The dish list could not be read.', 'Your logged foods could not be read.']);
    });

    test('every asset missing -> an empty menu with the Unsorted group, no crash', () async {
      final c = MenuCatalog(
        ingredients: () async => throw StateError('x'),
        readAsset: (_) async => throw StateError('x'),
        logged: () async => const [],
        products: () async => const [],
        photoOf: (_) async => null,
        store: MemoryMenuGroupStore(),
      );
      final d = await c.load();
      expect(d.items, isEmpty);
      expect(d.groups.single.id, 'unsorted');
      expect(d.counts(), {'unsorted': 0});
      expect(d.problems, hasLength(2));
    });
  });

  group('groups: user > file > unsorted', () {
    final file = jsonEncode({
      'assignments': {
        'dish:pappu': 'solid',
        'rice': 'solid', // bare id, only the ingredient has it
        'dosa': 'sweet', // bare id of the dish
        'ingredient:no_such_food': 'liquid', // unknown item: ignored
        'ingredient:wheat': 'no_such_group', // unknown group: Unsorted
        'product:8901262010016': 'liquid',
      },
    });

    test('the file places items; unknown items and groups are ignored', () async {
      final d = await fakeCatalog(override: {menuAssignmentsAsset: file}, products: [product('8901262010016', 'Milk')]).load();
      MenuGroup g(String id) => d.groupOf(d.items.firstWhere((i) => i.id == id));
      expect(g('dish:pappu').id, 'solid');
      expect(g('ingredient:rice').id, 'solid');
      expect(g('dish:dosa').id, 'sweet');
      expect(g('ingredient:wheat').id, 'unsorted');
      expect(g('product:8901262010016').id, 'liquid');
      expect(d.fileAssignments.containsKey('ingredient:no_such_food'), isFalse);
      expect(d.counts()['solid'], 2);
      expect(d.counts().values.reduce((x, y) => x + y), d.items.length);
    });

    test('a bare id shared by two items is ambiguous and ignored', () {
      final items = [
        const MenuItem(kind: MenuKind.ingredient, key: 'x', nameEn: 'X'),
        const MenuItem(kind: MenuKind.dish, key: 'x', nameEn: 'X dish'),
      ];
      expect(resolveAssignments({'x': 'solid'}, items), isEmpty);
      expect(resolveAssignments({'dish:x': 'solid'}, items), {'dish:x': 'solid'});
    });

    test("the user's choice wins; a choice for a removed group falls back to the file", () async {
      final store = MemoryMenuGroupStore({'dish:pappu': 'liquid', 'ingredient:rice': 'gone_group', 'ingredient:mango': 'sweet'});
      final c = fakeCatalog(override: {menuAssignmentsAsset: file}, store: store);
      var d = await c.load();
      MenuGroup g(String id) => d.groupOf(d.items.firstWhere((i) => i.id == id));
      expect(g('dish:pappu').id, 'liquid');
      expect(g('ingredient:rice').id, 'solid'); // from the file
      expect(g('ingredient:mango').id, 'sweet');
      expect(d.isUserChoice(d.items.firstWhere((i) => i.id == 'ingredient:rice')), isFalse);

      await c.setGroup('dish:pappu', null); // back to the default
      await c.setGroup('ingredient:banana', 'junk_food');
      d = await c.load();
      expect(g('dish:pappu').id, 'solid');
      expect(g('ingredient:banana').id, 'junk_food');
      expect(store.data, {'ingredient:rice': 'gone_group', 'ingredient:mango': 'sweet', 'ingredient:banana': 'junk_food'});
    });

    test('withChoice changes one item without touching the store', () async {
      final d = await fakeCatalog().load();
      final rice = d.items.firstWhere((i) => i.id == 'ingredient:rice');
      final d2 = d.withChoice(rice.id, 'solid');
      expect(d2.groupOf(rice).id, 'solid');
      expect(d.groupOf(rice).id, 'unsorted');
      expect(d2.withChoice(rice.id, null).groupOf(rice).id, 'unsorted');
    });
  });

  group('search (English, Telugu, transliteration, aliases, barcode)', () {
    late MenuData d;
    setUpAll(() async => d = await fakeCatalog(products: [product('8901262010016', 'Amul Taaza')]).load());

    test('English, Telugu script and transliteration find the dish', () {
      expect(d.search('dosa').map((i) => i.id), contains('dish:dosa'));
      expect(d.search('దోసె').map((i) => i.id), contains('dish:dosa'));
      expect(d.search('DOSE').map((i) => i.id), contains('dish:dosa'));
      expect(d.search('biyyam').first.id, 'ingredient:rice');
      expect(d.search('annam').map((i) => i.id), containsAll(['ingredient:rice', 'dish:perugu_annam']));
      expect(d.search('8901262010016').single.id, 'product:8901262010016');
      expect(d.search('zzzz'), isEmpty);
    });

    test('names starting with the word come first; group filter applies', () {
      final r = d.search('pappu');
      expect(r.first.nameEn.toLowerCase().startsWith('pappu') || r.first.transliteration.startsWith('pappu'), isTrue);
      expect(d.search('pappu', groupId: 'solid'), isEmpty);
      expect(d.search('', groupId: 'unsorted'), hasLength(d.items.length));
      expect(d.counts(d.search('pappu'))['unsorted'], r.length);
    });
  });

  group('the store on the phone (per user, safe migrations)', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      Scope.uid = 'u1';
    });

    test('decode: empty, current, old bare map, newer version, broken', () {
      expect(decodeMenuChoices(null).choices, isEmpty);
      expect(decodeMenuChoices(encodeMenuChoices({'a': 'solid'})).choices, {'a': 'solid'});
      expect(decodeMenuChoices('{"dish:x": "sweet", "bad": 3}').choices, {'dish:x': 'sweet'});
      expect(decodeMenuChoices('{"v": 7, "a": {"x": "liquid"}, "future": true}').choices, {'x': 'liquid'});
      expect(decodeMenuChoices('{oops').broken, isTrue);
      expect(decodeMenuChoices('[1,2]').broken, isTrue);
    });

    test('set / remove, kept per user', () async {
      final s = PrefsMenuGroupStore();
      await s.set('dish:pappu', 'solid');
      await s.set('ingredient:rice', 'solid');
      await s.set('ingredient:rice', null);
      expect(await s.all(), {'dish:pappu': 'solid'});
      Scope.uid = 'u2';
      expect(await s.all(), isEmpty);
      Scope.uid = 'u1';
      final raw = (await SharedPreferences.getInstance()).getString(PrefsMenuGroupStore.key('u1'));
      expect(jsonDecode(raw!), {'v': 1, 'a': {'dish:pappu': 'solid'}});
    });

    test('a broken stored value is kept aside before the next write', () async {
      SharedPreferences.setMockInitialValues({PrefsMenuGroupStore.key('u1'): '{oops'});
      final s = PrefsMenuGroupStore();
      expect(await s.all(), isEmpty);
      await s.set('a', 'solid');
      final p = await SharedPreferences.getInstance();
      expect(p.getString('${PrefsMenuGroupStore.key('u1')}_broken'), '{oops');
      expect(await s.all(), {'a': 'solid'});
    });
  });

  group('the real sources on this phone (database + product photos)', () {
    late Directory tmp;
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('menu_products_');
      ProductStore.dirOverride = tmp.path;
      Scope.uid = 'menu-user';
    });
    tearDown(() {
      ProductStore.dirOverride = null;
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('logged foods and scanned products come from the database, with the product photo', () async {
      await FoodDb.instance.save(eaten('Menu test oats'));
      await FoodDb.instance.save(eaten('Menu test oats', date: '2026-11-04'));
      File('${tmp.path}/890_product_1.jpg').writeAsBytesSync([1, 2, 3]);
      await FoodDb.instance.putProduct(product('8900000000123', 'Menu test juice', photos: {'product': '890_product_1.jpg', 'nutrition': 'n.jpg'}));
      await FoodDb.instance.putProduct(product('8900000000124', 'No photo juice', photos: {'nutrition': 'n.jpg'}));
      // A clean cut-out next to the product photo (F1.3) is preferred.
      File('${tmp.path}/890_product_2.jpg').writeAsBytesSync([1, 2, 3]);
      File('${tmp.path}/${cleanPhotoName('890_product_2.jpg')}').writeAsBytesSync([4, 5, 6]);
      await FoodDb.instance.putProduct(product('8900000000125', 'Clean juice', photos: {'product': '890_product_2.jpg'}));
      final a = MenuAssets.load();
      final c = MenuCatalog(ingredients: () async => a.repo, readAsset: (p) async => a.texts[p]!, store: MemoryMenuGroupStore());
      final d = await c.load();
      final oats = d.items.firstWhere((i) => i.id == 'food:menu test oats');
      expect(oats.loggedCount, 2);
      final juice = d.items.firstWhere((i) => i.id == 'product:8900000000123');
      expect(juice.photoPath, endsWith('890_product_1.jpg'));
      expect(d.items.firstWhere((i) => i.id == 'product:8900000000124').photoPath, isNull); // a label photo is not a thumbnail
      expect(d.items.firstWhere((i) => i.id == 'product:8900000000125').photoPath, endsWith(cleanPhotoName('890_product_2.jpg')));
      expect(d.problems, isEmpty);
    });
  });
}
