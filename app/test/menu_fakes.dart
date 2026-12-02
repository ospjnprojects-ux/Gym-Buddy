// Shared harness of the menu_* tests (ADDENDUM F2, Settings > Menu): the
// real bundled assets read ONCE (no file I/O inside fake async) and a
// MenuCatalog on fakes.
import 'dart:io';

import 'package:gymbuddy/food_model.dart';
import 'package:gymbuddy/menu/menu_catalog.dart';

class MenuAssets {
  MenuAssets._(this.texts, this.repo);
  final Map<String, String> texts;
  final IngredientRepo repo;

  static MenuAssets? _cached;
  static MenuAssets load() => _cached ??= () {
    final texts = {
      for (final p in [dishesAsset, menuGroupsAsset, menuAssignmentsAsset, 'assets/food/ingredients.json']) p: File(p).readAsStringSync(),
    };
    return MenuAssets._(texts, IngredientRepo.parse(texts['assets/food/ingredients.json']!));
  }();

  int get ingredients => repo.length;
  int get dishes => parseDishes(texts[dishesAsset]).length;
}

/// A catalog on the real assets and fake diary / products / store.
/// [override] replaces asset texts (null value = the file is missing).
MenuCatalog fakeCatalog({
  List<FoodEntry> logged = const [],
  List<OffProduct> products = const [],
  Map<String, String> photos = const {},
  MenuGroupStore? store,
  Map<String, String?> override = const {},
  bool loggedFails = false,
}) {
  final a = MenuAssets.load();
  return MenuCatalog(
    ingredients: () async => a.repo,
    readAsset: (p) async {
      if (override.containsKey(p)) {
        final v = override[p];
        if (v == null) throw StateError('missing $p');
        return v;
      }
      final t = a.texts[p];
      if (t == null) throw StateError('missing $p');
      return t;
    },
    logged: () async => loggedFails ? throw StateError('db closed') : logged,
    products: () async => products,
    photoOf: (p) async => photos[p.barcode],
    store: store ?? MemoryMenuGroupStore(),
  );
}

FoodEntry eaten(String name, {String date = '2026-11-03', String time = '08:00', String? barcode, double kcal = 0, String? qty}) =>
    FoodEntry(date: date, time: time, name: name, barcode: barcode, calories: kcal, quantity: qty);

OffProduct product(String barcode, String name, {String brand = '', double? kcal, Map<String, String>? photos}) => OffProduct(
  barcode: barcode,
  name: name,
  brands: brand,
  kcal100: kcal,
  protein100: kcal == null ? null : 3.1,
  carbs100: kcal == null ? null : 4.7,
  fat100: kcal == null ? null : 3.0,
  quantity: '200 ml',
  photos: photos,
);
