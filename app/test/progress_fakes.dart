// Realistic, deterministic sample data for the Progress graphs (0.8.2,
// ADDENDUM R): ten weeks of a Push / Pull / Legs / Cardio / Upper / Yoga
// split with progressive weights, check-in weights and photos, a diet log
// and a few day marks. Clock-independent: everything hangs off [progressNow].
import 'package:flutter/material.dart';
import 'package:gymbuddy/day_marks.dart';
import 'package:gymbuddy/food_model.dart';
import 'package:gymbuddy/progress/progress_model.dart';
import 'package:gymbuddy/streaks.dart';
import 'package:gymbuddy/workout_model.dart';

/// Thursday 8 October 2026, 19:00 local.
final progressNow = DateTime(2026, 10, 8, 19);

final demoGym = Gym(id: 'g1', name: 'Iron Temple', lat: 28.6139, lon: 77.2090);

final push = Routine(id: 'r-push', name: 'Push Day', color: '#4F5BD5', icon: 'fitness_center');
final pull = Routine(id: 'r-pull', name: 'Pull Day', color: '#0E8A7A', icon: 'fitness_center');
final legs = Routine(id: 'r-legs', name: 'Leg Day', color: '#D2481F', icon: 'fitness_center');
final cardio = Routine(id: 'r-cardio', name: 'Cardio', color: '#1F6FC9', icon: 'directions_run');
final upper = Routine(id: 'r-upper', name: 'Upper Body', color: '#9C2FB5', icon: 'fitness_center');
final yogaSession = Routine(id: 'r-yoga', name: 'Morning Yoga', color: '#6A4BC4', icon: 'self_improvement', kind: kindYoga);

int _uuid = 0;
String _mediaId() => '0000aaaa-0000-4000-8000-${(_uuid++).toRadixString(16).padLeft(12, '0')}';

List<SetEntry> _sets(double top, {List<int> reps = const [10, 8, 6]}) => [
  for (var i = 0; i < reps.length; i++) SetEntry(reps: reps[i], weightKg: top - (reps.length - 1 - i) * 5),
];

Exercise _lift(String name, double top, {List<int> reps = const [10, 8, 6]}) =>
    Exercise(name: name, type: typeStrength, setList: _sets(top, reps: reps), done: true);

Workout _w(Routine r, DateTime day, int startMin, int minutes, {List<Exercise>? ex}) {
  final w = pastSession(
    name: r.name,
    date: day,
    startMinute: startMin,
    endMinute: (startMin + minutes) % (24 * 60),
    gym: r.kind == kindYoga ? null : demoGym,
    exercises: ex,
    session: r,
  );
  return w;
}

