/// The bundled ingredient reference (ADDENDUM Q1): loads
/// assets/food/ingredients.json OFFLINE and answers lookups and searches.
/// Accepts a top-level list or an object with an "items" (the generated
/// asset) or "ingredients" list; rows
/// without an id or English name are skipped; duplicate ids keep the first.
library;

import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

import 'food_models.dart';

const foodAssetPath = 'assets/food/ingredients.json';

class IngredientRepo {
  IngredientRepo(Iterable<Ingredient> items) : all = List.unmodifiable(_dedupe(items)) {
    for (final i in all) {
      _byId[i.id] = i;
    }
  }

  final List<Ingredient> all;
  final _byId = <String, Ingredient>{};

  static Iterable<Ingredient> _dedupe(Iterable<Ingredient> items) {
    final seen = <String>{};
    return [
      for (final i in items)
        if (seen.add(i.id)) i,
    ];
  }

  /// Parses the asset text. A broken file gives an empty repo, never throws.
  factory IngredientRepo.parse(String text) {
    try {
      var j = jsonDecode(text);
      if (j is Map) j = j['items'] ?? j['ingredients'];
      if (j is! List) return IngredientRepo(const []);
      return IngredientRepo([for (final r in j) Ingredient.tryJson(r)].nonNulls);
    } catch (_) {
      return IngredientRepo(const []);
    }
  }

  /// Loads the asset ([read] replaces the bundle in tests).
  static Future<IngredientRepo> load({Future<String> Function(String path)? read, String path = foodAssetPath}) async {
    try {
      return IngredientRepo.parse(await (read ?? rootBundle.loadString)(path));
    } catch (_) {
      return IngredientRepo(const []);
    }
  }

  bool get isEmpty => all.isEmpty;
  int get length => all.length;

  Ingredient? byId(String id) => _byId[id];

  /// Food groups in the order of first appearance.
  List<String> get groups {
    final out = <String>[];
    for (final i in all) {
      if (i.group.isNotEmpty && !out.contains(i.group)) out.add(i.group);
    }
    return out;
  }

  List<Ingredient> inGroup(String group) => [
    for (final i in all)
      if (i.group == group) i,
  ];

  /// Words of [query] must ALL appear (English, Telugu, transliteration,
  /// aliases, scientific name), optionally inside one [group]. Names that
  /// START with the first word come first.
  List<Ingredient> search(String query, {String? group}) {
    final words = query.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    final hits = [
      for (final i in all)
        if ((group == null || i.group == group) && words.every(i.searchText.contains)) i,
    ];
    if (words.isEmpty) return hits;
    int rank(Ingredient i) {
      final w = words.first;
      if (i.nameEn.toLowerCase().startsWith(w) || i.nameTe.startsWith(w) || i.transliteration.toLowerCase().startsWith(w)) {
        return 0;
      }
      return 1;
    }

    final indexed = [for (var n = 0; n < hits.length; n++) (n, hits[n])];
    indexed.sort((a, b) {
      final r = rank(a.$2).compareTo(rank(b.$2));
      return r != 0 ? r : a.$1.compareTo(b.$1);
    });
    return [for (final e in indexed) e.$2];
  }
}
