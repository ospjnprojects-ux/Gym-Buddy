import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart' show ConflictAlgorithm;
import 'package:uuid/uuid.dart';

import 'db.dart';

const meals = ['breakfast', 'lunch', 'dinner', 'snack', 'other'];
const mealLabels = {
  'breakfast': 'Breakfast',
  'lunch': 'Lunch',
  'dinner': 'Dinner',
  'snack': 'Snack',
  'other': 'Other',
};
const sourceManual = 'manual', sourceOff = 'openfoodfacts';

String _two(int n) => n.toString().padLeft(2, '0');
String hhmm(DateTime t) => '${_two(t.hour)}:${_two(t.minute)}';
String ymd(DateTime t) => '${t.year}-${_two(t.month)}-${_two(t.day)}';

/// Meal from the local time of day.
String mealForTime(DateTime t) {
  final h = t.hour;
  if (h >= 5 && h < 11) return 'breakfast';
  if (h >= 11 && h < 15) return 'lunch';
  if (h >= 18 && h < 23) return 'dinner';
  return 'snack';
}

double? _num(Object? v) {
  if (v is num) return v.isFinite ? v.toDouble() : null;
  if (v is String) return double.tryParse(v.trim().replaceAll(',', '.'));
  return null;
}

double? _nonNeg(Object? v) {
  final n = _num(v);
  return n == null || n < 0 ? null : n;
}

/// "120", "62.5", "0.3".
String fmtNum(double v, [int digits = 1]) {
  final s = v.toStringAsFixed(digits);
  return s.contains('.') ? s.replaceFirst(RegExp(r'\.?0+$'), '') : s;
}

/// How much of a food was eaten (ADDENDUM G1-B data contract, wire key
/// `portion` of a [FoodEntry]): `{kind: 'pack'|'fraction'|'serving'|'grams',
/// value: number, pack_g: number|null, basis: 'per100'|'perserving'}`.
/// [approx] / [unit] are written only when set (1 ml counted as 1 g); any
/// other key a newer app wrote is kept in [extra] and written back.
class FoodPortion {
  FoodPortion({
    required this.kind,
    required this.value,
    this.packG,
    this.basis = portionPer100,
    this.approx = false,
    this.unit,
    Map<String, dynamic>? extra,
  }) : extra = extra ?? {};

  /// 'pack' (value = number of packs), 'fraction' (value = part of a pack),
  /// 'serving' (value = number of servings), 'grams' (value = g or ml).
  final String kind;
  final double value;

  /// Pack size in g (or ml) when known.
  final double? packG;

  /// 'per100' (scaled from per-100 values) or 'perserving' (scaled from one
  /// serving as logged before).
  final String basis;

  /// The amount is in ml and was counted as the same number of g.
  final bool approx;

  /// 'g' or 'ml' (null = g).
  final String? unit;
  final Map<String, dynamic> extra;

  static const kinds = {'pack', 'fraction', 'serving', 'grams'};
  static const _known = {'kind', 'value', 'pack_g', 'basis', 'approx', 'unit'};

  Map<String, dynamic> toJson() => {
    ...extra,
    'kind': kind,
    'value': value,
    'pack_g': packG,
    'basis': basis,
    if (approx) 'approx': true,
    'unit': ?unit,
  };

  /// Null when [j] is not a usable portion map (the raw value is then kept
  /// untouched by [FoodEntry]).
  static FoodPortion? tryJson(Object? j) {
    if (j is! Map) return null;
    final kind = j['kind'];
    final value = _nonNeg(j['value']);
    if (kind is! String || !kinds.contains(kind) || value == null) return null;
    final basis = j['basis'] == portionPerServing ? portionPerServing : portionPer100;
    final unit = j['unit'];
    return FoodPortion(
      kind: kind,
      value: value,
      packG: _nonNeg(j['pack_g']),
      basis: basis,
      approx: j['approx'] == true,
      unit: unit is String && unit.isNotEmpty ? unit : null,
      extra: {
        for (final e in j.entries)
          if (!_known.contains('${e.key}')) '${e.key}': e.value,
      },
    );
  }

