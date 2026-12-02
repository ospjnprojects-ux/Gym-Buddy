/// The gamification engine (ADDENDUM K): everything is DERIVED from the
/// synced workouts and food, so the result is identical on every device.
/// Pure and deterministic ([now] is injected). Tuning: game_config.dart.
library;

import '../day_marks.dart';
import '../food_model.dart';
import '../streaks.dart';
import '../workout_model.dart';
import 'game_config.dart';
import 'game_models.dart';

export 'game_config.dart';
export 'game_models.dart';

/// Whole state from scratch. Counted workouts: status done, not deleted,
/// a valid start and end, at least [GameConfig.minWorkoutMinutes] long and
/// not dated after [now]'s local day. Food: not deleted, not in the future.
/// Days and weeks use the rows' own local dates (ISO weeks, Monday start).
GameState computeGame({
  required List<Workout> workouts,
  required List<FoodEntry> food,
  required GameSettings settings,
  required DateTime now,
  List<DayMark> dayMarks = const [],
}) {
  final today = localDate(now.toLocal());
  final goal = settings.weeklyGoal.clamp(GameConfig.minWeeklyGoal, GameConfig.maxWeeklyGoal);

  // ---- counted workouts, oldest first ----
  final ws = <_W>[];
  for (final w in workouts) {
    final c = _W.tryCreate(w, today);
    if (c != null) ws.add(c);
  }
  ws.sort((a, b) {
    final c = a.startMs.compareTo(b.startMs);
    return c != 0 ? c : a.w.id.compareTo(b.w.id);
  });

  // ---- food by day ----
  final foodDays = <String, _Food>{};
  for (final f in food) {
    if (f.deleted || f.date.compareTo(today) > 0 || dayOf(f.date) == null) continue;
    final d = foodDays.putIfAbsent(f.date, _Food.new);
    d.count++;
    if (f.barcode != null && f.barcode!.isNotEmpty) d.scans++;
  }

  // ---- streak days and the streak length reached on each ----
  final rules = settings.streakRules;
  final streakDays =
      {
          for (final c in ws)
            if (c.streakOk(rules)) c.w.date,
        }.toList()
        ..sort();
  final runOn = <String, int>{};
  var streakBest = 0, streakCurrent = 0;
  if (streakDays.isNotEmpty) {
    final calc = StreakCalc(rules, MarkIndex(dayMarks));
    final res = calc.runs([for (final d in streakDays) dayOf(d)!], dayOf(today)!);
    for (var i = 0; i < streakDays.length; i++) {
      runOn[streakDays[i]] = res.runs[i];
    }
    // Same numbers as computeStreaks() (a test cross-checks them), without
    // re-parsing every timestamp.
    streakBest = res.best;
    streakCurrent = res.current;
  }

  // ---- ledger ----
  final events = <_Ev>[];
  var seq = 0;
  final tz = _Tz();
  void add(int ms, String source, String label, int xp, [String? wid]) {
    events.add(_Ev(XpEvent.atMs(ms, source: source, label: label, xp: xp, workoutId: wid), seq++));
  }

  final days = <String, _Day>{};
  final steps = <_Step>[];
  final bests = <String, double>{};
  final keys = <String, _Key>{};
  final weekCounts = <String, int>{};
  final bonusDays = <String>{};
  var goalRunLen = 0;
  int? lastGoalWeek;

  for (final c in ws) {
    final w = c.w;
    final end = c.endMs;
    final day = days.putIfAbsent(w.date, _Day.new);
    day.workouts++;

    // base + exercises + check-in
    add(end, xpSourceWorkout, 'Workout: ${w.title} (${c.minutes} min)', c.baseXp, w.id);
    var done = 0, volume = 0.0, km = 0.0, holds = 0, longest = 0, holdSec = 0, cardioS = 0;
    for (final e in w.exercises) {
      if (e.done) done++;
      if (e.isStrength) volume += e.volume;
      if (e.isCardio) {
        km += e.cardio.distanceKm ?? 0;
        cardioS += e.cardio.durationS ?? 0;
      }
    }
    // Yoga holds: the top-level block of a yoga workout and yoga items
    // (every pose held in every set counts as one hold).
    for (final a in w.holdSeconds) {
      holds++;
      holdSec += a;
      if (a > longest) longest = a;
    }
    day.doneEx += done;
    day.cardioS += cardioS;
    if (longest > day.holdMax) day.holdMax = longest;
    final exXp = (done * GameConfig.exerciseXp).clamp(0, GameConfig.exerciseXpCap);
    if (exXp > 0) add(end, xpSourceExercises, '$done exercise${done == 1 ? '' : 's'} done', exXp, w.id);
    final ck = w.checkin;
    final hasCheckin = w.hasCheckin;
    if (hasCheckin) {
      add(end, xpSourceCheckin, 'Check-in saved', GameConfig.checkinXp, w.id);
      if (ck!.photos.isNotEmpty || ck.bodyWeightKg != null || ck.note.trim().isNotEmpty) {
        day.checkin = true;
      }
    }

    // personal records vs. all earlier workouts only
    final prs = _records(w.recordItems, bests, keys);
    day.prs += prs.length;
    for (final p in prs) {
      add(end, xpSourcePr, p, GameConfig.prXp, w.id);
    }

    // streak bonus: first streak-qualifying workout of the day
    final r = runOn[w.date];
    if (r != null && c.streakOk(rules) && bonusDays.add(w.date)) {
      final n = r < GameConfig.streakBonusCap ? r : GameConfig.streakBonusCap;
      add(end, xpSourceStreak, 'Streak bonus ($r day${r == 1 ? '' : 's'})',
          GameConfig.streakBonusPerDay * n, w.id);
    }

    // weekly goal: once, on the target-th workout of the ISO week
    final wk = _mondayOf(c.dayUtc);
    final wkKey = localDate(wk);
    final n = (weekCounts[wkKey] ?? 0) + 1;
    weekCounts[wkKey] = n;
    var goalWeeks = false;
    if (n == goal) {
      add(end, xpSourceGoal, 'Weekly goal reached ($goal workouts)', GameConfig.weeklyGoalXp, w.id);
      final idx = wk.difference(_epochMonday).inDays ~/ 7;
      goalRunLen = lastGoalWeek != null && idx == lastGoalWeek + 1 ? goalRunLen + 1 : 1;
      lastGoalWeek = idx;
      goalWeeks = true;
    }
    final gRun = goalRunLen;

    final startHour = tz.hourOf(c.startMs);
    final cwKm = km;
    steps.add(
      _Step(end, seq, (m) {
        m.inc('workouts', 1);
        m.inc('hours', c.span.inSeconds / 3600);
        m.inc('volumeKg', volume);
        m.inc('totalKm', cwKm);
        m.max('bestWorkoutKm', cwKm);
        m.inc('holds', holds.toDouble());
        m.max('longestHoldS', longest.toDouble());
        m.inc('holdMinutes', holdSec / 60);
        m.inc('prs', prs.length.toDouble());
        if (ck != null && ck.photos.isNotEmpty) m.inc('photos', 1);
        if (ck != null && ck.bodyWeightKg != null) m.inc('weights', 1);
        if (startHour < GameConfig.earlyBirdBeforeHour) m.inc('early', 1);
        if (startHour >= GameConfig.nightOwlFromHour) m.inc('night', 1);
        if (goalWeeks) {
          m.inc('goalWeeks', 1);
          m.max('goalRun', gRun.toDouble());
        }
      }),
    );
    seq++;
  }

  // streak steps (best streak reached on each streak day)
  for (final e in runOn.entries) {
    steps.add(_Step(tz.dayEndMs(e.key), seq++, (m) => m.max('streakBest', e.value.toDouble())));
  }

  // diet days
  final foodKeys = foodDays.keys.toList()..sort();
  for (final k in foodKeys) {
    final f = foodDays[k]!;
    final at = tz.dayEndMs(k);
    days.putIfAbsent(k, _Day.new).food = true;
    if (f.scans > 0) days[k]!.scan = true;
    add(at, xpSourceDiet, 'Food logged', GameConfig.dietDayXp);
    final scans = f.scans;
    steps.add(
      _Step(at, seq++, (m) {
        m.inc('dietDays', 1);
        m.inc('scans', scans.toDouble());
      }),
    );
  }

  // daily quests on every day that has data (a day without data has none done)
  final todayDay = dayOf(today)!;
  final dayKeys = days.keys.toList()..sort();
  for (final k in dayKeys) {
    final at = tz.dayEndMs(k);
    var all = true;
    for (final q in _questsFor(k)) {
      if (days[k]!.satisfies(q.id)) {
        add(at, xpSourceQuest, 'Quest: ${q.title}', GameConfig.questXp);
      } else {
        all = false;
      }
    }
    if (all) add(at, xpSourceQuestBonus, 'All daily quests done', GameConfig.questAllBonusXp);
  }

  // ---- final ledger, newest first ----
  final asc = [...events]
    ..sort((a, b) {
      final c = a.e.epochMs.compareTo(b.e.epochMs);
      return c != 0 ? c : a.seq.compareTo(b.seq);
    });
  var total = 0, lvl = 1;
  for (final ev in asc) {
    total += ev.e.xp;
    while (GameConfig.xpToReach(lvl + 1) <= total) {
      lvl++;
      final reached = lvl.toDouble();
      steps.add(_Step(ev.e.epochMs, ev.seq + 1000000, (m) => m.set('level', reached)));
    }
  }
  final xpEvents = [for (final ev in asc.reversed) ev.e];

  // ---- badges: replay all steps in time order ----
  steps.sort((a, b) {
    final c = a.ms.compareTo(b.ms);
    return c != 0 ? c : a.seq.compareTo(b.seq);
  });
  final m = _Metrics()..set('level', 1);
  final unlocked = <String, int>{};
  final locked = [...badgeDefs];
  for (final s in steps) {
    s.apply(m);
    if (locked.isEmpty) continue;
    locked.removeWhere((def) {
      final hit = m.get(badgeMetric[def.id]!) >= def.target;
      if (hit) unlocked[def.id] = s.ms;
      return hit;
    });
  }
  final badges = [
    for (final def in badgeDefs)
      () {
        final cur = m.get(badgeMetric[def.id]!);
        final p = (cur / def.target).clamp(0.0, 1.0);
        return BadgeStatus(
          def: def,
          unlockedAt: unlocked.containsKey(def.id) ? DateTime.fromMillisecondsSinceEpoch(unlocked[def.id]!) : null,
          progress: unlocked.containsKey(def.id) ? 1.0 : p,
          current: cur,
          target: def.target,
        );
      }(),
  ];

  // ---- headline numbers ----
  final level = GameConfig.levelFor(total);
  final into = total - GameConfig.xpToReach(level);
  final span = GameConfig.xpToAdvance(level);
  final todayData = days[today];
  final todayQuests = [
    for (final q in _questsFor(today))
      Quest(id: q.id, title: q.title, done: todayData?.satisfies(q.id) ?? false, xp: GameConfig.questXp),
  ];
  final monKey = localDate(_mondayOf(todayDay));
  final weekDone = weekCounts[monKey] ?? 0;
  var volumeTotal = 0.0, kmTotal = 0.0;
  for (final c in ws) {
    for (final e in c.w.exercises) {
      if (e.isStrength) volumeTotal += e.volume;
      if (e.isCardio) kmTotal += e.cardio.distanceKm ?? 0;
    }
  }

  return GameState(
    totalXp: total,
    level: level,
    xpIntoLevel: into,
    xpForNextLevel: span,
    levelProgress: (into / span).clamp(0.0, 1.0),
    streakCurrent: streakCurrent,
    streakBest: streakBest,
    flameAlive: streakCurrent > 0,
    week: WeekProgress(
      target: goal,
      done: weekDone,
      complete: weekDone >= goal,
      daysLeft: 8 - todayDay.weekday,
    ),
    quests: todayQuests,
    badges: badges,
    xpEvents: xpEvents,
    totals: GameTotals(
      workouts: ws.length,
      hours: m.get('hours'),
      volumeKg: volumeTotal,
      distanceKm: kmTotal,
      prs: m.get('prs').round(),
    ),
  );
}

