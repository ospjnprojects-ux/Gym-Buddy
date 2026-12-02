// 0.11.0 (ADDENDUM V) logic: GymTimeModel, TargetTimes, deviation + score,
// presence, the v12 tables. No clocks, no sleeps.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/db.dart';
import 'package:gymbuddy/reminders/gym_score.dart';
import 'package:gymbuddy/reminders/gym_time_model.dart';
import 'package:gymbuddy/reminders/presence.dart';
import 'package:gymbuddy/reminders/reminder_models.dart';
import 'package:gymbuddy/reminders/target_times.dart';
import 'package:gymbuddy/reminders/time_math.dart';
import 'package:gymbuddy/workout_model.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'reminder_fakes.dart';

void main() {
  final now = thursdayNoon;
  DateTime at(DateTime d, int h, [int m = 0]) => DateTime(d.year, d.month, d.day, h, m);

  group('time math', () {
    test('circular median wraps around midnight', () {
      expect(circularMedian([23 * 60 + 50, 10, 23 * 60 + 55, 5]), 0);
      expect(circularMedian([23 * 60 + 50, 0, 10]), 0);
      expect(circularMedian([60, 70, 80]), 70);
      expect(circularMedian([18 * 60]), 18 * 60);
    });
    test('circular diff is signed and short', () {
      expect(circularDiff(10, 23 * 60 + 50), 20);
      expect(circularDiff(23 * 60 + 50, 10), -20);
      expect(circularDiff(600, 600), 0);
    });
    test('antipodal values fall back to a plain median', () {
      expect(circularMedian([0, 720]), anyOf(0, 360, 720, 1080));
    });
  });

  group('GymTimeModel', () {
    test('a weekday with >= 4 samples uses its own median', () {
      final ws = weekly(now, DateTime.monday, 18, 0, minuteJitter: [0, 10, 20, 30]);
      final m = GymTimeModel.fromWorkouts(ws, now: now);
      final mon = m.weekdayTable[DateTime.monday]!;
      expect(mon.minutes, 18 * 60 + 15);
      expect(mon.samples, 4);
      expect(mon.perWeekday, isTrue);
      expect(m.learnedFor(DateTime(2026, 10, 12))!.minutes, 18 * 60 + 15); // a Monday
    });

    test('fewer than 4 samples fall back to the overall median', () {
      final ws = [
        ...weekly(now, DateTime.monday, 18, 0, weeks: 4, minuteJitter: [0, 10, 20, 30]),
        ...weekly(now, DateTime.tuesday, 7, 0, weeks: 2),
      ];
      final m = GymTimeModel.fromWorkouts(ws, now: now);
      expect(m.weekdayTable[DateTime.tuesday], isNull);
      final tue = m.learnedFor(DateTime(2026, 10, 13))!; // a Tuesday
      expect(tue.perWeekday, isFalse);
      expect(tue.samples, 6);
      // 6 samples: 07:00 x2, 18:00, 18:10, 18:20, 18:30; median = (18:00+18:10)/2.
      expect(tue.minutes, 18 * 60 + 5);
    });

    test('only the last 8 weeks count', () {
      final old = doneAt(at(now.subtract(const Duration(days: 57)), 6));
      final recent = doneAt(at(now.subtract(const Duration(days: 3)), 19));
      final m = GymTimeModel.fromWorkouts([old, recent], now: now);
      expect(m.overall!.samples, 1);
      expect(m.overall!.minutes, 19 * 60);
    });

    test('manual entries are ignored unless asked for', () {
      final ws = [
        doneAt(at(now.subtract(const Duration(days: 2)), 18)),
        doneAt(at(now.subtract(const Duration(days: 3)), 5), manual: true),
      ];
      expect(GymTimeModel.fromWorkouts(ws, now: now).overall!.samples, 1);
      expect(GymTimeModel.fromWorkouts(ws, now: now, includeManual: true).overall!.samples, 2);
    });

    test('planned, running and deleted workouts never count', () {
      final t = at(now.subtract(const Duration(days: 1)), 18);
      final ws = [
        doneAt(t, status: statusRunning),
        doneAt(t, status: statusPlanned),
        doneAt(t, deleted: true),
      ];
      expect(GymTimeModel.fromWorkouts(ws, now: now).isEmpty, isTrue);
      expect(GymTimeModel.fromWorkouts(const [], now: now).learnedFor(now), isNull);
    });

    test('near midnight the median does not jump to noon', () {
      final ws = [
        doneAt(DateTime(2026, 10, 1, 23, 50)),
        doneAt(DateTime(2026, 10, 2, 0, 10)),
        doneAt(DateTime(2026, 10, 3, 23, 55)),
        doneAt(DateTime(2026, 10, 5, 0, 5)),
      ];
      final m = GymTimeModel.fromWorkouts(ws, now: now);
      expect(m.overall!.minutes, 0);
    });

    test('confidence grows with samples and falls with spread', () {
      final tight = GymTimeModel.fromWorkouts(
        weekly(now, DateTime.monday, 18, 0, weeks: 8),
        now: now,
      ).weekdayTable[DateTime.monday]!;
      final loose = GymTimeModel.fromWorkouts(
        weekly(now, DateTime.monday, 18, 0, weeks: 8, minuteJitter: [0, 90, -90, 60, -60, 120, -120, 30]),
        now: now,
      ).weekdayTable[DateTime.monday]!;
      final few = GymTimeModel.fromWorkouts([doneAt(DateTime(2026, 10, 5, 18))], now: now).overall!;
      expect(tight.confidence, 1.0);
      expect(loose.confidence, lessThan(tight.confidence));
      expect(few.confidence, lessThan(0.2));
      expect(few.samples, 1);
    });

    test('the start time is read in local time', () {
      final w = doneAt(DateTime(2026, 10, 6, 18, 30));
      final m = GymTimeModel.fromWorkouts([w], now: now);
      expect(m.overall!.text, '18:30');
    });
  });

  group('TargetTimes', () {
    test('weekday target wins over global; none -> null', () {
      var t = TargetTimes.none;
      expect(t.forWeekday(1), isNull);
      t = t.withGlobal(18 * 60);
      expect(t.forWeekday(3), 18 * 60);
      t = t.withWeekday(3, 7 * 60);
      expect(t.forWeekday(3), 7 * 60);
      expect(t.forWeekday(4), 18 * 60);
      expect(t.hasOwn(3), isTrue);
      expect(t.hasOwn(4), isFalse);
      t = t.withWeekday(3, null).withGlobal(null);
      expect(t.isEmpty, isTrue);
    });
    test('invalid minutes and weekdays are rejected', () {
      expect(() => TargetTimes.none.withGlobal(1440), throwsArgumentError);
      expect(() => TargetTimes.none.withGlobal(-1), throwsArgumentError);
      expect(() => TargetTimes.none.withWeekday(0, 10), throwsArgumentError);
      expect(() => TargetTimes.none.withWeekday(8, 10), throwsArgumentError);
    });
    test('JSON round trip; junk is dropped', () {
      final t = TargetTimes.none.withGlobal(1080).withWeekday(2, 420);
      expect(TargetTimes.fromJson(t.toJson()), t);
      final junk = TargetTimes.fromJson({
        'global': 99999,
        'per_weekday': {'1': 60, 'x': 5, '9': 5, '2': 'no'},
      });
      expect(junk.global, isNull);
      expect(junk.perWeekday, {1: 60});
      expect(TargetTimes.fromJson('nope').isEmpty, isTrue);
    });
    test('the in-memory store is per user', () async {
      final s = MemoryTargetTimesStore();
      await s.save('a', TargetTimes.none.withGlobal(600));
      expect((await s.load('a')).global, 600);
      expect((await s.load('b')).isEmpty, isTrue);
    });
  });

  group('deviation and score', () {
    // Workouts on consecutive past days (Mon..Wed) with a global 18:00 target.
    GymTimeReport report(List<int> startMinutes, {TargetTimes? targets, Map<String, DateTime> arrivals = const {}}) {
      final ws = <Workout>[];
      for (var i = 0; i < startMinutes.length; i++) {
        final day = DateTime(2026, 9, 28 + i); // Mon 28 Sep ..
        ws.add(doneAt(DateTime(day.year, day.month, day.day, 0, startMinutes[i])));
      }
      return buildGymReport(
        workouts: ws,
        targets: targets ?? TargetTimes.none.withGlobal(18 * 60),
        now: now,
        arrivals: arrivals,
      );
    }

    test('the formula: D = max(60, worst) clamped to 240', () {
      final r = report([18 * 60, 18 * 60 + 30, 17 * 60, 20 * 60]);
      expect(r.scale, 120);
      expect(r.entries.map((e) => e.deviationMin), [0, 30, -60, 120]);
      expect(r.entries.map((e) => e.score), [100, 75, 50, 0]);
      expect(r.worstDeviation, 120);
    });

    test('D is at least 60 and at most 240', () {
      final small = report([18 * 60 + 30]);
      expect(small.scale, 60);
      expect(small.entries.single.score, 50);
      final huge = report([18 * 60, 18 * 60 + 300]);
      expect(huge.scale, 240);
      expect(huge.entries.last.score, 0); // capped at 0
      expect(huge.entries.first.score, 100);
    });

    test('bands: on time <= 10, close <= 30, else early / late', () {
      const t = GymTolerances();
      expect(t.bandOf(10), ScoreBand.onTime);
      expect(t.bandOf(-10), ScoreBand.onTime);
      expect(t.bandOf(11), ScoreBand.close);
      expect(t.bandOf(-30), ScoreBand.close);
      expect(t.bandOf(31), ScoreBand.late);
      expect(t.bandOf(-31), ScoreBand.early);
      expect(const GymTolerances(onTimeMin: 5, closeMin: 15).bandOf(12), ScoreBand.close);
      expect(ScoreBand.onTime.label, 'on time');
    });

    test('weekly and all-time averages', () {
      // 28 Sep..30 Sep are last week; 5 Oct (Mon) and 6 Oct are this week.
      final ws = [
        doneAt(DateTime(2026, 9, 28, 18)),
        doneAt(DateTime(2026, 9, 29, 19)),
        doneAt(DateTime(2026, 10, 5, 18)),
        doneAt(DateTime(2026, 10, 6, 18, 30)),
      ];
      final r = buildGymReport(workouts: ws, targets: TargetTimes.none.withGlobal(1080), now: now);
      expect(r.scale, 60);
      expect(r.entries.map((e) => e.score), [100, 0, 100, 50]);
      expect(r.allTimeAverage, 62.5);
      expect(r.weeklyAverage, 75.0);
      expect(r.weeklyCount, 2);
    });

    test('no target for the weekday -> not scored', () {
      final r = report([18 * 60], targets: TargetTimes.none.withWeekday(DateTime.tuesday, 18 * 60));
      expect(r.isEmpty, isTrue); // 28 Sep 2026 is a Monday
      expect(r.allTimeAverage, isNull);
      expect(r.weeklyAverage, isNull);
    });

    test('per-weekday targets are used per weekday', () {
      final t = TargetTimes.none.withWeekday(DateTime.monday, 18 * 60).withWeekday(DateTime.tuesday, 7 * 60);
      final r = report([18 * 60 + 5, 7 * 60 + 20], targets: t);
      expect(r.entries.map((e) => e.deviationMin), [5, 20]);
    });

    test('a presence arrival replaces the workout start when known', () {
      final start = DateTime(2026, 10, 6, 19, 10);
      final w = doneAt(start);
      final arrival = DateTime(2026, 10, 6, 18, 52);
      final r = buildGymReport(
        workouts: [w],
        targets: TargetTimes.none.withGlobal(19 * 60),
        now: now,
        arrivals: {'2026-10-06': arrival.toUtc()},
      );
      expect(r.entries.single.deviationMin, -8);
      expect(r.entries.single.source, ActualSource.arrival);
      expect(r.entries.single.band, ScoreBand.onTime);
      final without = buildGymReport(workouts: [w], targets: TargetTimes.none.withGlobal(19 * 60), now: now);
      expect(without.entries.single.deviationMin, 10);
      expect(without.entries.single.source, ActualSource.workoutStart);
    });

    test('an arrival from another outing the same day is not used', () {
      final w = doneAt(DateTime(2026, 10, 6, 19, 0));
      final r = buildGymReport(
        workouts: [w],
        targets: TargetTimes.none.withGlobal(19 * 60),
        now: now,
        arrivals: {'2026-10-06': DateTime(2026, 10, 6, 7, 0)},
      );
      expect(r.entries.single.source, ActualSource.workoutStart);
      expect(r.entries.single.deviationMin, 0);
    });

    test('the deviation wraps around midnight', () {
      final w = doneAt(DateTime(2026, 10, 7, 0, 10));
      final r = buildGymReport(workouts: [w], targets: TargetTimes.none.withGlobal(23 * 60 + 50), now: now);
      expect(r.entries.single.deviationMin, 20);
    });

    test('manual entries are not scored by default; one workout per day', () {
      final a = doneAt(DateTime(2026, 10, 6, 18, 0));
      final b = doneAt(DateTime(2026, 10, 6, 20, 0));
      final m = doneAt(DateTime(2026, 10, 5, 18, 0), manual: true);
      final t = TargetTimes.none.withGlobal(18 * 60);
      expect(buildGymReport(workouts: [b, a, m], targets: t, now: now).entries, hasLength(1));
      expect(buildGymReport(workouts: [b, a, m], targets: t, now: now, includeManual: true).entries, hasLength(2));
    });

    test('chip text and deviation text', () {
      expect(deviationText(12), '+12 min');
      expect(deviationText(-5), '-5 min');
      expect(deviationText(0), 'on target');
      final r = report([18 * 60 + 12]);
      expect(r.entries.single.chip, '+12 min, 80');
      expect(r.forWorkout(r.entries.single.workoutId), isNotNull);
    });
  });

  group('presence', () {
    test('enter + exit make a visit with arrival and dwell', () {
      final m = PresenceModel([
        exitAt(DateTime(2026, 10, 7, 20, 10)),
        enter(DateTime(2026, 10, 7, 18, 50)),
      ], now: now);
      expect(m.visits, hasLength(1));
      final v = m.visits.single;
      expect(v.isOpen, isFalse);
      expect(v.dwell(now), const Duration(minutes: 80));
      expect(m.arrivalOn('2026-10-07')!.toLocal(), DateTime(2026, 10, 7, 18, 50));
      expect(m.firstArrivalByDay.keys, ['2026-10-07']);
      expect(m.dwellOn('2026-10-07'), const Duration(minutes: 80));
      expect(m.atGymNow(), isFalse);
    });

    test('an open visit means at the gym now', () {
      final m = PresenceModel([enter(DateTime(2026, 10, 8, 11, 30))], now: now);
      expect(m.atGymNow(), isTrue);
      expect(m.atGymNow('g1'), isTrue);
      expect(m.atGymNow('other'), isFalse);
      expect(m.current()!.dwell(now), const Duration(minutes: 30));
    });

    test('a visit with no sign of life for 12 h is closed (missed exit)', () {
      final m = PresenceModel([enter(DateTime(2026, 10, 7, 20, 0))], now: now);
      expect(m.atGymNow(), isFalse);
      expect(m.visits.single.departure, isNotNull);
    });

    test('samples extend a visit and close it when outside', () {
      PresenceEvent s(int h, int min, PresenceKind k) =>
          PresenceEvent(gymId: 'g1', kind: k, at: DateTime(2026, 10, 8, h, min));
      final m = PresenceModel([
        s(9, 0, PresenceKind.sampleIn),
        s(9, 30, PresenceKind.sampleIn),
        s(10, 0, PresenceKind.sampleOut),
        s(11, 0, PresenceKind.sampleIn),
      ], now: now);
      expect(m.visits, hasLength(2));
      expect(m.visits.first.departure!.toLocal(), DateTime(2026, 10, 8, 10, 0));
      expect(m.visits.last.isOpen, isTrue);
    });

    test('duplicate enters do not create two visits; stray exits are ignored', () {
      final m = PresenceModel([
        exitAt(DateTime(2026, 10, 6, 8)),
        enter(DateTime(2026, 10, 6, 18, 0)),
        enter(DateTime(2026, 10, 6, 18, 5)),
        exitAt(DateTime(2026, 10, 6, 19, 0)),
      ], now: now);
      expect(m.visits, hasLength(1));
      expect(m.visits.single.arrival.toLocal(), DateTime(2026, 10, 6, 18, 0));
    });

    test('events in the future are ignored; gyms are separate', () {
      final m = PresenceModel([
        enter(DateTime(2026, 10, 8, 13)),
        enter(DateTime(2026, 10, 8, 11), gym: 'g2'),
      ], now: now);
      expect(m.atGymNow('g1'), isFalse);
      expect(m.atGymNow('g2'), isTrue);
    });

    test('the memory store keeps 90 days', () async {
      final s = MemoryPresenceStore();
      await s.add(enter(now.subtract(const Duration(days: 91))));
      await s.add(enter(now.subtract(const Duration(days: 89))));
      expect(await s.prune(now), 1);
      expect(await s.events(), hasLength(1));
      await s.clear();
      expect(await s.events(), isEmpty);
    });
  });

  group('database v12', () {
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });
    var n = 0;
    setUp(() => Scope.uid = 'v12-u${n++}');

    test('targets, log and presence round-trip through SQLite per user', () async {
      final tStore = DbTargetTimesStore();
      await tStore.save(Scope.uid, TargetTimes.none.withGlobal(1080).withWeekday(2, 420));
      final back = await tStore.load(Scope.uid);
      expect(back.global, 1080);
      expect(back.perWeekday, {2: 420});
      await tStore.save(Scope.uid, TargetTimes.none);
      expect((await tStore.load(Scope.uid)).isEmpty, isTrue);

      final log = DbReminderLogStore();
      await log.add(LogEntry(key: 'prepare:2026-10-08:1080', type: 'prepare', day: '2026-10-08', at: now, status: LogStatus.sent));
      await log.add(LogEntry(key: 'prepare:2026-10-08:1080', day: '2026-10-08', at: now.add(const Duration(minutes: 1)), status: LogStatus.snoozed, until: now.add(const Duration(minutes: 30))));
      final entries = await log.since('2026-10-08');
      expect(entries.map((e) => e.status), [LogStatus.sent, LogStatus.snoozed]);
      expect(entries.last.until!.toLocal(), now.add(const Duration(minutes: 30)));
      expect(await log.since('2026-10-09'), isEmpty);

      final pres = DbPresenceStore();
      await pres.add(enter(now));
      await pres.add(enter(now.subtract(const Duration(days: 100))));
      expect(await pres.events(), hasLength(2));
      expect(await pres.prune(now), 1);
      expect((await pres.events()).single.kind, PresenceKind.enter);
      Scope.uid = 'someone-else';
      expect(await pres.events(), isEmpty);
    });

    test('a database from v11 gains the three tables and keeps its data', () async {
      final dir = Directory.systemTemp.createTempSync('gb_v12_');
      final file = '${dir.path}${Platform.pathSeparator}v11.db';
      final db = await openGymDb(file);
      await db.insert('notes', Note(id: 'n1', title: 'kept', updatedAt: nowUtc()).toRow()..['user_id'] = 'u');
      for (final t in ['gym_targets', 'reminder_log', 'presence_events']) {
        await db.execute('DROP TABLE $t');
      }
      await db.execute('PRAGMA user_version = 11');
      await db.close();
      final up = await openGymDb(file);
      expect(await up.getVersion(), dbVersion);
      expect((await up.query('notes')).single['title'], 'kept');
      for (final t in ['gym_targets', 'reminder_log', 'presence_events']) {
        expect(await up.rawQuery('PRAGMA table_info($t)'), isNotEmpty, reason: t);
        expect(syncedTables, isNot(contains(t)));
      }
      await up.close();
      dir.deleteSync(recursive: true);
    });
  });
}
