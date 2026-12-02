// In-memory Today data for widget tests and golden images (not a test).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/day_marks.dart';
import 'package:gymbuddy/drag_delete.dart';
import 'package:gymbuddy/game/game_engine.dart';
import 'package:gymbuddy/streaks.dart' show StreakRules;
import 'package:gymbuddy/theme.dart';
import 'package:gymbuddy/timeline/color_engine.dart';
import 'package:gymbuddy/timeline/day_timeline.dart';
import 'package:gymbuddy/timeline/lane_engine.dart';
import 'package:gymbuddy/today/day_bars.dart' show dateOf;
import 'package:gymbuddy/today_screen.dart';
import 'package:gymbuddy/workout_model.dart';

/// Tuesday 6 October 2026, 09:00.
final fakeNow = DateTime(2026, 10, 6, 9);
const fakeToday = '2026-10-06';

class MemorySource extends TodaySource {
  MemorySource({
    List<Workout>? workouts,
    List<DayMark>? marks,
    List<Routine>? routines,
    this.withGame = true,
  }) : workouts = workouts ?? [],
       marks = marks ?? [],
       routines = routines ?? [];

  final List<Workout> workouts;
  final List<DayMark> marks;
  final List<Routine> routines;
  final bool withGame;
  final calls = <String>[];
  final _changes = ValueNotifier<int>(0);

  /// Saved gyms and the GPS fix the sheets see (null = no fix).
  List<Gym> gymList = [];
  ({double lat, double lon})? fixAt;

  @override
  Future<List<Gym>> gyms() async => gymList;

  @override
  Future<({double lat, double lon})?> fix() async => fixAt;

  List<Workout> get live => workouts.where((w) => !w.deleted).toList();

  void _bump() => _changes.value++;

  @override
  Listenable get changes => _changes;

  @override
  Future<List<DayEntry>> days(String from, String to, String today) async =>
      buildDayTimeline(from, to, live, marks.where((m) => !m.deleted), today: today);

  @override
  Future<LaneEngine> lanes(String today) async => LaneEngine.build(
    live,
    today: today,
    sessionColors: {
      for (final r in routines)
        if (r.color != null) r.id: r.color!,
    },
  );

  @override
  Future<String?> earliest() async {
    final ds = live.map((w) => w.date).toList()..sort();
    return ds.firstOrNull;
  }

  @override
  Future<GameState?> game() async => !withGame
      ? null
      : computeGame(
          workouts: live.where((w) => !w.isPlanned).toList(),
          food: const [],
          settings: const GameSettings(),
          now: fakeNow,
          dayMarks: marks,
        );

  @override
  Future<List<Routine>> sessions() async => routines;

  @override
  Future<StreakRules> streakRules() async => const StreakRules();

  @override
  Future<Workout?> scheduleSession(String sessionId, String date, {String? variantId}) async {
    calls.add('schedule $sessionId $date');
    final r = routines.where((x) => x.id == sessionId).firstOrNull;
    if (r == null) return null;
    final w = Workout.plan(name: r.name, routine: r, day: dateOf(date), now: fakeNow, variantId: variantId);
    workouts.add(w);
    _bump();
    return w;
  }

  @override
  Future<Workout> addItem(String date, Exercise item) async {
    calls.add('add $date ${item.name}');
    final day = live.where((w) => w.date == date).toList();
    var target = day.where((w) => w.isRunning).firstOrNull ?? day.where((w) => w.isPlanned).firstOrNull;
    if (target == null) {
      target = Workout.plan(day: dateOf(date), now: fakeNow);
      workouts.add(target);
    }
    target.exercises.add(item);
    _bump();
    return target;
  }

  @override
  Future<Workout?> repeat(String workoutId, String date) async {
    calls.add('repeat $workoutId $date');
    final src = workouts.where((w) => w.id == workoutId).firstOrNull;
    if (src == null) return null;
    final w = Workout.plan(name: src.name, day: dateOf(date), now: fakeNow)
      ..routineId = src.routineId
      ..color = src.color
      ..icon = src.icon
      ..exercises = [for (final e in src.exercises) e.fresh()];
    workouts.add(w);
    _bump();
    return w;
  }

  @override
  Future<DayMark> setMark(String date, String kind, String reason, String note) async {
    calls.add('mark $date $kind');
    marks.removeWhere((m) => m.date == date);
    final m = DayMark(date: date, kind: kind, reason: reason, note: note);
    marks.add(m);
    _bump();
    return m;
  }

  @override
  Future<bool> clearMark(String date) async {
    calls.add('clear $date');
    final had = marks.any((m) => m.date == date);
    marks.removeWhere((m) => m.date == date);
    _bump();
    return had;
  }

  @override
  Future<Workout?> begin(Workout w) async {
    calls.add('begin ${w.title}');
    final other = live.where((x) => x.isRunning && x.id != w.id).firstOrNull;
    if (other != null) return other;
    w.begin(fakeNow);
    if (!workouts.contains(w)) workouts.add(w);
    _bump();
    return null;
  }