  @override
  bool operator ==(Object other) =>
      other is FoodPortion &&
      other.kind == kind &&
      other.value == value &&
      other.packG == packG &&
      other.basis == basis &&
      other.approx == approx &&
      other.unit == unit;

  @override
  int get hashCode => Object.hash(kind, value, packG, basis, approx, unit);

  @override
  String toString() => 'FoodPortion($kind $value${packG == null ? '' : ' of $packG'} $basis)';
}

const portionPer100 = 'per100', portionPerServing = 'perserving';

/// One diet entry (wire key "food").
class FoodEntry {
  FoodEntry({
    String? id,
    required this.date,
    required this.time,
    this.meal = 'other',
    this.name = '',
    this.quantity,
    this.calories = 0,
    this.proteinG,
    this.carbsG,
    this.fatG,
    this.sugarsG,
    this.fiberG,
    this.saltG,
    this.satFatG,
    this.grams,
    this.portion,
    this.barcode,
    this.source = sourceManual,
    String? updatedAt,
    this.deleted = false,
    this.dirty = true,
    Map<String, dynamic>? extra,
  }) : id = id ?? const Uuid().v4(),
       updatedAt = updatedAt ?? nowUtc(),
       extra = extra ?? {};

  /// A new entry now (local date/time, meal from the time of day).
  factory FoodEntry.now({DateTime? at, String? date}) {
    final t = at ?? DateTime.now();
    return FoodEntry(date: date ?? ymd(t), time: hhmm(t), meal: mealForTime(t));
  }

  final String id;
  String date, time, meal, name, source;
  String? quantity, barcode;
  double calories;
  double? proteinG, carbsG, fatG;

  /// ADDENDUM G1-B: amounts EATEN (already scaled, like [calories]); null =
  /// not known. Wire keys sugars_g, fiber_g, salt_g, sat_fat_g.
  double? sugarsG, fiberG, saltG, satFatG;

  /// Amount eaten in g (or ml, see [portion]); wire key `grams`.
  double? grams;

  /// How the amount was picked; wire key `portion`.
  FoodPortion? portion;
  String updatedAt;
  bool deleted, dirty;
  Map<String, dynamic> extra;

  static const _keys = {
    'id', 'date', 'time', 'meal', 'name', 'quantity', 'calories', 'protein_g', 'carbs_g', //
    'fat_g', 'barcode', 'source', 'updated_at', 'deleted', 'dirty', 'user_id', 'extra',
  };

  /// G1-B keys: top level on the wire, inside the `extra` JSON column in the
  /// local database (no migration; older apps keep them as unknown keys).
  static const g1Keys = {'sugars_g', 'fiber_g', 'salt_g', 'sat_fat_g', 'grams', 'portion'};

  factory FoodEntry.fromJson(Map<String, dynamic> j, {bool dirty = false}) {
    String? s(Object? v) => v is String && v.isNotEmpty ? v : null;
    Map<String, dynamic> ex = {};
    final x = j['extra'];
    if (x is String) {
      try {
        final d = jsonDecode(x);
        if (d is Map) ex = Map<String, dynamic>.from(d);
      } on FormatException {
        // ignore corrupt extra
      }
    }
    final all = <String, dynamic>{
      ...ex,
      for (final e in j.entries)
        if (!_keys.contains(e.key)) e.key: e.value,
    };
    final portion = FoodPortion.tryJson(all['portion']);
    // Typed G1 keys leave the extra map; a value that is not usable (wrong
    // type) stays there untouched so nothing is lost.
    Object? take(String k, bool ok) {
      final v = all[k];
      if (ok) all.remove(k);
      return v;
    }

    double? g1(String k) {
      final v = all[k];
      final n = _nonNeg(v);
      take(k, v == null || n != null);
      return n;
    }

    final sugars = g1('sugars_g'), fiber = g1('fiber_g'), salt = g1('salt_g');
    final satFat = g1('sat_fat_g'), grams = g1('grams');
    take('portion', all['portion'] == null || portion != null);
    return FoodEntry(
      id: j['id'] as String,
      date: s(j['date']) ?? ymd(DateTime.now()),
      time: s(j['time']) ?? '12:00',
      meal: meals.contains(j['meal']) ? j['meal'] as String : 'other',
      name: j['name'] as String? ?? '',
      quantity: s(j['quantity']),
      calories: _nonNeg(j['calories']) ?? 0,
      proteinG: _nonNeg(j['protein_g']),
      carbsG: _nonNeg(j['carbs_g']),
      fatG: _nonNeg(j['fat_g']),
      sugarsG: sugars,
      fiberG: fiber,
      saltG: salt,
      satFatG: satFat,
      grams: grams,
      portion: portion,
      barcode: s(j['barcode']),
      source: j['source'] == sourceOff ? sourceOff : sourceManual,
      updatedAt: j['updated_at'] as String? ?? nowUtc(),
      deleted: j['deleted'] == true || j['deleted'] == 1,
      dirty: dirty,
      extra: all,
    );
  }

