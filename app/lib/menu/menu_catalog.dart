/// Settings > MENU (ADDENDUM F2): gathers EVERY food item the app knows and
/// puts each in a menu group. No widgets; every source is replaceable in tests.
///
/// Sources (each read on its own: one failing source never hides the others,
/// it only adds a line to [MenuData.problems]):
///  1. ingredients  assets/food/ingredients.json   (FoodKnowledge repo)
///  2. dishes       assets/food/dishes_to_define.json (all DRAFTS: no recipe yet)
///  3. logged foods the Diet diary on this phone, folded by name; a logged name
///                  equal to an ingredient/dish name (English, Telugu or
///                  transliteration) or a product barcode counts on that item
///                  instead of making a second row
///  4. products     scanned packaged products (local cache), with the product photo
///
/// Group of an item: the user's own choice on this phone (if that group still
/// exists) > menu_assignments.json (if the group exists) > 'unsorted'.
/// NO automatic classification.
library;

import 'package:flutter/services.dart' show rootBundle;

import '../food/food_facade.dart';
import '../food_model.dart';
import '../product_store.dart';
import 'menu_group_store.dart';
import 'menu_models.dart';

export '../food/food_facade.dart' show Ingredient, IngredientRepo;
export 'menu_group_store.dart';
export 'menu_models.dart';

const dishesAsset = 'assets/food/dishes_to_define.json';

/// Everything the screen shows, at one moment.
class MenuData {
  MenuData({
    required this.groups,
    required List<MenuItem> items,
    required this.fileAssignments,
    required this.userChoices,
    this.problems = const [],
  }) : items = List.unmodifiable(items) {
    for (final g in groups) {
      _groupById[g.id] = g;
    }
    for (final i in items) {
      _itemIds.add(i.id);
    }
  }

  /// Sorted by the file's sort order; always holds 'unsorted'.
  final List<MenuGroup> groups;

  /// Alphabetical (English name).
  final List<MenuItem> items;

  /// itemId -> groupId from menu_assignments.json (only known items).
  final Map<String, String> fileAssignments;

  /// itemId -> groupId the user chose on this phone.
  final Map<String, String> userChoices;

  /// Plain sentences about sources that could not be read.
  final List<String> problems;

  final _groupById = <String, MenuGroup>{};
  final _itemIds = <String>{};

  MenuGroup groupById(String id) => _groupById[id] ?? _groupById[unsortedGroupId] ?? MenuGroup.unsorted;

  /// The menu group of [item] (see the library doc).
  MenuGroup groupOf(MenuItem item) {
    final mine = userChoices[item.id];
    if (mine != null && _groupById.containsKey(mine)) return _groupById[mine]!;
    final file = fileAssignments[item.id];
    if (file != null && _groupById.containsKey(file)) return _groupById[file]!;
    return groupById(unsortedGroupId);
  }

  /// Did the user pick this item's group on the phone (a pick that still applies)?
  bool isUserChoice(MenuItem item) {
    final mine = userChoices[item.id];
    return mine != null && _groupById.containsKey(mine);
  }

  /// Items whose words ALL appear (English, Telugu, transliteration, aliases,
  /// barcode), optionally in one group. Names that START with the first word
  /// come first; otherwise the alphabetical order is kept.
  List<MenuItem> search(String query, {String? groupId}) {
    final words = query.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    final hits = [
      for (final i in items)
        if ((groupId == null || groupOf(i).id == groupId) && words.every(i.searchText.contains)) i,
    ];
    if (words.isEmpty) return hits;
    final w = words.first;
    int rank(MenuItem i) =>
        i.nameEn.toLowerCase().startsWith(w) || i.nameTe.startsWith(w) || i.transliteration.toLowerCase().startsWith(w) ? 0 : 1;
    final idx = [for (var n = 0; n < hits.length; n++) (n, hits[n])];
    idx.sort((a, b) {
      final r = rank(a.$2).compareTo(rank(b.$2));
      return r != 0 ? r : a.$1.compareTo(b.$1);
    });
    return [for (final e in idx) e.$2];
  }

  /// groupId -> number of [among] (default: all items) in it; every group is
  /// present (0 when empty).
  Map<String, int> counts([Iterable<MenuItem>? among]) {
    final out = {for (final g in groups) g.id: 0};
    for (final i in among ?? items) {
      final g = groupOf(i).id;
      out[g] = (out[g] ?? 0) + 1;
    }
    return out;
  }

  /// Items per source kind.
  Map<MenuKind, int> kindCounts() {
    final out = {for (final k in MenuKind.values) k: 0};
    for (final i in items) {
      out[i.kind] = out[i.kind]! + 1;
    }
    return out;
  }

