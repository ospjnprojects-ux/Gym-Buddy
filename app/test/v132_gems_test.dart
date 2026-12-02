// 0.13.2 (ADDENDUM G1) health gems: the pure engine (amounts, idempotent award
// keys, PR cap, weekly goal only when crossed, streak day once, no back-pay,
// signed ledger), the DB store (UNIQUE key, per user), the v16 migration and
// the Gems service (finish + photo, never throws).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/db.dart';
import 'package:gymbuddy/gems/gem_engine.dart';
import 'package:gymbuddy/gems/gem_store.dart';
import 'package:gymbuddy/streaks.dart';
import 'package:gymbuddy/workout_model.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// 2026-10-28 is a Wednesday (ISO week of Monday 2026-10-26).
final _wed = DateTime(2026, 10, 28, 18);
const _rules = StreakRules(); // 20 min, at a gym

Workout _w(String id, DateTime start, {int min = 30, List<Exercise>? ex, bool atGym = true, Checkin? checkin, bool deleted = false, String status = statusDone}) {
  final end = start.add(Duration(minutes: min));
  return Workout(
    id: id,
    name: 'W $id',
    date: localDate(start),
    day: weekdays[start.weekday - 1],
    status: status,
    startAt: start.toUtc().toIso8601String(),
    endAt: status == statusDone ? end.toUtc().toIso8601String() : null,
    exercises: ex,
    updatedAt: '2026-10-01T00:00:00Z',
    atGym: atGym,
    deleted: deleted,
    checkin: checkin,
  );
}

Exercise _lift(String name, double kg, {int reps = 5}) =>
    Exercise(name: name, setList: [SetEntry(reps: reps, weightKg: kg)], done: true);

List<GemAward> _finish(Workout w, [List<Workout> history = const [], int goal = 3]) =>
    finishAwards(w: w, history: history, weeklyGoal: goal, rules: _rules);

Map<String, int> _keys(List<GemAward> l) => {for (final a in l) a.key: a.delta};