/// What changed between two states: XP, levels reached, new badges.
GameDiff diffGame(GameState before, GameState after) {
  final had = {
    for (final b in before.badges)
      if (b.unlocked) b.def.id,
  };
  return GameDiff(
    xpGained: after.totalXp - before.totalXp,
    levelBefore: before.level,
    levelAfter: after.level,
    levelUps: [for (var l = before.level + 1; l <= after.level; l++) l],
    newBadges: [
      for (final b in after.badges)
        if (b.unlocked && !had.contains(b.def.id)) b,
    ],
  );
}

/// XP split of finishing [w]: ledger deltas per source between [before]
/// (without it) and [after] (with it). Always sums to the total XP delta.
XpBreakdown workoutReward(Workout w, GameState before, GameState after) {
  int sum(GameState s, Set<String> sources) => s.xpEvents
      .where((e) => sources.contains(e.source))
      .fold(0, (a, e) => a + e.xp);
  int delta(Set<String> sources) => sum(after, sources) - sum(before, sources);
  return XpBreakdown(
    workout: delta({xpSourceWorkout}),
    exercises: delta({xpSourceExercises}),
    checkin: delta({xpSourceCheckin}),
    prs: delta({xpSourcePr}),
    streak: delta({xpSourceStreak}),
    goal: delta({xpSourceGoal}),
    quests: delta({xpSourceQuest, xpSourceQuestBonus}),
    diet: delta({xpSourceDiet}),
    prLabels: [
      for (final e in after.xpEvents.reversed)
        if (e.source == xpSourcePr && e.workoutId == w.id) e.label,
    ],
  );
}