  factory FoodEntry.fromRow(Map<String, Object?> r) =>
      FoodEntry.fromJson(Map<String, dynamic>.from(r), dirty: r['dirty'] == 1);

  /// The G1-B keys that are set (absent keys are simply not written, so an
  /// old entry serialises exactly as before).
  Map<String, dynamic> get _g1Json => {
    'sugars_g': ?sugarsG,
    'fiber_g': ?fiberG,
    'salt_g': ?saltG,
    'sat_fat_g': ?satFatG,
    'grams': ?grams,
    'portion': ?portion?.toJson(),
  };

  Map<String, dynamic> toJson() => {
    ...extra,
    ..._g1Json,
    'id': id,
    'date': date,
    'time': time,
    'meal': meal,
    'name': name,
    'quantity': quantity,
    'calories': calories,
    'protein_g': proteinG,
    'carbs_g': carbsG,
    'fat_g': fatG,
    'barcode': barcode,
    'source': source,
    'updated_at': updatedAt,
    'deleted': deleted,
  };

  Map<String, Object?> toRow() => {
    for (final e in toJson().entries)
      if (_keys.contains(e.key)) e.key: e.value,
  }
    ..['deleted'] = deleted ? 1 : 0
    ..['dirty'] = dirty ? 1 : 0
    ..['extra'] = jsonEncode({...extra, ..._g1Json});

  /// "Eat again": same food on [day] at [at] (new id).
  FoodEntry copyTo(DateTime at) => FoodEntry.fromJson({
    ...toJson(),
    'id': const Uuid().v4(),
    'date': ymd(at),
    'time': hhmm(at),
    'meal': mealForTime(at),
  }, dirty: true);

  FoodEntry copy() => FoodEntry.fromJson(toJson(), dirty: dirty);

  void touch() {
    updatedAt = nowUtc();
    dirty = true;
  }

  String get subtitle => [
    ?quantity,
    if (proteinG != null) 'P ${fmtNum(proteinG!)}g',
    if (carbsG != null) 'C ${fmtNum(carbsG!)}g',
    if (fatG != null) 'F ${fmtNum(fatG!)}g',
  ].join('  -  ');
}

/// Day totals: kcal and macros (null when no entry knows that macro).
typedef DayTotals = ({double kcal, double? protein, double? carbs, double? fat, int count});

DayTotals dayTotals(Iterable<FoodEntry> l) {
  double? add(double? a, double? b) => b == null ? a : (a ?? 0) + b;
  double kcal = 0;
  double? p, c, f;
  var n = 0;
  for (final e in l) {
    if (e.deleted) continue;
    kcal += e.calories;
    p = add(p, e.proteinG);
    c = add(c, e.carbsG);
    f = add(f, e.fatG);
    n++;
  }
  return (kcal: kcal, protein: p, carbs: c, fat: f, count: n);
}

