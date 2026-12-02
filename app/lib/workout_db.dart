import 'package:flutter/foundation.dart';

import 'db.dart';
import 'nfc_store.dart' show applyNfcAtGym;
import 'timeline/color_engine.dart';
import 'workout_model.dart';

/// Values offered as chips in the exercise sheet, derived from history.
class Suggestions {
  final List<String> names; // most used first
  final List<String> equipment; // history first, then defaults
  final Map<String, Exercise> lastByName; // lower-case name -> latest logged
  final List<String> activities; // cardio activities, most used first

  const Suggestions(
    this.names,
    this.equipment,
    this.lastByName, [
    this.activities = cardioActivities,
  ]);
  static const empty = Suggestions([], defaultEquipment, {});

  Exercise? last(String name) => lastByName[name.trim().toLowerCase()];
}

/// Sessions ("workouts" table) of the signed-in profile.
class WorkoutDb with UserTable {
  WorkoutDb._();
  static final WorkoutDb instance = WorkoutDb._();

  @override
  String get table => 'workouts';

  Future<List<Workout>> _query({
    String? where,
    List<Object?> args = const [],
    int? limit,
    String? orderBy,
  }) async => (await rows(
    where: where,
    args: args,
    orderBy: orderBy ?? 'date DESC, COALESCE(start_at, updated_at) DESC',
    limit: limit,
  )).map(Workout.fromRow).toList();

  static const _live = 'deleted = 0';
  static const _logged = "deleted = 0 AND status != 'planned'";

  /// Bumped on every local write, so open lists can refresh (e.g. Undo).
  final changes = ValueNotifier<int>(0);

  /// Started or finished sessions, newest first: history, progress, chips.
  /// Planned sessions never count.
  Future<List<Workout>> logged() => _query(where: _logged);

  /// Non-deleted sessions (any status) on a local date ("YYYY-MM-DD").
  Future<List<Workout>> onDate(String date) => _query(where: '$_live AND date = ?', args: [date]);

  /// Planned sessions after [date], soonest first.
  Future<List<Workout>> plannedAfter(String date) => _query(
    where: "$_live AND status = 'planned' AND date > ?",
    args: [date],
    orderBy: 'date ASC, updated_at ASC',
  );

  /// Planned for a day before [date] and never started, newest first
  /// (Today's "Unfinished plans"; starting one moves it to today).
  Future<List<Workout>> plannedBefore(String date) => _query(
    where: "$_live AND status = 'planned' AND date < ?",
    args: [date],
    orderBy: 'date DESC, updated_at DESC',
  );

  /// The running session, if any (also after the app was killed mid-session).
  Future<Workout?> running() async {
    final l = await _query(where: "$_live AND status = 'running'", limit: 1);
    return l.isEmpty ? null : l.first;
  }

  Future<Workout?> byId(String id) async {
    final l = await _query(where: 'id = ?', args: [id]);
    return l.isEmpty ? null : l.first;
  }

  /// Starts planned [w] now. Only one session may run at a time: returns the
  /// other running session (and leaves [w] untouched) if there is one. Every
  /// start flow comes through here: a start within 90 minutes after an NFC
  /// check-in at its location is "at the gym" (ADDENDUM T).
  Future<Workout?> begin(Workout w) async {
    final other = await running();
    if (other != null && other.id != w.id) return other;
    w.begin();
    await applyNfcAtGym(w);
    await save(w);
    return null;
  }

  /// Local edit: bumps updated_at, marks dirty, writes the whole document.
  Future<void> save(Workout w) async {
    w.touch();
    await put(w.toRow());
    changes.value++;
  }

  Future<void> softDelete(Workout w) async {
    w.deleted = true;
    await save(w);
  }

  Future<List<Workout>> dirty() => _query(where: 'dirty = 1');

  /// Copies [r]'s colour and icon onto its live workouts that differ.
  Future<void> restyleSession(Routine r) async {
    if (r.color == null) return;
    for (final w in await _query(where: '$_live AND routine_id = ?', args: [r.id])) {
      if (w.color != r.color || w.icon != r.icon) {
        w
          ..color = r.color
          ..icon = r.icon;
        await save(w);
      }
    }
  }

  /// Sessions (live AND deleted) that may carry check-in media.
  Future<List<Workout>> withCheckins() =>
      _query(where: "checkin IS NOT NULL OR extra LIKE '%checkin%'");