/// The day's quests: the first [GameConfig.questsPerDay] of a shuffle of
/// [questPool] seeded by the date only (same on every device, every run).
List<QuestDef> questsForDate(String date) => _questsFor(date);

// ---------------------------------------------------------------- internals

final _epochMonday = DateTime.utc(1970, 1, 5);

DateTime _mondayOf(DateTime utcDay) => utcDay.subtract(Duration(days: utcDay.weekday - 1));

final _questCache = <String, List<QuestDef>>{};

List<QuestDef> _questsFor(String date) => _questCache.putIfAbsent(date, () {
  final d = dayOf(date);
  var s = d == null ? 1 : (d.year * 10000 + d.month * 100 + d.day) & 0xFFFFFFFF;
  int next() {
    s = (s * 1664525 + 1013904223) & 0xFFFFFFFF;
    return s >> 8;
  }

  for (var i = 0; i < 4; i++) {
    next();
  }
  final pool = [...questPool];
  for (var i = pool.length - 1; i > 0; i--) {
    final j = next() % (i + 1);
    final t = pool[i];
    pool[i] = pool[j];
    pool[j] = t;
  }
  return List.unmodifiable(pool.take(GameConfig.questsPerDay));
});

/// Cached "trimmed name" and record keys (names repeat across workouts).
class _Key {
  _Key(String raw)
    : name = raw.trim(),
      w = 'w:${raw.trim().toLowerCase()}',
      v = 'v:${raw.trim().toLowerCase()}',
      d = 'd:${raw.trim().toLowerCase()}',
      p = 'p:${raw.trim().toLowerCase()}',
      t = 't:${raw.trim().toLowerCase()}';
  final String name, w, v, d, p, t;
}