/// Entries of one day grouped by meal (meal order), each sorted by time.
Map<String, List<FoodEntry>> groupByMeal(Iterable<FoodEntry> l) {
  final out = <String, List<FoodEntry>>{};
  for (final m in meals) {
    final g = l.where((e) => !e.deleted && e.meal == m).toList()
      ..sort((a, b) => a.time.compareTo(b.time));
    if (g.isNotEmpty) out[m] = g;
  }
  return out;
}

// ---------------------------------------------------------- Open Food Facts

/// Label photo roles (ADDENDUM J), in capture order.
const photoRoles = ['nutrition', 'ingredients', 'product'];
const productSourceUser = 'user';

/// Nutrient keys of the server product DB (per 100 g).
const nutrientKeys = ['kcal', 'protein', 'carbs', 'fat', 'sugars', 'fiber', 'salt', 'sat_fat'];

/// A product (per-100 g values) from the local cache, Open Food Facts or the
/// shared server DB, plus local-only label photos and share state.
class OffProduct {
  OffProduct({
    required this.barcode,
    this.name = '',
    this.brands = '',
    this.kcal100,
    this.protein100,
    this.carbs100,
    this.fat100,
    this.servingSize,
    this.servingG,
    this.quantity,
    this.packG,
    this.packUnit,
    this.ingredientsText = '',
    this.source = sourceOff,
    Map<String, double?>? more,
    Map<String, String>? photos,
    this.shareState = '',
    this.sharedAt,
    Set<String>? photosShared,
  }) : more = more ?? {},
       photos = photos ?? {},
       photosShared = photosShared ?? {};

  final String barcode;
  String name, brands, ingredientsText, source;
  double? kcal100, protein100, carbs100, fat100;
  String? servingSize, quantity;
  double? servingG;

  /// ADDENDUM G1-B: net quantity of the pack in g (or ml when [packUnit] is
  /// 'ml'), from the label's "Net Qty" line, Open Food Facts' quantity or the
  /// user. Null = not known.
  double? packG;

  /// 'g' or 'ml' (null = g).
  String? packUnit;

  /// sugars / fiber / salt / sat_fat per 100 g.
  final Map<String, double?> more;

  /// role -> file name in the private products dir (never in the diary).
  final Map<String, String> photos;

  /// '' (nothing to share) | 'pending' | 'shared' | 'failed'.
  String shareState;
  String? sharedAt;

  /// Photo roles already sent (accepted or refused as already present).
  final Set<String> photosShared;

  bool get hasNutrition => kcal100 != null;
  String get title => [name, brands].where((s) => s.isNotEmpty).join(' - ');

  double? nutrient(String k) => switch (k) {
    'kcal' => kcal100,
    'protein' => protein100,
    'carbs' => carbs100,
    'fat' => fat100,
    _ => more[k],
  };

  void setNutrient(String k, double? v) => switch (k) {
    'kcal' => kcal100 = v,
    'protein' => protein100 = v,
    'carbs' => carbs100 = v,
    'fat' => fat100 = v,
    _ => more[k] = v,
  };

  Map<String, dynamic> toJson() => {
    'barcode': barcode,
    'name': name,
    'brands': brands,
    'kcal100': kcal100,
    'protein100': protein100,
    'carbs100': carbs100,
    'fat100': fat100,
    'serving_size': servingSize,
    'serving_g': servingG,
    'quantity': quantity,
    'pack_g': packG,
    'pack_unit': packUnit,
    'ingredients_text': ingredientsText,
    'source': source,
    'more': more,
  };

  factory OffProduct.fromCache(Map<String, dynamic> j) => OffProduct(
    barcode: j['barcode'] as String? ?? '',
    name: j['name'] as String? ?? '',
    brands: j['brands'] as String? ?? '',
    kcal100: _num(j['kcal100']),
    protein100: _num(j['protein100']),
    carbs100: _num(j['carbs100']),
    fat100: _num(j['fat100']),
    servingSize: j['serving_size'] as String?,
    servingG: _num(j['serving_g']),
    quantity: j['quantity'] as String?,
    packG: _nonNeg(j['pack_g']) == 0 ? null : _nonNeg(j['pack_g']),
    packUnit: j['pack_unit'] == 'ml' ? 'ml' : (j['pack_unit'] == 'g' ? 'g' : null),
    ingredientsText: j['ingredients_text'] as String? ?? '',
    source: j['source'] == productSourceUser ? productSourceUser : sourceOff,
    more: {
      if (j['more'] is Map)
        for (final e in (j['more'] as Map).entries) '${e.key}': _nonNeg(e.value),
    },
  );