  Future<void> markClean(List<Workout> sent) => markCleanRows(sent.map((w) => w.toRow()));

  Future<int> applyRemote(List<Workout> remote) async {
    final n = await applyRemoteRows(remote.map((w) => w.toRow()));
    if (n > 0) changes.value++;
    return n;
  }

  /// Name/equipment history for chips; "last time" = most recent logged entry.
  /// Routine templates count too, so planned exercises show up as chips.
  Future<Suggestions> suggestions() async {
    final counts = <String, int>{};
    final display = <String, String>{};
    final equipment = <String>[];
    final last = <String, Exercise>{};
    final used = <String, int>{};
    final routines = await RoutineDb.instance.all();
    for (final l in [
      for (final w in await logged()) w.exercises,
      for (final r in routines) r.exercises,
    ]) {
      for (final e in l.reversed) {
        if (e.isCardio) used[e.cardio.activity] = (used[e.cardio.activity] ?? 0) + 1;
        final key = e.name.trim().toLowerCase();
        if (key.isEmpty) continue;
        counts[key] = (counts[key] ?? 0) + 1;
        display.putIfAbsent(key, () => e.name.trim());
        last.putIfAbsent(key, () => e);
        if (e.equipment.isNotEmpty && !equipment.contains(e.equipment)) {
          equipment.add(e.equipment);
        }
      }
    }
    final names = counts.keys.toList()..sort((a, b) => counts[b]!.compareTo(counts[a]!));
    return Suggestions(
      names.map((k) => display[k]!).toList(),
      [...equipment, ...defaultEquipment.where((d) => !equipment.contains(d))],
      last,
      mostUsedActivities(used),
    );
  }
}

class RoutineDb with UserTable {
  RoutineDb._();
  static final RoutineDb instance = RoutineDb._();

  @override
  String get table => 'routines';

  Future<List<Routine>> _query({String? where}) async =>
      (await rows(where: where, orderBy: 'name COLLATE NOCASE')).map(Routine.fromRow).toList();

  Future<List<Routine>> all() => _query(where: 'deleted = 0');

  /// Session colours of the other live sessions (for the uniqueness checks).
  Future<List<SessionColor>> colors({String? except}) async => [
    for (final r in await all())
      if (r.id != except && r.color != null) SessionColor(r.id, r.name, r.color!),
  ];

  /// Saves a session. Colours are UNIQUE among the user's live sessions:
  /// an empty colour is auto-assigned (far from the others), an exact
  /// duplicate is replaced by the nearest distinct colour (near-duplicates
  /// are the UI's soft warning, not enforced here). An empty icon gets the
  /// default. A changed colour/icon is copied to the session's workouts.
  Future<void> save(Routine r) async {
    if (!r.deleted) {
      final others = await colors(except: r.id);
      final taken = {for (final o in others) parseHex(o.color)};
      var c = cleanColor(r.color);
      if (c == null) {
        c = assignColor(others.map((o) => o.color));
      } else if (taken.contains(parseHex(c))) {
        c = suggestAlternative(c, others);
      }
      r.color = c;
      r.icon = cleanIcon(r.icon) ?? defaultIcon;
    }
    r.touch();
    await put(r.toRow());
    if (!r.deleted) await WorkoutDb.instance.restyleSession(r);
  }

  /// One-time backfill: gives every colourless live session a colour.
  Future<int> ensureColors() async {
    var n = 0;
    for (final r in await all()) {
      if (r.color == null || r.icon == null) {
        await save(r);
        n++;
      }
    }
    return n;
  }

  Future<void> softDelete(Routine r) async {
    r.deleted = true;
    await save(r);
  }

  Future<List<Routine>> dirty() => _query(where: 'dirty = 1');

  Future<void> markClean(List<Routine> sent) => markCleanRows(sent.map((r) => r.toRow()));

  Future<int> applyRemote(List<Routine> remote) => applyRemoteRows(remote.map((r) => r.toRow()));
}

/// Cardio activity chips: most used first (ties keep the default order),
/// then the rest of the defaults; custom activities from history included.
List<String> mostUsedActivities(Map<String, int> used) {
  final all = [...cardioActivities, ...used.keys.where((a) => !cardioActivities.contains(a))];
  final order = {for (final (i, a) in all.indexed) a: i};
  return all..sort((a, b) {
    final c = (used[b] ?? 0).compareTo(used[a] ?? 0);
    return c != 0 ? c : order[a]!.compareTo(order[b]!);
  });
}
