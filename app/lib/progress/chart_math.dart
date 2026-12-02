/// Axis maths for the Progress graphs (pure Dart): "nice" ranges, the
/// nearest data slot under a finger, and compact number labels.
library;

import 'dart:math' as math;

/// A round number >= [v] (1, 1.2, 1.5, 2, 2.5, 3, 4, 5, 6, 8 x 10^k), at
/// least [floor].
double niceCeil(double v, {double floor = 1}) {
  if (!v.isFinite || v <= floor) return floor;
  final p = math.pow(10, (math.log(v) / math.ln10).floor()).toDouble();
  for (final m in const [1.0, 1.2, 1.5, 2.0, 2.5, 3.0, 4.0, 5.0, 6.0, 8.0, 10.0]) {
    if (m * p >= v - 1e-9) return m * p;
  }
  return 10 * p;
}

/// A y range that does NOT start at zero (top weight, pace): the bars
/// start a little below the smallest value so progress is visible; rounded
/// to a nice step. The base label shows where it starts.
({double lo, double hi}) floatingRange(Iterable<double> values) {
  final l = values.where((v) => v.isFinite).toList();
  if (l.isEmpty) return (lo: 0, hi: 1);
  final mn = l.reduce(math.min), mx = l.reduce(math.max);
  var span = mx - mn;
  if (span <= 0) span = math.max(mx.abs() * 0.1, 1);
  final rawLo = math.max(0.0, mn - span * 0.9), rawHi = mx + span * 0.15;
  final step = niceCeil((rawHi - rawLo) / 4, floor: 0.1);
  final lo = (rawLo / step).floorToDouble() * step;
  final hi = (rawHi / step).ceilToDouble() * step;
  return (lo: lo, hi: hi > lo ? hi : lo + step);
}

/// A y range for a line of [values] (body weight): padded so the line never
/// touches the edges, at least [minSpan] tall, rounded to [step].
({double lo, double hi}) paddedRange(Iterable<double> values, {double minSpan = 2, double step = 1}) {
  final l = values.where((v) => v.isFinite).toList();
  if (l.isEmpty) return (lo: 0, hi: 1);
  var lo = l.reduce(math.min), hi = l.reduce(math.max);
  final pad = math.max((hi - lo) * 0.15, minSpan / 2);
  lo -= pad;
  hi += pad;
  lo = (lo / step).floorToDouble() * step;
  hi = (hi / step).ceilToDouble() * step;
  return (lo: lo, hi: hi);
}

/// Index of the slot under [dx] for [count] equal slots across [width]
/// (clamped; -1 when there are none).
int slotAt(double dx, double width, int count) {
  if (count <= 0 || width <= 0) return -1;
  return (dx / width * count).floor().clamp(0, count - 1);
}

/// Centre x of slot [i].
double slotCenter(int i, double width, int count) => (i + 0.5) * width / count;

/// 950 -> "950", 1250 -> "1.3k", 12500 -> "13k".
String compactNumber(double v) {
  final a = v.abs();
  if (a >= 10000) return '${(v / 1000).round()}k';
  if (a >= 1000) return '${(v / 1000).toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '')}k';
  if (a >= 100 || v == v.roundToDouble()) return '${v.round()}';
  return v.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');
}

/// 330 s -> "5:30".
String clockText(double seconds) {
  final s = seconds.round();
  final h = s ~/ 3600, m = (s % 3600) ~/ 60, r = s % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(r)}' : '$m:${two(r)}';
}

/// 75.4 min -> "1h 15m", 42 -> "42m".
String minutesText(double minutes) {
  final m = minutes.round();
  return m >= 60 ? '${m ~/ 60}h ${m % 60}m' : '${m}m';
}
