/// Small clock helpers shared by the reminder engines (ADDENDUM V). Pure
/// Dart: every function takes the time it needs, none reads the clock.
library;

import 'dart:math' as math;

const minutesPerDay = 1440;

/// Minutes since local midnight of [t] (converted to local time first).
int minuteOfDay(DateTime t) {
  final l = t.toLocal();
  return l.hour * 60 + l.minute;
}

/// Parses a UTC (or offset) ISO timestamp; null when unparseable.
DateTime? parseIso(String? s) => s == null || s.isEmpty ? null : DateTime.tryParse(s);

/// "YYYY-MM-DD" of the LOCAL day of [t].
String localDay(DateTime t) {
  final l = t.toLocal();
  return '${l.year.toString().padLeft(4, '0')}-${l.month.toString().padLeft(2, '0')}-'
      '${l.day.toString().padLeft(2, '0')}';
}

/// Local midnight of the day of [t].
DateTime dayStart(DateTime t) {
  final l = t.toLocal();
  return DateTime(l.year, l.month, l.day);
}

/// The local date [days] after [t]'s day (calendar arithmetic, DST safe).
DateTime addDays(DateTime t, int days) {
  final l = t.toLocal();
  return DateTime(l.year, l.month, l.day + days);
}

/// [minutes] since midnight on the local day of [day] (may exceed 24 h).
DateTime atMinute(DateTime day, int minutes) {
  final l = day.toLocal();
  return DateTime(l.year, l.month, l.day, 0, minutes);
}

/// Signed circular difference a - b in minutes, in [-720, 720).
int circularDiff(int a, int b) {
  final d = (a - b) % minutesPerDay;
  return d >= 720 ? d - minutesPerDay : d;
}

int wrapMinute(num m) {
  final r = m.round() % minutesPerDay;
  return r < 0 ? r + minutesPerDay : r;
}

/// "18:38" (24 h, zero padded). Uses the local time of [t].
String hhmm(DateTime t) {
  final l = t.toLocal();
  return '${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
}

/// "19:05" of a minutes-since-midnight value.
String minutesText(int minutes) {
  final m = wrapMinute(minutes);
  return '${(m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}';
}

/// Median of [v] (average of the two middle values for an even count).
double median(List<double> v) {
  if (v.isEmpty) return 0;
  final s = [...v]..sort();
  final n = s.length;
  return n.isOdd ? s[n ~/ 2] : (s[n ~/ 2 - 1] + s[n ~/ 2]) / 2;
}

/// Circular mean of minute-of-day values (null when they cancel out).
int? circularMean(List<int> minutes) {
  if (minutes.isEmpty) return null;
  var s = 0.0, c = 0.0;
  for (final m in minutes) {
    final a = m * 2 * math.pi / minutesPerDay;
    s += math.sin(a);
    c += math.cos(a);
  }
  if (math.sqrt(s * s + c * c) < 1e-9 * minutes.length) return null;
  return wrapMinute(math.atan2(s, c) * minutesPerDay / (2 * math.pi));
}

/// Median of minute-of-day values on the 24 h circle: values are unwrapped
/// around their circular mean, so 23:50, 00:10 and 00:00 give 00:00 (not
/// noon). Returns minutes since midnight 0..1439.
int circularMedian(List<int> minutes) {
  if (minutes.isEmpty) throw ArgumentError('no values');
  final centre = circularMean(minutes);
  if (centre == null) return wrapMinute(median([for (final m in minutes) m.toDouble()]));
  final off = [for (final m in minutes) circularDiff(m, centre).toDouble()];
  return wrapMinute(centre + median(off));
}

/// Mean absolute circular distance of [minutes] from [centre].
double circularSpread(List<int> minutes, int centre) {
  if (minutes.isEmpty) return 0;
  var t = 0.0;
  for (final m in minutes) {
    t += circularDiff(m, centre).abs();
  }
  return t / minutes.length;
}
