/// Health gems engine (ADDENDUM G1). Pure Dart and deterministic: the clock
/// and every input are passed in. Unlike XP (derived from history), gems are
/// a LEDGER: each award has an idempotent key (reason + workout id / week /
/// day), so reopening, editing or re-finishing a session never pays twice,
/// and past workouts are never back-paid (awards only happen at the moment a
/// session is finished or its check-in photo is saved). Deltas are signed so
/// spending can be added later; nothing subtracts yet.
library;

import '../game/game_engine.dart' show recordsAgainst;
import '../streaks.dart';
import '../workout_model.dart';
import 'gem_config.dart';

export 'gem_config.dart';

/// Something that may be paid (once per [key]).
class GemAward {
  const GemAward(this.key, this.delta, this.reason, {this.workoutId});
  final String key;
  final int delta;
  final String reason;
  final String? workoutId;

  @override
  bool operator ==(Object other) =>
      other is GemAward &&
      other.key == key &&
      other.delta == delta &&
      other.reason == reason &&
      other.workoutId == workoutId;

  @override
  int get hashCode => Object.hash(key, delta, reason, workoutId);

  @override
  String toString() => 'GemAward($key, $delta)';
}

/// One row of the ledger (table gem_ledger).
class GemEntry {
  const GemEntry({
    required this.id,
    required this.key,
    required this.at,
    required this.delta,
    required this.reason,
    this.workoutId,
  });
  final String id, key, reason;

  /// UTC instant.
  final DateTime at;
  final int delta;
  final String? workoutId;

  String get label => gemReasonLabel(reason);

  /// Row for gem_ledger (the store adds user_id; updated_at = at).
  Map<String, Object?> toRow() {
    final ts = at.toUtc().toIso8601String();
    return {
      'id': id,
      'key': key,
      'at': ts,
      'delta': delta,
      'reason': reason,
      'workout_id': workoutId,
      'updated_at': ts,
      'deleted': 0,
    };
  }

  static GemEntry? tryRow(Map<String, Object?> r) {
    final id = r['id'], key = r['key'], at = DateTime.tryParse('${r['at']}');
    final delta = r['delta'];
    if (id is! String || key is! String || at == null || delta is! num) return null;
    return GemEntry(
      id: id,
      key: key,
      at: at.toUtc(),
      delta: delta.toInt(),
      reason: r['reason'] as String? ?? '',
      workoutId: r['workout_id'] as String?,
    );
  }
}

// ---- keys (stable forever: changing one would pay again) ----
String gemKeyWorkout(String workoutId) => 'workout:$workoutId';
String gemKeyPhoto(String workoutId) => 'photo:$workoutId';
String gemKeyPr(String workoutId, int n) => 'pr:$workoutId:$n';
String gemKeyWeek(String mondayDate) => 'week:$mondayDate';
String gemKeyStreak(String date) => 'streak:$date';

/// The balance: the sum of every delta (negative entries allowed).
int gemBalance(Iterable<GemEntry> ledger) => ledger.fold(0, (a, e) => a + e.delta);

/// Does [w] count as a finished session: done, not deleted, valid times and
/// at least [GemConfig.minWorkoutMinutes] long.
bool gemCounts(Workout w) {
  if (w.deleted || !w.isDone || w.startAt == null || w.endAt == null) return false;
  final s = DateTime.tryParse(w.startAt!), e = DateTime.tryParse(w.endAt!);
  if (s == null || e == null) return false;
  return e.difference(s) >= const Duration(minutes: GemConfig.minWorkoutMinutes);
}

/// "YYYY-MM-DD" of the Monday of [date]'s ISO week (null when unparsable).
String? isoMonday(String date) {
  final d = dayOf(date);
  if (d == null) return null;
  return isoDay(d.subtract(Duration(days: d.weekday - 1)));
}

/// What finishing [w] may pay. [history] is every other logged workout (the
/// list may contain [w] itself; it is skipped by id). Nothing for a session
/// that does not count. The store pays only keys it has not seen.
List<GemAward> finishAwards({
  required Workout w,
  required Iterable<Workout> history,
  required int weeklyGoal,
  required StreakRules rules,
}) {
  if (!gemCounts(w)) return const [];
  final id = w.id;
  final out = <GemAward>[GemAward(gemKeyWorkout(id), GemConfig.workout, gemReasonWorkout, workoutId: id)];

  // New personal records against earlier workouts only (the game's rules:
  // ties and first attempts do not count), capped per workout.
  List<String> prs;
  try {
    prs = recordsAgainst(
      w.recordItems,
      history,
      before: DateTime.tryParse(w.startAt!),
      excludeId: id,
    );
  } catch (_) {
    prs = const [];
  }
  final n = prs.length < GemConfig.prMaxPerWorkout ? prs.length : GemConfig.prMaxPerWorkout;
  for (var i = 1; i <= n; i++) {
    out.add(GemAward(gemKeyPr(id, i), GemConfig.pr, gemReasonPr, workoutId: id));
  }

  // Weekly goal: only the workout that takes the week from below the goal
  // to the goal pays (a week already complete before gems existed is not
  // back-paid by a later session).
  final monday = isoMonday(w.date);
  if (monday != null) {
    final goal = weeklyGoal.clamp(1, 7);
    var others = 0;
    for (final o in history) {
      if (o.id == id || !gemCounts(o)) continue;
      if (isoMonday(o.date) == monday) others++;
    }
    if (others < goal && others + 1 >= goal) {
      out.add(GemAward(gemKeyWeek(monday), GemConfig.weeklyGoal, gemReasonWeeklyGoal, workoutId: id));
    }
  }

  // A day that counts for the streak (same rule as the streak engine).
  if (streakSession(w, rules) && dayOf(w.date) != null) {
    out.add(GemAward(gemKeyStreak(w.date), GemConfig.streakDay, gemReasonStreak, workoutId: id));
  }
  return out;
}

/// The photo award for [w] (null when it has no check-in photo or does not
/// count). Only offered by the finish flow ("right after").
GemAward? photoAward(Workout w) {
  if (!gemCounts(w) || w.checkin == null || w.checkin!.photos.isEmpty) return null;
  return GemAward(gemKeyPhoto(w.id), GemConfig.photo, gemReasonPhoto, workoutId: w.id);
}

/// The entries to add for [awards], given the keys already in the ledger:
/// unseen keys only, each once, stamped [now]. [newId] makes row ids.
List<GemEntry> newEntries({
  required Set<String> existingKeys,
  required Iterable<GemAward> awards,
  required DateTime now,
  required String Function() newId,
}) {
  final seen = {...existingKeys};
  return [
    for (final a in awards)
      if (a.delta != 0 && seen.add(a.key))
        GemEntry(
          id: newId(),
          key: a.key,
          at: now.toUtc(),
          delta: a.delta,
          reason: a.reason,
          workoutId: a.workoutId,
        ),
  ];
}

/// Total of [entries] per reason, in the order of first appearance.
List<({String reason, int delta})> gemBreakdown(Iterable<GemEntry> entries) {
  final m = <String, int>{};
  for (final e in entries) {
    m[e.reason] = (m[e.reason] ?? 0) + e.delta;
  }
  return [for (final e in m.entries) (reason: e.key, delta: e.value)];
}