void main() {
  group('config', () {
    test('one display name; the amounts of the contract', () {
      expect(gemName, 'Rubies');
      expect(
        (GemConfig.workout, GemConfig.photo, GemConfig.pr, GemConfig.prMaxPerWorkout, GemConfig.weeklyGoal, GemConfig.streakDay),
        (10, 5, 3, 3, 15, 2),
      );
      expect(gemEarnRules, hasLength(5));
      expect(gemReasonLabel('workout'), 'Session finished');
      expect(gemReasonLabel('future_thing'), 'future_thing');
    });
  });

  group('finish awards', () {
    test('a 30 min gym session: +10 workout, +2 streak day, keys by workout id and date', () {
      final w = _w('a', _wed);
      expect(_keys(_finish(w)), {'workout:a': 10, 'streak:2026-10-28': 2});
    });

    test('shorter than 5 minutes, not done, deleted: nothing', () {
      expect(_finish(_w('a', _wed, min: 4)), isEmpty);
      expect(_finish(_w('a', _wed, status: statusRunning)), isEmpty);
      expect(_finish(_w('a', _wed, deleted: true)), isEmpty);
      expect(_keys(_finish(_w('a', _wed, min: 5))), {'workout:a': 10}); // 5 min: counts, too short for the streak
    });

    test('streak day only when the streak rules count the session', () {
      expect(_keys(_finish(_w('a', _wed, atGym: false))), {'workout:a': 10});
      final noGym = finishAwards(w: _w('a', _wed, atGym: false), history: const [], weeklyGoal: 3, rules: const StreakRules(gymRequired: false));
      expect(_keys(noGym)['streak:2026-10-28'], 2);
    });

    test('personal records: +3 each against earlier workouts, at most 3, first attempt and ties do not count', () {
      final before = _w('old', _wed.subtract(const Duration(days: 2)), ex: [
        _lift('Bench', 60), _lift('Squat', 80), _lift('Row', 50), _lift('Press', 30),
      ]);
      // first attempt of everything: no record
      expect(_keys(_finish(before)).keys.where((k) => k.startsWith('pr:')), isEmpty);
      final tie = _w('t', _wed, ex: [_lift('Bench', 60)]);
      expect(_keys(_finish(tie, [before])).keys.where((k) => k.startsWith('pr:')), isEmpty);
      final w = _w('a', _wed, ex: [_lift('Bench', 65), _lift('Squat', 85), _lift('Row', 55), _lift('Press', 35), _lift('New', 10)]);
      final k = _keys(_finish(w, [before, w]));
      expect(k.keys.where((x) => x.startsWith('pr:')), ['pr:a:1', 'pr:a:2', 'pr:a:3']);
      expect(k['pr:a:1'], 3);
    });

    test('a later workout is not compared with itself or the future', () {
      final later = _w('later', _wed.add(const Duration(days: 1)), ex: [_lift('Bench', 100)]);
      final first = _w('first', _wed.subtract(const Duration(days: 1)), ex: [_lift('Bench', 50)]);
      final w = _w('a', _wed, ex: [_lift('Bench', 70)]);
      expect(_keys(_finish(w, [later, first])).keys.where((k) => k.startsWith('pr:')), hasLength(2)); // top weight + best set
    });

    test('weekly goal: +15 only for the workout that reaches it, key per ISO week', () {
      final mon = _w('m', DateTime(2026, 10, 26, 18));
      final tue = _w('t', DateTime(2026, 10, 27, 18));
      final lastWeek = _w('l', DateTime(2026, 10, 25, 18)); // Sunday of the week before
      final w = _w('a', _wed);
      expect(_keys(_finish(w, [mon, lastWeek]))['week:2026-10-26'], isNull); // 2 of 3
      expect(_keys(_finish(w, [mon, tue, lastWeek]))['week:2026-10-26'], 15); // 3 of 3
      // A week already complete (e.g. before gems existed) is not back-paid later.
      final thu = _w('th', DateTime(2026, 10, 29, 18));
      expect(_keys(_finish(thu, [mon, tue, w]))['week:2026-10-26'], isNull);
      // Short / deleted sessions do not count towards the goal.
      final short = _w('s', DateTime(2026, 10, 27, 7), min: 3);
      expect(_keys(_finish(w, [mon, short]))['week:2026-10-26'], isNull);
      expect(_keys(_finish(w, [mon], 2))['week:2026-10-26'], 15);
    });

    test('photo award: only with a check-in photo on a counted workout', () {
      final w = _w('a', _wed);
      expect(photoAward(w), isNull);
      w.checkin = Checkin(note: 'ok');
      expect(photoAward(w), isNull);
      w.checkin = Checkin(photos: [MediaRef(kind: kindPhoto, bytes: 9)]);
      expect(photoAward(w), const GemAward('photo:a', 5, gemReasonPhoto, workoutId: 'a'));
      expect(photoAward(_w('b', _wed, min: 2, checkin: Checkin(photos: [MediaRef(kind: kindPhoto, bytes: 9)]))), isNull);
    });

    test('deterministic: the same input gives the same awards', () {
      final h = [_w('x', DateTime(2026, 10, 26, 18), ex: [_lift('Bench', 50)])];
      final w = _w('a', _wed, ex: [_lift('Bench', 60)]);
      expect(_finish(w, h), _finish(w, h));
    });
  });

  group('ledger', () {
    test('newEntries pays each key once (also inside one batch); zero deltas skipped', () {
      var n = 0;
      String id() => 'e${++n}';
      final now = DateTime.utc(2026, 10, 28, 12);
      const a = GemAward('workout:a', 10, gemReasonWorkout, workoutId: 'a');
      final first = newEntries(existingKeys: {}, awards: [a, a, const GemAward('x', 0, 'x')], now: now, newId: id);
      expect(first.map((e) => e.key), ['workout:a']);
      expect(first.single.at, now);
      final again = newEntries(existingKeys: {'workout:a'}, awards: [a], now: now, newId: id);
      expect(again, isEmpty);
    });

    test('balance = sum of signed deltas (spending later can subtract)', () {
      GemEntry e(int d) => GemEntry(id: '$d', key: 'k$d', at: DateTime.utc(2026), delta: d, reason: 'r');
      expect(gemBalance([e(10), e(5), e(-4)]), 11);
      expect(gemBalance(const []), 0);
      expect(gemBreakdown([e(10), e(5)]).map((r) => r.delta), [15]);
    });

    test('row round trip', () {
      final e = GemEntry(id: 'i', key: 'pr:a:1', at: DateTime.utc(2026, 10, 28, 12), delta: 3, reason: gemReasonPr, workoutId: 'a');
      final back = GemEntry.tryRow({...e.toRow(), 'user_id': 'u'})!;
      expect((back.id, back.key, back.at, back.delta, back.reason, back.workoutId), (e.id, e.key, e.at, e.delta, e.reason, e.workoutId));
      expect(e.toRow()['updated_at'], e.toRow()['at']);
      expect(GemEntry.tryRow({'id': 'x'}), isNull);
    });

    test('isoMonday', () {
      expect(isoMonday('2026-10-28'), '2026-10-26');
      expect(isoMonday('2026-10-26'), '2026-10-26');
      expect(isoMonday('2026-11-01'), '2026-10-26'); // Sunday
      expect(isoMonday('junk'), isNull);
    });
  });

  group('database', () {
    late Directory dir;
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      dir = Directory.systemTemp.createTempSync('gb_gems_');
    });
    tearDownAll(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    String file(String n) => '${dir.path}${Platform.pathSeparator}$n.db';

    test('v16: fresh database has gem_ledger; a v14 database gets it, keeping its rows', () async {
      expect(dbVersion, 17);
      expect(localTables, contains('gem_ledger'));
      expect(syncedTables, isNot(contains('gem_ledger')));
      final fresh = await openGymDb(file('fresh'));
      expect(await fresh.getVersion(), 17);
      expect(await fresh.query('gem_ledger'), isEmpty);
      await fresh.close();

      final path = file('v14');
      var db = await openGymDb(path);
      await db.insert('notes', Note(id: 'n1', title: 'kept', updatedAt: nowUtc()).toRow()..['user_id'] = 'u');
      await db.execute('DROP TABLE gem_ledger');
      await db.execute('PRAGMA user_version = 14');
      await db.close();
      db = await openGymDb(path);
      expect(await db.getVersion(), 17);
      expect((await db.query('notes')).single['title'], 'kept');
      final cols = {for (final r in await db.rawQuery('PRAGMA table_info(gem_ledger)')) r['name']};
      expect(cols, containsAll(['user_id', 'id', 'key', 'at', 'delta', 'reason', 'workout_id', 'updated_at', 'deleted']));
      await db.close();
    });

    test('DbGemStore: unseen keys only, per user, newest first', () async {
      final db = await openGymDb(file('store'));
      final store = DbGemStore(db: () async => db);
      final old = Scope.uid;
      addTearDown(() => Scope.uid = old);
      Scope.uid = 'u1';
      final t1 = DateTime.utc(2026, 10, 28, 10), t2 = DateTime.utc(2026, 10, 28, 11);
      const w = GemAward('workout:a', 10, gemReasonWorkout, workoutId: 'a');
      const s = GemAward('streak:2026-10-28', 2, gemReasonStreak, workoutId: 'a');
      expect((await store.add([w, s], t1)).map((e) => e.key), ['workout:a', 'streak:2026-10-28']);
      expect(await store.add([w, s], t2), isEmpty); // re-finish / reopen: nothing
      expect((await store.add([const GemAward('photo:a', 5, gemReasonPhoto)], t2)).single.delta, 5);
      final l = await store.entries();
      expect(l.first.key, 'photo:a');
      expect(gemBalance(l), 17);
      Scope.uid = 'u2'; // another account on the phone starts at 0 and may earn the same key
      expect(await store.entries(), isEmpty);
      expect(await store.add([w], t2), hasLength(1));
      await db.close();
    });
  });

  group('Gems service', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    Gems make(List<Workout> history, {GemStore? store}) => Gems(
      store: store ?? MemoryGemStore(),
      clock: () => DateTime.utc(2026, 10, 28, 19),
      context: () async => (history: history, weeklyGoal: 3, rules: _rules),
    );

    test('finish pays once; photo pays +5 once; balance notifier follows', () async {
      final w = _w('a', _wed);
      final g = make([w]);
      final r = await g.finish(w);
      expect(r.total, 12);
      expect(r.balance, 12);
      expect(g.balance.value, 12);
      expect((await g.finish(w)).earned, isFalse); // re-finishing never pays twice
      expect((await g.photo(w)).earned, isFalse); // no photo yet
      w.checkin = Checkin(photos: [MediaRef(kind: kindPhoto, bytes: 9)]);
      final p = await g.photo(w);
      expect((p.total, p.balance), (5, 17));
      expect((await g.photo(w)).earned, isFalse);
      expect(g.balance.value, 17);
    });

    test('never throws: a broken store or context just pays nothing', () async {
      final g = Gems(store: _Broken(), context: () async => throw StateError('no db'));
      expect((await g.finish(_w('a', _wed))).earned, isFalse);
      final g2 = Gems(store: _Broken(), context: () async => (history: <Workout>[], weeklyGoal: 3, rules: _rules));
      expect((await g2.finish(_w('a', _wed))).earned, isFalse);
      expect(await g2.refresh(), isNull);
    });

    test('the intro note shows on the first open only (per user)', () async {
      final g = make(const []);
      expect(await g.takeIntro(), isTrue);
      expect(await g.takeIntro(), isFalse);
    });

    test('resetForTests gives a fresh wallet', () {
      final before = Gems.instance;
      Gems.resetForTests();
      expect(identical(before, Gems.instance), isFalse);
      expect(Gems.instance.store, isA<DbGemStore>());
    });
  });
}

class _Broken implements GemStore {
  @override
  Future<List<GemEntry>> entries() async => throw StateError('broken');
  @override
  Future<List<GemEntry>> add(Iterable<GemAward> awards, DateTime now) async => throw StateError('broken');
}