/// Ten weeks up to yesterday (+ this week's Mon-Wed). Sundays rest; a few
/// skipped days (one marked sick, one missed).
List<Workout> demoProgressWorkouts() {
  _uuid = 0;
  final out = <Workout>[];
  final start = DateTime(2026, 7, 27); // a Monday
  var k = 0; // a running index for gentle variation
  var pushN = 0, legsN = 0, pullN = 0, cardioN = 0, yogaN = 0;
  for (var d = start; d.isBefore(DateTime(2026, 10, 8)); d = DateTime(d.year, d.month, d.day + 1)) {
    final iso = localDate(d);
    if (const {'2026-08-13', '2026-09-09', '2026-09-30', '2026-08-26'}.contains(iso)) continue; // skipped
    k++;
    final jitter = (k * 37) % 23 - 11;
    Workout? w;
    switch (d.weekday) {
      case DateTime.monday:
        pushN++;
        w = _w(push, d, 18 * 60, 62 + jitter, ex: [
          _lift('Bench Press', 60 + 2.5 * (pushN ~/ 2)),
          _lift('Shoulder Press', 30 + 2.5 * (pushN ~/ 3), reps: const [12, 10, 8]),
          _lift('Tricep Pushdown', 25 + 2.5 * (pushN ~/ 4), reps: const [15, 12, 12]),
        ]);
      case DateTime.tuesday:
        pullN++;
        w = _w(pull, d, 18 * 60 + 15, 55 + jitter, ex: [
          _lift('Lat Pulldown', 50 + 2.5 * (pullN ~/ 2)),
          _lift('Seated Row', 45 + 2.5 * (pullN ~/ 3)),
          Exercise(name: 'Pull-up', type: typeStrength, setList: [
            for (final r in [6 + pullN ~/ 3, 5 + pullN ~/ 3, 4 + pullN ~/ 4]) SetEntry(reps: r),
          ], done: true),
        ]);
      case DateTime.wednesday:
        legsN++;
        w = _w(legs, d, 7 * 60, 70 + jitter, ex: [
          _lift('Squat', 80 + 2.5 * legsN, reps: const [8, 6, 5]),
          _lift('Leg Press', 140 + 5.0 * (legsN ~/ 2)),
        ]);
      case DateTime.thursday:
        cardioN++;
        final km = 4.0 + 0.2 * cardioN;
        w = _w(cardio, d, 6 * 60 + 30, 34 + jitter ~/ 2, ex: [
          Exercise(
            name: 'Running',
            type: typeCardio,
            cardio: Cardio(activity: 'Running', distanceKm: km, durationS: (km * (372 - 4 * cardioN)).round()),
            done: true,
          ),
        ]);
      case DateTime.friday:
        w = _w(upper, d, 18 * 60, 50 + jitter, ex: [
          _lift('Bench Press', 57.5 + 2.5 * (pushN ~/ 2), reps: const [12, 10, 8]),
          _lift('Bicep Curl', 12 + 1.0 * (pushN ~/ 3), reps: const [12, 10, 10]),
        ]);
      case DateTime.saturday:
        yogaN++;
        w = _w(yogaSession, d, 7 * 60, 28 + jitter ~/ 2);
        final hold = 40 + 5 * yogaN;
        w.yoga = YogaBlock(
          sets: 2,
          poses: [
            YogaPose(names: {'en': 'Plank', 'sa': 'फलकासन'}, holdS: 60),
            YogaPose(names: {'en': 'Mountain', 'sa': 'ताडासन'}, holdS: 30),
          ],
          results: [
            [hold - 5, 30],
            [hold, 30],
          ],
        );
      default:
        w = null; // Sunday: the weekly rest day
    }
    if (w == null) continue;
    // Check-ins: weight on Mondays and Thursdays, a photo every other Monday.
    if (d.weekday == DateTime.monday || d.weekday == DateTime.thursday) {
      final day = d.difference(start).inDays;
      final kg = 79.6 - 0.045 * day + ((k * 5) % 7 - 3) * 0.12;
      w.checkin = Checkin(
        bodyWeightKg: double.parse(kg.toStringAsFixed(1)),
        at: DateTime(d.year, d.month, d.day, 20).toUtc().toIso8601String(),
        photos: [
          if (d.weekday == DateTime.monday && pushN.isOdd) MediaRef(id: _mediaId(), kind: kindPhoto),
          if (d.weekday == DateTime.monday && pushN % 4 == 1) MediaRef(id: _mediaId(), kind: kindPhoto),
        ],
      );
    }
    out.add(w);
  }
  return out;
}

/// Marks: a sick day and a rest day in the past, a marked missed day.
List<DayMark> demoMarks() => [
  DayMark(date: '2026-09-09', kind: markSick),
  DayMark(date: '2026-08-13', kind: markRest),
  DayMark(date: '2026-09-30', kind: markMissed),
];

/// 30 days of meals (two days not logged).
List<FoodEntry> demoFood() {
  final out = <FoodEntry>[];
  for (var i = 0; i < 30; i++) {
    final d = DateTime(progressNow.year, progressNow.month, progressNow.day - i);
    if (i == 4 || i == 17) continue;
    final base = 1850 + ((i * 137) % 700);
    final meals = [
      ('breakfast', 0.25, 0.30, 0.50, 0.20),
      ('lunch', 0.35, 0.35, 0.45, 0.20),
      ('dinner', 0.30, 0.40, 0.35, 0.25),
      ('snack', 0.10, 0.15, 0.55, 0.30),
    ];
    for (final (meal, share, p, c, f) in meals) {
      final kcal = base * share;
      out.add(
        FoodEntry(
          date: localDate(d),
          time: '12:00',
          meal: meal,
          name: meal,
          calories: kcal.roundToDouble(),
          proteinG: (kcal * p / 4).roundToDouble(),
          carbsG: (kcal * c / 4).roundToDouble(),
          fatG: (kcal * f / 9).roundToDouble(),
        ),
      );
    }
  }
  return out;
}

/// Painted stand-in for a local photo (tests have no files).
Widget fakePhoto(BuildContext context, MediaRef photo, {required bool thumb}) {
  final h = photo.id.codeUnits.fold(0, (a, c) => (a * 31 + c) & 0xFFFF);
  final hues = [(0xFF7A6CF0, 0xFF3C7BE0), (0xFF9C6ADE, 0xFF4E62C9), (0xFF6C8CF0, 0xFF5A4BD0)];
  final (a, b) = hues[h % hues.length];
  return DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(a), Color(b)],
      ),
    ),
    child: const Center(child: Icon(Icons.accessibility_new, color: Colors.white70, size: 48)),
  );
}

ProgressData demoProgressData() => ProgressData(
  sessions: demoProgressWorkouts(),
  rules: const StreakRules(),
  gyms: 1,
  marks: demoMarks(),
  food: demoFood(),
  kcalGoal: 2200,
);
