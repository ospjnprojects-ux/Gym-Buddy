// 0.8.0 UI-A (ADDENDUM O): locations, machines library, the exercise creation
// flow, horizontal chip rows everywhere, units, machine / muscle chips and
// the set bars inside the exercise sheet. Clock-independent; no database
// (every screen takes a loader hook or swallows the missing DB).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_test/flutter_test.dart' as ft show testWidgets;
import 'package:gymbuddy/exercise_def.dart';
import 'package:gymbuddy/exercise_flow.dart';
import 'package:gymbuddy/gym.dart';
import 'package:gymbuddy/gyms_screen.dart';
import 'package:gymbuddy/h_chips.dart';
import 'package:gymbuddy/haptics.dart';
import 'package:gymbuddy/location_prefs.dart';
import 'package:gymbuddy/machine.dart';
import 'package:gymbuddy/machine_ui.dart';
import 'package:gymbuddy/machines_screen.dart';
import 'package:gymbuddy/presets/machine_presets.dart';
import 'package:gymbuddy/privacy_screen.dart';
import 'package:gymbuddy/screens.dart';
import 'package:gymbuddy/set_bars.dart';
import 'package:gymbuddy/sync_permissions.dart';
import 'package:gymbuddy/theme.dart';
import 'package:gymbuddy/units.dart';
import 'package:gymbuddy/workout_db.dart' show Suggestions;
import 'package:gymbuddy/workout_model.dart';
import 'package:gymbuddy/workout_sheet.dart';
import 'package:gymbuddy/workout_widgets.dart';

import 'settings_scroll.dart';
import 'test_support.dart';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' show databaseFactory, databaseFactoryFfiNoIsolate;

import 'today_golden_test.dart' show loadRealFonts;

// ------------------------------------------------------------------ data

final _home = Gym.home(updatedAt: '2026-10-01T00:00:00Z');
final _iron = Gym(id: 'iron', name: 'Iron Temple', lat: 28.6139, lon: 77.2090, updatedAt: '2026-10-01T00:00:00Z');

Machine _press() => Machine(
  id: 'm-press',
  name: 'Chest press machine',
  kind: MachineKind.bodyMachine,
  locationId: 'iron',
  description: 'Seated press forward for the chest.',
  muscles: ['chest_mid', 'triceps', 'delts_front'],
  weight: MachineWeight(stepKg: 4, minKg: 8, maxKg: 96),
  settingsNote: 'Seat 4, handles wide',
  updatedAt: '2026-10-01T00:00:00Z',
);

Machine _bike() => Machine(
  id: 'm-bike',
  name: 'Spin bike',
  kind: MachineKind.cardio,
  locationId: 'iron',
  muscles: ['cardio', 'quads'],
  cardio: CardioSteps(speedStep: 0.2, inclineStep: 1),
  updatedAt: '2026-10-01T00:00:00Z',
);

Machine _dumbbells() => Machine(
  id: 'm-db',
  name: 'Dumbbells',
  kind: MachineKind.freeWeights,
  locationId: _home.id,
  muscles: ['biceps'],
  weight: MachineWeight(stepKg: 2, type: WeightType.free),
  updatedAt: '2026-10-01T00:00:00Z',
);

ExerciseDef _myDef() => ExerciseDef(
  id: 'def-1',
  name: 'Paused chest press',
  machineId: 'm-press',
  muscles: ['chest_mid', 'triceps'],
  description: 'Two second pause at the chest.',
  updatedAt: '2026-10-01T00:00:00Z',
);

FlowData _flowData() => (defs: [_myDef()], machines: [_press(), _bike(), _dumbbells()], locations: [_home, _iron]);

Future<void> _phone(WidgetTester tester, {double height = 900}) async {
  tester.view.physicalSize = Size(412 * 2.5, height * 2.5);
  tester.view.devicePixelRatio = 2.5;
  addTearDown(tester.view.reset);
}