  OffProduct copy() => OffProduct.fromCache(toJson())
    ..photos.addAll(photos)
    ..shareState = shareState
    ..sharedAt = sharedAt
    ..photosShared.addAll(photosShared);

  /// Fills only the empty fields of this product from [o] (never overwrites).
  /// Returns true when something was added.
  bool fillFrom(OffProduct? o) {
    if (o == null) return false;
    var added = false;
    String s(String a, String b) {
      if (a.isEmpty && b.isNotEmpty) added = true;
      return a.isEmpty ? b : a;
    }

    name = s(name, o.name);
    brands = s(brands, o.brands);
    ingredientsText = s(ingredientsText, o.ingredientsText);
    for (final k in nutrientKeys) {
      if (nutrient(k) == null && o.nutrient(k) != null) {
        setNutrient(k, o.nutrient(k));
        added = true;
      }
    }
    servingG ??= o.servingG;
    servingSize ??= o.servingSize;
    quantity ??= o.quantity;
    if (packG == null && o.packG != null) {
      packG = o.packG;
      packUnit = o.packUnit;
    }
    return added;
  }

  /// POST /api/products body: product facts only, nothing about the user.
  Map<String, dynamic> toServerJson() => {
    'barcode': barcode,
    // The server needs a name to create a product.
    'name': name.trim().isEmpty ? 'Unnamed product $barcode' : name.trim(),
    'brand': brands,
    'quantity': quantity ?? (packG == null ? null : '${fmtNum(packG!)} ${packUnit ?? 'g'}'),
    'serving_size_g': servingG,
    'nutrients': {for (final k in nutrientKeys) k: nutrient(k)},
    'ingredients_text': ingredientsText,
    'source': source,
  };

  /// GET /api/products/{barcode} answer -> product (null when unusable).
  static OffProduct? fromServerJson(String barcode, Object? j) {
    if (j is! Map) return null;
    String str(Object? v) => v is String ? v.trim() : '';
    final n = j['nutrients'] is Map ? j['nutrients'] as Map : const {};
    final p = OffProduct(
      barcode: barcode,
      name: str(j['name']),
      brands: str(j['brand']),
      quantity: str(j['quantity']).isEmpty ? null : str(j['quantity']),
      servingG: _nonNeg(j['serving_size_g']) == 0 ? null : _nonNeg(j['serving_size_g']),
      ingredientsText: str(j['ingredients_text']),
      source: j['source'] == sourceOff ? sourceOff : productSourceUser,
    );
    for (final k in nutrientKeys) {
      p.setNutrient(k, _nonNeg(n[k]));
    }
    return p;
  }
}

enum OffStatus { found, notFound, noNutrition, offline }

typedef OffLookup = ({OffStatus status, OffProduct? product});

