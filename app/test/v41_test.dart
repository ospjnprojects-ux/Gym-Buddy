import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/progress.dart';
import 'package:gymbuddy/workout_db.dart';
import 'package:gymbuddy/workout_model.dart';
import 'package:gymbuddy/workout_sheet.dart';

import 'today_fakes.dart';

Exercise _ex(List<(int, double?)> sets, {String name = 'Bench'}) => Exercise(
  name: name,
  setList: [for (final (r, kg) in sets) SetEntry(reps: r, weightKg: kg)],
);

List<(int, double?)> _sets(Exercise e) => [for (final s in e.setList) (s.reps, s.weightKg)];

Workout _done(String date, List<Exercise> ex) {
  final t = DateTime.parse('${date}T07:00:00');
  return Workout.plan(now: t)
    ..exercises = ex
    ..begin(t)
    ..finish(t.add(const Duration(hours: 1)));
}

void main() {
  group('set_list', () {
    test('old rows without set_list expand reps x sets at weight_kg', () {
      final e = Exercise.fromJson({'name': 'Squat', 'weight_kg': 80, 'reps': 5, 'sets': 3});
      expect(_sets(e), [(5, 80.0), (5, 80.0), (5, 80.0)]);
      // Old exercises stored inside a workout row (JSON text) derive at read time.
      final row = Workout.plan(name: 'Old').toRow()
        ..['exercises'] = jsonEncode([
          {'id': 'x', 'name': 'Dips', 'category': 'bodyweight', 'reps': 12, 'sets': 2},
        ]);
      final w = Workout.fromRow(row);
      expect(_sets(w.exercises.single), [(12, null), (12, null)]);
      expect(w.exercises.single.toJson()['set_list'], hasLength(2)); // always sent
      // Zero sets / empty or junk-only set_list still gives one set.
      expect(Exercise.fromJson({'reps': 8, 'sets': 0}).sets, 1);
      expect(Exercise.fromJson({'reps': 8, 'sets': 2, 'set_list': []}).sets, 2);
      expect(
        Exercise.fromJson({
          'reps': 8,
          'sets': 2,
          'set_list': ['bad', 3],
        }).sets,
        2,
      );
    });

    test('lenient set entries: junk dropped, negatives coerced, max 50', () {
      final e = Exercise.fromJson({
        'set_list': [
          {'reps': 10, 'weight_kg': 40},
          {'reps': 'x'},
          null,
          {'reps': -3, 'weight_kg': -5},
          {'reps': 8.0, 'weight_kg': 'heavy'},
        ],
      });
      expect(_sets(e), [(10, 40.0), (0, null), (8, null)]);
      final many = Exercise.fromJson({
        'set_list': List.generate(70, (_) => {'reps': 1}),
      });
      expect(many.sets, maxSets);
    });

    test('summary fields derive from set_list', () {
      final e = _ex([(12, 40), (10, 50), (8, 45)]);
      expect((e.sets, e.reps, e.weightKg), (3, 12, 50.0));
      final j = e.toJson();
      expect((j['sets'], j['reps'], j['weight_kg']), (3, 12, 50.0));
      expect(_ex([(10, null), (10, null)]).weightKg, isNull);
      expect(_ex([(10, null), (10, 20)]).weightKg, 20);
    });

    test('quick row: identical sets, resize copies the last set', () {
      final e = _ex([(12, 40), (10, 50)]);
      e.sets = 4;
      expect(_sets(e).last, (10, 50.0));
      e.reps = 8;
      e.weightKg = 60;
      expect(_sets(e), List.filled(4, (8, 60.0)));
      e.sets = 0; // never below one
      expect(e.sets, 1);
      e.sets = 99;
      expect(e.sets, maxSets);
    });

    test('ramp and drop math', () {
      final up = _ex([(10, 40), (10, 40), (10, 40), (10, 40)]).setList;
      rampSets(up, 2.5);
      expect(up.map((s) => s.weightKg), [40, 42.5, 45, 47.5]);
      final drop = _ex([(10, 20), (10, 20), (10, 20), (10, 20)]).setList;
      rampSets(drop, -7.5);
      expect(drop.map((s) => s.weightKg), [20, 12.5, 5, null]); // <= 0 -> no weight
      final fromNone = _ex([(10, null), (10, null), (10, null)]).setList;
      rampSets(fromNone, 1.25);
      expect(fromNone.map((s) => s.weightKg), [null, 1.25, 2.5]);
      expect(stepKg(null, 2.5), 2.5);
      expect(stepKg(2.5, -2.5), isNull);
      expect(stepKg(0.1 + 0.2, 0), 0.3); // no float drift
    });

    test('compact card text', () {
      expect(_ex([(15, 40), (15, 40), (15, 40)]).setsText, '15x3 @ 40kg');
      expect(_ex([(15, null), (15, null)]).setsText, '15x2');
      expect(_ex([(15, 40), (15, 45), (15, 50)]).setsText, '15 x 40 / 45 / 50 kg');
      expect(
        _ex([(15, 40), (15, 45), (15, 50), (15, 55), (15, 60)]).setsText,
        '15x5 @ 40 -> 60 kg',
      );
      expect(_ex([(12, 40), (10, 45), (8, 50)]).setsText, '12/10/8 @ 40/45/50');
      expect(_ex([(12, 40), (10, 40)]).setsText, '12/10 @ 40kg');
      expect(_ex([(12, 40), (10, 40)]).summary, 'Bench - 12/10 @ 40kg');
    });

    test('volume, best set, per-session trends', () {
      final mixed = _ex([(10, 60), (8, 70), (12, null)]);
      expect(mixed.volume, 600 + 560); // bodyweight set adds no volume
      expect(exerciseVolume(mixed), mixed.volume);
      expect(mixed.totalReps, 30);
      expect(mixed.bestSet.label, '8 x 70kg');
      expect(_ex([(8, 70), (10, 70)]).bestSet.label, '10 x 70kg'); // tie -> more reps

      final p = computeProgress([
        _done('2026-10-01', [
          _ex([(10, 60), (8, 65)]),
        ]),
        _done('2026-10-03', [
          _ex([(10, 60), (6, 72.5)]),
          _ex([(5, 80)]),
        ]),
        _done('2026-10-05', [
          _ex([(20, null)], name: 'Push-up'),
        ]),
      ]);
      final bench = p.firstWhere((x) => x.name == 'Bench');
      expect(bench.bestWeight, 80);
      expect(bench.bestSet!.label, '5 x 80kg');
      expect(bench.totalVolume, 600 + 520 + 600 + 435 + 400);
      expect(bench.series, [1120, 1435]);
      expect(bench.topWeightSeries, [65, 80]);
      final push = p.firstWhere((x) => x.name == 'Push-up');
      expect(push.series, [20]); // no weights -> total reps
      expect(push.topWeightSeries, isEmpty);
    });

    test('JSON round trip keeps per-set values', () {
      final w = Workout.plan(name: 'Pyramid')
        ..exercises = [
          _ex([(12, 40), (10, 45), (8, 50.5)]),
        ];
      final j = jsonDecode(jsonEncode(w.toJson())) as Map<String, dynamic>;
      final ex = (j['exercises'] as List).single as Map;
      // 0.12.0: every value that differs from the previous set was set by hand.
      expect(ex['set_list'], [
        {'reps': 12, 'weight_kg': 40, 'reps_manual': true, 'weight_manual': true},
        {'reps': 10, 'weight_kg': 45, 'reps_manual': true, 'weight_manual': true},
        {'reps': 8, 'weight_kg': 50.5, 'reps_manual': true, 'weight_manual': true},
      ]);
      expect((ex['sets'], ex['reps'], ex['weight_kg']), (3, 12, 50.5));
      expect(Workout.fromJson(j).toJson(), w.toJson());
      expect(Workout.fromRow(w.toRow()).toJson(), w.toJson());
      final c = w.exercises.single.copy(); // deep copy
      c.setList.first.reps = 1;
      expect(w.exercises.single.reps, 12);
    });
  });

  // 0.8.0: the set strip is replaced by the set bars (lib/set_bars.dart has
  // its own gesture tests); the sheet's integration is in v80_ui_test.dart.
  testWidgets('edit sheet keeps the sets and the live preview', (tester) async {
    tester.view.physicalSize = const Size(1080, 2600);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    Exercise? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () async => saved = await showExerciseSheet(
                  context,
                  initial: Exercise(name: 'Bench', weightKg: 40, reps: 15, sets: 3),
                  suggestions: Suggestions.empty,
                  machines: const [],
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('15x3'), findsOneWidget); // live preview
    expect(find.textContaining('Delete'), findsNothing); // no delete button
    await tester.tap(find.byKey(const ValueKey('exercise-save')));
    await tester.pumpAndSettle();
    expect(_sets(saved!), [(15, 40.0), (15, 40.0), (15, 40.0)]);
  });

  testWidgets('Today: a past plan never started stays on its day; expanded it offers START TODAY', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    final old = Workout.plan(name: 'Leg day', day: DateTime(2026, 10, 5), now: DateTime(2026, 9, 30));
    await tester.pumpWidget(todayHarness(MemorySource(workouts: [old])));
    await tester.pumpAndSettle();
    expect(find.text('Leg day'), findsOneWidget); // yesterday: a sliver behind today's card
    expect(find.text('Nothing planned yet'), findsOneWidget);
    await centreRow(tester, 'w:${old.id}'); // turn the wheel to it
    await tester.tap(find.text('Leg day'));
    await tester.pumpAndSettle();
    expect(find.text('START TODAY  >>>'), findsOneWidget);
  });
}
