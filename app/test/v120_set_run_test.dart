// 0.12.0 (ADDENDUM W) logic: set timestamps + manual flags, set follow, derived
// exercise done, step timing, session variants, DB v13, previous results.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/db.dart';
import 'package:gymbuddy/previous_data.dart';
import 'package:gymbuddy/set_follow.dart';
import 'package:gymbuddy/step_timing.dart';
import 'package:gymbuddy/timeline/timeline_repository.dart';
import 'package:gymbuddy/workout_db.dart';
import 'package:gymbuddy/workout_model.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

SetEntry _s(int reps, double? kg, {bool rm = false, bool wm = false, String? at}) =>
    SetEntry(reps: reps, weightKg: kg, repsManual: rm, weightManual: wm, doneAt: at);

List<int> _reps(List<SetEntry> l) => [for (final s in l) s.reps];
List<double?> _kgs(List<SetEntry> l) => [for (final s in l) s.weightKg];

Map<String, dynamic> _j(Object o) => jsonDecode(jsonEncode(o)) as Map<String, dynamic>;

Workout _done(
  String id,
  String date, {
  String? routineId = 'r1',
  String? variantId,
  String? variantName,
  List<Exercise>? exercises,
  String status = statusDone,
  String start = '10:00:00',
}) => Workout(
  id: id,
  date: date,
  day: 'Monday',
  status: status,
  routineId: routineId,
  variantId: variantId,
  variantName: variantName,
  startAt: '${date}T$start.000Z',
  endAt: status == statusDone ? '${date}T11:00:00.000Z' : null,
  exercises: exercises,
  updatedAt: '${date}T12:00:00.000Z',
);