class _Cand {
  _Cand(this.key, this.value, this.label, this.lowerBetter);
  final String key;
  double value;
  String Function() label;
  final bool lowerBetter;
}

/// The records [exercises] (one workout's list) set against the counted
/// workouts in [earlier] that started before [before] (all when null),
/// with exactly the ledger's rules: ties and first attempts don't count.
/// [excludeId] skips the workout being edited. For live "New record" callouts.
List<String> recordsAgainst(
  List<Exercise> exercises,
  Iterable<Workout> earlier, {
  DateTime? before,
  String? excludeId,
}) {
  final ws = <_W>[];
  final cut = before?.millisecondsSinceEpoch;
  for (final w in earlier) {
    if (w.id == excludeId) continue;
    final c = _W.tryCreate(w, '9999-12-31');
    if (c != null && (cut == null || c.startMs < cut)) ws.add(c);
  }
  ws.sort((a, b) {
    final c = a.startMs.compareTo(b.startMs);
    return c != 0 ? c : a.w.id.compareTo(b.w.id);
  });
  final bests = <String, double>{};
  final keys = <String, _Key>{};
  for (final c in ws) {
    _records(c.w.recordItems, bests, keys);
  }
  return _records(exercises, bests, keys);
}

/// New records of one workout's [exercises] against [bests] (earlier
/// workouts); updates [bests].
List<String> _records(List<Exercise> exercises, Map<String, double> bests, Map<String, _Key> keys) {
  List<_Cand>? cand;
  void offer(String key, double v, String Function() text, {bool lowerBetter = false}) {
    cand ??= [];
    for (final c in cand!) {
      if (c.key == key) {
        if (lowerBetter ? v < c.value : v > c.value) {
          c.value = v;
          c.label = text;
        }
        return;
      }
    }
    cand!.add(_Cand(key, v, text, lowerBetter));
  }

  for (final e in exercises) {
    if (e.isCardio) {
      final c = e.cardio, k = keys.putIfAbsent(c.activity, () => _Key(c.activity)), a = k.name;
      final dist = c.distanceKm;
      if (dist != null && dist > 0) offer(k.d, dist, () => 'New record: $a ${trimNum(dist)} km');
      final pace = c.paceSPerKm;
      if (pace != null) offer(k.p, pace, () => 'New record: $a pace ${formatPace(pace)}', lowerBetter: true);
    } else if (e.isYoga) {
      // Longest hold per pose (any set), keyed by the pose's name.
      final b = e.yoga;
      for (var i = 0; i < b.poses.length; i++) {
        var best = 0;
        for (final row in b.results ?? const <List<int?>>[]) {
          final v = i < row.length ? row[i] : null;
          if (v != null && v > best) best = v;
        }
        if (best <= 0) continue;
        final pn = yogaPoseKeyName(b.poses[i]);
        if (pn.isEmpty) continue;
        final k = keys.putIfAbsent(pn, () => _Key(pn)), n = k.name;
        offer(k.t, best.toDouble(), () => 'New record: $n ${formatClock(best)}');
      }
    } else {
      final k = keys.putIfAbsent(e.name, () => _Key(e.name)), n = k.name;
      if (n.isEmpty) continue;
      var kg = 0.0, bestVol = 0.0;
      for (final s in e.setList) {
        final x = s.weightKg;
        if (x == null) continue;
        if (x > kg) kg = x;
        final vol = x * s.reps;
        if (vol > bestVol) bestVol = vol;
      }
      if (kg > 0) offer(k.w, kg, () => 'New record: $n ${formatWeight(kg)}');
      if (bestVol > 0) offer(k.v, bestVol, () => 'New record: $n best set ${trimNum(bestVol, 1)} kg');
    }
  }
  if (cand == null) return const [];
  final out = <String>[];
  for (final c in cand!) {
    final prev = bests[c.key];
    final better = prev != null && (c.lowerBetter ? c.value < prev : c.value > prev);
    if (better) out.add(c.label());
    if (prev == null || better) bests[c.key] = c.value;
  }
  return out;
}

