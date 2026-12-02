import 'package:flutter/material.dart';

import 'day_marks.dart';
import 'diet_screen.dart' show kcalGoal;
import 'food_model.dart';
import 'game/game_models.dart' show GameState;
import 'progress.dart' show sessionsByDay;
import 'progress/calendar_data.dart';
import 'progress/progress_model.dart';
import 'progress/richness.dart' show ProgressSection, sectionEmphasis;
import 'progress_ui/graph_card.dart' show HintRow;
import 'progress_calendar.dart' show showDaySheet;
import 'progress_ui/body_cards.dart';
import 'progress_ui/exercise_card.dart';
import 'progress_ui/gym_time_card.dart';
import 'reminders_ui/reminder_hub.dart';
import 'progress_ui/photos_card.dart';
import 'progress_ui/session_time_card.dart';
import 'progress_ui/streak_calendar.dart';
import 'streaks.dart';
import 'today/game_strip.dart' show StreakWeekHeader;
import 'workout_db.dart';
import 'workout_model.dart';

export 'progress/progress_model.dart' show ProgressData, GymTimeData;

/// Everything the Progress tab shows, from the local database.
Future<ProgressData> loadProgress() async {
  Future<T> safe<T>(Future<T> Function() f, T fallback) async {
    try {
      return await f();
    } catch (_) {
      return fallback;
    }
  }

  return ProgressData(
    sessions: await WorkoutDb.instance.logged(),
    rules: await StreakRules.load(),
    gyms: await safe(() async => (await GymDb.instance.all()).where((g) => !g.isHome).length, 0),
    marks: await safe(DayMarkDb.instance.live, const <DayMark>[]),
    food: await safe(FoodDb.instance.live, const <FoodEntry>[]),
    kcalGoal: await safe(kcalGoal, 0),
    gymTime: await safe<GymTimeData?>(() => loadGymTime(ReminderHub.current, DateTime.now()), null),
  );
}

/// The Gym time card's data from the reminder engine (0.11.0).
Future<GymTimeData> loadGymTime(ReminderHub hub, DateTime now) async {
  final s = hub.scheduler;
  final targets = await s.targets();
  final learned = (await s.gymTimeModel(now)).learnedFor(now);
  return GymTimeData(
    report: await s.gymTimeReport(now),
    hasTarget: !targets.isEmpty,
    targetMinutes: targets.forDate(now),
    learnedMinutes: learned?.minutes,
    learnedSamples: learned?.samples ?? 0,
  );
}

/// Progress (ADDENDUM R): almost all graphs. The streak flame + weekly ring
/// strip, the streak week row (swipe down for the month), then session
/// time, body weight, exercises, nutrition and progress photos ORDERED AND
/// SIZED BY THEIR AMOUNT OF DATA (0.9.2); empty sections are one hint row.
class ProgressScreen extends StatefulWidget {
  const ProgressScreen({
    super.key,
    this.loader = loadProgress,
    this.now,
    this.gameLoader,
    this.photoBuilder = defaultPhotoBuilder,
  });

  final Future<ProgressData> Function() loader;

  /// The clock (tests); defaults to now.
  final DateTime? now;

  /// Game state source (tests); defaults to the cached Game.current.
  final Future<GameState?> Function()? gameLoader;

  /// Progress photo thumbnails (goldens use painted stand-ins).
  final PhotoBuilder photoBuilder;

  @override
  State<ProgressScreen> createState() => _ProgressScreenState();
}