  @override
  Future<void> save(Workout w) async {
    if (!workouts.contains(w)) workouts.add(w);
    _bump();
  }

  @override
  Future<bool> delete(BuildContext context, Workout w) async {
    calls.add('delete ${w.title}');
    w.deleted = true;
    _bump();
    return true;
  }
}

// ------------------------------------------------------------ demo data

Exercise _lift(String name, String eq, int reps, int sets, double? kg, {bool done = false}) =>
    Exercise(name: name, equipment: eq, reps: reps, sets: sets, weightKg: kg, done: done);

Exercise _pose(String name, int sets, int s, {bool lr = false}) => Exercise(
  name: name,
  type: typeYoga,
  yoga: YogaBlock(poses: [YogaPose(names: {'en': name}, holdS: s)], sets: sets),
);

Exercise _surya() => Exercise(
  name: 'Surya Namaskar A',
  type: typeYoga,
  yoga: YogaBlock(
    poses: [
      for (final p in [
        'Tadasana',
        'Urdhva Hastasana',
        'Uttanasana',
        'Ardha Uttanasana',
        'Chaturanga',
        'Urdhva Mukha Svanasana',
        'Adho Mukha Svanasana',
      ])
        YogaPose(names: {'en': p}, holdS: 10),
    ],
    sets: 6,
  ),
);

/// Four sessions with distinct auto-assigned colours.
List<Routine> demoSessions() {
  final colors = <String>[];
  String next() {
    final c = assignColor(colors);
    colors.add(c);
    return c;
  }

  return [
    Routine(
      id: 'push',
      name: 'Push Day',
      description: 'Chest, shoulders and triceps. Two light warm-up sets first.',
      color: next(),
      icon: 'fitness_center',
      estimatedMin: 70,
      exercises: [
        _lift('Bench Press', 'Barbell', 8, 4, 60),
        _lift('Overhead Press', 'Barbell', 10, 3, 35),
        _lift('Incline Press', 'Dumbbell', 12, 3, 22.5),
        _lift('Tricep Pushdown', 'Cable', 12, 3, 25),
        _lift('Lateral Raise', 'Dumbbell', 15, 3, 8),
        _lift('Push-ups', '', 15, 3, null),
      ],
    ),
    Routine(
      id: 'yoga',
      name: 'Morning Yoga',
      description: 'Slow flow to wake up the spine, then balance.',
      color: next(),
      icon: 'self_improvement',
      estimatedMin: 35,
      exercises: [
        _surya(),
        _pose('Vrksasana', 2, 45, lr: true),
        _pose('Bhujangasana', 3, 30),
        _pose('Savasana', 1, 300),
      ],
    ),
    Routine(
      id: 'legs',
      name: 'Leg Day',
      description: 'Heavy squats, then volume.',
      color: next(),
      icon: 'sports_gymnastics',
      estimatedMin: 75,
      exercises: [
        _lift('Back Squat', 'Barbell', 5, 5, 80),
        _lift('Romanian Deadlift', 'Barbell', 10, 3, 60),
        _lift('Walking Lunges', 'Dumbbell', 12, 3, 14),
        _lift('Leg Press', 'Machine', 12, 3, 120),
        _lift('Calf Raise', 'Machine', 15, 4, 50),
      ],
    ),
    Routine(
      id: 'run',
      name: 'Easy Run',
      color: next(),
      icon: 'directions_run',
      estimatedMin: 30,
      exercises: [
        Exercise(
          name: 'Running',
          type: typeCardio,
          category: 'cardio',
          cardio: Cardio(activity: 'Running', distanceKm: 5.2, durationS: 1800),
        ),
      ],
    ),
  ];
}

String _d(int offset) => localDate(DateTime(2026, 10, 6 + offset));

Workout _planned(Routine r, int offset) =>
    Workout.plan(name: r.name, routine: r, day: DateTime(2026, 10, 6 + offset), now: fakeNow);

Workout _done(Routine r, int offset, {int hour = 7, int minutes = 68}) {
  final start = DateTime(2026, 10, 6 + offset, hour, 10);
  final w = _planned(r, offset)
    ..begin(start)
    ..finish(start.add(Duration(minutes: minutes)))
    ..atGym = true
    ..gymName = 'Iron Temple';
  for (final e in w.exercises) {
    e.done = true;
  }
  return w;
}