  bool hasItem(String id) => _itemIds.contains(id);

  /// An ingredient of the menu by its id (a dish's key ingredients link here).
  Ingredient? ingredient(String id) {
    for (final i in items) {
      if (i.kind == MenuKind.ingredient && i.key == id && i.payload is Ingredient) return i.payload as Ingredient;
    }
    return null;
  }

  /// The same data with the user's choice for [itemId] changed (null removes it).
  MenuData withChoice(String itemId, String? groupId) {
    final next = {...userChoices};
    if (groupId == null) {
      next.remove(itemId);
    } else {
      next[itemId] = groupId;
    }
    return MenuData(groups: groups, items: items, fileAssignments: fileAssignments, userChoices: next, problems: problems);
  }
}

/// Folds diary entries by name (trimmed, lower case); the latest entry
/// (date, time) is the example shown on the facts page.
Map<String, LoggedFood> foldLogged(Iterable<FoodEntry> entries) {
  final byKey = <String, List<FoodEntry>>{};
  for (final e in entries) {
    if (e.deleted) continue;
    final k = e.name.trim().toLowerCase();
    if (k.isEmpty) continue;
    (byKey[k] ??= []).add(e);
  }
  return {
    for (final MapEntry(:key, :value) in byKey.entries)
      key: () {
        final last = value.reduce((a, b) => '${b.date} ${b.time}'.compareTo('${a.date} ${a.time}') > 0 ? b : a);
        return LoggedFood(
          name: last.name.trim(),
          count: value.length,
          lastDate: last.date,
          lastQuantity: last.quantity,
          kcal: last.calories,
          proteinG: last.proteinG,
          carbsG: last.carbsG,
          fatG: last.fatG,
          barcode: last.barcode,
        );
      }(),
  };
}

bool _isTelugu(String s) => s.runes.any((r) => r >= 0x0C00 && r <= 0x0C7F);

/// Builds the item list from already-loaded sources (pure; used by [MenuCatalog]).
List<MenuItem> buildMenuItems({
  Iterable<Ingredient> ingredients = const [],
  Iterable<DishDraft> dishes = const [],
  Iterable<FoodEntry> logged = const [],
  Iterable<OffProduct> products = const [],
  Map<String, String> productPhotos = const {},
}) {
  final items = <MenuItem>[
    for (final i in ingredients)
      MenuItem(
        kind: MenuKind.ingredient,
        key: i.id,
        nameEn: i.nameEn,
        nameTe: i.nameTe,
        transliteration: i.transliteration,
        aliases: i.aliases,
        refGroup: i.group,
        payload: i,
      ),
    for (final d in dishes)
      MenuItem(
        kind: MenuKind.dish,
        key: d.id,
        nameEn: d.nameEn,
        nameTe: d.nameTe,
        transliteration: d.transliteration,
        refGroup: 'dish to define',
        draft: true,
        payload: d,
      ),
  ];
  final seenBarcodes = <String>{};
  for (final p in products) {
    if (p.barcode.isEmpty || !seenBarcodes.add(p.barcode)) continue;
    items.add(
      MenuItem(
        kind: MenuKind.product,
        key: p.barcode,
        nameEn: p.title.isEmpty ? 'Barcode ${p.barcode}' : p.title,
        refGroup: 'packaged product',
        photoPath: productPhotos[p.barcode],
        payload: p,
      ),
    );
  }

  // Name index for folding logged foods into the items above.
  final byName = <String, int>{};
  final byBarcode = <String, int>{};
  for (final (n, it) in items.indexed) {
    if (it.kind == MenuKind.product) {
      byBarcode[it.key] = n;
      continue;
    }
    for (final name in [it.nameEn, it.nameTe, it.transliteration]) {
      final k = name.trim().toLowerCase();
      if (k.isNotEmpty) byName.putIfAbsent(k, () => n);
    }
  }
  for (final MapEntry(key: k, value: f) in foldLogged(logged).entries) {
    final at = (f.barcode != null ? byBarcode[f.barcode] : null) ?? byName[k];
    if (at != null) {
      items[at] = items[at].withLogged(f.count);
      continue;
    }
    final te = _isTelugu(f.name);
    items.add(
      MenuItem(
        kind: MenuKind.logged,
        key: k,
        nameEn: f.name,
        nameTe: te ? f.name : '',
        refGroup: 'logged in Diet',
        loggedCount: f.count,
        payload: f,
      ),
    );
  }
  final idx = [for (var n = 0; n < items.length; n++) (n, items[n])];
  idx.sort((a, b) {
    final c = a.$2.nameEn.toLowerCase().compareTo(b.$2.nameEn.toLowerCase());
    return c != 0 ? c : a.$1.compareTo(b.$1);
  });
  return [for (final e in idx) e.$2];
}