class _ProgressScreenState extends State<ProgressScreen> with SingleTickerProviderStateMixin {
  ProgressModel? _model;
  Map<String, List<Workout>> _byDay = const {};
  StreakRules _rules = const StreakRules();
  int _gen = 0;
  late final AnimationController _intro = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 650),
  );
  late final Listenable _changes = Listenable.merge([
    WorkoutDb.instance.changes,
    FoodDb.instance.changes,
    DayMarkDb.instance.changes,
    ReminderHub.current.revision, // targets, presence arrivals (0.11.0)
  ]);

  @override
  void initState() {
    super.initState();
    _changes.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    _changes.removeListener(_load);
    _intro.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final gen = ++_gen;
    ProgressData d;
    try {
      d = await widget.loader();
    } catch (_) {
      d = ProgressData.empty; // no DB (tests)
    }
    final now = widget.now ?? DateTime.now();
    final model = await buildProgressModelAsync(d, now);
    if (!mounted || gen != _gen) return;
    final first = _model == null;
    setState(() {
      _model = model;
      _byDay = sessionsByDay(d.sessions);
      _rules = d.rules;
    });
    if (first) _intro.forward();
  }

  void _openDay(CalendarDay d) => showDaySheet(context, d.date, _byDay[d.iso] ?? const [], rules: _rules);

  /// Cards slide up and fade in one after another (short).
  Widget _enter(int i, Widget child) {
    final start = (i * 0.07).clamp(0.0, 0.5);
    final a = CurvedAnimation(parent: _intro, curve: Interval(start, start + 0.5, curve: Curves.easeOutCubic));
    return AnimatedBuilder(
      animation: a,
      builder: (context, c) => Opacity(
        opacity: a.value,
        child: Transform.translate(offset: Offset(0, 16 * (1 - a.value)), child: c),
      ),
      child: child,
    );
  }

  Widget _section(ProgressModel m, ProgressSection s, double r) => switch (s) {
    ProgressSection.sessionTime => SessionTimeCard(series: m.sessions, emphasis: r),
    ProgressSection.bodyWeight => BodyWeightCard(points: m.weight, emphasis: r),
    ProgressSection.exercises => ExerciseSection(series: m.exercises, emphasis: r),
    ProgressSection.nutrition => NutritionCard(
      week: m.nutritionWeek,
      month: m.nutritionMonth,
      goal: m.kcalGoal,
      emphasis: r,
    ),
    ProgressSection.photos => PhotosCard(
      days: m.photos,
      photo: widget.photoBuilder,
      emphasis: r,
      collapsedCount: r >= 0.6 ? 6 : 3,
    ),
    ProgressSection.gymTime => GymTimeCard(data: m.gymTime!, emphasis: r),
  };

  Widget _hint(ProgressSection s) {
    final (icon, text) = switch (s) {
      ProgressSection.sessionTime => (Icons.timer_outlined, 'Finish a workout to see its time'),
      ProgressSection.bodyWeight => (Icons.monitor_weight_outlined, 'Log your weight to see this'),
      ProgressSection.exercises => (Icons.fitness_center, 'Log exercises to see them grow'),
      ProgressSection.nutrition => (Icons.restaurant_outlined, 'Log food in Diet to see this'),
      ProgressSection.photos => (Icons.photo_camera_outlined, 'Add a check-in photo to see this'),
      ProgressSection.gymTime => (
        Icons.alarm_add_rounded,
        _model?.gymTime?.hasTarget ?? false
            ? 'Your gym-time score appears after a workout on a target day'
            : 'Set a target gym time to see your score',
      ),
    };
    return HintRow(key: ValueKey('hint-${s.name}'), icon: icon, text: text);
  }

  @override
  Widget build(BuildContext context) {
    final m = _model;
    if (m == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Progress')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    // Data priority (0.9.2): the streak row first, then the sections with
    // the most data (bigger, louder), empty ones as one small hint row each.
    final ranked = m.sections;
    final cards = <Widget>[
      StreakCalendarCard(model: m.calendar, onDayTap: _openDay),
      for (final (i, s) in ranked.indexed)
        if (s.count > 0)
          KeyedSubtree(
            key: ValueKey('section-${s.section.name}'),
            child: _section(m, s.section, sectionEmphasis(i, s.richness)),
          ),
      for (final s in ranked)
        // Gym time only when its data source exists (0.11.0).
        if (s.count == 0 && (s.section != ProgressSection.gymTime || m.gymTime != null)) _hint(s.section),
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('Progress')),
      body: ListView(
        key: const ValueKey('progress-list'),
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          StreakWeekHeader(loader: widget.gameLoader),
          for (var i = 0; i < cards.length; i++) _enter(i, cards[i]),
        ],
      ),
    );
  }
}
