/// User-set TARGET gym start times (ADDENDUM V): one global time and/or one per
/// weekday, per user, stored locally in the `gym_targets` table (never
/// synced). Minutes are since local midnight.
library;

import '../db.dart';
import 'time_math.dart';

class TargetTimes {
  const TargetTimes({this.global, this.perWeekday = const {}});

  /// The target for every weekday without its own, null = none.
  final int? global;

  /// Weekday (1 = Monday .. 7 = Sunday) -> minutes since midnight.
  final Map<int, int> perWeekday;

  static const none = TargetTimes();

  bool get isEmpty => global == null && perWeekday.isEmpty;

  static int _check(int m) {
    if (m < 0 || m >= minutesPerDay) throw ArgumentError.value(m, 'minutes', '0..1439');
    return m;
  }

  /// The target for [weekday]: its own, else the global one, else null.
  int? forWeekday(int weekday) => perWeekday[weekday] ?? global;

  int? forDate(DateTime date) => forWeekday(date.toLocal().weekday);

  /// True when [weekday] has its own entry (not just the global one).
  bool hasOwn(int weekday) => perWeekday.containsKey(weekday);

  /// A copy with the global target set (null clears it).
  TargetTimes withGlobal(int? minutes) =>
      TargetTimes(global: minutes == null ? null : _check(minutes), perWeekday: perWeekday);

  /// A copy with [weekday]'s own target set (null clears it).
  TargetTimes withWeekday(int weekday, int? minutes) {
    if (weekday < 1 || weekday > 7) throw ArgumentError.value(weekday, 'weekday', '1..7');
    final m = Map<int, int>.of(perWeekday);
    if (minutes == null) {
      m.remove(weekday);
    } else {
      m[weekday] = _check(minutes);
    }
    return TargetTimes(global: global, perWeekday: Map.unmodifiable(m));
  }

  Map<String, dynamic> toJson() => {
    'global': global,
    'per_weekday': {for (final e in perWeekday.entries) '${e.key}': e.value},
  };

  /// Lenient: junk entries are dropped.
  factory TargetTimes.fromJson(Object? j) {
    if (j is! Map) return none;
    int? ok(Object? v) => v is int && v >= 0 && v < minutesPerDay ? v : null;
    final per = <int, int>{};
    final pw = j['per_weekday'];
    if (pw is Map) {
      for (final e in pw.entries) {
        final d = int.tryParse('${e.key}'), m = ok(e.value);
        if (d != null && d >= 1 && d <= 7 && m != null) per[d] = m;
      }
    }
    return TargetTimes(global: ok(j['global']), perWeekday: Map.unmodifiable(per));
  }

  @override
  bool operator ==(Object other) =>
      other is TargetTimes &&
      other.global == global &&
      other.perWeekday.length == perWeekday.length &&
      perWeekday.entries.every((e) => other.perWeekday[e.key] == e.value);

  @override
  int get hashCode =>
      Object.hash(global, Object.hashAll([for (final k in perWeekday.keys.toList()..sort()) '$k:${perWeekday[k]}']));

  @override
  String toString() => 'TargetTimes(global: $global, perWeekday: $perWeekday)';
}

/// Where the targets live (per user).
abstract class TargetTimesStore {
  Future<TargetTimes> load(String uid);
  Future<void> save(String uid, TargetTimes targets);
}

/// In-memory fake for tests.
class MemoryTargetTimesStore implements TargetTimesStore {
  final Map<String, TargetTimes> byUser = {};

  @override
  Future<TargetTimes> load(String uid) async => byUser[uid] ?? TargetTimes.none;

  @override
  Future<void> save(String uid, TargetTimes targets) async => byUser[uid] = targets;
}

/// SQLite (`gym_targets`: weekday 0 = global, 1..7 = Monday..Sunday).
class DbTargetTimesStore implements TargetTimesStore {
  @override
  Future<TargetTimes> load(String uid) async {
    final rows = await (await NotesDb.instance.db).query(
      'gym_targets',
      where: 'user_id = ?',
      whereArgs: [uid],
    );
    int? global;
    final per = <int, int>{};
    for (final r in rows) {
      final d = r['weekday'] as int, m = r['minutes'] as int;
      if (m < 0 || m >= minutesPerDay) continue;
      if (d == 0) {
        global = m;
      } else if (d >= 1 && d <= 7) {
        per[d] = m;
      }
    }
    return TargetTimes(global: global, perWeekday: Map.unmodifiable(per));
  }

  @override
  Future<void> save(String uid, TargetTimes t) async {
    final db = await NotesDb.instance.db;
    final now = nowUtc();
    await db.transaction((tx) async {
      await tx.delete('gym_targets', where: 'user_id = ?', whereArgs: [uid]);
      Future<void> put(int d, int m) =>
          tx.insert('gym_targets', {'user_id': uid, 'weekday': d, 'minutes': m, 'updated_at': now});
      if (t.global != null) await put(0, t.global!);
      for (final e in t.perWeekday.entries) {
        await put(e.key, e.value);
      }
    });
  }
}

/// The store in use (tests replace it; the app uses SQLite).
class TargetTimesStores {
  static TargetTimesStore current = DbTargetTimesStore();
}
