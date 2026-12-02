// 0.8.0 phone data layer (ADDENDUM O): muscles, units, weight stepping,
// Machine / ExerciseDef models, DB v9 migrations, repositories, library search,
// presets, sync gating, legacy-equipment migration, haptic events.
// Clock-independent (the one timing check uses a generous budget).
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/api.dart';
import 'package:gymbuddy/auth.dart';
import 'package:gymbuddy/db.dart';
import 'package:gymbuddy/equipment_migration.dart';
import 'package:gymbuddy/exercise_def.dart';
import 'package:gymbuddy/exercise_library.dart';
import 'package:gymbuddy/gym.dart';
import 'package:gymbuddy/haptics.dart';
import 'package:gymbuddy/machine.dart';
import 'package:gymbuddy/muscles.dart';
import 'package:gymbuddy/presets/icon_keys.dart';
import 'package:gymbuddy/presets/library_presets.dart';
import 'package:gymbuddy/presets/machine_presets.dart';
import 'package:gymbuddy/set_bars.dart' show WeightRules;
import 'package:gymbuddy/sync_permissions.dart';
import 'package:gymbuddy/units.dart';
import 'package:gymbuddy/weight_steps.dart';
import 'package:gymbuddy/workout_db.dart';
import 'package:gymbuddy/workout_model.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

String _tmp(String name) =>
    '${Directory.systemTemp.createTempSync('gb80_').path}${Platform.pathSeparator}$name.db';

Map<String, dynamic> _j(Object o) => jsonDecode(jsonEncode(o)) as Map<String, dynamic>;