/// Opens [open] from a button in a plain app (light or dark).
Future<void> _open(
  WidgetTester tester,
  Future<void> Function(BuildContext) open, {
  Brightness b = Brightness.light,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: appTheme(b),
      home: Builder(
        builder: (c) => Scaffold(
          body: Center(
            child: TextButton(onPressed: () => open(c), child: const Text('open')),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

/// Scrolls [f] into view (chip rows scroll sideways) and taps it. A little
/// real time passes afterwards so a save to the database can finish.
Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await _real(tester, () => tester.tap(f));
}

/// Taps a save/create button and waits (real time, polling) until that button
/// is gone: the sheet closes only after the database save finished, so this does
/// not depend on how fast the machine is. Fails after 30 s.
Future<void> _save(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  // The tap runs in real time so the database work it starts can finish.
  await tester.runAsync(() => tester.tap(f));
  final end = DateTime.now().add(const Duration(seconds: 30));
  while (f.evaluate().isNotEmpty && DateTime.now().isBefore(end)) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpAndSettle();
}

/// Runs [action] in real time (database I/O started by it can finish), then
/// settles the frames.
Future<void> _real(WidgetTester tester, Future<void> Function() action) async {
  await tester.runAsync(() async {
    await action();
    await Future<void>.delayed(const Duration(milliseconds: 60));
  });
  await tester.pumpAndSettle();
}

class _RecordingHaptics extends Haptics {
  _RecordingHaptics() : super(driver: (_) async {}, clock: _tick);
  static DateTime _t = DateTime(2026);
  static DateTime _tick() => _t = _t.add(const Duration(seconds: 1));
  final events = <HapticEvent>[];

  @override
  bool fire(HapticEvent e) {
    final ok = super.fire(e);
    if (ok) events.add(e);
    return ok;
  }
}

void main() {
  // A real database without a background isolate: its calls finish inside
  // fake-async widget tests (the screens save what they edit).
  setUpAll(() => databaseFactory = databaseFactoryFfiNoIsolate);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    UnitSetting.unit.value = WeightUnit.kg;
    LocationPrefs.yogaAtHome.value = true;
  });

  // -------------------------------------------------------------- chip rows

  group('horizontal chip rows', () {
    testWidgets('one row that scrolls sideways (no wrapping), fades only where chips hide', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 300,
              child: HChips(
                children: [for (var i = 0; i < 12; i++) ChoiceChip(label: Text('Chip $i'), selected: i == 0)],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final ys = {for (var i = 0; i < 12; i++) tester.getTopLeft(find.text('Chip $i')).dy};
      expect(ys, hasLength(1)); // a single row
      expect(tester.getTopLeft(find.text('Chip 11')).dx, greaterThan(300)); // beyond the edge
      final before = tester.getTopLeft(find.text('Chip 0')).dx;
      await tester.drag(find.byType(HChips), const Offset(-400, 0));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('Chip 0')).dx, lessThan(before)); // it scrolled
      expect(find.byType(ShaderMask), findsOneWidget);
    });

    test('no Wrap-style chip group is left in lib/ (audit)', () {
      // Allowed: non-chip layouts (photo thumbnails, number fields, the colour /
      // icon grids, info lines, two text buttons) and the unwired game UI.
      const allowed = {
        'checkin_flow.dart': 1, // photo thumbnails
        'guided_capture.dart': 1, // nutrient number fields
        'session_style.dart': 2, // colour swatch grid + icon grid
        'day_bars.dart': 1, // the meta info line (time, place)
        'hero.dart': 1, // two text buttons
        'celebration.dart': 1, // game engine UI, unwired since 0.7.3
        'graph_card.dart': 1, // the Progress graphs' colour key (a legend, not chips; 0.8.2)
      };
      final found = <String, int>{};
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.dart')) continue;
        final n = RegExp(r'\bWrap\(').allMatches(f.readAsStringSync()).length;
        if (n > 0) found[f.uri.pathSegments.last] = n;
      }
      expect(found, allowed);
    });
  });

  // ------------------------------------------------------------- muscles

  testWidgets('muscle picker: grouped rows, single muscles and whole groups', (tester) async {
    var sel = <String>{};
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (c, set) => SingleChildScrollView(
              child: MusclePicker(selected: sel, onChanged: (s) => set(() => sel = s)),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('muscle-lats')));
    await tester.pump();
    expect(sel, {'lats'});
    await tester.tap(find.byKey(const ValueKey('muscle-group-legs')));
    await tester.pump();
    expect(sel, {'lats', 'quads', 'hamstrings', 'glutes', 'adductors', 'abductors', 'hip_flexors', 'calves'});
    await tester.tap(find.byKey(const ValueKey('muscle-group-legs'))); // all picked: clears the group
    await tester.pump();
    expect(sel, {'lats'});
    // Each group is one row: Upper chest and Lower chest share a line.
    expect(tester.getTopLeft(find.text('Upper chest')).dy, tester.getTopLeft(find.text('Lower chest')).dy);
  });

  // ---------------------------------------------------------- summaries

  test('machine summaries are in the user unit', () {
    final m = _press();
    expect(machineWeightSummary(m, WeightUnit.kg), 'Weight stack - step 4 kg - 8 to 96 kg');
    expect(machineWeightSummary(m, WeightUnit.lb), 'Weight stack - step 8.8 lb - 17.6 to 211.6 lb');
    expect(machineWeightSummary(_bike(), WeightUnit.kg), 'Speed step 0.2 km/h - incline step 1 %');
    expect(weightChoicesPreview(m.rules, WeightUnit.kg), '8, 12, 16, 20, 24 ... 96 kg');
    final custom = Machine(weight: MachineWeight(customKg: [5, 9, 14, 18]));
    expect(machineWeightSummary(custom, WeightUnit.kg), 'Weight stack - 4 set weights 5 to 18 kg');
  });

  // ------------------------------------------------------- machine editor

  group('machine editor', () {
    testWidgets('new equipment: name, kind chips, muscles, steps typed in lb are stored in kg', (tester) async {
      await _phone(tester, height: 1400);
      UnitSetting.unit.value = WeightUnit.lb;
      Machine? saved;
      await _open(
        tester,
        (c) async => saved = await showMachineEditor(c, locationId: 'iron', locations: [_home, _iron]),
      );
      expect(find.text('New equipment'), findsOneWidget);
      // The save button waits for a name.
      expect(tester.widget<FilledButton>(find.byKey(const ValueKey('machine-save'))).onPressed, isNull);
      await tester.enterText(find.byKey(const ValueKey('machine-name')), 'Pec deck');
      await tester.pump();
      await _tap(tester, find.byKey(const ValueKey('muscle-chest_mid')));
      await tester.enterText(find.byKey(const ValueKey('machine-step')), '10');
      await tester.enterText(find.byKey(const ValueKey('machine-min')), '20');
      await tester.enterText(find.byKey(const ValueKey('machine-max')), '200');
      await tester.pump();
      expect(find.textContaining('Set bars step through 20, 30, 40'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('machine-max')), '10');
      await tester.pump();
      expect(find.text('Max is below min'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('machine-max')), '200');
      await tester.enterText(find.byKey(const ValueKey('machine-note')), 'Seat 3');
      await _tap(tester, find.byKey(const ValueKey('machine-icon-bolt')));
      await _save(tester, find.byKey(const ValueKey('machine-save')));
      final m = saved!;
      expect(
        (m.name, m.kind, m.locationId, m.icon, m.settingsNote),
        ('Pec deck', MachineKind.bodyMachine, 'iron', 'bolt', 'Seat 3'),
      );
      expect(m.muscles, ['chest_mid']);
      expect(m.weight.stepKg, closeTo(4.5359, 1e-3)); // 10 lb
      expect(m.weight.minKg, closeTo(9.0718, 1e-3));
      expect(m.weight.maxKg, closeTo(90.718, 1e-2));
    });

    testWidgets('cardio kind: speed / incline steps instead of weights; custom stack list', (tester) async {
      await _phone(tester, height: 1400);
      Machine? saved;
      await _open(tester, (c) async => saved = await showMachineEditor(c, locations: const []));
      await tester.enterText(find.byKey(const ValueKey('machine-name')), 'Old stack');
      await tester.enterText(find.byKey(const ValueKey('machine-custom')), '5 9 14 18,5');
      await tester.pump();
      expect(find.textContaining('5, 9, 14, 18.5 kg'), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('machine-kind-cardio')));
      expect(find.byKey(const ValueKey('machine-step')), findsNothing);
      expect(find.byKey(const ValueKey('machine-speed-step')), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('machine-speed-step')), '0.5');
      await _save(tester, find.byKey(const ValueKey('machine-save')));
      expect(saved!.kind, MachineKind.cardio);
      expect(saved!.cardio!.speedStep, 0.5);
      expect(saved!.muscles, ['cardio']);
    });

    testWidgets('editing offers Copy to another location', (tester) async {
      await _phone(tester, height: 1400);
      await _open(tester, (c) => showMachineEditor(c, initial: _press(), locations: [_home, _iron]));
      expect(find.text('Edit equipment'), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('machine-copy')));
      expect(find.byKey(ValueKey('copy-to-${_home.id}')), findsOneWidget);
      expect(find.byKey(const ValueKey('copy-to-iron')), findsNothing); // not where it already is
    });

    testWidgets('presets picker: kind and body-part chips narrow the list', (tester) async {
      await _phone(tester);
      Object? picked;
      await _open(tester, (c) async => picked = await showMachinePresetPicker(c));
      await _tap(tester, find.byKey(const ValueKey('preset-kind-cardio')));
      expect(find.byKey(const ValueKey('machine-preset-air_bike')), findsOneWidget); // first by name
      await _tap(tester, find.byKey(const ValueKey('preset-kind-body_machine')));
      expect(find.byKey(const ValueKey('machine-preset-air_bike')), findsNothing);
      await tester.enterText(find.byKey(const ValueKey('machine-preset-search')), 'chest press');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('machine-preset-chest_press')), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('preset-group-legs'))); // body part
      expect(find.byKey(const ValueKey('machine-preset-chest_press')), findsNothing);
      await _tap(tester, find.byKey(const ValueKey('preset-group-legs')));
      await _tap(tester, find.byKey(const ValueKey('preset-kind-cardio')));
      await tester.enterText(find.byKey(const ValueKey('machine-preset-search')), 'tread');
      await tester.pumpAndSettle();
      await _tap(tester, find.byKey(const ValueKey('machine-preset-treadmill')));
      expect((picked as dynamic).name, 'Treadmill');
    });
  });

  // ------------------------------------------------------ machines screen

  testWidgets('machines screen: grouped by location, search and kind filters, hold-drag delete with Undo', (
    tester,
  ) async {
    await _phone(tester);
    final machines = [_press(), _bike(), _dumbbells()];
    await tester.pumpWidget(
      MaterialApp(home: MachinesScreen(loader: () async => (machines: machines, locations: [_home, _iron]))),
    );
    await tester.pumpAndSettle();
    expect(find.text('Chest press machine'), findsOneWidget);
    expect(find.text('Weight stack - step 4 kg - 8 to 96 kg'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Dumbbells')).dy,
      lessThan(tester.getTopLeft(find.text('Spin bike')).dy),
    ); // Home first
    await tester.enterText(find.byKey(const ValueKey('machines-search')), 'chest');
    await tester.pumpAndSettle();
    expect(find.text('Spin bike'), findsNothing);
    expect(find.text('Chest press machine'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('machines-search')), '');
    await _tap(tester, find.byKey(const ValueKey('machines-kind-cardio')));
    expect(find.text('Chest press machine'), findsNothing);
    expect(find.text('Spin bike'), findsOneWidget);
    await _tap(tester, find.byKey(const ValueKey('machines-kind-cardio')));
    // Hold-drag to the bin at the top.
    final g = await tester.startGesture(tester.getCenter(find.text('Spin bike')));
    await tester.pump(const Duration(milliseconds: 700));
    await g.moveBy(const Offset(0, -20));
    await tester.pump(const Duration(milliseconds: 300));
    await g.moveTo(tester.getCenter(find.byKey(const ValueKey('dustbin'))));
    await tester.pump();
    await tester.runAsync(() => g.up()); // real time: the delete saves to the database
    await settleReal(tester, done: () => find.text('Spin bike').evaluate().isEmpty);
    await tester.pumpAndSettle(); // the Undo snackbar slides in
    expect(find.text('Spin bike'), findsNothing);
    expect(machines[1].deleted, isTrue); // a tombstone (syncs as deleted)
    expect(find.text('UNDO'), findsOneWidget);
    await tester.runAsync(() => tester.tap(find.text('UNDO')));
    await settleReal(tester, done: () => find.text('Spin bike').evaluate().isNotEmpty);
    expect(find.text('Spin bike'), findsOneWidget);
    // The Undo snackbar was shown in real time: let its timer run out.
    // (its real 4 s timer must fire before the test ends; waiting longer is always safe)
    await settleReal(tester, minimum: const Duration(seconds: 6));
    await tester.pumpAndSettle();
  });

  // ------------------------------------------------------------ locations

  testWidgets('locations: Home first (no coordinates, not deletable), gyms with radius and machine counts', (
    tester,
  ) async {
    await _phone(tester);
    await tester.pumpWidget(
      MaterialApp(home: LocationsScreen(loader: () async => (locations: [_home, _iron], machineCounts: {'iron': 2}))),
    );
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('Home')).dy, lessThan(tester.getTopLeft(find.text('Iron Temple')).dy));
    expect(find.textContaining('no coordinates needed'), findsOneWidget);
    expect(find.textContaining('150 m around 28.613900, 77.209000'), findsOneWidget);
    expect(find.text('2 machines'), findsOneWidget);
    expect(find.byKey(const ValueKey('yoga-home-default')), findsOneWidget);
    // Home cannot be picked up for the bin.
    final g = await tester.startGesture(tester.getCenter(find.text('Home')));
    await tester.pump(const Duration(milliseconds: 700));
    await g.moveBy(const Offset(0, -20));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('dustbin')), findsNothing);
    await g.up();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('yoga-home-default')));
    await tester.pumpAndSettle();
    expect(LocationPrefs.yogaAtHome.value, isFalse);
  });

  testWidgets('location editor: Home / other need no coordinates, a gym does; radius stepper', (tester) async {
    await _phone(tester);
    Gym? g;
    await _open(tester, (c) async => g = await showGymEditor(c));
    await tester.enterText(find.byType(TextField).first, 'Park');
    await tester.pump();
    final save = find.ancestor(
      of: find.text('Save gym'),
      matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
    );
    expect(tester.widget<ButtonStyleButton>(save).onPressed, isNull); // a gym needs coordinates
    await _tap(tester, find.byKey(const ValueKey('location-kind-other')));
    await _save(tester, find.text('Save location'));
    expect((g!.name, g!.kind, g!.lat, g!.lon), ('Park', gymKindOther, 0.0, 0.0));
  });

  test('yoga-only workouts default to Home; Home never counts as at the gym', () {
    final yoga = Workout.plan(name: 'Flow', now: DateTime(2026, 10, 7, 8))
      ..exercises = [Exercise(type: typeYoga, name: 'Tree pose', yoga: YogaBlock())];
    expect(defaultLocationFor(yoga, yogaAtHome: true, home: _home), same(_home));
    expect(defaultLocationFor(yoga, yogaAtHome: false, home: _home), isNull);
    final mixed = Workout.plan(name: 'Mixed', now: DateTime(2026, 10, 7, 8))
      ..exercises = [Exercise(type: typeYoga, name: 'Tree pose', yoga: YogaBlock()), Exercise(name: 'Squat')];
    expect(defaultLocationFor(mixed, yogaAtHome: true, home: _home), isNull);
    final placed = Workout.plan(name: 'Flow', now: DateTime(2026, 10, 7, 8), gym: _iron)..exercises = yoga.exercises;
    expect(defaultLocationFor(placed, yogaAtHome: true, home: _home), isNull);
    final manual = Workout.plan(name: 'x', now: DateTime(2026, 10, 7, 8))..manual = true;
    manual.setGym(_home);
    expect(manual.atGym, isFalse);
    manual.setGym(_iron);
    expect(manual.atGym, isTrue);
  });

  // --------------------------------------------------------- exercise flow

  group('exercise flow', () {
    late _RecordingHaptics rec;
    late Haptics old;
    setUp(() {
      rec = _RecordingHaptics();
      old = Haptics.debugReplace(rec);
    });
    tearDown(() => Haptics.debugReplace(old));

    testWidgets('search first: my definition with its machine and saved settings, then the set bars', (tester) async {
      await _phone(tester);
      Exercise? out;
      await _open(
        tester,
        (c) async => out = await showExerciseFlow(c, locationId: 'iron', loader: () async => _flowData()),
      );
      expect(find.text('Add exercise'), findsOneWidget);
      expect(find.text('At Iron Temple'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('flow-search')), 'paused');
      await tester.pumpAndSettle();
      expect(find.text('Mine'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('flow-hit-Paused chest press')));
      await tester.pumpAndSettle();
      expect(rec.events, [HapticEvent.sectionChange]); // the step change is the only vibration
      final bars = tester.widget<SetBarsEditor>(find.byType(SetBarsEditor));
      expect((bars.rules.stepKg, bars.rules.minKg, bars.rules.maxKg), (4.0, 8.0, 96.0));
      expect(bars.unit, WeightUnit.kg);
      expect(bars.sets.first.weightKg, 8); // starts at the machine's first weight
      expect(find.text('Seat 4, handles wide'), findsOneWidget); // its saved settings
      expect(find.text('Step 4 kg'), findsOneWidget);
      bars.onChanged([SetEntry(reps: 12, weightKg: 40), SetEntry(reps: 10, weightKg: 44)]);
      await tester.pump();
      await _save(tester, find.byKey(const ValueKey('flow-save')));
      expect(
        (out!.name, out!.defId, out!.machineId, out!.equipment),
        ('Paused chest press', 'def-1', 'm-press', 'Chest press machine'),
      );
      expect(out!.muscles, ['chest_mid', 'triceps']);
      expect([for (final s in out!.setList) (s.reps, s.weightKg)], [(12, 40.0), (10, 44.0)]);
    });

    testWidgets('picking a preset loads the last weights; filter chips narrow by kind and muscle group', (
      tester,
    ) async {
      await _phone(tester);
      final last = Exercise(
        name: 'Lat Pulldown',
        setList: [SetEntry(reps: 8, weightKg: 50), SetEntry(reps: 8, weightKg: 55)],
      );
      Exercise? out;
      await _open(
        tester,
        (c) async => out = await showExerciseFlow(
          c,
          locationId: 'iron',
          suggestions: Suggestions(const ['Lat Pulldown'], const [], {'lat pulldown': last}),
          loader: () async => _flowData(),
        ),
      );
      await _tap(tester, find.byKey(const ValueKey('flow-filter-cardio')));
      expect(find.byKey(const ValueKey('flow-hit-Lat Pulldown')), findsNothing);
      await _tap(tester, find.byKey(const ValueKey('flow-filter-cardio')));
      await _tap(tester, find.byKey(const ValueKey('flow-filter-back')));
      await tester.enterText(find.byKey(const ValueKey('flow-search')), 'pulldown');
      await tester.pumpAndSettle();
      expect(find.textContaining('last 8 x 50 / 55 kg'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('flow-hit-Lat Pulldown')));
      await tester.pumpAndSettle();
      await _save(tester, find.byKey(const ValueKey('flow-save')));
      expect(out!.defId, isNull); // a preset is not stored as a definition
      expect([for (final s in out!.setList) s.weightKg], [50, 55]);
      // Its usual machine joins this location's list (the list grows while working out).
      expect(out!.equipment, machinePresetByKey('lat_pulldown')!.name);
      expect(out!.machineId, isNotNull);
    });

    testWidgets('no match -> create new: equipment, muscles, name, sets; saved as a definition', (tester) async {
      await _phone(tester);
      Exercise? out;
      await _open(
        tester,
        (c) async => out = await showExerciseFlow(c, locationId: 'iron', loader: () async => _flowData()),
      );
      await tester.enterText(find.byKey(const ValueKey('flow-search')), 'zottman twist');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('flow-create-query')));
      await tester.pumpAndSettle();
      expect(find.text('New exercise - step 1 of 3'), findsOneWidget);
      // Only the location's strength equipment; Next waits for a choice.
      expect(find.byKey(const ValueKey('flow-machine-m-press')), findsOneWidget);
      expect(find.byKey(const ValueKey('flow-machine-m-bike')), findsNothing);
      expect(find.byKey(const ValueKey('flow-machine-m-db')), findsNothing); // lives at Home
      expect(tester.widget<FilledButton>(find.byKey(const ValueKey('flow-next'))).onPressed, isNull);
      await _tap(tester, find.byKey(const ValueKey('flow-machine-m-press')));
      expect(find.byKey(const ValueKey('flow-machine-card')), findsOneWidget); // saved settings shown
      expect(find.textContaining('My settings: Seat 4'), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('flow-next')));
      expect(find.text('New exercise - step 2 of 3'), findsOneWidget);
      // Muscles start from the machine's; add biceps.
      expect(tester.widget<FilterChip>(find.byKey(const ValueKey('muscle-chest_mid'))).selected, isTrue);
      await _tap(tester, find.byKey(const ValueKey('muscle-biceps')));
      await _tap(tester, find.byKey(const ValueKey('flow-next')));
      expect(find.text('New exercise - step 3 of 3'), findsOneWidget);
      expect(find.text('Zottman twist'), findsOneWidget); // the query became the name
      await tester.enterText(find.byKey(const ValueKey('description-field')), 'Slow on the way down');
      await _tap(tester, find.byKey(const ValueKey('flow-next')));
      expect(find.byType(SetBarsEditor), findsOneWidget);
      await _save(tester, find.byKey(const ValueKey('flow-save')));
      final e = out!;
      expect((e.name, e.machineId, e.description), ('Zottman twist', 'm-press', 'Slow on the way down'));
      expect(e.defId, isNotNull);
      expect(e.muscles, ['chest_mid', 'delts_front', 'biceps', 'triceps']);
      expect(rec.events.where((x) => x != HapticEvent.sectionChange), isEmpty); // taps are silent
      expect(rec.events.length, 4); // one per step
    });

    testWidgets('cardio + back: the kind-only path and the machine speed steps', (tester) async {
      await _phone(tester);
      Exercise? out;
      await _open(
        tester,
        (c) async => out = await showExerciseFlow(c, locationId: 'iron', loader: () async => _flowData()),
      );
      await _tap(tester, find.byKey(const ValueKey('flow-create')));
      await _tap(tester, find.text('Cardio'));
      expect(find.byKey(const ValueKey('flow-machine-m-bike')), findsOneWidget);
      expect(find.byKey(const ValueKey('flow-machine-m-press')), findsNothing);
      await _tap(tester, find.byKey(const ValueKey('flow-machine-m-bike')));
      await _tap(tester, find.byKey(const ValueKey('flow-next')));
      await _tap(tester, find.byKey(const ValueKey('flow-back'))); // back to equipment
      expect(find.text('New exercise - step 1 of 3'), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('flow-next')));
      await _tap(tester, find.byKey(const ValueKey('flow-next')));
      await tester.enterText(find.byKey(const ValueKey('flow-name')), 'Hill ride');
      await tester.pump();
      await _tap(tester, find.byKey(const ValueKey('flow-next')));
      expect(find.text('Speed'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.add).at(1)); // speed +
      await tester.pump();
      expect(find.text('0.2 km/h'), findsOneWidget); // the machine's 0.2 step
      await _save(tester, find.byKey(const ValueKey('flow-save')));
      expect((out!.isCardio, out!.machineId, out!.cardio.speedKmh), (true, 'm-bike', 0.2));
    });

    testWidgets('New equipment inside the flow grows the location list', (tester) async {
      await _phone(tester, height: 1400);
      await _open(tester, (c) => showExerciseFlow(c, locationId: 'iron', loader: () async => _flowData()));
      await _tap(tester, find.byKey(const ValueKey('flow-create')));
      await _tap(tester, find.byKey(const ValueKey('flow-new-machine')));
      expect(find.text('New equipment at Iron Temple'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('machine-name')), 'Hack squat');
      await tester.pump();
      await _save(tester, find.byKey(const ValueKey('machine-save')));
      expect(find.text('Hack squat'), findsWidgets); // now a chip, selected
      expect(find.byKey(const ValueKey('flow-machine-card')), findsOneWidget);
    });
  });

  // ------------------------------------------------------ exercise sheet

  testWidgets('edit sheet: machine chips, the machine rules feed the set bars, muscles editor', (tester) async {
    await _phone(tester, height: 1400);
    final press = _press();
    Exercise? out;
    await _open(
      tester,
      (c) async => out = await showExerciseSheet(
        c,
        initial: Exercise(name: 'Bench', weightKg: 40, reps: 10, sets: 3),
        suggestions: Suggestions.empty,
        locationId: 'iron',
        machines: [press, _bike(), _dumbbells()],
      ),
    );
    expect(find.text('Edit exercise'), findsOneWidget);
    expect(find.byKey(const ValueKey('sheet-machine-m-bike')), findsNothing); // cardio: not for strength
    expect(tester.widget<SetBarsEditor>(find.byType(SetBarsEditor)).rules.stepKg, 2.5);
    await _tap(tester, find.byKey(const ValueKey('sheet-machine-m-press')));
    expect(tester.widget<SetBarsEditor>(find.byType(SetBarsEditor)).rules.stepKg, 4);
    expect(find.text('Weight stack - step 4 kg - 8 to 96 kg  -  Seat 4, handles wide'), findsOneWidget);
    await _tap(tester, find.byKey(const ValueKey('edit-muscles')));
    await _tap(tester, find.byKey(const ValueKey('muscle-abs')));
    await _tap(tester, find.byKey(const ValueKey('muscles-done')));
    await _save(tester, find.byKey(const ValueKey('exercise-save')));
    expect((out!.machineId, out!.equipment), ('m-press', 'Chest press machine'));
    expect(out!.muscles, ['chest_mid', 'delts_front', 'triceps', 'abs']);
  });

  testWidgets('step chip without a machine cycles common steps (in lb when chosen)', (tester) async {
    await _phone(tester, height: 1400);
    UnitSetting.unit.value = WeightUnit.lb;
    await _open(
      tester,
      (c) => showExerciseSheet(
        c,
        initial: Exercise(name: 'Curl'),
        suggestions: Suggestions.empty,
        machines: const [],
      ),
    );
    expect(tester.widget<SetBarsEditor>(find.byType(SetBarsEditor)).unit, WeightUnit.lb);
    await _tap(tester, find.byKey(const ValueKey('sheet-step')));
    expect(find.text('Step 1 lb'), findsOneWidget);
    await _tap(tester, find.byKey(const ValueKey('sheet-step')));
    expect(find.text('Step 2.5 lb'), findsOneWidget);
  });

  // --------------------------------------------------- cards, units, privacy

  testWidgets('exercise cards show a machine chip and muscle chips; weights follow the unit', (tester) async {
    await _phone(tester);
    final items = [
      Exercise(
        name: 'Bench',
        equipment: 'Chest press machine',
        machineId: 'm-press',
        muscles: ['chest_mid', 'triceps'],
        weightKg: 60,
        reps: 8,
        sets: 3,
      ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ExerciseList(items: items, save: () async {}),
        ),
      ),
    );
    expect(find.text('1. Bench'), findsOneWidget); // the machine is its own chip
    expect(find.byKey(ValueKey('machine-chip-${items.first.id}')), findsOneWidget);
    expect(find.text('Mid chest'), findsOneWidget);
    expect(find.text('8x3 @ 60kg'), findsOneWidget);
    UnitSetting.unit.value = WeightUnit.lb;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ExerciseList(key: UniqueKey(), items: items, save: () async {}),
        ),
      ),
    );
    expect(find.text('8x3 @ 132.3lb'), findsOneWidget);
  });

  testWidgets('settings: units switch, Locations and Machines entries', (tester) async {
    phoneView(tester); // 0.17.0: scrolls to the rows (Training section)
    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await tester.pumpAndSettle();
    await scrollToSetting(tester, 'settings-machines');
    expect(find.byKey(const ValueKey('settings-locations')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-machines')), findsOneWidget);
    await scrollToSetting(tester, 'units-switch');
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('units-switch')), matching: find.text('lb')));
    await tester.pumpAndSettle();
    expect(UnitSetting.unit.value, WeightUnit.lb);
    expect(find.text('Weights are shown and typed in pounds'), findsOneWidget);
    expect(formatWeight(60), '132.3lb');
  });

  testWidgets('privacy lists machines and the exercise library as local-only switches (off)', (tester) async {
    SyncPermissions.store = MemoryPermissionStore();
    tester.view.physicalSize = const Size(1080, 5000);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: PrivacyScreen()));
    await tester.pumpAndSettle();
    for (final k in [syncMachines, syncExerciseDefs]) {
      expect(tester.widget<SwitchListTile>(find.byKey(ValueKey('perm-$k'))).value, isFalse);
    }
    expect(find.byKey(const ValueKey('privacy-local-only')), findsOneWidget);
  });

  // ---------------------------------------------------------------- goldens

  group('goldens', () {
    setUpAll(loadRealFonts);
    // Real (blurred) shadows as on a phone, restored before the test ends.
    void testWidgets(String name, Future<void> Function(WidgetTester) body) => ft.testWidgets(name, (tester) async {
      debugDisableShadows = false;
      try {
        await body(tester);
      } finally {
        debugDisableShadows = true;
      }
    });

    Future<void> golden(WidgetTester tester, String name) =>
        expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/$name.png'));

    for (final b in Brightness.values) {
      final dark = b == Brightness.dark;
      testWidgets('machine editor ${b.name}', (tester) async {
        await _phone(tester, height: 1500);
        await _open(
          tester,
          (c) => showMachineEditor(c, initial: _press(), locations: [_home, _iron], tagCount: () async => dark ? 2 : 0),
          b: b,
        );
        await golden(tester, dark ? 'machine_editor_dark' : 'machine_editor');
      });
    }

    testWidgets('flow: search', (tester) async {
      await _phone(tester);
      await _open(tester, (c) => showExerciseFlow(c, locationId: 'iron', loader: () async => _flowData()));
      await tester.enterText(find.byKey(const ValueKey('flow-search')), 'chest');
      await tester.pumpAndSettle();
      await golden(tester, 'flow_search');
    });

    testWidgets('flow: equipment (machine chosen)', (tester) async {
      await _phone(tester);
      await _open(tester, (c) => showExerciseFlow(c, locationId: 'iron', loader: () async => _flowData()));
      await _tap(tester, find.byKey(const ValueKey('flow-create')));
      await _tap(tester, find.byKey(const ValueKey('flow-machine-m-press')));
      await golden(tester, 'flow_equipment');
    });

    testWidgets('flow: muscles dark', (tester) async {
      await _phone(tester);
      await _open(
        tester,
        (c) => showExerciseFlow(c, locationId: 'iron', loader: () async => _flowData()),
        b: Brightness.dark,
      );
      await _tap(tester, find.byKey(const ValueKey('flow-create')));
      await _tap(tester, find.byKey(const ValueKey('flow-machine-m-press')));
      await _tap(tester, find.byKey(const ValueKey('flow-next')));
      await golden(tester, 'flow_muscles_dark');
    });

    testWidgets('flow: name', (tester) async {
      await _phone(tester);
      await _open(tester, (c) => showExerciseFlow(c, locationId: 'iron', loader: () async => _flowData()));
      await tester.enterText(find.byKey(const ValueKey('flow-search')), 'zottman curl');
      await tester.pumpAndSettle();
      await _tap(tester, find.byKey(const ValueKey('flow-create-query')));
      await _tap(tester, find.byKey(const ValueKey('flow-kind-free_weights')));
      await _tap(tester, find.byKey(const ValueKey('flow-next')));
      await _tap(tester, find.byKey(const ValueKey('muscle-biceps')));
      await _tap(tester, find.byKey(const ValueKey('muscle-forearms')));
      await _tap(tester, find.byKey(const ValueKey('flow-next')));
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await golden(tester, 'flow_name');
    });

    testWidgets('locations and machines', (tester) async {
      await _phone(tester);
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: appTheme(Brightness.light),
          home: LocationsScreen(
            loader: () async => (locations: [_home, _iron], machineCounts: {'iron': 2, _home.id: 1}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await golden(tester, 'locations');
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: appTheme(Brightness.dark),
          darkTheme: appTheme(Brightness.dark),
          home: MachinesScreen(
            loader: () async => (machines: [_press(), _bike(), _dumbbells()], locations: [_home, _iron]),
            tagCounts: () async => {'m-press': 2, 'm-bike': 1},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await golden(tester, 'machines_dark');
    });

    testWidgets('chip rows: check-in add actions and day-mark reasons scroll, never wrap', (tester) async {
      await _phone(tester, height: 420);
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: appTheme(Brightness.light),
          home: Scaffold(
            body: ListView(
              padding: const EdgeInsets.symmetric(vertical: 16),
              children: [
                const Padding(padding: EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text('Kinds')),
                HChips(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  children: [
                    for (final k in MachineKind.values)
                      FilterChip(
                        avatar: Icon(machineKindIcon(k), size: 18),
                        label: Text(k.label),
                        selected: k == MachineKind.freeWeights,
                        showCheckmark: false,
                        onSelected: (_) {},
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                const Padding(padding: EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text('Muscles')),
                Padding(
                  padding: const EdgeInsets.only(left: 16),
                  child: MusclePicker(selected: const {'biceps', 'forearms', 'lats'}, onChanged: (_) {}),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await golden(tester, 'chip_rows');
    });
  });
}