/// Parses an Open Food Facts API v3 product response (any HTTP status).
OffLookup parseOffResponse(String barcode, Object? json) {
  if (json is! Map) return (status: OffStatus.notFound, product: null);
  final p = json['product'];
  final failed = json['status'] == 'failure' || p is! Map;
  if (failed) return (status: OffStatus.notFound, product: null);
  final n = p['nutriments'] is Map ? p['nutriments'] as Map : const {};
  var kcal = _nonNeg(n['energy-kcal_100g']);
  final kj = _nonNeg(n['energy-kj_100g']) ?? _nonNeg(n['energy_100g']);
  if (kcal == null && kj != null) kcal = kj / 4.184;
  String str(Object? v) => v is String ? v.trim() : '';
  final serving = _nonNeg(p['serving_quantity']);
  final prod = OffProduct(
    barcode: barcode,
    name: str(p['product_name']),
    brands: str(p['brands']).split(',').first.trim(),
    kcal100: kcal == null ? null : double.parse(kcal.toStringAsFixed(1)),
    protein100: _nonNeg(n['proteins_100g']),
    carbs100: _nonNeg(n['carbohydrates_100g']),
    fat100: _nonNeg(n['fat_100g']),
    servingSize: str(p['serving_size']).isEmpty ? null : str(p['serving_size']),
    servingG: serving == null || serving == 0 ? null : serving,
    quantity: str(p['quantity']).isEmpty ? null : str(p['quantity']),
    more: {
      'sugars': _nonNeg(n['sugars_100g']),
      'fiber': _nonNeg(n['fiber_100g']),
      'salt': _nonNeg(n['salt_100g']),
      'sat_fat': _nonNeg(n['saturated-fat_100g']),
    },
  );
  return (status: prod.hasNutrition ? OffStatus.found : OffStatus.noNutrition, product: prod);
}

/// Calories and macros for [grams] of a product (per-100 g values).
typedef Portion = ({double kcal, double? protein, double? carbs, double? fat});

Portion portionFor(OffProduct p, double grams) {
  double? scale(double? per100, [int digits = 1]) =>
      per100 == null ? null : double.parse((per100 * grams / 100).toStringAsFixed(digits));
  return (
    kcal: scale(p.kcal100, 0) ?? 0,
    protein: scale(p.protein100),
    carbs: scale(p.carbs100),
    fat: scale(p.fat100),
  );
}

/// A diet entry for [grams] of [p].
FoodEntry entryFromProduct(OffProduct p, double grams, {DateTime? at, String? date}) {
  final x = portionFor(p, grams);
  return FoodEntry.now(at: at, date: date)
    ..name = p.name.isEmpty ? 'Barcode ${p.barcode}' : p.title
    ..quantity = '${fmtNum(grams, 0)} g'
    ..calories = x.kcal
    ..proteinG = x.protein
    ..carbsG = x.carbs
    ..fatG = x.fat
    ..barcode = p.barcode
    ..source = sourceOff;
}

/// The newest entry of each distinct food name, newest first (pure).
List<FoodEntry> recentDistinct(Iterable<FoodEntry> entries, {int limit = 12}) {
  final l = entries.where((e) => !e.deleted && e.name.trim().isNotEmpty).toList()
    ..sort((a, b) => '${b.date} ${b.time}'.compareTo('${a.date} ${a.time}'));
  final seen = <String>{};
  return [
    for (final e in l)
      if (seen.add(e.name.trim().toLowerCase())) e,
  ].take(limit).toList();
}

// --------------------------------------------------------------------- DB

class FoodDb with UserTable {
  FoodDb._();
  static final FoodDb instance = FoodDb._();

  @override
  String get table => 'food';

  final changes = ValueNotifier<int>(0);

  Future<List<FoodEntry>> _query(String where, [List<Object?> args = const []]) async =>
      (await rows(where: where, args: args, orderBy: 'date DESC, time ASC'))
          .map(FoodEntry.fromRow)
          .toList();

  Future<List<FoodEntry>> onDate(String date) => _query('deleted = 0 AND date = ?', [date]);

  /// Every non-deleted entry (gamification derives diet XP from these).
  Future<List<FoodEntry>> live() => _query('deleted = 0');

  Future<void> save(FoodEntry e) async {
    e.touch();
    await put(e.toRow());
    changes.value++;
  }

  Future<void> softDelete(FoodEntry e) async {
    e.deleted = true;
    await save(e);
  }

  Future<List<FoodEntry>> dirty() => _query('dirty = 1');

  Future<void> markClean(List<FoodEntry> sent) => markCleanRows(sent.map((e) => e.toRow()));

  Future<int> applyRemote(List<FoodEntry> remote) async {
    final n = await applyRemoteRows(remote.map((e) => e.toRow()));
    if (n > 0) changes.value++;
    return n;
  }