void main() {
  group('muscle vocabulary', () {
    test('contract keys, groups and names', () {
      const keys = [
        'chest_upper', 'chest_mid', 'chest_lower', 'lats', 'traps', 'rhomboids', 'lower_back', //
        'delts_front', 'delts_side', 'delts_rear', 'rotator_cuff', 'biceps', 'triceps', 'forearms',
        'abs', 'obliques', 'quads', 'hamstrings', 'glutes', 'adductors', 'abductors', 'hip_flexors',
        'calves', 'neck', 'full_body', 'cardio',
      ];
      expect(muscles.map((m) => m.key).toSet(), keys.toSet());
      expect(muscles, hasLength(keys.length));
      expect(muscleGroups.map((g) => g.name), ['Chest', 'Back', 'Shoulders', 'Arms', 'Core', 'Legs', 'Other']);
      for (final m in muscles) {
        expect(muscleGroups.map((g) => g.key), contains(m.group));
        expect(m.name, isNotEmpty);
      }
      expect(muscleGroupOf('delts_rear'), 'shoulders');
      expect(muscleName('chest_upper'), 'Upper chest');
      expect(musclesInGroup('core'), ['abs', 'obliques']);
    });

    test('unknown keys are kept; junk is dropped; duplicates removed', () {
      expect(cleanMuscles(['Biceps', 'my_muscle', 'biceps', 'Bad Key!', 5, null, ' lats ']), ['biceps', 'my_muscle', 'lats']);
      expect(cleanMuscles('x'), isEmpty);
      expect(muscleName('my_muscle'), 'My muscle');
      expect(muscleGroupOf('my_muscle'), 'other');
    });
  });

  group('units', () {
    test('conversion and display', () {
      expect(kgToLb(1), closeTo(2.20462, 1e-4));
      expect(lbToKg(100), closeTo(45.359237, 1e-6));
      expect(weightNumber(60, WeightUnit.kg), '60');
      expect(weightNumber(62.5, WeightUnit.kg), '62.5');
      expect(weightNumber(60, WeightUnit.lb), '132.3');
      expect(weightNumber(storedKg(5, WeightUnit.lb), WeightUnit.lb), '5'); // typed 5 lb shows 5
      expect(weightNumber(storedKg(135, WeightUnit.lb), WeightUnit.lb), '135');
      expect(weightNumber(2.5, WeightUnit.lb), '5.5');
      expect(formatWeightIn(null, WeightUnit.lb), '');
      expect(formatWeight(60), '60kg');
      expect(formatWeight(60, WeightUnit.lb), '132.3lb');
      expect(formatWeight(null, WeightUnit.lb), '');
      expect(unitLabel(WeightUnit.lb), 'lb');
      expect(unitFromName('lb'), WeightUnit.lb);
      expect(unitFromName('???'), WeightUnit.kg);
    });

    test('parsing with unit', () {
      expect(parseWeightKg('62.5', WeightUnit.kg), 62.5);
      expect(parseWeightKg('62,5', WeightUnit.kg), 62.5);
      expect(parseWeightKg(' 135 ', WeightUnit.lb), closeTo(61.2349, 1e-3));
      expect(parseWeightKg('135lb', WeightUnit.kg), closeTo(61.2349, 1e-3)); // suffix wins
      expect(parseWeightKg('135 lbs', WeightUnit.kg), closeTo(61.2349, 1e-3));
      expect(parseWeightKg('60kg', WeightUnit.lb), 60);
      expect(parseWeightKg('0', WeightUnit.kg), 0);
      expect(parseWeightKg('.5', WeightUnit.kg), 0.5);
      for (final bad in ['', 'abc', '-5', '5 stone', '1e3', '99999', '1.2.3']) {
        expect(parseWeightKg(bad, WeightUnit.kg), isNull, reason: bad);
      }
      expect(parseWeightWithUnit('20 lb', WeightUnit.kg)!.unit, WeightUnit.lb);
      // round trip
      final kg = parseWeightKg('225', WeightUnit.lb)!;
      expect(weightNumber(kg, WeightUnit.lb), '225');
    });

    test('formatWeight keeps the old kg behaviour', () {
      expect(formatWeight(62.5), '62.5kg');
      expect(kgNumber(null), 'BW');
    });
  });

  group('stepping', () {
    const grid = WeightRules(stepKg: 2.5);
    const stack = WeightRules(stepKg: 5, minKg: 5, maxKg: 100);
    const custom = WeightRules(customKg: [4, 8, 12, 20, 32], stepKg: 99);

    test('grid steps up and down, snapping off-grid values first', () {
      expect(nextWeight(20, grid, 1), 22.5);
      expect(nextWeight(20, grid, -1), 17.5);
      expect(nextWeight(21, grid, 1), 22.5);
      expect(nextWeight(21, grid, -1), 20);
      expect(nextWeight(null, grid, 1), 2.5);
      expect(nextWeight(2.5, grid, -1), isNull); // down to zero = no weight
      expect(nextWeight(null, grid, -1), isNull);
      expect(nextWeight(20, grid, 0), 20);
    });

    test('no float drift over many steps', () {
      var w = 0.0 as double?;
      const r = WeightRules(stepKg: 0.1);
      for (var i = 0; i < 100; i++) {
        w = nextWeight(w, r, 1);
      }
      expect(w, 10);
      final lb = WeightRules(stepKg: lbToKg(5));
      var x = 0.0 as double?;
      for (var i = 0; i < 40; i++) {
        x = nextWeight(x, lb, 1);
      }
      expect(weightNumber(x!, WeightUnit.lb), '200');
    });

    test('min and max clamp without reversing', () {
      expect(nextWeight(95, stack, 1), 100);
      expect(nextWeight(100, stack, 1), 100);
      expect(nextWeight(120, stack, 1), 120); // beyond max: no move
      expect(nextWeight(5, stack, -1), 5);
      expect(nextWeight(7, stack, -1), 5);
      expect(nextWeight(null, stack, 1), 5); // first allowed weight
      expect(nextWeight(null, stack, -1), isNull);
      const bar = WeightRules(stepKg: 2.5, minKg: 20); // grid anchored at the bar
      expect(nextWeight(20, bar, 1), 22.5);
      expect(nextWeight(21, bar, -1), 20);
      expect(nextWeight(20, bar, -1), 20);
    });

    test('custom list', () {
      expect(nextWeight(null, custom, 1), 4);
      expect(nextWeight(4, custom, 1), 8);
      expect(nextWeight(9, custom, 1), 12);
      expect(nextWeight(32, custom, 1), 32);
      expect(nextWeight(33, custom, 1), 33);
      expect(nextWeight(12, custom, -1), 8);
      expect(nextWeight(5, custom, -1), 4);
      expect(nextWeight(4, custom, -1), isNull);
      const bounded = WeightRules(customKg: [4, 8, 12, 20], minKg: 8, maxKg: 12);
      expect(nextWeight(8, bounded, -1), 8);
      expect(nextWeight(8, bounded, 1), 12);
      expect(nextWeight(12, bounded, 1), 12);
      expect(weightChoices(bounded), [8, 12]);
    });

    test('snapping', () {
      expect(snapWeight(21, grid), 20); // 21 is nearer 20
      expect(snapWeight(21.5, grid), 22.5);
      expect(snapWeight(21.25, grid), 22.5); // tie goes up
      expect(snapWeight(null, grid), isNull);
      expect(snapWeight(0, grid), isNull);
      expect(snapWeight(150, stack), 100);
      expect(snapWeight(1, stack), 5);
      expect(snapWeight(10, custom), 12); // tie between 8 and 12 goes up
      expect(snapWeight(18, custom), 20);
      expect(snapWeight(100, custom), 32);
      expect(snapWeight(45, const WeightRules(stepKg: 10, minKg: 0, maxKg: 45)), 40);
    });

    test('weightChoices and other helpers', () {
      expect(weightChoices(const WeightRules(stepKg: 5, minKg: 5, maxKg: 20)), [5, 10, 15, 20]);
      expect(weightChoices(const WeightRules(stepKg: 5), maxCount: 3), [5, 10, 15]);
      expect(nextReps(0, -1), 0);
      expect(nextReps(10, 1), 11);
      expect(nextOnGrid(5.0, 0.1, 1), 5.1);
      expect(nextOnGrid(0, 0.5, -1), 0);
      expect(nextOnGrid(14.9, 0.1, 1, max: 15), 15);
    });
  });

  group('models', () {
    test('Machine JSON, row and rules round trip', () {
      final m = Machine(
        name: 'Leg press',
        kind: MachineKind.bodyMachine,
        locationId: 'g1',
        description: 'd',
        muscles: ['quads', 'glutes'],
        icon: 'bolt',
        weight: MachineWeight(stepKg: 4, minKg: 4, maxKg: 120, type: WeightType.plateLoaded, customKg: [4, 8, 20]),
        settingsNote: 'seat 5',
        extra: {'future': 1},
      );
      final j = _j(m.toJson());
      expect(j.keys.toSet(), containsAll(['id', 'name', 'kind', 'location_id', 'description', 'muscles', 'icon', 'weight', 'cardio', 'settings_note', 'updated_at', 'deleted', 'future']));
      expect(j['kind'], 'body_machine');
      expect(j['weight'], {'step_kg': 4.0, 'min_kg': 4.0, 'max_kg': 120.0, 'type': 'plate_loaded', 'custom_kg': [4.0, 8.0, 20.0]});
      expect(j['cardio'], isNull);
      expect(Machine.fromJson(j).toJson(), j);
      expect(Machine.fromRow(m.toRow()).toJson(), j);
      expect(m.rules.stepKg, 4);
      expect(m.rules.customKg, [4, 8, 20]);
    });

    test('Machine lenient reading', () {
      final m = Machine.fromJson({
        'id': 'a',
        'kind': 'spaceship',
        'muscles': ['Biceps', 'bad key', 3],
        'weight': {'step_kg': -1, 'min_kg': 50, 'max_kg': 10, 'type': 'x', 'custom_kg': [5, 5, -2, 'a', 1]},
        'icon': 'Not Valid!',
        'deleted': 1,
      });
      expect(m.kind, MachineKind.none);
      expect(m.muscles, ['biceps']);
      expect((m.weight.stepKg, m.weight.minKg, m.weight.maxKg), (2.5, 50, null));
      expect(m.weight.customKg, [1, 5]);
      expect(m.icon, '');
      expect(m.deleted, isTrue);
      final c = Machine.fromJson({'id': 'c', 'kind': 'cardio', 'cardio': {'speed_step': 0.2}});
      expect((c.cardio!.speedStep, c.cardio!.inclineStep), (0.2, 0.5));
      expect(Machine.fromJson({'id': 'c', 'kind': 'cardio'}).cardio, isNotNull);
      expect(Machine.fromJson({'id': 'f', 'kind': 'free_weights'}).weight.type, WeightType.free);
    });

    test('copyTo gives a new id and keeps settings', () {
      final a = Machine(name: 'X', locationId: 'g1', muscles: ['abs'], weight: MachineWeight(stepKg: 3, customKg: [3, 6]));
      final b = a.copyTo('g2');
      expect(b.id == a.id, isFalse);
      expect((b.locationId, b.name), ('g2', 'X'));
      expect(b.weight.stepKg, 3);
      expect(b.weight.customKg, [3, 6]);
      b.weight.customKg!.add(9);
      expect(a.weight.customKg, [3, 6]); // deep copy
    });

    test('ExerciseDef JSON, row, aliases', () {
      final d = ExerciseDef(
        name: 'Pec fly',
        machineId: 'm1',
        muscles: ['chest_mid'],
        aliases: ['butterfly', 'Butterfly', '  ', 'fly'],
        extra: {'z': 2},
      );
      expect(cleanAliases(d.aliases), ['butterfly', 'fly']);
      final j = _j(d.toJson());
      expect(j['type'], 'strength');
      expect(ExerciseDef.fromJson(j).toJson(), j);
      expect(ExerciseDef.fromRow(d.toRow()).toJson(), j);
      expect(ExerciseDef.fromJson({'id': 'x', 'type': 'weird'}).type, 'strength');
      expect(ExerciseDef.fromJson({'id': 'x', 'type': 'cardio'}).isCardio, isTrue);
    });

    test('Exercise carries def_id / machine_id / muscles through JSON, copy and rows', () {
      final e = Exercise(name: 'Fly', defId: 'd1', machineId: 'm1', muscles: ['chest_mid', 'custom_m'], equipment: 'Pec deck');
      final j = _j(e.toJson());
      expect((j['def_id'], j['machine_id']), ('d1', 'm1'));
      expect(j['muscles'], ['chest_mid', 'custom_m']);
      final b = Exercise.fromJson(j);
      expect((b.defId, b.machineId, b.equipment), ('d1', 'm1', 'Pec deck'));
      expect(b.muscles, ['chest_mid', 'custom_m']);
      expect(b.extra, isEmpty);
      final c = e.copy();
      expect((c.defId, c.machineId), ('d1', 'm1'));
      expect(c.muscles, ['chest_mid', 'custom_m']);
      expect(identical(c.muscles, e.muscles), isFalse);
      // old rows have none of the keys, and none are emitted
      final plain = _j(Exercise(name: 'Row').toJson());
      expect(plain.containsKey('def_id') || plain.containsKey('machine_id') || plain.containsKey('muscles'), isFalse);
      final old = Exercise.fromJson(plain);
      expect((old.defId, old.machineId), (null, null));
      expect(old.muscles, isEmpty);
      // inside a workout row
      final w = Workout.plan(now: DateTime(2026, 10, 7))..exercises = [e];
      expect(Workout.fromRow(w.toRow()).exercises.single.machineId, 'm1');
    });

    test('Gym kind and Home', () {
      final g = Gym(name: 'G', lat: 1, lon: 2);
      expect(g.kind, 'gym');
      expect(_j(g.toJson())['kind'], 'gym');
      expect(Gym.fromJson({'id': 'x', 'updated_at': 'u', 'kind': 'weird'}).kind, 'gym');
      expect(Gym.fromJson({'id': 'x', 'updated_at': 'u', 'kind': 'other'}).kind, 'other');
      expect(Gym.fromJson({'id': 'x', 'updated_at': 'u'}).kind, 'gym'); // old server rows
      final h = Gym.home();
      expect((h.kind, h.title, h.isHome, h.id), ('home', 'Home', true, homeLocationId));
      expect(Gym.fromRow(h.toRow()).kind, 'home');
      expect(gymAt([h], 0, 0), isNull);
    });

    test('LibraryHit builds exercises and defs', () {
      final hits = searchExerciseLibrary('pec deck');
      final top = hits.first;
      expect(top.name, 'Pec Deck Fly');
      final m = Machine(name: 'Pec deck (chest fly)', locationId: 'g1');
      final e = top.toExercise(machine: m);
      expect((e.name, e.machineId, e.equipment, e.defId), ('Pec Deck Fly', m.id, m.name, null));
      expect(e.muscles, contains('chest_mid'));
      final d = top.toDef(machine: m);
      expect((d.name, d.machineId), ('Pec Deck Fly', m.id));
      final cardio = searchExerciseLibrary('treadmill run').first.toExercise();
      expect(cardio.isCardio, isTrue);
    });
  });

  group('presets', () {
    test('machine presets: counts, valid data', () {
      expect(machinePresets.length, greaterThanOrEqualTo(60));
      final keys = <String>{};
      for (final p in machinePresets) {
        expect(keys.add(p.key), isTrue, reason: 'duplicate ${p.key}');
        expect(p.name, isNotEmpty);
        expect(p.muscles, isNotEmpty, reason: p.key);
        for (final m in p.muscles) {
          expect(isKnownMuscle(m), isTrue, reason: '${p.key}: $m');
        }
        expect(isKnownIconKey(p.icon), isTrue, reason: '${p.key}: ${p.icon}');
        expect(p.stepKg, greaterThan(0));
        final m = p.toMachine('loc');
        expect(Machine.fromJson(_j(m.toJson())).toJson(), _j(m.toJson()));
        expect((m.cardio != null), p.kind == MachineKind.cardio);
      }
      for (final k in MachineKind.values) {
        expect(machinePresetsOfKind(k), isNotEmpty);
      }
      for (final g in ['chest', 'back', 'shoulders', 'arms', 'core', 'legs']) {
        expect(machinePresetsForGroup(g).length, greaterThanOrEqualTo(3), reason: g);
      }
      for (final name in ['chest press', 'pec deck', 'lat pulldown', 'seated cable row', 'leg press', 'leg extension', 'seated leg curl', 'shoulder press', 'cable crossover', 'smith machine', 'treadmill', 'stationary bike', 'upright bike', 'elliptical', 'rowing']) {
        expect(machinePresets.any((p) => p.name.toLowerCase().contains(name)), isTrue, reason: name);
      }
    });

    test('free-weight kits', () {
      final db = machinePresetByKey('dumbbells')!;
      expect(db.customKg!.take(11), [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12]);
      expect(db.customKg![11], 14);
      expect(nextWeight(10, db.toMachine(null).rules, 1), 12);
      expect(nextWeight(4, db.toMachine(null).rules, 1), 5);
      final bb = machinePresetByKey('barbell')!;
      expect(bb.stepKg, 2.5);
      expect(bb.type, WeightType.plateLoaded);
      expect(machinePresetByKey('nope'), isNull);
    });

    test('exercise presets: ~120+, mapped to muscles and machines', () {
      expect(libraryPresets.length, greaterThanOrEqualTo(120));
      final names = <String>{};
      for (final p in libraryPresets) {
        expect(names.add(p.key), isTrue, reason: 'duplicate ${p.name}');
        expect(p.muscles, isNotEmpty, reason: p.name);
        for (final m in p.muscles) {
          expect(isKnownMuscle(m), isTrue, reason: '${p.name}: $m');
        }
        if (p.machineKey != null) expect(p.machine, isNotNull, reason: '${p.name}: ${p.machineKey}');
        if (p.isCardio) expect(p.muscles, contains('cardio'));
      }
      expect(libraryPresetByName('lat pulldown')!.machineKind, MachineKind.bodyMachine);
      expect(libraryPresetByName('Running')!.machineKind, MachineKind.cardio);
      expect(libraryPresetByName('Barbell Row')!.machineKind, MachineKind.freeWeights);
      expect(libraryPresetByName('Push-Up')!.machineKind, MachineKind.none);
      // every muscle group and machine kind is covered
      for (final g in ['chest', 'back', 'shoulders', 'arms', 'core', 'legs']) {
        expect(libraryPresets.where((p) => groupsOf(p.muscles).contains(g)).length, greaterThan(8), reason: g);
      }
    });
  });

  group('library search', () {
    List<String> names(List<LibraryHit> h) => [for (final x in h) x.name];

    test('ranking: exact > prefix > token; name > alias', () {
      final defs = [
        ExerciseDef(name: 'Bench Press'),
        ExerciseDef(name: 'Bench Press Wide', muscles: ['chest_mid']),
        ExerciseDef(name: 'Cable Row', aliases: ['bench press trick']),
      ];
      final r = searchExerciseLibrary('bench press', defs: defs);
      expect(r[0].name, 'Bench Press'); // exact name (beats the preset's exact alias)
      expect(r[0].isPreset, isFalse);
      final order = names(r);
      expect(order.indexOf('Bench Press Wide'), lessThan(order.indexOf('Dumbbell Bench Press'))); // prefix before token
      expect(order.indexOf('Dumbbell Bench Press'), isNonNegative);
      // alias exact beats a token match in a name
      expect(names(searchExerciseLibrary('rdl')).first, 'Romanian Deadlift');
    });

    test('exact name beats prefix beats token', () {
      final defs = [
        ExerciseDef(name: 'Zed Curl Thing'),
        ExerciseDef(name: 'Curl Zed Thing'),
        ExerciseDef(name: 'Zed'),
      ];
      final r = searchExerciseLibrary('zed', defs: defs, filters: const LibraryFilters(includePresets: false));
      expect(names(r), ['Zed', 'Zed Curl Thing', 'Curl Zed Thing']);
      final r2 = searchExerciseLibrary('curl', defs: defs, filters: const LibraryFilters(includePresets: false));
      expect(names(r2), ['Curl Zed Thing', 'Zed Curl Thing']); // prefix before token
    });

    test('searches aliases, machine names and muscles / groups', () {
      final m = Machine(name: 'Iron Beast 3000', locationId: 'g1');
      final defs = [ExerciseDef(name: 'Mystery Move', machineId: m.id, muscles: ['obliques'], aliases: ['squiggle'])];
      List<LibraryHit> s(String q, {LibraryFilters f = const LibraryFilters()}) =>
          searchExerciseLibrary(q, defs: defs, machines: [m], filters: f);
      expect(s('squiggle').first.name, 'Mystery Move');
      expect(s('iron beast').first.name, 'Mystery Move');
      expect(s('beast').first.machine, same(m));
      expect(names(s('obliques')), contains('Mystery Move'));
      expect(names(s('core')), contains('Mystery Move')); // group name
      expect(names(s('pecs')), contains('Barbell Bench Press')); // synonym -> chest
      expect(names(s('upper chest')), contains('Incline Barbell Bench Press'));
      expect(names(s('chest dumbbell')), contains('Dumbbell Fly')); // across fields
      expect(names(s('pushup')), contains('Push-Up')); // punctuation-free
      expect(names(s('squats')), contains('Barbell Back Squat')); // plural
      expect(names(s('pec deck')).first, 'Pec Deck Fly'); // preset machine name
      expect(s('qqqqzzzz'), isEmpty);
    });

    test('filters: type, kind, muscle group, muscle, location, sources', () {
      final m1 = Machine(name: 'Press A', kind: MachineKind.bodyMachine, locationId: 'g1');
      final m2 = Machine(name: 'Press B', kind: MachineKind.bodyMachine, locationId: 'g2');
      final defs = [
        ExerciseDef(name: 'At G1', machineId: m1.id, muscles: ['chest_mid']),
        ExerciseDef(name: 'At G2', machineId: m2.id, muscles: ['chest_mid']),
        ExerciseDef(name: 'No machine', muscles: ['abs']),
        ExerciseDef(name: 'Gone', muscles: ['abs'])..deleted = true,
      ];
      List<LibraryHit> s(LibraryFilters f, [String q = '']) =>
          searchExerciseLibrary(q, defs: defs, machines: [m1, m2], filters: f, limit: 0);
      final cardio = s(const LibraryFilters(type: 'cardio'));
      expect(cardio.every((h) => h.isCardio), isTrue);
      expect(cardio, isNotEmpty);
      expect(s(const LibraryFilters(kinds: {MachineKind.cardio})).every((h) => h.kind == MachineKind.cardio), isTrue);
      final chest = s(const LibraryFilters(muscleGroups: {'chest'}));
      expect(chest.every((h) => h.muscles.any((x) => muscleGroupOf(x) == 'chest')), isTrue);
      expect(s(const LibraryFilters(muscles: {'calves'})).every((h) => h.muscles.contains('calves')), isTrue);
      final onlyDefs = s(const LibraryFilters(includePresets: false));
      expect(names(onlyDefs), ['At G1', 'At G2', 'No machine']);
      expect(names(s(const LibraryFilters(includePresets: false, locationId: 'g1'))), ['At G1', 'No machine']);
      expect(s(const LibraryFilters(includeDefs: false)).every((h) => h.isPreset), isTrue);
      // combined: abs + defs-only + none kind
      expect(names(s(const LibraryFilters(includePresets: false, kinds: {MachineKind.none}, muscleGroups: {'core'}))), ['No machine']);
      // empty query: user defs first, then alphabetical presets
      expect(names(s(const LibraryFilters())).take(3), ['At G1', 'At G2', 'No machine']);
    });

    test('a user def hides the preset with the same name; presets attach the location machine', () {
      final mine = Machine(name: 'Pec deck (chest fly)', locationId: 'g1');
      final defs = [ExerciseDef(name: 'pec deck fly', machineId: mine.id)];
      final r = searchExerciseLibrary('pec deck fly', defs: defs, machines: [mine]);
      expect(r.where((h) => h.name.toLowerCase() == 'pec deck fly').length, 1);
      expect(r.first.def, isNotNull);
      final r2 = searchExerciseLibrary('pec deck', machines: [mine], filters: const LibraryFilters(locationId: 'g1'));
      expect(r2.first.machine, same(mine));
      final r3 = searchExerciseLibrary('pec deck', machines: [mine], filters: const LibraryFilters(locationId: 'g2'));
      expect(r3.first.machine, isNull);
      expect(r3.first.machineName, 'Pec deck (chest fly)');
    });

    test('limit and determinism', () {
      expect(searchExerciseLibrary('', limit: 10), hasLength(10));
      expect(searchExerciseLibrary('', limit: 0).length, libraryPresets.length);
      expect(names(searchExerciseLibrary('press')), names(searchExerciseLibrary('press')));
    });

    test('searchMachines ranks user machines and presets', () {
      final mine = Machine(name: 'Leg press', kind: MachineKind.bodyMachine, locationId: 'g1', muscles: ['quads']);
      final r = searchMachines('leg press', machines: [mine]);
      expect(r.first.machine, same(mine));
      expect(r.where((h) => h.name.toLowerCase() == 'leg press').length, 1); // preset 'Leg press' hidden
      expect(searchMachines('', kind: MachineKind.cardio).every((h) => h.kind == MachineKind.cardio), isTrue);
      expect(searchMachines('chest', muscleGroup: 'chest').isNotEmpty, isTrue);
      expect(searchMachines('treadmill', includePresets: false), isEmpty);
    });

    test('performance: 500 defs + presets well under budget', () {
      final defs = [
        for (var i = 0; i < 500; i++)
          ExerciseDef(
            name: 'Custom move $i ${i.isEven ? 'press' : 'curl'}',
            muscles: ['chest_mid', 'triceps'],
            aliases: ['alias $i', 'other $i'],
            machineId: 'm${i % 20}',
          ),
      ];
      final machines = [for (var i = 0; i < 20; i++) Machine(id: 'm$i', name: 'Machine $i', locationId: 'g')];
      searchExerciseLibrary('warm', defs: defs, machines: machines); // builds the preset index
      var best = 1 << 30;
      for (final q in ['press', 'chest dumbbell', 'cu', 'zzzz']) {
        for (var run = 0; run < 3; run++) {
          final sw = Stopwatch()..start();
          searchExerciseLibrary(q, defs: defs, machines: machines);
          best = best < sw.elapsedMilliseconds ? best : sw.elapsedMilliseconds;
          expect(sw.elapsedMilliseconds, lessThan(6000));
        }
      }
      final sw = Stopwatch()..start();
      for (var i = 0; i < 3; i++) {
        searchExerciseLibrary('press', defs: defs, machines: machines);
      }
      // Typically a few ms; generous because test files run in parallel on a busy machine.
      expect(sw.elapsedMilliseconds / 3, lessThan(2000));
    });
  });

  group('database v9', () {
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

    Future<Set<String>> cols(Database db, String t) async => {
      for (final c in await db.rawQuery('PRAGMA table_info($t)')) c['name'] as String,
    };

    const tail = '''updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        dirty INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(user_id, id)''';
    const owner = "user_id TEXT NOT NULL DEFAULT '', id TEXT NOT NULL";

    Future<void> expectV9(Database db) async {
      expect(await db.getVersion(), dbVersion);
      expect(await cols(db, 'gyms'), contains('kind'));
      expect(await cols(db, 'machines'), containsAll({'user_id', 'id', 'name', 'kind', 'location_id', 'description', 'muscles', 'icon', 'weight', 'cardio', 'settings_note', 'extra', 'updated_at', 'deleted', 'dirty'}));
      expect(await cols(db, 'exercise_defs'), containsAll({'name', 'type', 'machine_id', 'muscles', 'description', 'aliases', 'extra', 'dirty'}));
      expect(syncedTables, containsAll(['machines', 'exercise_defs']));
      // usable
      await db.insert('machines', Machine(name: 'M', locationId: 'x').toRow());
      await db.insert('exercise_defs', ExerciseDef(name: 'D').toRow());
      expect(await db.query('machines'), hasLength(1));
    }

    test('v8 -> v9 keeps realistic rows and gives gyms kind gym', () async {
      final file = _tmp('v8');
      final v8 = await openDatabase(
        file,
        version: 8,
        onCreate: (db, _) async {
          await db.execute('''CREATE TABLE gyms($owner, name TEXT NOT NULL DEFAULT '', lat REAL NOT NULL DEFAULT 0,
            lon REAL NOT NULL DEFAULT 0, radius_m REAL NOT NULL DEFAULT 150, $tail)''');
          await db.execute('''CREATE TABLE workouts($owner, name TEXT NOT NULL DEFAULT '', routine_id TEXT,
            date TEXT NOT NULL, day TEXT NOT NULL, status TEXT NOT NULL DEFAULT '', start_at TEXT, end_at TEXT,
            start_lat REAL, start_lon REAL, end_lat REAL, end_lon REAL,
            exercises TEXT NOT NULL DEFAULT '[]', estimated_min INTEGER, gym_id TEXT, gym_name TEXT,
            gym_lat REAL, gym_lon REAL, at_gym INTEGER NOT NULL DEFAULT 0, manual INTEGER NOT NULL DEFAULT 0,
            extra TEXT NOT NULL DEFAULT '{}', checkin TEXT, description TEXT NOT NULL DEFAULT '', color TEXT,
            icon TEXT, $tail)''');
          await db.execute('''CREATE TABLE notes($owner, title TEXT NOT NULL DEFAULT '', body TEXT NOT NULL DEFAULT '', $tail)''');
        },
      );
      await v8.insert('gyms', {'user_id': 'u1', 'id': 'g1', 'name': 'Iron Temple', 'lat': 28.6, 'lon': 77.2, 'radius_m': 200, 'updated_at': '2026-09-01T00:00:00Z', 'dirty': 0});
      await v8.insert('notes', {'user_id': 'u1', 'id': 'n1', 'title': 'T', 'updated_at': '2026-09-01T00:00:00Z'});
      await v8.insert('workouts', {
        'user_id': 'u1',
        'id': 'w1',
        'name': 'Push',
        'date': '2026-10-01',
        'day': 'Thursday',
        'status': 'done',
        'start_at': '2026-10-01T10:00:00Z',
        'end_at': '2026-10-01T11:00:00Z',
        'gym_id': 'g1',
        'exercises': jsonEncode([
          {'id': 'e1', 'name': 'Bench', 'equipment': 'Barbell', 'set_list': [{'reps': 8, 'weight_kg': 60.0}]},
        ]),
        'updated_at': '2026-10-01T11:00:00Z',
      });
      await v8.close();
      final db = await openGymDb(file);
      await expectV9(db);
      final g = Gym.fromRow((await db.query('gyms')).single);
      expect((g.name, g.kind, g.lat, g.radiusM, g.dirty), ('Iron Temple', 'gym', 28.6, 200.0, false));
      final w = Workout.fromRow((await db.query('workouts')).single);
      expect((w.name, w.gymId, w.exercises.single.equipment, w.exercises.single.setList.single.weightKg), ('Push', 'g1', 'Barbell', 60.0));
      expect((await db.query('notes')).single['title'], 'T');
      await db.close();
      final again = await openGymDb(file); // reopen: nothing changes
      expect(await again.query('gyms'), hasLength(1));
      await again.close();
    });

    test('v2 -> v9 jump keeps notes and workouts', () async {
      final file = _tmp('v2');
      final v2 = await openDatabase(
        file,
        version: 2,
        onCreate: (db, _) async {
          await db.execute('''CREATE TABLE notes(id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '',
            body TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL,
            deleted INTEGER NOT NULL DEFAULT 0, dirty INTEGER NOT NULL DEFAULT 1)''');
          await db.execute('''CREATE TABLE workouts(id TEXT PRIMARY KEY, date TEXT NOT NULL,
            day TEXT NOT NULL, start_at TEXT NOT NULL, end_at TEXT, start_lat REAL, start_lon REAL,
            end_lat REAL, end_lon REAL, exercises TEXT NOT NULL DEFAULT '[]',
            updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, dirty INTEGER NOT NULL DEFAULT 1)''');
        },
      );
      await v2.insert('notes', {'id': 'n1', 'title': 'Old note', 'updated_at': '2026-01-01T00:00:00Z'});
      await v2.insert('workouts', {
        'id': 'w1',
        'date': '2026-01-02',
        'day': 'Friday',
        'start_at': '2026-01-02T10:00:00Z',
        'end_at': '2026-01-02T11:00:00Z',
        'exercises': jsonEncode([
          {'id': 'e', 'name': 'Squat', 'category': 'weight_training', 'equipment': 'Machine', 'reps': 10, 'sets': 3, 'weight_kg': 80},
        ]),
        'updated_at': '2026-01-02T11:00:00Z',
      });
      await v2.close();
      final db = await openGymDb(file);
      await expectV9(db);
      expect((await db.query('notes')).single['title'], 'Old note');
      final w = Workout.fromRow((await db.query('workouts')).single);
      expect((w.status, w.exercises.single.equipment, w.exercises.single.weightKg), ('done', 'Machine', 80.0));
      await db.close();
    });

    test('v1 -> v9 and a fresh install', () async {
      final f1 = _tmp('v1');
      final v1 = await openDatabase(f1, version: 1, onCreate: (db, _) => db.execute('''CREATE TABLE notes(id TEXT PRIMARY KEY,
        title TEXT NOT NULL DEFAULT '', body TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL,
        deleted INTEGER NOT NULL DEFAULT 0, dirty INTEGER NOT NULL DEFAULT 1)'''));
      await v1.insert('notes', {'id': 'n', 'updated_at': nowUtc()});
      await v1.close();
      final d1 = await openGymDb(f1);
      await expectV9(d1);
      await d1.close();
      final fresh = await openGymDb(_tmp('fresh'));
      await expectV9(fresh);
      await fresh.close();
    });

    test('v6 -> v9 (gyms table already exists without kind)', () async {
      final file = _tmp('v6');
      final v6 = await openDatabase(
        file,
        version: 6,
        onCreate: (db, _) async {
          await db.execute('''CREATE TABLE gyms($owner, name TEXT NOT NULL DEFAULT '', lat REAL NOT NULL DEFAULT 0,
            lon REAL NOT NULL DEFAULT 0, radius_m REAL NOT NULL DEFAULT 150, $tail)''');
          await db.execute('''CREATE TABLE workouts($owner, name TEXT NOT NULL DEFAULT '', routine_id TEXT,
            date TEXT NOT NULL, day TEXT NOT NULL, status TEXT NOT NULL DEFAULT '', start_at TEXT, end_at TEXT,
            start_lat REAL, start_lon REAL, end_lat REAL, end_lon REAL, exercises TEXT NOT NULL DEFAULT '[]',
            estimated_min INTEGER, gym_id TEXT, gym_name TEXT, gym_lat REAL, gym_lon REAL,
            at_gym INTEGER NOT NULL DEFAULT 0, manual INTEGER NOT NULL DEFAULT 0,
            extra TEXT NOT NULL DEFAULT '{}', checkin TEXT, $tail)''');
          await db.execute('''CREATE TABLE routines($owner, name TEXT NOT NULL DEFAULT '', exercises TEXT NOT NULL DEFAULT '[]', $tail)''');
          await db.execute('CREATE TABLE food_products(barcode TEXT PRIMARY KEY, json TEXT NOT NULL, fetched_at TEXT NOT NULL)');
        },
      );
      await v6.insert('gyms', {'user_id': 'u', 'id': 'g', 'name': 'G', 'updated_at': '2026-01-01T00:00:00Z'});
      await v6.close();
      final db = await openGymDb(file);
      await expectV9(db);
      expect(Gym.fromRow((await db.query('gyms')).single).kind, 'gym');
      await db.close();
    });
  });

  group('repositories (database)', () {
    late Directory dir;

    setUpAll(() async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      dir = Directory.systemTemp.createTempSync('gb80repo_');
      await databaseFactory.setDatabasesPath(dir.path);
      SharedPreferences.setMockInitialValues({'server_url': 'http://gym.test'});
      Scope.uid = 'u80';
      Session.token = 'tok';
    });

    test('Home is created once, idempotently, with the fixed id; deleted Home is revived', () async {
      final a = await GymDb.instance.ensureHome();
      final b = await GymDb.instance.ensureHome();
      expect((a.id, b.id), (homeLocationId, homeLocationId));
      expect((await GymDb.instance.ofKind('home')), hasLength(1));
      await GymDb.instance.softDelete(a);
      expect(await GymDb.instance.ofKind('home'), isEmpty);
      final c = await GymDb.instance.ensureHome();
      expect(c.deleted, isFalse);
      expect(await GymDb.instance.ofKind('home'), hasLength(1));
      // another user gets their own Home
      Scope.uid = 'other80';
      expect((await GymDb.instance.ensureHome()).id, homeLocationId);
      expect(await GymDb.instance.ofKind('home'), hasLength(1));
      Scope.uid = 'u80';
    });

    test('MachineDb: per-location queries, kinds, copy, tombstones, scope', () async {
      final db = MachineDb.instance;
      final press = Machine(name: 'Chest press', locationId: 'gA', muscles: ['chest_mid']);
      final bike = Machine(name: 'Bike', kind: MachineKind.cardio, locationId: 'gA');
      final other = Machine(name: 'Chest press', locationId: 'gB');
      for (final m in [press, bike, other]) {
        await db.save(m);
      }
      expect((await db.atLocation('gA')).map((m) => m.name), ['Bike', 'Chest press']);
      expect((await db.atLocation('gA', kind: MachineKind.cardio)).map((m) => m.name), ['Bike']);
      expect(await db.atLocation('gB'), hasLength(1));
      expect(await db.atLocation(null), isEmpty);
      expect((await db.ofKind(MachineKind.cardio)).single.id, bike.id);
      expect((await db.findByName('gA', '  chest   PRESS ')), isNotNull);
      expect(await db.findByName('gB', 'Bike'), isNull);
      final copy = await db.copyToLocation(press, 'gC');
      expect((await db.atLocation('gC')).single.id, copy.id);
      expect(copy.id, isNot(press.id));
      expect((await db.byId(press.id))!.muscles, ['chest_mid']);
      await db.softDelete(press);
      expect((await db.atLocation('gA')).map((m) => m.name), ['Bike']);
      expect((await db.byId(press.id))!.deleted, isTrue);
      expect((await db.dirty()).length, greaterThanOrEqualTo(4));
      await db.markClean(await db.dirty());
      expect(await db.dirty(), isEmpty);
      Scope.uid = 'u80b';
      expect(await db.all(), isEmpty);
      Scope.uid = 'u80';
    });

    test('remote rows apply with last-write-wins', () async {
      final db = MachineDb.instance;
      final m = Machine(name: 'Local', locationId: 'gLWW');
      await db.save(m);
      final older = Machine.fromJson({..._j(m.toJson()), 'name': 'Old remote', 'updated_at': '2000-01-01T00:00:00Z'});
      expect(await db.applyRemote([older]), 0);
      expect((await db.byId(m.id))!.name, 'Local');
      final newer = Machine.fromJson({..._j(m.toJson()), 'name': 'New remote', 'updated_at': '2999-01-01T00:00:00Z', 'future': 'kept'});
      expect(await db.applyRemote([newer]), 1);
      final got = (await db.byId(m.id))!;
      expect((got.name, got.dirty, got.extra['future']), ('New remote', false, 'kept'));
      final dd = ExerciseDefDb.instance;
      final d = ExerciseDef(name: 'Local def');
      await dd.save(d);
      expect(await dd.applyRemote([ExerciseDef.fromJson({..._j(d.toJson()), 'name': 'x', 'updated_at': '2000-01-01T00:00:00Z'})]), 0);
      expect(await dd.applyRemote([ExerciseDef.fromJson({..._j(d.toJson()), 'name': 'Remote def', 'updated_at': '2999-01-01T00:00:00Z'})]), 1);
      expect((await dd.byId(d.id))!.name, 'Remote def');
    });

    test('ExerciseDefDb: per machine, per location, find, search from the database', () async {
      final mdb = MachineDb.instance, ddb = ExerciseDefDb.instance;
      final m1 = Machine(name: 'Rig One', locationId: 'gX'), m2 = Machine(name: 'Rig Two', locationId: 'gY');
      await mdb.save(m1);
      await mdb.save(m2);
      final a = ExerciseDef(name: 'Rig move A', machineId: m1.id, muscles: ['lats']);
      final b = ExerciseDef(name: 'Rig move B', machineId: m2.id);
      final c = ExerciseDef(name: 'Floor move C');
      for (final d in [a, b, c]) {
        await ddb.save(d);
      }
      expect((await ddb.forMachine(m1.id)).single.id, a.id);
      final atX = (await ddb.atLocation('gX')).map((d) => d.name);
      expect(atX, containsAll(['Rig move A', 'Floor move C']));
      expect(atX, isNot(contains('Rig move B')));
      expect((await ddb.findByName(' rig MOVE a '))!.id, a.id);
      final hits = await searchExerciseLibraryDb('rig two');
      expect(hits.first.name, 'Rig move B');
      expect(hits.first.machine!.id, m2.id);
      await ddb.softDelete(a);
      expect(await ddb.forMachine(m1.id), isEmpty);
    });
  });

  group('sync permissions and Api.sync', () {
    late Directory dir;

    setUpAll(() async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      dir = Directory.systemTemp.createTempSync('gb80sync_');
      await databaseFactory.setDatabasesPath(dir.path);
      Scope.uid = 'u80s';
      Session.token = 'tok';
    });

    setUp(() {
      SharedPreferences.setMockInitialValues({'server_url': 'http://gym.test'});
      SyncPermissions.store = MemoryPermissionStore();
    });
    tearDown(() => SyncPermissions.store = const PrefsPermissionStore());

    Future<Map<String, dynamic>> runSync(SyncPermissions perm, Map<String, dynamic> response) async {
      late Map<String, dynamic> body;
      final client = MockClient((r) async {
        body = jsonDecode(r.body) as Map<String, dynamic>;
        return http.Response(jsonEncode({'accepted': 0, 'server_time': '2026-10-07T10:00:00Z', ...response}), 200);
      });
      await http.runWithClient(() => Api.sync(permissions: perm), () => client);
      return body;
    }

    test('categories exist and default to OFF', () async {
      expect(syncCategories, containsAll([syncMachines, syncExerciseDefs]));
      expect(syncLabels[syncMachines], isNotNull);
      expect(syncLabels[syncExerciseDefs], isNotNull);
      expect(await SyncPermissions.isEnabled('machines'), isFalse);
      expect(await SyncPermissions.isEnabled('exercise_defs'), isFalse);
      expect((await SyncPermissions.load()).enabled, isEmpty);
      await SyncPermissions.setEnabled('machines', true);
      expect(await SyncPermissions.isEnabled('machines'), isTrue);
      expect(await SyncPermissions.isEnabled('exercise_defs'), isFalse);
    });

    test('OFF: nothing sent, remote rows ignored; ON: sent and applied', () async {
      final m = Machine(name: 'Sync me', locationId: 'g');
      final d = ExerciseDef(name: 'Sync def');
      await MachineDb.instance.save(m);
      await ExerciseDefDb.instance.save(d);
      final remote = {
        'machines': [Machine(id: 'rm1', name: 'Remote machine', updatedAt: '2999-01-01T00:00:00Z').toJson()],
        'exercise_defs': [ExerciseDef(id: 'rd1', name: 'Remote def', updatedAt: '2999-01-01T00:00:00Z').toJson()],
      };
      var body = await runSync(SyncPermissions.none, remote);
      expect(body.containsKey('machines') || body.containsKey('exercise_defs'), isFalse);
      expect(await MachineDb.instance.byId('rm1'), isNull);
      expect(await ExerciseDefDb.instance.byId('rd1'), isNull);
      expect((await MachineDb.instance.byId(m.id))!.dirty, isTrue); // untouched

      body = await runSync(const SyncPermissions({syncMachines}), remote);
      expect((body['machines'] as List).map((x) => (x as Map)['id']), contains(m.id));
      expect(body.containsKey('exercise_defs'), isFalse);
      expect((await MachineDb.instance.byId('rm1'))!.name, 'Remote machine');
      expect((await MachineDb.instance.byId(m.id))!.dirty, isFalse);
      expect(await ExerciseDefDb.instance.byId('rd1'), isNull);

      body = await runSync(const SyncPermissions({syncExerciseDefs}), remote);
      expect((body['exercise_defs'] as List).map((x) => (x as Map)['id']), contains(d.id));
      expect(body.containsKey('machines'), isFalse);
      expect((await ExerciseDefDb.instance.byId('rd1'))!.name, 'Remote def');
    });
  });

  group('legacy equipment migration', () {
    test('kind inference', () {
      expect(inferMachineKind('Treadmill'), MachineKind.cardio);
      expect(inferMachineKind('Stationary bike'), MachineKind.cardio);
      expect(inferMachineKind('Barbell'), MachineKind.freeWeights);
      expect(inferMachineKind('dumbbells'), MachineKind.freeWeights);
      expect(inferMachineKind('Bodyweight'), MachineKind.none);
      expect(inferMachineKind('Band'), MachineKind.none);
      expect(inferMachineKind('Cable'), MachineKind.bodyMachine);
      expect(inferMachineKind('Machine'), MachineKind.bodyMachine);
      expect(inferMachineKind('Hammer strength thing'), MachineKind.bodyMachine);
    });

    test('defaults per text', () {
      final db = machineFromLegacyText('Dumbbell', 'h');
      expect((db.kind, db.name, db.locationId), (MachineKind.freeWeights, 'Dumbbell', 'h'));
      expect(db.weight.customKg, isNotNull);
      final bb = machineFromLegacyText('Barbell', 'h');
      expect((bb.weight.stepKg, bb.weight.type), (2.5, WeightType.plateLoaded));
      final pd = machineFromLegacyText('Pec deck (chest fly)', 'h');
      expect(pd.muscles, contains('chest_mid'));
      final unk = machineFromLegacyText('Some Odd Rig', 'h');
      expect((unk.kind, unk.weight.stepKg, unk.weight.type), (MachineKind.bodyMachine, 5, WeightType.stack));
      final tm = machineFromLegacyText('treadmill', 'h');
      expect((tm.kind, tm.name), (MachineKind.cardio, 'treadmill'));
      expect(tm.cardio, isNotNull);
    });

    test('creates machines at the workout location (Home when none), links exercises, idempotent', () async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final dir = Directory.systemTemp.createTempSync('gb80mig_');
      await databaseFactory.setDatabasesPath(dir.path);
      SharedPreferences.setMockInitialValues({});
      Scope.uid = 'umig';
      final gym = Gym(name: 'Iron', lat: 1, lon: 2);
      await GymDb.instance.save(gym);
      Workout mk(String name, String? gymId, List<Exercise> ex) =>
          Workout.plan(name: name, now: DateTime(2026, 10, 1))
            ..gymId = gymId
            ..exercises = ex;
      final w1 = mk('At gym', gym.id, [
        Exercise(name: 'Bench', equipment: 'Barbell'),
        Exercise(name: 'Fly', equipment: 'barbell '), // same machine, other spelling
        Exercise(name: 'Curl', equipment: 'Dumbbell'),
        Exercise(name: 'Plank', equipment: ''),
      ]);
      final w2 = mk('No gym', null, [Exercise(name: 'Row', equipment: 'Barbell'), Exercise(name: 'Run', equipment: 'Treadmill', type: 'cardio')]);
      final w3 = mk('Ghost gym', 'deleted-gym', [Exercise(name: 'Press', equipment: 'Cable')]);
      for (final w in [w1, w2, w3]) {
        await WorkoutDb.instance.save(w);
      }
      final r = await migrateLegacyEquipment();
      expect((r.machinesCreated, r.exercisesLinked, r.workoutsChanged), (5, 6, 3));
      final home = await GymDb.instance.ensureHome();
      final atGym = await MachineDb.instance.atLocation(gym.id);
      final atHome = await MachineDb.instance.atLocation(home.id);
      expect(atGym.map((m) => m.name).toSet(), {'Barbell', 'Dumbbell'});
      expect(atHome.map((m) => m.name).toSet(), {'Barbell', 'Treadmill', 'Cable'});
      expect(atHome.firstWhere((m) => m.name == 'Treadmill').kind, MachineKind.cardio);
      final got = (await WorkoutDb.instance.byId(w1.id))!;
      expect(got.exercises[0].machineId, got.exercises[1].machineId);
      expect(got.exercises[0].machineId, atGym.firstWhere((m) => m.name == 'Barbell').id);
      expect(got.exercises[0].equipment, 'Barbell'); // legacy text kept
      expect(got.exercises[3].machineId, isNull);
      // second run: nothing changes
      final again = await migrateLegacyEquipment();
      expect((again.machinesCreated, again.exercisesLinked, again.workoutsChanged), (0, 0, 0));
      expect(await MachineDb.instance.all(), hasLength(5));
      // an existing machine at the location is reused
      final w4 = mk('Later', gym.id, [Exercise(name: 'Bench', equipment: 'Barbell')]);
      await WorkoutDb.instance.save(w4);
      final third = await migrateLegacyEquipment();
      expect((third.machinesCreated, third.exercisesLinked), (0, 1));
    });
  });

  group('haptic events', () {
    DateTime now = DateTime(2026);
    DateTime clock() => now;

    test('set bar events are on the allow-list with the right strengths', () {
      expect(Haptics.allowList[HapticEvent.setStep], HapticStrength.heavy);
      expect(Haptics.allowList[HapticEvent.setMove], HapticStrength.medium);
      expect(Haptics.allowList[HapticEvent.sectionChange], HapticStrength.heavy);
      final played = <HapticStrength>[];
      final h = Haptics(driver: (s) async => played.add(s), clock: clock);
      expect(h.fire(HapticEvent.setStep), isTrue);
      expect(h.fire(HapticEvent.setMove), isTrue);
      expect(h.fire(HapticEvent.sectionChange), isTrue);
      expect(played, [HapticStrength.heavy, HapticStrength.medium, HapticStrength.heavy]);
    });

    test('rate limit per event and the master switch', () {
      final played = <HapticStrength>[];
      final h = Haptics(driver: (s) async => played.add(s), clock: clock);
      now = DateTime(2026);
      expect(h.fire(HapticEvent.setStep), isTrue);
      now = now.add(const Duration(milliseconds: 5));
      expect(h.fire(HapticEvent.setStep), isFalse);
      expect(h.fire(HapticEvent.setMove), isTrue); // own clock
      now = now.add(const Duration(milliseconds: 100));
      expect(h.fire(HapticEvent.setStep), isTrue);
      h.enabled.value = false;
      expect(h.fire(HapticEvent.sectionChange), isFalse);
      expect(Haptics.timelineEvents, isNot(contains(HapticEvent.setStep)));
    });
  });

  test('WeightRules default', () {
    expect(const WeightRules().stepKg, 2.5);
  });
}
