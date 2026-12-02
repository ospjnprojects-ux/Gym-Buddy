// Data-priority scenarios (0.9.2): rich, sparse, mixed and empty Progress
// data with very different volumes per session / exercise / section.
// Deterministic; hangs off [progressNow] (Thursday 8 October 2026).
import 'package:gymbuddy/food_model.dart';
import 'package:gymbuddy/progress/progress_model.dart';
import 'package:gymbuddy/streaks.dart';
import 'package:gymbuddy/workout_model.dart';

import 'progress_fakes.dart';

int _media = 0;
String _mediaId() => '0000bbbb-0000-4000-8000-${(_media++).toRadixString(16).padLeft(12, '0')}';

Exercise _lift(String name, double top, {List<int> reps = const [10, 8, 6]}) => Exercise(
  name: name,
  type: typeStrength,
  done: true,
  setList: [
    for (var i = 0; i < reps.length; i++) SetEntry(reps: reps[i], weightKg: top - (reps.length - 1 - i) * 5),
  ],
);

/// One session done [n] times, every [every] days back from yesterday
/// (offset by [shift] days so sessions do not share a day).
List<Workout> _series(
  Routine r,
  int n, {
  int every = 2,
  int shift = 0,
  int minutes = 60,
  List<Exercise> Function(int k)? ex,
  void Function(Workout w, int k)? tweak,
}) => [
  for (var k = 0; k < n; k++)
    () {
      final back = 1 + shift + (n - 1 - k) * every;
      final d = DateTime(progressNow.year, progressNow.month, progressNow.day - back);
      final jitter = (k * 37) % 23 - 11;
      final w = pastSession(
        name: r.name,
        date: d,
        startMinute: 18 * 60,
        endMinute: 18 * 60 + minutes + jitter,
        gym: r.kind == kindYoga ? null : demoGym,
        exercises: ex?.call(k),
        session: r,
      );
      tweak?.call(w, k);
      return w;
    }(),
];

void _weight(Workout w, double kg, {bool photo = false}) => w.checkin = Checkin(
  bodyWeightKg: double.parse(kg.toStringAsFixed(1)),
  at: DateTime.parse('${w.date}T20:00:00').toUtc().toIso8601String(),
  photos: [if (photo) MediaRef(id: _mediaId(), kind: kindPhoto)],
);

List<FoodEntry> _food(int days) => [
  for (var i = 0; i < days; i++)
    for (final (meal, share) in const [('breakfast', 0.3), ('lunch', 0.4), ('dinner', 0.3)])
      () {
        final d = DateTime(progressNow.year, progressNow.month, progressNow.day - i);
        final kcal = (1900 + (i * 137) % 650) * share;
        return FoodEntry(
          date: localDate(d),
          time: '12:00',
          meal: meal,
          name: meal,
          calories: kcal.roundToDouble(),
          proteinG: (kcal * 0.3 / 4).roundToDouble(),
          carbsG: (kcal * 0.45 / 4).roundToDouble(),
          fatG: (kcal * 0.25 / 9).roundToDouble(),
        );
      }(),
];

/// RICH: Push Day 45 times (Bench Press every time), Leg Day 12, Cardio 5,
/// Yoga 2, one Upper Body; weights on many Push days; photos; food.
ProgressData richScenario() {
  _media = 0;
  final ws = [
    ..._series(push, 45, every: 2, ex: (k) => [
      _lift('Bench Press', 55 + 1.0 * k),
      if (k.isEven) _lift('Shoulder Press', 30 + 0.5 * k, reps: const [12, 10, 8]),
    ], tweak: (w, k) {
      if (k % 3 == 0) _weight(w, 82 - 0.08 * k, photo: k % 9 == 0);
    }),
    ..._series(legs, 12, every: 7, shift: 1, minutes: 70, ex: (k) => [_lift('Squat', 80 + 2.5 * k, reps: const [8, 6, 5])]),
    ..._series(cardio, 5, every: 9, shift: 3, minutes: 35, ex: (k) => [
      Exercise(
        name: 'Running',
        type: typeCardio,
        done: true,
        cardio: Cardio(activity: 'Running', distanceKm: 4 + 0.3 * k, durationS: ((4 + 0.3 * k) * (360 - 5 * k)).round()),
      ),
    ]),
    ..._series(yogaSession, 2, every: 11, shift: 5, minutes: 30, tweak: (w, k) {
      w.yoga = YogaBlock(sets: 1, poses: [YogaPose(names: {'en': 'Plank'}, holdS: 60)], results: [
        [45 + 10 * k],
      ]);
    }),
    ..._series(upper, 1, shift: 13, minutes: 50, ex: (k) => [_lift('Bicep Curl', 14, reps: const [12, 10, 10])]),
  ];
  return ProgressData(sessions: ws, rules: const StreakRules(), gyms: 1, food: _food(14), kcalGoal: 2200);
}

/// SPARSE: three workouts, one weight, nothing else.
ProgressData sparseScenario() {
  _media = 0;
  final ws = [
    ..._series(push, 2, every: 3, ex: (k) => [_lift('Bench Press', 50 + 2.5 * k)], tweak: (w, k) {
      if (k == 1) _weight(w, 74.2);
    }),
    ..._series(cardio, 1, shift: 1, minutes: 30, ex: (k) => [
      Exercise(name: 'Running', type: typeCardio, done: true, cardio: Cardio(activity: 'Running', distanceKm: 3, durationS: 1100)),
    ]),
  ];
  return ProgressData(sessions: ws, rules: const StreakRules(), gyms: 1);
}

/// MIXED: lots of nutrition (30 days), little training (6 workouts), two
/// weights, no photos.
ProgressData mixedScenario() {
  _media = 0;
  final ws = [
    ..._series(pull, 6, every: 4, ex: (k) => [_lift('Lat Pulldown', 45 + 2.5 * k)], tweak: (w, k) {
      if (k == 2 || k == 5) _weight(w, 68.4 - 0.3 * k);
    }),
  ];
  return ProgressData(sessions: ws, rules: const StreakRules(), gyms: 1, food: _food(30), kcalGoal: 2100);
}