/// Turns the file's keys into item ids: a full id ("dish:pappu") must exist; a
/// bare id ("pappu") counts only when exactly one item has that key.
Map<String, String> resolveAssignments(Map<String, String> raw, List<MenuItem> items) {
  final ids = {for (final i in items) i.id};
  final bare = <String, List<String>>{};
  for (final i in items) {
    (bare[i.key] ??= []).add(i.id);
  }
  final out = <String, String>{};
  for (final MapEntry(:key, :value) in raw.entries) {
    if (ids.contains(key)) {
      out[key] = value;
    } else if (bare[key] case [final only]) {
      out.putIfAbsent(only, () => value);
    }
  }
  return out;
}

/// Loads the menu. Every dependency is replaceable (tests); defaults read the
/// bundle, the diary and the product cache of this phone.
class MenuCatalog {
  MenuCatalog({
    Future<IngredientRepo> Function()? ingredients,
    Future<String> Function(String path)? readAsset,
    Future<List<FoodEntry>> Function()? logged,
    Future<List<OffProduct>> Function()? products,
    Future<String?> Function(OffProduct)? photoOf,
    MenuGroupStore? store,
  }) : _ingredients = ingredients ?? FoodKnowledge.instance.repo,
       _read = readAsset ?? rootBundle.loadString,
       _logged = logged ?? FoodDb.instance.live,
       _products = products ?? _allProducts,
       _photoOf = photoOf ?? productPhotoPath,
       store = store ?? PrefsMenuGroupStore();

  final Future<IngredientRepo> Function() _ingredients;
  final Future<String> Function(String) _read;
  final Future<List<FoodEntry>> Function() _logged;
  final Future<List<OffProduct>> Function() _products;
  final Future<String?> Function(OffProduct) _photoOf;
  final MenuGroupStore store;

  static Future<List<OffProduct>> _allProducts() => FoodDb.instance.productsWhere('1 = 1');

  Future<T> _try<T>(Future<T> Function() f, T fallback, String problem, List<String> problems) async {
    try {
      return await f();
    } catch (_) {
      problems.add(problem);
      return fallback;
    }
  }

  Future<String?> _text(String path) async {
    try {
      return await _read(path);
    } catch (_) {
      return null;
    }
  }

  Future<MenuData> load() async {
    final problems = <String>[];
    final repo = await _try(_ingredients, IngredientRepo(const []), 'The ingredient list could not be read.', problems);
    if (repo.isEmpty && problems.isEmpty) problems.add('The ingredient list could not be read.');
    final dishText = await _text(dishesAsset);
    final dishes = parseDishes(dishText);
    if (dishText == null) problems.add('The dish list could not be read.');
    final logged = await _try(_logged, const <FoodEntry>[], 'Your logged foods could not be read.', problems);
    final products = await _try(_products, const <OffProduct>[], 'Scanned products could not be read.', problems);
    final photos = <String, String>{};
    for (final p in products) {
      try {
        final path = await _photoOf(p);
        if (path != null) photos[p.barcode] = path;
      } catch (_) {}
    }
    final items = buildMenuItems(
      ingredients: repo.all,
      dishes: dishes,
      logged: logged,
      products: products,
      productPhotos: photos,
    );
    final groups = parseMenuGroups(await _text(menuGroupsAsset));
    final file = resolveAssignments(parseMenuAssignments(await _text(menuAssignmentsAsset)), items);
    Map<String, String> mine;
    try {
      mine = await store.all();
    } catch (_) {
      mine = const {};
    }
    return MenuData(groups: groups, items: items, fileAssignments: file, userChoices: mine, problems: problems);
  }

  /// The user's choice for [itemId]; null = back to the file / Unsorted.
  Future<void> setGroup(String itemId, String? groupId) async {
    try {
      await store.set(itemId, groupId);
    } catch (_) {}
  }
}

/// The best photo of a product on this phone: the clean cut-out made from the
/// product photo (F1.3, `cleanPhotoName`) when it exists, else the product
/// photo itself (never a label photo). Null when no file is there.
Future<String?> productPhotoPath(OffProduct p) async {
  final photo = p.photos['product'];
  if (photo == null || photo.isEmpty) return null;
  for (final name in [cleanPhotoName(photo), photo]) {
    try {
      final f = await ProductStore.file(name);
      if (f.existsSync()) return f.path;
    } catch (_) {
      continue; // no documents folder (tests) or an unreadable file
    }
  }
  return null;
}
