/// Stepping math for the set bars (ADDENDUM O): pure functions, no clock, no
/// UI. All weights are kg. A machine's [WeightRules] give either a step grid
/// (anchored at [WeightRules.minKg], else 0) or an explicit custom list,
/// optionally bounded by min / max.
library;

import 'set_bars.dart' show WeightRules;

const _eps = 1e-6;

/// Tolerance in GRID units (fractions of a step) so 4-decimal tidying never
/// makes a step stick.
const _gridEps = 1e-3;

/// Rounds away floating point noise (4 decimals).
double tidy(double v) => (v * 10000).round() / 10000;

/// The custom list restricted to [min, max], sorted; null when there is none.
List<double>? _list(WeightRules r) {
  final c = r.customKg;
  if (c == null || c.isEmpty) return null;
  final l = [
    for (final w in c)
      if (w.isFinite && w > 0 && (r.minKg == null || w >= r.minKg! - _eps) && (r.maxKg == null || w <= r.maxKg! + _eps)) w,
  ]..sort();
  return l.isEmpty ? null : l;
}

double _step(WeightRules r) => r.stepKg.isFinite && r.stepKg > 0 ? r.stepKg : 2.5;

double _origin(WeightRules r) => r.minKg ?? 0;

/// One step from [current] (null = no weight = 0) in [direction] (> 0 up,
/// < 0 down, 0 = unchanged). Never moves the opposite way:
///  - custom list: the next listed weight above / below; at the ends it stays;
///  - otherwise the next point of the step grid (anchored at min, else 0), so
///    an off-grid value first snaps onto the grid;
///  - min / max clamp; with NO min, stepping down to zero or below returns
///    null (bodyweight / no weight).
double? nextWeight(double? current, WeightRules rules, int direction) {
  if (direction == 0) return current;
  final cur = current ?? 0;
  final list = _list(rules);
  final lo = rules.minKg, hi = rules.maxKg;
  if (direction > 0) {
    double? cand;
    if (list != null) {
      for (final w in list) {
        if (w > cur + _eps) {
          cand = w;
          break;
        }
      }
    } else {
      final step = _step(rules), o = _origin(rules);
      cand = tidy(o + ((cur - o) / step + _gridEps).floor() * step + step);
    }
    if (cand == null) return current; // end of the list
    if (lo != null && cand < lo - _eps) cand = lo;
    if (hi != null && cand > hi + _eps) return current; // at (or beyond) the top
    return cand;
  }
  double? cand;
  if (list != null) {
    for (final w in list.reversed) {
      if (w < cur - _eps) {
        cand = w;
        break;
      }
    }
  } else {
    final step = _step(rules), o = _origin(rules);
    cand = tidy(o + ((cur - o) / step - _gridEps).ceil() * step - step);
  }
  if (lo != null) {
    if (cand == null) return current;
    if (cand < lo - _eps) return cur > lo + _eps ? lo : current;
    return cand;
  }
  if (cand == null || cand <= _eps) return null; // down to zero = no weight
  return cand;
}

/// The allowed weight nearest to [kg] (ties go up), clamped to min / max.
/// Null in = null out; without a min, zero or less is "no weight" (null).
double? snapWeight(double? kg, WeightRules rules) {
  if (kg == null || !kg.isFinite) return null;
  final lo = rules.minKg, hi = rules.maxKg;
  if (lo == null && kg <= _eps) return null;
  final list = _list(rules);
  double v;
  if (list != null) {
    v = list.first;
    var best = (v - kg).abs();
    for (final w in list) {
      final d = (w - kg).abs();
      if (d < best - _eps || ((d - best).abs() <= _eps && w > v)) {
        v = w;
        best = d;
      }
    }
  } else {
    final step = _step(rules), o = _origin(rules);
    final k = ((kg - o) / step + 0.5 + _gridEps).floor();
    v = tidy(o + k * step);
    if (hi != null && v > hi + _eps) v = tidy(o + ((hi - o) / step + _gridEps).floor() * step);
  }
  if (lo != null && v < lo) v = lo;
  if (hi != null && v > hi) v = hi;
  if (lo == null && v <= _eps) return null;
  return v;
}

/// Every selectable weight in order (custom list, or the grid from min [or one
/// step] up to max); with no max at most [maxCount] values. For pickers.
List<double> weightChoices(WeightRules rules, {int maxCount = 200}) {
  final list = _list(rules);
  if (list != null) return list.take(maxCount).toList();
  final step = _step(rules), o = _origin(rules);
  final out = <double>[];
  var k = rules.minKg == null ? 1 : 0;
  while (out.length < maxCount) {
    final v = tidy(o + k * step);
    if (rules.maxKg != null && v > rules.maxKg! + _eps) break;
    out.add(v);
    k++;
  }
  return out;
}

/// Reps one step up / down (never below 0 or above 9999).
int nextReps(int current, int direction) =>
    (current + (direction > 0 ? 1 : direction < 0 ? -1 : 0)).clamp(0, 9999);

/// A generic numeric step on a grid (cardio speed / incline): [current] moved by
/// [direction] steps of [step], clamped to [min, max], never below 0.
double nextOnGrid(double current, double step, int direction, {double min = 0, double? max}) {
  if (direction == 0 || !step.isFinite || step <= 0) return current;
  final n = (current - min) / step;
  final k = direction > 0 ? (n + _gridEps).floor() + 1 : (n - _gridEps).ceil() - 1;
  var v = tidy(min + k * step);
  if (v < min) v = min;
  if (max != null && v > max) v = max;
  return v;
}
