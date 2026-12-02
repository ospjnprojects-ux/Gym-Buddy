/// Cardio exercises (ADDENDUM H): activity, incline, speed, distance, time.
/// No sets or weights. Speed, distance and time are linked: entering any
/// two computes the third.
library;

const typeStrength = 'strength', typeCardio = 'cardio', typeYoga = 'yoga';

/// Legacy (before 0.7.0): read as a yoga pose, rewritten as "yoga" on save.
const typeTimed = 'timed';
const exerciseTypes = [typeStrength, typeCardio, typeYoga];

const cardioActivities = [
  'Running',
  'Cycling',
  'Walking',
  'Rowing',
  'Elliptical',
  'Swimming',
  'Stair climber',
  'Other',
];

double? _pos(Object? v) => v is num && v.isFinite && v > 0 ? v.toDouble() : null;

/// 5.0 -> "5", 5.25 -> "5.25", 10.40 -> "10.4" (at most [digits] decimals).
String trimNum(double v, [int digits = 2]) {
  final s = v.toStringAsFixed(digits);
  return s.contains('.') ? s.replaceFirst(RegExp(r'\.?0+$'), '') : s;
}

/// 1800 -> "30:00", 3725 -> "1:02:05".
String formatClock(int seconds) {
  final h = seconds ~/ 3600, m = seconds % 3600 ~/ 60, s = seconds % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
}

/// Seconds per km -> "5:46 /km".
String formatPace(double secondsPerKm) => '${formatClock(secondsPerKm.round())} /km';

class Cardio {
  Cardio({this.activity = 'Running', this.incline, this.speedKmh, this.distanceKm, this.durationS});

  String activity;
  double? incline; // percent
  double? speedKmh, distanceKm;
  int? durationS;

  /// Lenient: junk / negative values become null.
  factory Cardio.fromJson(Object? j, {String fallbackActivity = 'Other'}) {
    if (j is! Map) return Cardio(activity: fallbackActivity);
    final a = j['activity'];
    final inc = j['incline'];
    return Cardio(
      activity: a is String && a.trim().isNotEmpty ? a.trim() : fallbackActivity,
      incline: inc is num && inc.isFinite && inc >= 0 ? inc.toDouble() : null,
      speedKmh: _pos(j['speed_kmh']),
      distanceKm: _pos(j['distance_km']),
      durationS: _pos(j['duration_s'])?.round(),
    );
  }

  Map<String, dynamic> toJson() => {
    'activity': activity,
    'incline': incline,
    'speed_kmh': speedKmh,
    'distance_km': distanceKm,
    'duration_s': durationS,
  };

  Cardio copy() => Cardio.fromJson(toJson(), fallbackActivity: activity);

  /// Seconds per km, when distance and time are known.
  double? get paceSPerKm {
    final d = distanceKm, t = durationS;
    return d == null || t == null || d <= 0 || t <= 0 ? null : t / d;
  }

  /// "5.2 km - 30:00 - 10.4 km/h - 2% incline" (unknown parts skipped).
  String get details => [
    if (distanceKm != null) '${trimNum(distanceKm!)} km',
    if (durationS != null) formatClock(durationS!),
    if (speedKmh != null) '${trimNum(speedKmh!, 1)} km/h',
    if (incline != null && incline! > 0) '${trimNum(incline!, 1)}% incline',
  ].join(' - ');

  /// "Running - 5.2 km - 30:00 - 10.4 km/h - 2% incline".
  String get summary => [activity, details].where((s) => s.isNotEmpty).join(' - ');
}

/// The three linked cardio fields.
enum CardioField { speed, distance, time }

/// Remembers the order the user entered speed / distance / time; after each
/// entry, the two most recently entered values compute the third (which
/// stays editable: editing it makes it one of the two "entered" values).
class CardioLink {
  CardioLink([Cardio? seed]) {
    // An existing entry: distance and time are treated as entered.
    if (seed?.distanceKm != null) _order.add(CardioField.distance);
    if (seed?.durationS != null) _order.add(CardioField.time);
    if (_order.length < 2 && seed?.speedKmh != null) _order.insert(0, CardioField.speed);
  }

  final _order = <CardioField>[];

  /// Sets [f] to [v] (null clears it) and recomputes the third field.
  void set(Cardio c, CardioField f, num? v) {
    final value = v == null || !v.isFinite || v <= 0 ? null : v;
    switch (f) {
      case CardioField.speed:
        c.speedKmh = value?.toDouble();
      case CardioField.distance:
        c.distanceKm = value?.toDouble();
      case CardioField.time:
        c.durationS = value?.round();
    }
    _order.remove(f);
    if (value != null) _order.add(f);
    if (_order.length < 2) return;
    final a = _order[_order.length - 1], b = _order[_order.length - 2];
    final third = CardioField.values.firstWhere((x) => x != a && x != b);
    final s = c.speedKmh, d = c.distanceKm, t = c.durationS;
    switch (third) {
      case CardioField.time:
        if (s != null && d != null) c.durationS = (d / s * 3600).round();
      case CardioField.distance:
        if (s != null && t != null) {
          c.distanceKm = double.parse((s * t / 3600).toStringAsFixed(2));
        }
      case CardioField.speed:
        if (d != null && t != null) {
          c.speedKmh = double.parse((d / (t / 3600)).toStringAsFixed(1));
        }
    }
  }
}