/// A counted workout with its parsed times.
class _W {
  _W(this.w, this.startMs, this.endMs, this.dayUtc);
  final Workout w;
  final int startMs, endMs; // epoch ms (instants)
  final DateTime dayUtc; // w.date as a UTC midnight

  /// Same rule as streaks.dart streakSession (a test cross-checks them).
  bool streakOk(StreakRules r) =>
      (w.atGym || !r.gymRequired) && span >= Duration(minutes: r.minMinutes);

  Duration get span => Duration(milliseconds: endMs - startMs);
  int get minutes => span.inMinutes;
  int get baseXp =>
      GameConfig.workoutBaseXp +
      (minutes < GameConfig.workoutMinutesCap ? minutes : GameConfig.workoutMinutesCap);

  static _W? tryCreate(Workout w, String today) {
    if (w.deleted || !w.isDone || w.startAt == null || w.endAt == null) return null;
    final s = DateTime.tryParse(w.startAt!), e = DateTime.tryParse(w.endAt!);
    if (s == null || e == null || dayOf(w.date) == null || w.date.compareTo(today) > 0) return null;
    if (e.difference(s) < const Duration(minutes: GameConfig.minWorkoutMinutes)) return null;
    return _W(w, s.millisecondsSinceEpoch, e.millisecondsSinceEpoch, dayOf(w.date)!);
  }
}

