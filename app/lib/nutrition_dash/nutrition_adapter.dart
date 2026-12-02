/// ADDENDUM G1-C: the ONE place the nutrition dashboard and the home-screen
/// food widget read a [FoodEntry]. It understands the G1-B data contract
/// (`sugars_g`, `fiber_g`, `salt_g`, `sat_fat_g`, `grams`, `portion`) whether
/// those keys live in `entry.extra` (old builds, unknown keys preserved) or in
/// typed fields (they are read through `toJson()`, which carries both under
/// the same wire key). Missing, empty, negative or non-numeric values are
/// UNKNOWN (null), never zero, so entries logged before 0.17.0 keep working.
library;

import '../food_model.dart';

/// Energy per gram (the label convention): protein 4, carbs 4, fat 9 kcal/g.
const kcalPerGProtein = 4.0, kcalPerGCarbs = 4.0, kcalPerGFat = 9.0;

/// Wire keys of the G1-B contract.
const kSugarsG = 'sugars_g', kFiberG = 'fiber_g', kSaltG = 'salt_g', kSatFatG = 'sat_fat_g';
const kGrams = 'grams', kPortion = 'portion';

double? _num(Object? v) {
  double? d;
  if (v is num) d = v.toDouble();
  if (v is String) d = double.tryParse(v.trim().replaceAll(',', '.'));
  if (d == null || !d.isFinite || d < 0) return null;
  return d;
}

/// The amount eaten (G1-B `portion`): {kind: pack|fraction|serving|grams,
/// value, pack_g, basis: per100|perserving}. Unknown kinds are kept as text.
class PortionInfo {
  const PortionInfo({required this.kind, this.value, this.packG, this.basis, this.approx = false});

  final String kind;
  final double? value;
  final double? packG;
  final String? basis;

  /// Flagged approximate by the writer (e.g. ml counted as g).
  final bool approx;

  static PortionInfo? parse(Object? raw) {
    if (raw is! Map) return null;
    final kind = raw['kind'];
    if (kind is! String || kind.trim().isEmpty) return null;
    final b = raw['basis'];
    return PortionInfo(
      kind: kind.trim(),
      value: _num(raw['value']),
      packG: _num(raw['pack_g']),
      basis: b is String && b.isNotEmpty ? b : null,
      approx: raw['approx'] == true,
    );
  }

  /// "whole pack", "1/2 pack", "2 servings", "150 g".
  String get label {
    final v = value;
    switch (kind) {
      case 'pack':
        if (v == null || v == 1) return 'whole pack';
        return '${fmtNum(v, 2)} packs';
      case 'fraction':
        if (v == null) return 'part of a pack';
        for (final (f, s) in const [(0.5, '1/2'), (0.25, '1/4'), (0.75, '3/4'), (1 / 3, '1/3'), (2 / 3, '2/3')]) {
          if ((v - f).abs() < 0.005) return '$s pack';
        }
        if (v >= 1) return v == 1 ? 'whole pack' : '${fmtNum(v, 2)} packs';
        return '${fmtNum(v * 100, 0)}% of a pack';
      case 'serving':
        if (v == null || v == 1) return '1 serving';
        return '${fmtNum(v, 2)} servings';
      case 'grams':
        return v == null ? 'weighed' : '${fmtNum(v, 0)} g';
      default:
        return v == null ? kind : '${fmtNum(v, 2)} $kind';
    }
  }
}

/// Read-only nutrition view of one entry. Calories and P/C/F are the amounts
/// EATEN (already scaled, as before 0.17.0); the extra nutrients too.
class NutritionFacts {
  NutritionFacts._(this.entry, this.sugars, this.fiber, this.salt, this.satFat, this.grams, this.portion, this.approx, this.approxReason);

  factory NutritionFacts.of(FoodEntry e) {
    final j = e.toJson(); // extra keys + typed fields, one wire map
    final portion = PortionInfo.parse(j[kPortion]);
    final grams = _num(j[kGrams]);
    final qty = (e.quantity ?? '').toLowerCase();
    String? reason;
    if (portion?.approx == true || j['approx'] == true) {
      reason = 'approximate amount';
    } else if (grams != null && RegExp(r'\d\s*(ml|l)\b').hasMatch(qty)) {
      reason = 'ml counted as g';
    } else if (portion != null && (portion.kind == 'pack' || portion.kind == 'fraction') && portion.packG == null && grams == null) {
      reason = 'pack size unknown';
    } else if (portion != null && portion.kind == 'serving' && grams == null) {
      reason = 'serving size unknown';
    }
    return NutritionFacts._(
      e,
      _num(j[kSugarsG]),
      _num(j[kFiberG] ?? j['fibre_g']),
      _num(j[kSaltG]),
      _num(j[kSatFatG]),
      grams,
      portion,
      reason != null,
      reason,
    );
  }

  final FoodEntry entry;
  final double? sugars, fiber, salt, satFat;

  /// Amount eaten in g (or ml) when the writer knew it.
  final double? grams;
  final PortionInfo? portion;

  /// The amount is an estimate (portion of an unknown pack, ml as g, ...).
  final bool approx;
  final String? approxReason;

  double get kcal => entry.calories;
  double? get protein => entry.proteinG;
  double? get carbs => entry.carbsG;
  double? get fat => entry.fatG;
  bool get hasMacros => protein != null || carbs != null || fat != null;

  /// For the detailed list: "1/2 pack (about 75 g)", "about 250 g: ml counted as g".
  String? get note {
    final parts = <String>[];
    final p = portion;
    if (p != null && (p.kind != 'grams' || grams == null)) parts.add(p.label);
    if (grams != null) parts.add('${fmtNum(grams!, 0)} g');
    if (parts.isEmpty && !approx) return null;
    final head = parts.isEmpty ? '' : parts.join(', ');
    if (!approx) return head;
    return head.isEmpty ? 'about: $approxReason' : 'about $head ($approxReason)';
  }
}
