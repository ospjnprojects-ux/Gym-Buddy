/// PORTIONS (ADDENDUM G1-B): a pack shows per-100 values but the pack is not
/// 100 g, so the amount actually eaten is noted. Pure Dart (no Flutter):
/// what can be eaten ([FoodChoice]), the one-tap portion options (Whole pack,
/// 1/2, 1/4, 1 serving, custom grams), the math, and the diary entry with the
/// G1-B keys (grams, portion, sugars_g, fiber_g, salt_g, sat_fat_g).
/// Liquids: 1 ml is counted as 1 g and the portion is marked approximate.
library;

import '../food_model.dart';
import '../label_ui/net_quantity.dart';

/// Nutrients of an amount (per 100 g/ml, per serving, or eaten).
class Nutrients {
  const Nutrients({this.kcal, this.protein, this.carbs, this.fat, this.sugars, this.fiber, this.salt, this.satFat});

  final double? kcal, protein, carbs, fat, sugars, fiber, salt, satFat;

  bool get isEmpty => [kcal, protein, carbs, fat, sugars, fiber, salt, satFat].every((v) => v == null);

  Nutrients scale(double f) {
    double? s(double? v) => v == null ? null : v * f;
    return Nutrients(
      kcal: s(kcal),
      protein: s(protein),
      carbs: s(carbs),
      fat: s(fat),
      sugars: s(sugars),
      fiber: s(fiber),
      salt: s(salt),
      satFat: s(satFat),
    );
  }

  /// Per-100 values of a product (null when it has none at all).
  static Nutrients? ofProduct(OffProduct p) {
    final n = Nutrients(
      kcal: p.kcal100,
      protein: p.protein100,
      carbs: p.carbs100,
      fat: p.fat100,
      sugars: p.more['sugars'],
      fiber: p.more['fiber'],
      salt: p.more['salt'],
      satFat: p.more['sat_fat'],
    );
    return n.kcal == null ? null : n;
  }

  /// What one diary entry recorded (the amount eaten).
  static Nutrients ofEntry(FoodEntry e) => Nutrients(
    kcal: e.calories,
    protein: e.proteinG,
    carbs: e.carbsG,
    fat: e.fatG,
    sugars: e.sugarsG,
    fiber: e.fiberG,
    salt: e.saltG,
    satFat: e.satFatG,
  );
}

/// Something the user can eat: a product, a food logged before, or a menu
/// item without nutrition data yet.
class FoodChoice {
  FoodChoice({
    required this.name,
    this.barcode,
    this.source = sourceManual,
    this.per100,
    this.perUnit,
    this.unitLabel,
    this.unitGrams,
    this.packG,
    this.servingG,
    this.servingLabel,
    this.liquid = false,
    this.kindLabel = '',
    this.product,
    this.template,
  });

  /// A packaged product (per-100 values, pack and serving size).
  factory FoodChoice.product(OffProduct p) {
    final net = p.packG != null
        ? NetQuantity(p.packG!, p.packUnit ?? 'g')
        : (p.quantity == null ? null : parseNetAmount(p.quantity!));
    final liquid =
        net?.isLiquid ?? (p.servingSize != null && RegExp(r'\bml\b', caseSensitive: false).hasMatch(p.servingSize!));
    return FoodChoice(
      name: p.name.isEmpty ? 'Barcode ${p.barcode}' : p.title,
      barcode: p.barcode,
      source: p.source == sourceOff ? sourceOff : sourceManual,
      per100: Nutrients.ofProduct(p),
      packG: net?.amount,
      servingG: p.servingG,
      servingLabel: p.servingSize,
      liquid: liquid,
      kindLabel: 'Product',
      product: p,
    );
  }