class _Food {
  int count = 0, scans = 0;
}

/// Everything of one day the quests look at.
class _Day {
  int workouts = 0, doneEx = 0, holdMax = 0, cardioS = 0, prs = 0;
  bool checkin = false, food = false, scan = false;

  bool satisfies(String quest) => switch (quest) {
    'finish_workout' => workouts > 0,
    'tick_5' => doneEx >= questTickTarget,
    'log_meal' => food,
    'checkin' => checkin,
    'hold_60' => holdMax >= questHoldSeconds,
    'cardio_20' => cardioS >= questCardioSeconds,
    'beat_pr' => prs > 0,
    'scan_barcode' => scan,
    _ => false,
  };
}

class _Ev {
  _Ev(this.e, this.seq);
  final XpEvent e;
  final int seq;
}

class _Step {
  _Step(this.ms, this.seq, this.apply);
  final int ms;
  final int seq;
  final void Function(_Metrics) apply;
}

class _Metrics {
  final _m = <String, double>{};
  double get(String k) => _m[k] ?? 0;
  void set(String k, double v) => _m[k] = v;
  void inc(String k, double v) => _m[k] = get(k) + v;
  void max(String k, double v) {
    if (v > get(k)) _m[k] = v;
  }
}

/// Local-time helpers without the cost of a DateTime conversion per row
/// (slow on some platforms): the UTC offset is looked up per 30 day bucket
/// and only trusted when it is the same at both ends of the bucket.
class _Tz {
  static const _bucketMs = 30 * 86400000;
  final _buckets = <int, (int, int)>{};
  final _dayEnd = <String, int>{};

  static int _probe(int ms) => DateTime.fromMillisecondsSinceEpoch(ms).timeZoneOffset.inMilliseconds;

  int offsetMs(int utcMs) {
    final k = utcMs ~/ _bucketMs;
    final b = _buckets[k] ??= (_probe(k * _bucketMs), _probe((k + 1) * _bucketMs - 1));
    return b.$1 == b.$2 ? b.$1 : _probe(utcMs);
  }

  /// Local hour of day (0..23) of an instant.
  int hourOf(int utcMs) => ((utcMs + offsetMs(utcMs)) ~/ 3600000) % 24;

  /// The instant of 23:59:59 local time on "YYYY-MM-DD".
  int dayEndMs(String date) => _dayEnd[date] ??= () {
    final wall = dayOf(date)!.millisecondsSinceEpoch + 86399000; // as if UTC
    return wall - offsetMs(wall - offsetMs(wall));
  }();
}