  /// Latest distinct foods (by name), newest first: the "Recent" rows of
  /// the add-food sheet (ADDENDUM G1-B).
  Future<List<FoodEntry>> recent({int limit = 12}) async {
    final l = await rows(where: 'deleted = 0', orderBy: 'date DESC, time DESC', limit: 400);
    return recentDistinct(l.map(FoodEntry.fromRow), limit: limit);
  }

  /// Recent/frequent foods for one-tap chips: most used names first (the
  /// latest entry of each name is the template).
  Future<List<FoodEntry>> frequent({int limit = 12}) async {
    final l = await rows(where: 'deleted = 0', orderBy: 'date DESC, time DESC', limit: 400);
    final counts = <String, int>{};
    final latest = <String, FoodEntry>{};
    for (final r in l) {
      final e = FoodEntry.fromRow(r);
      final k = e.name.trim().toLowerCase();
      if (k.isEmpty) continue;
      counts[k] = (counts[k] ?? 0) + 1;
      latest.putIfAbsent(k, () => e);
    }
    final keys = latest.keys.toList()..sort((a, b) => counts[b]!.compareTo(counts[a]!));
    return [for (final k in keys.take(limit)) latest[k]!];
  }

  /// Local product cache (offline repeat scans, label photos, share queue).
  Future<OffProduct?> cachedProduct(String barcode) async {
    final l = await (await db).query(
      'food_products',
      where: 'barcode = ?',
      whereArgs: [barcode],
    );
    return l.isEmpty ? null : productFromRow(l.first);
  }

  /// Lookup result into the cache: fills empty fields of an existing row and
  /// keeps its photos, ingredients and share state.
  Future<void> cacheProduct(OffProduct p) async {
    final old = await cachedProduct(p.barcode);
    await putProduct(old == null ? p : (old..fillFrom(p)));
  }

  Future<void> putProduct(OffProduct p) async => (await db).insert(
    'food_products',
    productToRow(p),
    conflictAlgorithm: ConflictAlgorithm.replace,
  );

  Future<List<OffProduct>> productsWhere(String where, [List<Object?> args = const []]) async =>
      (await (await db).query('food_products', where: where, whereArgs: args, orderBy: 'fetched_at'))
          .map(productFromRow)
          .whereType<OffProduct>()
          .toList();
}

String _col(String k) => '${k}_100g';

Map<String, Object?> productToRow(OffProduct p) => {
  'barcode': p.barcode,
  'json': jsonEncode(p.toJson()),
  'fetched_at': nowUtc(),
  'name': p.name,
  'brand': p.brands,
  'quantity': p.quantity,
  'serving_size_g': p.servingG,
  for (final k in nutrientKeys) _col(k): p.nutrient(k),
  'ingredients_text': p.ingredientsText,
  'source': p.source,
  for (final r in photoRoles) 'photo_$r': p.photos[r],
  'photos_shared': (p.photosShared.toList()..sort()).join(','),
  'shared_at': p.sharedAt,
  'share_state': p.shareState,
};

/// Cache row -> product (v6 rows only have the json column).
OffProduct? productFromRow(Map<String, Object?> r) {
  try {
    final p = OffProduct.fromCache(
      Map<String, dynamic>.from(jsonDecode(r['json'] as String) as Map),
    );
    final cols = OffProduct(barcode: p.barcode, ingredientsText: r['ingredients_text'] as String? ?? '');
    for (final k in nutrientKeys) {
      cols.setNutrient(k, _nonNeg(r[_col(k)]));
    }
    p.fillFrom(cols);
    for (final role in photoRoles) {
      final f = r['photo_$role'];
      if (f is String && f.isNotEmpty) p.photos[role] = f;
    }
    final shared = r['photos_shared'];
    if (shared is String && shared.isNotEmpty) p.photosShared.addAll(shared.split(','));
    p
      ..shareState = r['share_state'] as String? ?? ''
      ..sharedAt = r['shared_at'] as String?;
    return p;
  } catch (_) {
    return null;
  }
}