void main() {
  group('SetEntry flags and JSON', () {
    test('done_at and manual flags round trip; flags only written when true', () {
      final s = _s(8, 40, rm: true, at: '2026-10-20T10:01:00.000Z');
      expect(s.toJson(), {
        'reps': 8,
        'weight_kg': 40.0,
        'done_at': '2026-10-20T10:01:00.000Z',
        'reps_manual': true,
      });
      expect(_s(8, 40).toJson(), {'reps': 8, 'weight_kg': 40.0});
      final back = SetEntry.tryJson(_j(s.toJson()))!;
      expect((back.reps, back.doneAt, back.repsManual, back.weightManual), (8, s.doneAt, true, false));
      final c = s.copy();
      expect((c.doneAt, c.repsManual, c.weightManual), (s.doneAt, true, false));
    });

    test('tryJson is tolerant of junk', () {
      expect(SetEntry.tryJson(null), isNull);
      expect(SetEntry.tryJson('x'), isNull);
      expect(SetEntry.tryJson({'weight_kg': 5}), isNull);
      final s = SetEntry.tryJson({
        'reps': 5,
        'done_at': 12,
        'reps_manual': 'yes',
        'weight_manual': 1,
        'weight_kg': -3,
      })!;
      expect((s.doneAt, s.repsManual, s.weightManual, s.weightKg), (null, false, false, null));
      expect(SetEntry.tryJson({'reps': 5, 'done_at': 'not a time'})!.doneAt, isNull);
      expect(SetEntry.tryJson({'reps': 5, 'done_at': '2026-10-20T10:00:00Z'})!.doneAt, isNotNull);
    });

    test('legacy sets without flags: manual = differs from the previous set, set 0 always manual', () {
      final l = SetEntry.listFrom([
        {'reps': 10, 'weight_kg': 40},
        {'reps': 10, 'weight_kg': 40},
        {'reps': 8, 'weight_kg': 40},
        {'reps': 8, 'weight_kg': 50},
        'junk',
        {'reps': 8, 'weight_kg': 50},
      ]);
      expect(l, hasLength(5));
      expect([for (final s in l) s.repsManual], [true, false, true, false, false]);
      expect([for (final s in l) s.weightManual], [true, false, false, true, false]);
    });

    test('a stored flag wins over inference; a missing one is inferred per field', () {
      final l = SetEntry.listFrom([
        {'reps': 10, 'weight_kg': 40},
        {'reps': 10, 'weight_kg': 40, 'reps_manual': true},
        {'reps': 12, 'weight_kg': 45, 'reps_manual': false},
      ]);
      expect([for (final s in l) s.repsManual], [true, true, false]);
      expect([for (final s in l) s.weightManual], [true, false, true]);
    });

    test('Exercise JSON keeps done_at and flags; unknown keys survive', () {
      final e = Exercise(
        name: 'Bench',
        setList: [_s(10, 40, rm: true, wm: true, at: '2026-10-20T10:01:00.000Z'), _s(10, 40), _s(8, 50, rm: true, wm: true)],
      );
      final j = _j(e.toJson());
      final back = Exercise.fromJson(j);
      expect([for (final s in back.setList) s.doneAt != null], [true, false, false]);
      expect([for (final s in back.setList) s.repsManual], [true, false, true]);
      expect([for (final s in back.setList) s.weightManual], [true, false, true]);
      final c = e.copy();
      expect(c.setList.first.doneAt, '2026-10-20T10:01:00.000Z');
      expect(Exercise.fromJson({...j, 'zzz': 7}).toJson()['zzz'], 7);
    });
  });

  group('applyFollow', () {
    List<SetEntry> five() => [
      _s(10, 40, rm: true, wm: true),
      _s(10, 40),
      _s(10, 40),
      _s(10, 40),
      _s(10, 40),
    ];

    test('first set: all later non-manual sets follow', () {
      final l = five();
      l[0].reps = 12;
      applyFollow(l, 0, SetField.reps);
      expect(_reps(l), [12, 12, 12, 12, 12]);
      expect(_kgs(l), [40, 40, 40, 40, 40]);
      expect([for (final s in l) s.repsManual], [true, false, false, false, false]);
    });

    test('middle set: earlier sets never move, the changed set becomes manual', () {
      final l = five();
      l[2].weightKg = 50;
      applyFollow(l, 2, SetField.weight);
      expect(_kgs(l), [40, 40, 50, 50, 50]);
      expect([for (final s in l) s.weightManual], [true, false, true, false, false]);
      expect(_reps(l), [10, 10, 10, 10, 10]);
    });

    test('a manual set in the middle stops the chain', () {
      final l = five();
      l[3]
        ..weightKg = 60
        ..weightManual = true;
      l[0].weightKg = 45;
      applyFollow(l, 0, SetField.weight);
      expect(_kgs(l), [45, 45, 45, 60, 40]);
      expect(l[3].weightManual, isTrue);
      // the set after the manual one is untouched until the manual one changes
      l[3].weightKg = 70;
      applyFollow(l, 3, SetField.weight);
      expect(_kgs(l), [45, 45, 45, 70, 70]);
    });

    test('reps and weight are independent', () {
      final l = five();
      l[1]
        ..repsManual = true
        ..reps = 8;
      applyFollow(l, 1, SetField.reps);
      l[0].weightKg = 30;
      applyFollow(l, 0, SetField.weight);
      expect(_reps(l), [10, 8, 8, 8, 8]);
      expect(_kgs(l), [30, 30, 30, 30, 30]);
      // a manual reps value does not block a weight change
      expect(l[1].weightManual, isFalse);
    });

    test('last set and out-of-range indexes are safe', () {
      final l = five();
      l.last.reps = 3;
      applyFollow(l, 4, SetField.reps);
      expect(_reps(l), [10, 10, 10, 10, 3]);
      applyFollow(l, 9, SetField.reps);
      applyFollow(l, -1, SetField.reps);
      applyFollow(<SetEntry>[], 0, SetField.reps);
      expect(_reps(l), [10, 10, 10, 10, 3]);
    });

    test('adding a set copies the last value, non-manual, not done', () {
      final l = [_s(10, 40, rm: true, wm: true, at: '2026-10-20T10:00:00.000Z'), _s(8, 50, rm: true, wm: true)];
      resizeSets(l, 3);
      expect((l[2].reps, l[2].weightKg, l[2].repsManual, l[2].weightManual, l[2].doneAt), (8, 50, false, false, null));
      // and it follows when the last manual set changes
      l[1].reps = 6;
      applyFollow(l, 1, SetField.reps);
      expect(_reps(l), [10, 6, 6]);
    });

    test('ramp and drop mark the affected sets manual', () {
      final l = five();
      rampSets(l, 5);
      expect(_kgs(l), [40, 45, 50, 55, 60]);
      expect([for (final s in l) s.weightManual], [true, true, true, true, true]);
      expect([for (final s in l) s.repsManual], [true, false, false, false, false]);
      rampSets(l, -10);
      expect(_kgs(l), [40, 30, 20, 10, null]);
    });

    test('removing a set keeps the flags of the others; undo puts it back', () {
      final l = five();
      l[2]
        ..weightKg = 50
        ..weightManual = true;
      final removed = l.removeAt(1);
      expect([for (final s in l) s.weightManual], [true, true, false, false]);
      expect(restoreSet(l, removed, 1), isTrue);
      expect([for (final s in l) s.weightManual], [true, false, true, false, false]);
      expect(_kgs(l), [40, 40, 50, 40, 40]);
    });

    test('legacy sets (no flags in storage) follow like manual ones', () {
      final l = SetEntry.listFrom([
        {'reps': 10, 'weight_kg': 40},
        {'reps': 10, 'weight_kg': 40},
        {'reps': 10, 'weight_kg': 50},
        {'reps': 10, 'weight_kg': 50},
      ]);
      l[0].weightKg = 35;
      applyFollow(l, 0, SetField.weight);
      expect(_kgs(l), [35, 35, 50, 50]); // the 50 set was set by hand
    });
  });

  group('derived exercise done, markSet, nextSetIndex', () {
    final t0 = DateTime.utc(2026, 10, 20, 10, 0);

    test('done needs >= 1 set and every set with done_at', () {
      final w = Workout.start(t0);
      final e = Exercise(name: 'Bench', sets: 3);
      w.exercises.add(e);
      expect(e.done, isFalse);
      expect(w.nextSetIndex(e), 0);
      w.markSet(e, 0, now: t0.add(const Duration(minutes: 1)));
      expect(e.setList[0].doneAt, '2026-10-20T10:01:00.000Z');
      expect((e.done, w.nextSetIndex(e)), (false, 1));
      w.markSet(e, 1, now: t0.add(const Duration(minutes: 2)));
      w.markSet(e, 2, now: t0.add(const Duration(minutes: 3)));
      expect((e.done, w.nextSetIndex(e)), (true, null));
      expect(doneCount(w.exercises), (done: 1, total: 1));
      // tapping a done set again clears it
      w.markSet(e, 1);
      expect((e.setList[1].doneAt, e.done, w.nextSetIndex(e)), (null, false, 1));
      w.markSet(e, 7); // out of range: nothing
      w.markSet(e, -1);
    });

    test('finishing does not need all sets done', () {
      final w = Workout.start(t0);
      final e = Exercise(sets: 3);
      w.exercises.add(e);
      w.markSet(e, 0, now: t0);
      w.finish(t0.add(const Duration(minutes: 30)));
      expect((w.isDone, e.done), (true, false));
    });

    test('an old row with only the stored tick still reads as done', () {
      final e = Exercise.fromJson({'name': 'Row', 'done': true, 'reps': 10, 'sets': 3, 'weight_kg': 40});
      expect(e.done, isTrue);
      expect(e.toJson()['done'], true);
      final w = Workout.start(t0)..exercises.add(e);
      w.markSet(e, 0, now: t0);
      expect(e.done, isFalse); // now it follows the sets
      w.markSet(e, 0);
      expect(e.done, isFalse); // the old tick is gone
    });

    test('the done setter: strength fills / clears the sets, others keep a flag', () {
      final e = Exercise(sets: 2);
      e.done = true;
      expect(e.setList.every((s) => s.doneAt != null), isTrue);
      expect(e.done, isTrue);
      e.done = false;
      expect(e.setList.any((s) => s.doneAt != null), isFalse);
      expect(e.done, isFalse);
      final c = Exercise(name: 'Run', type: typeCardio)..done = true;
      expect(c.done, isTrue);
      expect(Exercise.fromJson(_j(c.toJson())).done, isTrue);
      expect(markSetOnCardio(), isFalse);
    });

    test('fresh() clears done_at but keeps the manual flags', () {
      final e = Exercise(setList: [_s(10, 40, rm: true, wm: true, at: '2026-10-20T10:00:00.000Z'), _s(8, 50, rm: true, wm: true, at: '2026-10-20T10:02:00.000Z')]);
      final f = e.fresh();
      expect(f.setList.any((s) => s.doneAt != null), isFalse);
      expect([for (final s in f.setList) s.repsManual], [true, true]);
      expect(f.done, isFalse);
      expect(e.done, isTrue); // the original is untouched
    });
  });

  group('step timing', () {
    DateTime at(int m, [int s = 0]) => DateTime.utc(2026, 10, 20, 10, m, s);
    String iso(int m, [int s = 0]) => at(m, s).toIso8601String();

    test('first step from the start, later exercises from the previous exercise', () {
      final a = Exercise(id: 'a', sets: 2)
        ..setList[0].doneAt = iso(1)
        ..setList[1].doneAt = iso(3);
      final b = Exercise(id: 'b', sets: 3)
        ..setList[0].doneAt = iso(6)
        ..setList[2].doneAt = iso(7, 30);
      final w = Workout.start(at(0))..exercises.addAll([a, b]);
      final steps = stepDurations(w);
      expect([for (final s in steps) '${s.exerciseId}${s.setIndex}'], ['a0', 'a1', 'b0', 'b2']);
      expect([for (final s in steps) s.duration.inSeconds], [60, 120, 180, 90]);
      expect(totalActive(steps), const Duration(minutes: 7, seconds: 30));
      expect(longestStep(steps)!.exerciseId, 'b');
      expect(longestStep(steps)!.setIndex, 0);
    });

    test('no steps, no start, negative gaps and junk times', () {
      expect(stepDurations(Workout.start(at(0))), isEmpty);
      expect(longestStep(const []), isNull);
      expect(totalActive(const []), Duration.zero);
      final e = Exercise(id: 'a', sets: 3)
        ..setList[0].doneAt = iso(5)
        ..setList[1].doneAt = iso(2) // before the previous step
        ..setList[2].doneAt = iso(4);
      final w = Workout.plan()..exercises.add(e); // planned: no start
      final steps = stepDurations(w);
      expect([for (final s in steps) s.duration.inSeconds], [0, 0, 120]);
      final started = Workout.start(at(10))..exercises.add(e); // start after all steps
      expect(stepDurations(started).first.duration, Duration.zero);
      expect(stepDurations(started).every((s) => !s.duration.isNegative), isTrue);
    });

    test('cardio and yoga items are skipped', () {
      final run = Exercise(id: 'r', name: 'Run', type: typeCardio);
      final w = Workout.start(at(0))..exercises.add(run);
      expect(stepDurations(w), isEmpty);
    });

    test('elapsedSince is clock-injected and never negative', () {
      expect(elapsedSince(iso(0), at(1, 5)), const Duration(minutes: 1, seconds: 5));
      expect(elapsedSince(iso(5), at(1)), Duration.zero);
      expect(elapsedSince(null, at(1)), Duration.zero);
      expect(elapsedSince('junk', at(1)), Duration.zero);
    });
  });

  group('session variants', () {
    Routine routine() => Routine(
      name: 'Push',
      exercises: [
        Exercise(id: 'bench', name: 'Bench', setList: [_s(10, 40, rm: true, wm: true), _s(10, 40), _s(10, 40)]),
        Exercise(id: 'fly', name: 'Fly', setList: [_s(12, 10, rm: true, wm: true), _s(12, 10)]),
        Exercise(id: 'run', name: 'Run', type: typeCardio),
      ],
    );

    test('addVariant copies main; exercisesFor applies overrides and keeps ids', () {
      final r = routine();
      final heavy = r.addVariant('Heavy')!;
      expect(r.variants, [heavy]);
      expect(r.setVariantSets(heavy.id, 'bench', [_s(5, 80, rm: true, wm: true), _s(5, 80)]), isTrue);
      final ex = r.exercisesFor(heavy.id);
      expect([for (final e in ex) e.id], ['bench', 'fly', 'run']);
      expect(_reps(ex[0].setList), [5, 5]);
      expect(_kgs(ex[0].setList), [80, 80]);
      expect(_kgs(ex[1].setList), [10, 10]); // no override: main sets
      // the main version is untouched, null and unknown ids mean main
      expect(_reps(r.exercises[0].setList), [10, 10, 10]);
      expect(_reps(r.exercisesFor(null)[0].setList), [10, 10, 10]);
      expect(_reps(r.exercisesFor('nope')[0].setList), [10, 10, 10]);
      // copies, not shared
      ex[1].setList[0].reps = 99;
      expect(r.exercises[1].setList[0].reps, 12);
      expect(r.variants.first.sets['fly']!.first.reps, 12);
    });

    test('addVariant from another variant copies its sets', () {
      final r = routine();
      final a = r.addVariant('Heavy')!;
      r.setVariantSets(a.id, 'bench', [_s(5, 80, rm: true, wm: true)]);
      final b = r.addVariant('Heavy 2', a.id)!;
      expect(_kgs(r.exercisesFor(b.id)[0].setList), [80]);
      expect(_kgs(r.exercisesFor(b.id)[1].setList), [10, 10]);
      r.setVariantSets(a.id, 'bench', [_s(3, 90, rm: true, wm: true)]);
      expect(_kgs(r.exercisesFor(b.id)[0].setList), [80]); // independent copy
    });

    test('names are unique (case-insensitive) and non-empty; max 8', () {
      final r = routine();
      expect(r.addVariant('Heavy'), isNotNull);
      expect(r.addVariant('  heavy '), isNull);
      expect(r.addVariant('   '), isNull);
      for (var i = 1; i < maxVariants; i++) {
        expect(r.addVariant('V$i'), isNotNull);
      }
      expect(r.variants, hasLength(8));
      expect(r.addVariant('One too many'), isNull);
      expect(r.renameVariant(r.variants[1].id, 'HEAVY'), isFalse);
      expect(r.renameVariant(r.variants[1].id, 'Light'), isTrue);
      expect(r.renameVariant(r.variants[1].id, 'light'), isTrue); // itself
      expect(r.variants[1].name, 'light');
      expect(r.renameVariant('nope', 'X'), isFalse);
    });

    test('delete; setVariantSets rejects unknown ids and empty lists', () {
      final r = routine();
      final v = r.addVariant('Heavy')!;
      expect(r.setVariantSets(v.id, 'ghost', [_s(1, 1)]), isFalse);
      expect(r.setVariantSets('nope', 'bench', [_s(1, 1)]), isFalse);
      expect(r.setVariantSets(v.id, 'bench', []), isFalse);
      expect(r.deleteVariant(v.id), isTrue);
      expect(r.deleteVariant(v.id), isFalse);
      expect(r.variants, isEmpty);
    });

    test('removing an exercise drops its overrides; a new exercise uses main sets', () {
      final r = routine();
      final v = r.addVariant('Heavy')!;
      r.removeExercise('bench');
      expect(v.sets.containsKey('bench'), isFalse);
      expect(r.exercises.map((e) => e.id), ['fly', 'run']);
      // removed straight from the list: nothing stale is stored
      r.exercises.removeWhere((e) => e.id == 'fly');
      expect(_j(r.toJson())['variants'][0]['sets'], isEmpty);
      final added = Exercise(id: 'dips', setList: [_s(8, 0 + 20, rm: true, wm: true)]);
      r.exercises.add(added);
      expect(_kgs(r.exercisesFor(v.id).last.setList), [20]);
    });

    test('JSON: row and wire round trips, junk tolerated, key only when there are variants', () {
      final r = routine();
      expect(r.toJson().containsKey('variants'), isFalse);
      final v = r.addVariant('Heavy')!;
      r.setVariantSets(v.id, 'bench', [_s(5, 80, rm: true, wm: true), _s(5, 80)]);
      final wire = _j(r.toJson());
      final back = Routine.fromJson(wire);
      expect(back.variants.single.name, 'Heavy');
      expect(_kgs(back.exercisesFor(v.id)[0].setList), [80, 80]);
      final row = Routine.fromRow(_j(r.toRow()));
      expect(row.variants.single.id, v.id);
      expect(r.toRow()['variants'], isA<String>());
      expect(Routine(name: 'x').toRow()['variants'], '[]');

      final junk = Routine.fromJson({
        'id': 'r', 'updated_at': 'x',
        'variants': [
          'x', null, {'name': ''}, {'id': 'a', 'name': 'A', 'sets': 'bad'},
          {'id': 'b', 'name': 'a'}, // duplicate name
          {'id': 'c', 'name': 'C', 'sets': {'e1': [{'reps': 5}, 'x'], 'e2': 'bad', 'e3': []}},
          for (var i = 0; i < 12; i++) {'name': 'N$i'},
        ],
      });
      expect(junk.variants, hasLength(8));
      expect(junk.variants[0].name, 'A');
      expect(junk.variants[1].sets.keys, ['e1']);
      expect(Routine.fromJson({'id': 'r', 'updated_at': 'x', 'variants': 'not json'}).variants, isEmpty);
      expect(Routine.fromJson({'id': 'r', 'updated_at': 'x', 'variants': '{{'}).variants, isEmpty);
    });

    test('starting a variant copies its sets with done_at cleared and flags kept', () {
      final r = routine();
      final v = r.addVariant('Heavy')!;
      r.setVariantSets(v.id, 'bench', [_s(5, 80, rm: true, wm: true, at: '2026-01-01T00:00:00.000Z'), _s(5, 85, rm: true, wm: true)]);
      final w = Workout.start(DateTime(2026, 10, 20, 10), null, r, v.id);
      expect((w.variantId, w.variantName), (v.id, 'Heavy'));
      final bench = w.exercises[0];
      expect(_kgs(bench.setList), [80, 85]);
      expect(bench.setList.any((s) => s.doneAt != null), isFalse);
      expect([for (final s in bench.setList) s.weightManual], [true, true]);
      expect(w.exercises[0].id, isNot('bench')); // a workout item has its own id
      // main and unknown variants
      expect(Workout.plan(routine: r).variantId, isNull);
      final unknown = Workout.plan(routine: r, variantId: 'gone');
      expect((unknown.variantId, unknown.variantName), (null, null));
      expect(_kgs(unknown.exercises[0].setList), [40, 40, 40]);
      expect(Workout.plan().variantId, isNull);
    });

    test('Workout JSON: variant keys, unknown keys, row round trip', () {
      final w = Workout.fromJson({
        'id': 'w', 'updated_at': '2026-10-20T10:00:00Z', 'date': '2026-10-20', 'day': 'Tuesday',
        'variant_id': 'v1', 'variant_name': 'Heavy', 'future_key': {'a': 1},
      });
      expect((w.variantId, w.variantName), ('v1', 'Heavy'));
      final j = w.toJson();
      expect((j['variant_id'], j['variant_name']), ('v1', 'Heavy'));
      expect(j['future_key'], {'a': 1});
      final row = w.toRow();
      expect((row['variant_id'], row['variant_name']), ('v1', 'Heavy'));
      final back = Workout.fromRow(row);
      expect((back.variantId, back.variantName), ('v1', 'Heavy'));
      expect(back.extra['future_key'], {'a': 1});
      expect(back.extra.containsKey('variant_id'), isFalse);
      // an old workout has neither key
      final old = Workout.fromJson({'id': 'o', 'updated_at': 'x', 'date': 'd', 'day': 'd'});
      expect(old.toJson().containsKey('variant_id'), isFalse);
      expect(old.toRow()['variant_id'], isNull);
    });
  });

  group('previous results (temp database)', () {
    late Directory dir;
    setUpAll(() async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      dir = Directory.systemTemp.createTempSync('gb120_');
      await databaseFactory.setDatabasesPath(dir.path);
      Scope.uid = 'u120';
    });

    Exercise bench(List<SetEntry> sets, {String id = 'e'}) => Exercise(id: id, name: 'Bench', setList: sets);

    test('the latest DONE workout of that routine AND variant; never another variant', () async {
      final db = WorkoutDb.instance;
      await db.save(_done('old-main', '2026-10-01', exercises: [bench([_s(10, 30)])]));
      await db.save(_done('new-main', '2026-10-12', exercises: [bench([_s(10, 40), _s(10, 40), _s(10, 40)])]));
      await db.save(_done('heavy', '2026-10-15', variantId: 'v1', variantName: 'Heavy', exercises: [bench([_s(5, 80)])]));
      await db.save(_done('running', '2026-10-18', status: statusRunning, exercises: [bench([_s(1, 1)])]));
      await db.save(_done('planned', '2026-10-19', status: statusPlanned, exercises: [bench([_s(1, 1)])]));
      await db.save(_done('other-routine', '2026-10-17', routineId: 'r2', exercises: [bench([_s(2, 2)])]));
      final gone = _done('deleted', '2026-10-16', exercises: [bench([_s(3, 3)])])..deleted = true;
      await db.save(gone);

      final main = (await PreviousData.previousFor('r1', null))!;
      expect(main.workoutId, 'new-main');
      expect(main.exercises.single.sets, hasLength(3));
      expect(main.exercises.single.summary, '3 x 10 @ 40 kg, 12 Oct');

      final heavy = (await PreviousData.previousFor('r1', 'v1'))!;
      expect((heavy.workoutId, heavy.variantName), ('heavy', 'Heavy'));
      expect(heavy.exercises.single.sets.single.weightKg, 80);

      expect(await PreviousData.previousFor('r1', 'v-none'), isNull);
      expect(await PreviousData.previousFor('nope', null), isNull);
      expect((await PreviousData.previousFor('r1', null, excludeWorkoutId: 'new-main'))!.workoutId, 'old-main');
      expect(await PreviousData.previousFor('r1', 'v1', excludeWorkoutId: 'heavy'), isNull);
    });

    test('per-set step durations and matching by id, def id and name', () {
      final a = Exercise(id: 'a', name: 'Bench', defId: 'def1', setList: [
        _s(10, 40, at: '2026-10-12T10:01:00.000Z'),
        _s(10, 40, at: '2026-10-12T10:03:30.000Z'),
        _s(10, 40),
      ]);
      final w = _done('p', '2026-10-12', exercises: [a]);
      final r = PreviousData.pick([w], 'r1', null)!;
      final t = r.exercises.single;
      expect([for (final s in t.sets) s.stepDuration?.inSeconds], [60, 150, null]);
      expect(r.targetFor(Exercise(id: 'a', name: 'zzz')), t);
      expect(r.targetFor(Exercise(id: 'new', name: 'zzz', defId: 'def1')), t);
      expect(r.targetFor(Exercise(id: 'new', name: ' bench ')), t);
      expect(r.targetFor(Exercise(id: 'new', name: 'Squat')), isNull);
      expect(r.targetFor(Exercise(id: 'new', name: '')), isNull);
    });

    test('compareSet: heavier wins, ties more reps, bodyweight by reps', () {
      SetCompare c(SetEntry a, SetEntry b) => PreviousData.compareSet(a, b);
      expect(c(_s(8, 42.5), _s(10, 40)), SetCompare.better);
      expect(c(_s(12, 40), _s(10, 40)), SetCompare.better);
      expect(c(_s(10, 40), _s(10, 40)), SetCompare.same);
      expect(c(_s(8, 40), _s(10, 40)), SetCompare.worse);
      expect(c(_s(15, 35), _s(10, 40)), SetCompare.worse);
      expect(c(_s(12, null), _s(10, null)), SetCompare.better);
      expect(c(_s(10, null), _s(10, null)), SetCompare.same);
      expect(c(_s(8, null), _s(10, null)), SetCompare.worse);
      expect(c(_s(10, null), _s(5, 20)), SetCompare.worse);
    });

    test('summary text', () {
      ExerciseTarget t(List<TargetSet> s, [String date = '2026-10-12']) =>
          ExerciseTarget(exerciseId: 'e', name: 'n', sets: s, date: date);
      expect(PreviousData.summary(t([const TargetSet(10, 40), const TargetSet(10, 40)])), '2 x 10 @ 40 kg, 12 Oct');
      expect(PreviousData.summary(t([const TargetSet(12, 40), const TargetSet(10, 45), const TargetSet(8, 50)])), '12/10/8 @ 40/45/50 kg, 12 Oct');
      expect(PreviousData.summary(t([const TargetSet(10, null), const TargetSet(10, null)])), '2 x 10, 12 Oct');
      expect(PreviousData.summary(t([const TargetSet(10, 40), const TargetSet(8, 40)])), '10/8 @ 40 kg, 12 Oct');
      expect(PreviousData.summary(t([const TargetSet(10, 40)], 'junk')), '1 x 10 @ 40 kg');
    });

    test('scheduleSession and repeatWorkout carry the variant', () async {
      final repo = TimelineRepository.instance;
      final r = Routine(name: 'Push v', exercises: [bench([_s(10, 40, rm: true, wm: true)], id: 'b')]);
      final v = r.addVariant('Heavy')!;
      r.setVariantSets(v.id, 'b', [_s(5, 80, rm: true, wm: true)]);
      await RoutineDb.instance.save(r);
      // the variant survives the database
      final stored = (await RoutineDb.instance.all()).firstWhere((x) => x.id == r.id);
      expect(stored.variants.single.name, 'Heavy');
      final w = (await repo.scheduleSession(r.id, '2026-11-02', variantId: v.id))!;
      expect((w.variantId, w.variantName), (v.id, 'Heavy'));
      expect(w.exercises.single.setList.single.weightKg, 80);
      final plain = (await repo.scheduleSession(r.id, '2026-11-03'))!;
      expect(plain.variantId, isNull);
      expect(plain.exercises.single.setList.single.weightKg, 40);
      final again = (await repo.repeatWorkout(w.id, '2026-11-09'))!;
      expect((again.variantId, again.variantName), (v.id, 'Heavy'));
      final back = (await WorkoutDb.instance.byId(w.id))!;
      expect((back.variantId, back.variantName), (v.id, 'Heavy'));
    });
  });

  group('database v13', () {
    late Directory dir;
    setUpAll(() {
      sqfliteFfiInit();
      dir = Directory.systemTemp.createTempSync('gb13_');
    });

    String file(String n) => '${dir.path}${Platform.pathSeparator}$n.db';
    Future<Set<String>> cols(Database db, String t) async => {
      for (final r in await db.rawQuery('PRAGMA table_info($t)')) r['name'] as String,
    };

    test('version 13 and the new columns on a fresh database', () async {
      expect(dbVersion, 17);
      final f = await openGymDb(file('fresh2'));
      expect(await f.getVersion(), dbVersion);
      expect(await cols(f, 'routines'), contains('variants'));
      expect(await cols(f, 'workouts'), containsAll({'variant_id', 'variant_name'}));
      await f.close();
    });

    test('v12 -> v13 adds the columns and leaves the rows untouched', () async {
      final path = file('v12');
      var db = await openGymDb(path);
      final r = Routine(id: 'r1', name: 'Legs', exercises: [Exercise(id: 'e1', name: 'Squat')]);
      final w = _done('w1', '2026-10-01', exercises: [Exercise(id: 'e2', name: 'Bench', done: true)]);
      await db.insert('routines', {...r.toRow(), 'user_id': 'u'});
      await db.insert('workouts', {...w.toRow(), 'user_id': 'u'});
      await db.execute('ALTER TABLE routines DROP COLUMN variants');
      await db.execute('ALTER TABLE workouts DROP COLUMN variant_id');
      await db.execute('ALTER TABLE workouts DROP COLUMN variant_name');
      await db.execute('PRAGMA user_version = 12');
      await db.close();
      db = await openGymDb(path);
      expect(await db.getVersion(), dbVersion);
      expect(await cols(db, 'routines'), contains('variants'));
      expect(await cols(db, 'workouts'), containsAll({'variant_id', 'variant_name'}));
      final rr = Routine.fromRow((await db.query('routines')).single);
      expect((rr.name, rr.exercises.single.name), ('Legs', 'Squat'));
      expect(rr.variants, isEmpty);
      final ww = Workout.fromRow((await db.query('workouts')).single);
      expect((ww.id, ww.variantId, ww.variantName, ww.exercises.single.done), ('w1', null, null, true));
      await db.close();
      db = await openGymDb(path); // reopening changes nothing
      expect((await db.query('routines')), hasLength(1));
      await db.close();
    });

    test('older versions reach v13 with their data', () async {
      for (final v in [1, 2]) {
        final path = file('old$v');
        final old = await databaseFactoryFfi.openDatabase(
          path,
          options: OpenDatabaseOptions(
            version: v,
            onCreate: (db, _) async {
              await db.execute('''CREATE TABLE notes(id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '',
                body TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL,
                deleted INTEGER NOT NULL DEFAULT 0, dirty INTEGER NOT NULL DEFAULT 1)''');
              if (v == 2) {
                await db.execute('''CREATE TABLE workouts(id TEXT PRIMARY KEY, date TEXT NOT NULL, day TEXT NOT NULL,
                  start_at TEXT NOT NULL, end_at TEXT, start_lat REAL, start_lon REAL, end_lat REAL, end_lon REAL,
                  exercises TEXT NOT NULL DEFAULT '[]', updated_at TEXT NOT NULL,
                  deleted INTEGER NOT NULL DEFAULT 0, dirty INTEGER NOT NULL DEFAULT 1)''');
                await db.insert('workouts', {
                  'id': 'w', 'date': '2026-01-01', 'day': 'Thursday', 'start_at': '2026-01-01T10:00:00Z',
                  'exercises': '[]', 'updated_at': '2026-01-01T10:00:00Z',
                });
              }
              await db.insert('notes', {'id': 'n1', 'title': 'old', 'updated_at': '2026-01-01T00:00:00Z'});
            },
          ),
        );
        await old.close();
        final db = await openGymDb(path);
        expect(await db.getVersion(), dbVersion, reason: 'from v$v');
        expect((await db.query('notes')).single['title'], 'old');
        expect(await cols(db, 'routines'), contains('variants'));
        expect(await cols(db, 'workouts'), containsAll({'variant_id', 'variant_name'}));
        if (v == 2) expect((await db.query('workouts')).single['id'], 'w');
        await db.close();
      }
    });
  });
}

bool markSetOnCardio() {
  final w = Workout.start();
  final c = Exercise(name: 'Run', type: typeCardio);
  w.exercises.add(c);
  w.markSet(c, 0);
  return c.done;
}