  /// A food logged before ("eat it again" with another amount). With the
  /// grams known the values are turned back into per 100 g; otherwise the
  /// old entry is ONE serving (1x, 1/2, 2x).
  factory FoodChoice.entry(FoodEntry e) {
    final g = e.grams;
    final eaten = Nutrients.ofEntry(e);
    final perG = e.portion?.basis == portionPer100 && g != null && g > 0;
    double? serving;
    final p = e.portion;
    if (perG && p != null && p.kind == 'serving' && p.value > 0) serving = g / p.value;
    return FoodChoice(
      name: e.name,
      barcode: e.barcode,
      source: e.source,
      per100: perG ? eaten.scale(100 / g) : null,
      perUnit: perG ? null : eaten,
      unitLabel: e.quantity,
      unitGrams: g,
      packG: e.portion?.packG,
      servingG: serving,
      liquid: e.portion?.unit == 'ml',
      kindLabel: 'Logged food',
      template: e,
    );
  }

  /// A menu item without nutrition data (ingredient, dish to define): only
  /// the amount is noted; kcal can be typed.
  factory FoodChoice.named(String name, {String kindLabel = ''}) => FoodChoice(name: name, kindLabel: kindLabel);

  final String name, source, kindLabel;
  final String? barcode;

  /// Per 100 g (or ml).
  final Nutrients? per100;

  /// One serving as logged before (when no grams are known).
  final Nutrients? perUnit;
  final String? unitLabel;
  final double? unitGrams;

  /// Pack and serving size in g (or ml when [liquid]).
  final double? packG, servingG;
  final String? servingLabel;
  final bool liquid;
  final OffProduct? product;
  final FoodEntry? template;

  String get unit => liquid ? 'ml' : 'g';
  bool get hasNutrition => per100 != null || perUnit != null;

  /// Key of the "last portion" memory: one per product, else per name.
  String get memoryKey => barcode != null && barcode!.isNotEmpty ? 'barcode:$barcode' : 'name:${name.trim().toLowerCase()}';
}

/// One one-tap chip of the portion step.
class PortionOption {
  const PortionOption(this.id, this.label, this.portion);
  final String id, label;
  final FoodPortion portion;
}

FoodPortion _p(FoodChoice c, String kind, double value, {String basis = portionPer100}) => FoodPortion(
  kind: kind,
  value: value,
  packG: c.packG,
  basis: basis,
  approx: c.liquid && basis == portionPer100,
  unit: c.liquid ? 'ml' : null,
);

/// A custom amount in g (ml for drinks).
FoodPortion gramsPortion(FoodChoice c, double g) => _p(c, 'grams', double.parse(g.toStringAsFixed(1)));

/// The chips for [c], in order (the custom slider is separate).
List<PortionOption> portionOptions(FoodChoice c) {
  if (c.per100 == null && c.perUnit != null) {
    return [
      PortionOption('unit-1', '1x', _p(c, 'serving', 1, basis: portionPerServing)),
      PortionOption('unit-0.5', '1/2', _p(c, 'serving', 0.5, basis: portionPerServing)),
      PortionOption('unit-2', '2x', _p(c, 'serving', 2, basis: portionPerServing)),
    ];
  }
  return [
    if (c.packG != null) ...[
      PortionOption('pack', 'Whole pack', _p(c, 'pack', 1)),
      PortionOption('half', '1/2', _p(c, 'fraction', 0.5)),
      PortionOption('quarter', '1/4', _p(c, 'fraction', 0.25)),
    ],
    if (c.servingG != null) PortionOption('serving', '1 serving', _p(c, 'serving', 1)),
    if (c.packG == null && c.servingG == null) PortionOption('g100', '100 ${c.unit}', gramsPortion(c, 100)),
  ];
}

/// Amount eaten in g (ml for drinks); null when it cannot be known.
double? gramsOf(FoodChoice c, FoodPortion p) {
  final pack = p.packG ?? c.packG;
  final g = switch (p.kind) {
    'pack' || 'fraction' => pack == null ? null : pack * p.value,
    'serving' when p.basis == portionPerServing => c.unitGrams == null ? null : c.unitGrams! * p.value,
    'serving' => c.servingG == null ? null : c.servingG! * p.value,
    _ => p.value,
  };
  return g == null ? null : double.parse(g.toStringAsFixed(1));
}

/// Nutrients eaten (null when the food has no nutrition data).
Nutrients? nutrientsOf(FoodChoice c, FoodPortion p) {
  if (p.basis == portionPerServing) return c.perUnit?.scale(p.value);
  final g = gramsOf(c, p);
  if (c.per100 == null || g == null) return null;
  return c.per100!.scale(g / 100);
}

