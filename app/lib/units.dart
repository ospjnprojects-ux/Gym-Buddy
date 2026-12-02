/// Weight units (ADDENDUM O): storage is ALWAYS kg; kg <-> lb is display and
/// input only. Pure functions plus the app-wide unit setting.
library;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'set_bars.dart' show WeightUnit, kgPerLb;

export 'set_bars.dart' show WeightUnit, kgPerLb;

/// "kg" / "lb".
String unitLabel(WeightUnit u) => u == WeightUnit.kg ? 'kg' : 'lb';

/// Wire / preference name ("kg" | "lb"); unknown -> kg.
WeightUnit unitFromName(Object? v) => v == 'lb' ? WeightUnit.lb : WeightUnit.kg;

double _round(double v, int decimals) {
  final f = _pow10(decimals);
  return (v * f).round() / f;
}

double _pow10(int n) {
  var f = 1.0;
  for (var i = 0; i < n; i++) {
    f *= 10;
  }
  return f;
}

/// Kilograms -> pounds (exact, unrounded).
double kgToLb(double kg) => kg / kgPerLb;

/// Pounds -> kilograms (exact, unrounded).
double lbToKg(double lb) => lb * kgPerLb;

/// The number to SHOW for [kg] in [unit]: kg to 2 decimals; lb to 1 decimal,
/// snapped to a whole number when within 0.05 (so 5 lb typed -> stored kg ->
/// shown as 5, not 5.0001).
double displayWeight(double kg, WeightUnit unit) {
  if (unit == WeightUnit.kg) return _round(kg, 2);
  final lb = kgToLb(kg);
  final whole = lb.roundToDouble();
  return (lb - whole).abs() < 0.05 ? whole : _round(lb, 1);
}

/// The number to STORE (kg, 4 decimals) for a value typed in [unit].
double storedKg(double value, WeightUnit unit) =>
    _round(unit == WeightUnit.kg ? value : lbToKg(value), 4);

/// "60", "62.5" (no suffix, no trailing zeros).
String trimNumber(double v) {
  if (v == v.roundToDouble()) return v.toInt().toString();
  return v.toStringAsFixed(2).replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
}

/// A weight number in [unit] without a suffix: 62.5 / 138.
String weightNumber(double kg, WeightUnit unit) => trimNumber(displayWeight(kg, unit));

/// "60kg" / "132.3lb"; null kg -> "" (no weight).
String formatWeightIn(double? kg, [WeightUnit unit = WeightUnit.kg]) =>
    kg == null ? '' : '${weightNumber(kg, unit)}${unitLabel(unit)}';

/// A parsed typed weight: the value in kg and the unit it was typed in.
typedef ParsedWeight = ({double kg, WeightUnit unit});

final _weightText = RegExp(r'^([0-9]*[.,]?[0-9]+|[0-9]+[.,])\s*(kgs?|kilos?|lbs?|pounds?|#)?$', caseSensitive: false);

/// Parses typed weight text. A unit suffix in the text (kg, kgs, lb, lbs,
/// pounds, #) wins over [defaultUnit]; comma decimals are accepted. Null for
/// empty, negative, non-numeric or absurd (> 2000 kg) input. Zero is valid.
ParsedWeight? parseWeightWithUnit(String text, WeightUnit defaultUnit) {
  final m = _weightText.firstMatch(text.trim());
  if (m == null) return null;
  final n = double.tryParse(m[1]!.replaceAll(',', '.'));
  if (n == null || !n.isFinite) return null;
  final suffix = m[2]?.toLowerCase();
  final unit = suffix == null
      ? defaultUnit
      : (suffix.startsWith('k') ? WeightUnit.kg : WeightUnit.lb);
  final kg = storedKg(n, unit);
  if (kg > 2000) return null;
  return (kg: kg, unit: unit);
}

/// The typed weight in kg (see [parseWeightWithUnit]); null when invalid.
double? parseWeightKg(String text, WeightUnit defaultUnit) =>
    parseWeightWithUnit(text, defaultUnit)?.kg;

/// App-wide weight unit (Settings). Device-wide, default kg. Tests may replace
/// the value directly.
class UnitSetting {
  UnitSetting._();
  static const key = 'weight_unit';
  static final ValueNotifier<WeightUnit> unit = ValueNotifier(WeightUnit.kg);

  static Future<void> load() async {
    try {
      unit.value = unitFromName((await SharedPreferences.getInstance()).getString(key));
    } catch (_) {}
  }

  static Future<void> set(WeightUnit u) async {
    unit.value = u;
    try {
      await (await SharedPreferences.getInstance()).setString(key, unitLabel(u));
    } catch (_) {}
  }
}