/// The demo timeline around [fakeToday]: Push / Yoga / Legs / Run lanes,
/// rest days, one untracked day (yesterday), today's plan.
MemorySource demoSource({
  bool todayDone = false,
  bool todayEmpty = false,
  bool todayRunning = false,
  bool withGame = true,
  bool twoToday = false,
}) {
  final s = demoSessions();
  final push = s[0], yoga = s[1], legs = s[2], run = s[3];
  final ws = <Workout>[
    _done(push, -12),
    _done(yoga, -10, hour: 6, minutes: 35),
    _done(legs, -9),
    _done(push, -8),
    _done(yoga, -7, hour: 6, minutes: 32),
    _done(run, -6, hour: 18, minutes: 31),
    _done(push, -5),
    _done(legs, -5, hour: 18),
    _done(yoga, -3, hour: 6, minutes: 38),
    _done(run, -2, hour: 18, minutes: 29),
    if (twoToday) _done(yoga, 0, hour: 6, minutes: 34), // morning yoga done, push planned
    if (todayDone) _done(push, 0, minutes: 72),
    if (todayRunning) _planned(push, 0)..begin(DateTime(2026, 10, 6, 8, 20)),
    if (!todayDone && !todayEmpty && !todayRunning) _planned(push, 0)..gymName = 'Iron Temple',
    _planned(legs, 1),
    _planned(yoga, 2),
    _planned(push, 4),
    _planned(legs, 6),
  ];
  return MemorySource(
    workouts: ws,
    routines: s,
    withGame: withGame,
    marks: [
      DayMark(date: _d(-11), kind: markRest, reason: 'Rest day'),
      DayMark(date: _d(-4), kind: markRest, reason: 'Legs sore'),
    ],
  );
}

/// Eight sessions whose spans overlap around today: the gutter fills up
/// (six lanes side by side, the rest keep their bars and connectors).
MemorySource manyLanesSource() {
  final colors = <String>[];
  String next() {
    final c = assignColor(colors);
    colors.add(c);
    return c;
  }

  const names = ['Push', 'Pull', 'Legs', 'Yoga', 'Run', 'Swim', 'Core', 'Bike'];
  const icons = [
    'fitness_center',
    'rowing',
    'sports_gymnastics',
    'self_improvement',
    'directions_run',
    'pool',
    'bolt',
    'directions_bike',
  ];
  final rs = [
    for (var i = 0; i < names.length; i++)
      Routine(
        id: 's$i',
        name: names[i],
        color: next(),
        icon: icons[i],
        estimatedMin: 45,
        exercises: [_lift('Main lift', 'Barbell', 8, 3, 40), _lift('Accessory', 'Cable', 12, 3, 20)],
      ),
  ];
  final ws = <Workout>[
    for (var i = 0; i < rs.length; i++)
      for (var d = -18 + i; d <= 9 - i; d += 3 + (i % 3)) d < 0 ? _done(rs[i], d, hour: 6 + i) : _planned(rs[i], d),
  ];
  return MemorySource(workouts: ws, routines: rs);
}

TodayScreenState todayState(WidgetTester tester) => tester.state<TodayScreenState>(find.byType(TodayScreen));

/// Turns the wheel so row [key] sits on the centre line (a programmatic
/// jump, as the Today button does), then lets it settle.
Future<void> centreRow(WidgetTester tester, String key) async {
  final s = todayState(tester);
  s.scrollController.jumpTo(s.anchorOf(key));
  await tester.pump();
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// [centreRow] for the first row of [date] ("YYYY-MM-DD").
Future<void> centreDay(WidgetTester tester, String date) =>
    centreRow(tester, todayState(tester).rows.firstWhere((r) => r.date == date).key);

/// The Today tab as it sits in the app (status bar inset, bottom nav).
/// The app theme with the yoga scripts' font as a fallback (golden images;
/// see loadScriptFonts in today_golden_test.dart).
ThemeData goldenTheme(Brightness b) {
  final t = appTheme(b);
  return t.copyWith(textTheme: t.textTheme.apply(fontFamilyFallback: const ['Nirmala UI']));
}

Widget todayHarness(
  TodaySource src, {
  Brightness brightness = Brightness.light,
  double textScale = 1,
  Future<void> Function(BuildContext, Workout)? openWorkout,
  Key? key,
}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: goldenTheme(Brightness.light),
  darkTheme: goldenTheme(Brightness.dark),
  themeMode: brightness == Brightness.dark ? ThemeMode.dark : ThemeMode.light,
  builder: (c, child) => MediaQuery(
    data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(textScale)),
    child: child!,
  ),
  home: DustbinScope(
    child: Scaffold(
      body: TodayScreen(
        key: key,
        source: src,
        clock: () => fakeNow,
        resumeRunning: false,
        openWorkout: openWorkout ?? (c, w) async {},
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: 0,
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.view_timeline_outlined),
            selectedIcon: Icon(Icons.view_timeline),
            label: 'Timeline',
          ),
          NavigationDestination(icon: Icon(Icons.show_chart_outlined), label: 'Progress'),
          NavigationDestination(icon: Icon(Icons.restaurant_outlined), label: 'Diet'),
          NavigationDestination(icon: Icon(Icons.menu), label: 'More'),
        ],
      ),
    ),
  ),
);