String _frac(double v) => switch (v) {
  0.5 => '1/2',
  0.25 => '1/4',
  0.75 => '3/4',
  final x when x == x.roundToDouble() => fmtNum(x, 0),
  final x => fmtNum(x, 2),
};

/// "Whole pack (200 g)", "1/2 pack (100 g)", "1 serving (30 g)", "150 g",
/// "250 ml (about 250 g)", "1 bowl" (as last time), "2 x 1 bowl".
String portionLabel(FoodChoice c, FoodPortion p) {
  final g = gramsOf(c, p);
  String amount(double v) => c.liquid ? '${fmtNum(v, 0)} ml (about ${fmtNum(v, 0)} g)' : '${fmtNum(v, 0)} g';
  final inBrackets = g == null ? '' : ' (${c.liquid ? '${fmtNum(g, 0)} ml' : '${fmtNum(g, 0)} g'})';
  return switch (p.kind) {
    'pack' => p.value == 1 ? 'Whole pack$inBrackets' : '${_frac(p.value)} packs$inBrackets',
    'fraction' => '${_frac(p.value)} pack$inBrackets',
    'serving' when p.basis == portionPerServing =>
      p.value == 1 ? (c.unitLabel ?? '1 portion') : '${_frac(p.value)} x ${c.unitLabel ?? 'portion'}',
    'serving' => '${_frac(p.value)} serving${p.value == 1 ? '' : 's'}$inBrackets',
    _ => amount(p.value),
  };
}

/// Highest value of the custom slider.
double sliderMax(FoodChoice c) {
  final base = [c.packG, c.servingG == null ? null : c.servingG! * 4, 500.0].whereType<double>();
  final m = base.reduce((a, b) => a > b ? a : b);
  final top = c.packG != null && c.packG! >= m ? c.packG! * 1.5 : m;
  return (top / 10).ceilToDouble() * 10;
}

/// The portion the step starts on: the one remembered for this food when it
/// still fits, else Whole pack (packs up to 250 g/ml), 1 serving, the pack,
/// 100 g.
FoodPortion defaultPortion(FoodChoice c, {FoodPortion? remembered}) {
  final opts = portionOptions(c);
  if (remembered != null) {
    final fits = switch (remembered.kind) {
      'pack' || 'fraction' => c.packG != null,
      'serving' when remembered.basis == portionPerServing => c.per100 == null && c.perUnit != null,
      'serving' => c.servingG != null,
      _ => c.per100 != null || c.perUnit == null,
    };
    if (fits) return _p(c, remembered.kind, remembered.value, basis: remembered.basis);
  }
  if (opts.isEmpty) return gramsPortion(c, 100);
  if (c.packG != null && c.packG! <= 250) return opts.first.portion;
  return opts.firstWhere((o) => o.id == 'serving', orElse: () => opts.first).portion;
}

double? _r(double? v, [int digits = 1]) => v == null ? null : double.parse(v.toStringAsFixed(digits));

/// The diary entry for eating [p] of [c]. Calories/macros are the amounts
/// EATEN (as before G1); the G1-B keys carry grams, portion and the extra
/// nutrients. [kcalOverride] = calories typed for a food without data.
FoodEntry entryFor(
  FoodChoice c,
  FoodPortion p, {
  required String date,
  DateTime? at,
  String? meal,
  double? kcalOverride,
}) {
  final n = nutrientsOf(c, p);
  final e = FoodEntry.now(at: at, date: date)
    ..name = c.name
    ..quantity = portionLabel(c, p)
    ..calories = kcalOverride ?? _r(n?.kcal, 0) ?? 0
    ..proteinG = _r(n?.protein)
    ..carbsG = _r(n?.carbs)
    ..fatG = _r(n?.fat)
    ..sugarsG = _r(n?.sugars)
    ..fiberG = _r(n?.fiber)
    ..saltG = _r(n?.salt, 2)
    ..satFatG = _r(n?.satFat)
    ..grams = gramsOf(c, p)
    ..portion = p
    ..barcode = c.barcode
    ..source = c.source;
  if (meal != null) e.meal = meal;
  return e;
}
