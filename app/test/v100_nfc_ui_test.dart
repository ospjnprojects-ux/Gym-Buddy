// 0.10.0 NFC SCREENS (ADDENDUM T, UI phase 2): pairing a sticker (new, move,
// NFC off), tag counts on machine cards, the pairing wizard, scan handling
// (check-in sheet, machine scan add / start, new tag pairing, a stale tag),
// Settings -> NFC (status, switch, unpair by the bin with Undo), the
// foreground reader only while an NFC-aware page is visible, a cold-start
// tag, and golden images in light and dark. Everything uses FakeNfcService;
// real I/O is awaited with the polling helpers (no fixed sleeps).
import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_test/flutter_test.dart' as ft show testWidgets;
import 'package:gymbuddy/db.dart' show Scope;
import 'package:gymbuddy/exercise_flow.dart';
import 'package:gymbuddy/gym.dart';
import 'package:gymbuddy/gyms_screen.dart';
import 'package:gymbuddy/machine.dart';
import 'package:gymbuddy/machines_screen.dart';
import 'package:gymbuddy/nfc_router.dart';
import 'package:gymbuddy/nfc_scan.dart';
import 'package:gymbuddy/nfc_service.dart';
import 'package:gymbuddy/nfc_settings.dart';
import 'package:gymbuddy/nfc_store.dart';
import 'package:gymbuddy/nfc_ui.dart';
import 'package:gymbuddy/nfc_wizard.dart';
import 'package:gymbuddy/privacy_screen.dart';
import 'package:gymbuddy/session_screen.dart';
import 'package:gymbuddy/theme.dart';
import 'package:gymbuddy/workout_db.dart';
import 'package:gymbuddy/workout_model.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'test_support.dart';
import 'today_golden_test.dart' show loadRealFonts;

const uidA = '04a1b2c3d4e5f6', uidB = '04ffeeddccbbaa', uidC = '0102030405060708';

late FakeNfcService fake;

Finder _key(String k) => find.byKey(ValueKey(k));

/// A phone-sized app; animations off (the hint is still, frames settle).
/// Returns a context under the navigator.
Future<BuildContext> _app(
  WidgetTester tester, {
  Brightness b = Brightness.light,
  Widget? home,
  double height = 900,
}) async {
  tester.view.physicalSize = Size(412 * 2.5, height * 2.5);
  tester.view.devicePixelRatio = 2.5;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: appTheme(b),
      builder: (c, child) => MediaQuery(data: MediaQuery.of(c).copyWith(disableAnimations: true), child: child!),
      home: home ?? const Scaffold(body: SizedBox.expand(key: ValueKey('home'))),
    ),
  );
  await tester.pump();
  return tester.element(find.byType(Scaffold).first);
}

/// Runs real I/O (database) to completion.
Future<T> _io<T>(WidgetTester tester, Future<T> Function() f) async => (await tester.runAsync(f)) as T;

Future<void> _until(WidgetTester tester, Finder f) async {
  await settleReal(tester, done: () => f.evaluate().isNotEmpty);
  await _settle(tester);
}

/// Transitions finish (animations are off); a spinner of something still
/// loading would never settle, so then just a few frames.
Future<void> _settle(WidgetTester tester) async {
  if (find.byType(CircularProgressIndicator).evaluate().isEmpty) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump(const Duration(milliseconds: 400));
  }
}

Future<void> _gone(WidgetTester tester, Finder f) => settleReal(tester, done: () => f.evaluate().isEmpty);

Future<Gym> _gym(WidgetTester tester, String name, {String kind = gymKindGym}) => _io(tester, () async {
  final g = Gym(name: name, lat: 12.9, lon: 77.6, kind: kind);
  await GymDb.instance.save(g);
  return g;
});

Future<Machine> _machine(WidgetTester tester, String name, {String? loc, String note = ''}) => _io(tester, () async {
  final m = Machine(name: name, locationId: loc, weight: MachineWeight(stepKg: 5), settingsNote: note);
  await MachineDb.instance.save(m);
  return m;
});

Future<void> _pairDb(WidgetTester tester, String uid, String kind, String id) =>
    _io(tester, () => NfcTagDb.instance.pair(uid, kind: kind, targetId: id));

/// Taps and lets the (real) I/O it starts finish.
Future<void> _tap(WidgetTester tester, Finder f) async {
  await _settle(tester);
  await tester.ensureVisible(f);
  await _settle(tester);
  await tester.tap(f);
  await settleReal(tester);
}

void main() {
  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    // Open the shared DB handle outside the widget tests' fake-async zones.
    await WorkoutDb.instance.logged();
  });

  var n = 0;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    Scope.uid = 'nfc-ui-${n++}'; // a fresh user per test = empty tables
    fake = FakeNfcService();
    NfcService.current = fake;
    NfcIntake.instance = NfcIntake(service: fake);
  });

  // ------------------------------------------------------------- pairing

  group('pair sheet', () {
    testWidgets('waits for a sticker (reader claimed), pairs it, shows the short id', (tester) async {
      final m = await _machine(tester, 'Leg press');
      final ctx = await _app(tester);
      NfcTag? result;
      showPairTagSheet(ctx, kind: nfcKindMachine, targetId: m.id, targetName: m.title).then((t) => result = t);
      await _until(tester, _key('pair-waiting'));
      expect(find.text('Hold the sticker to the back of your phone'), findsOneWidget);
      expect(find.text('Leg press'), findsOneWidget);
      expect(fake.listeners, 1); // reader mode on only while it waits
      expect(NfcReader.claimed, isTrue); // not routed app-wide meanwhile
      expect(fake.tap('04:A1:B2:C3:D4:E5:F6'), isTrue);
      await _until(tester, _key('pair-done'));
      expect(find.text('Tag ...c3d4e5f6'), findsOneWidget);
      expect((await _io(tester, () => NfcTagDb.instance.find(uidA)))!.targetId, m.id);
      await _tap(tester, _key('pair-finish'));
      await _gone(tester, _key('pair-sheet'));
      expect(result?.uid, uidA);
      expect(fake.listeners, 0);
      expect(NfcReader.claimed, isFalse);
    });

    testWidgets('a tag of another machine asks "Move this tag here?" (move, or keep it)', (tester) async {
      final a = await _machine(tester, 'Row');
      final b = await _machine(tester, 'Chest press');
      await _pairDb(tester, uidA, nfcKindMachine, a.id);
      final ctx = await _app(tester);
      showPairTagSheet(ctx, kind: nfcKindMachine, targetId: b.id, targetName: b.title);
      await _until(tester, _key('pair-waiting'));
      fake.tap(uidA);
      await _until(tester, _key('pair-ask'));
      expect(find.text('Move this tag here?'), findsOneWidget);
      expect(find.textContaining('paired with Row now'), findsOneWidget);
      // Keep it: nothing changes, waiting again.
      await _tap(tester, _key('pair-keep'));
      await _until(tester, _key('pair-waiting'));
      expect((await _io(tester, () => NfcTagDb.instance.find(uidA)))!.targetId, a.id);
      fake.tap(uidA);
      await _until(tester, _key('pair-ask'));
      await _tap(tester, _key('pair-move'));
      await _until(tester, _key('pair-done'));
      expect(find.textContaining('Moved from Row'), findsOneWidget);
      expect((await _io(tester, () => NfcTagDb.instance.find(uidA)))!.targetId, b.id);
    });

    testWidgets('the same sticker again says "Already paired"; another tag can follow', (tester) async {
      final m = await _machine(tester, 'Row');
      await _pairDb(tester, uidA, nfcKindMachine, m.id);
      final ctx = await _app(tester);
      showPairTagSheet(ctx, kind: nfcKindMachine, targetId: m.id, targetName: m.title);
      await _until(tester, _key('pair-waiting'));
      fake.tap(uidA);
      await _until(tester, _key('pair-already'));
      await _tap(tester, _key('pair-another'));
      await _until(tester, _key('pair-waiting'));
      fake.tap(uidB);
      await _until(tester, _key('pair-done'));
      expect(await _io(tester, () => NfcTagDb.instance.countFor(nfcKindMachine, m.id)), 2);
    });

    testWidgets('a deleted owner is simply taken over (no question)', (tester) async {
      final gone = await _machine(tester, 'Old bench');
      final m = await _machine(tester, 'New bench');
      await _pairDb(tester, uidA, nfcKindMachine, gone.id);
      await _io(tester, () => MachineDb.instance.softDelete(gone));
      final ctx = await _app(tester);
      showPairTagSheet(ctx, kind: nfcKindMachine, targetId: m.id, targetName: m.title);
      await _until(tester, _key('pair-waiting'));
      fake.tap(uidA);
      await _until(tester, _key('pair-done'));
      expect((await _io(tester, () => NfcTagDb.instance.find(uidA)))!.targetId, m.id);
    });

    testWidgets('NFC off: a button to the system settings; no NFC: says so; nothing listens', (tester) async {
      fake.state = NfcAvailability.supported;
      final ctx = await _app(tester);
      showPairTagSheet(ctx, kind: nfcKindLocation, targetId: 'g', targetName: 'Iron');
      await _until(tester, _key('pair-off'));
      expect(find.text('Pair gym tag'), findsOneWidget);
      await _tap(tester, _key('pair-open-settings'));
      expect(fake.settingsOpened, 1);
      expect(fake.listeners, 0);
      await _tap(tester, _key('pair-cancel'));
      await _gone(tester, _key('pair-sheet'));
      fake.state = NfcAvailability.unavailable;
      showPairTagSheet(ctx, kind: nfcKindLocation, targetId: 'g', targetName: 'Iron');
      await _until(tester, _key('pair-missing'));
      expect(fake.listeners, 0);
    });

    testWidgets('the animated hint runs (animations on) and stops with the sheet', (tester) async {
      tester.view.physicalSize = const Size(1030, 2250);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme(Brightness.light),
          home: const Scaffold(body: Center(child: NfcHoldHint())),
        ),
      );
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 200)); // every phase of the loop paints
      }
      expect(find.byType(NfcHoldHint), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  // ---------------------------------------------------- machines / locations

  group('machines and locations', () {
    testWidgets('machine cards show the tag count and pair from the card', (tester) async {
      final g = await _gym(tester, 'Iron');
      final m = await _machine(tester, 'Leg press', loc: g.id);
      final other = await _machine(tester, 'Row', loc: g.id);
      await _pairDb(tester, uidA, nfcKindMachine, m.id);
      await _pairDb(tester, uidB, nfcKindMachine, m.id);
      await _app(tester, home: MachinesScreen(locationId: g.id));
      await _until(tester, _key('machine-tags-${m.id}'));
      expect(find.text('2 tags'), findsOneWidget);
      expect(_key('machine-tags-${other.id}'), findsNothing);
      await _tap(tester, _key('machine-pair-${other.id}'));
      await _until(tester, _key('pair-waiting'));
      expect(find.text('Row'), findsWidgets);
      fake.tap(uidC);
      await _until(tester, _key('pair-done'));
      await _tap(tester, _key('pair-finish'));
      await _until(tester, _key('machine-tags-${other.id}'));
      expect(find.text('1 tag'), findsOneWidget);
    });

    testWidgets('the machine editor has "Pair NFC tag" for a saved machine (not a new one)', (tester) async {
      final m = await _machine(tester, 'Leg press');
      final ctx = await _app(tester, height: 1500);
      showMachineEditor(ctx, initial: m, locations: const []);
      await _until(tester, _key('machine-pair-nfc'));
      expect(find.text('No tag yet'), findsOneWidget);
      await _tap(tester, _key('machine-pair-nfc'));
      await _until(tester, _key('pair-waiting'));
      fake.tap(uidA);
      await _until(tester, _key('pair-done'));
      await _tap(tester, _key('pair-finish'));
      await _until(tester, find.text('1 tag paired'));
      Navigator.of(ctx).pop();
      await tester.pumpAndSettle();
      showMachineEditor(ctx, locations: const []);
      await tester.pumpAndSettle();
      expect(_key('machine-pair-nfc'), findsNothing);
    });
  });

  // -------------------------------------------------------------- wizard

  group('pairing wizard', () {
    testWidgets('next unpaired: big name, saves, advances by itself; skip, back, finish', (tester) async {
      final g = await _gym(tester, 'Iron');
      final a = await _machine(tester, 'Abductor', loc: g.id);
      final b = await _machine(tester, 'Bench', loc: g.id);
      final c = await _machine(tester, 'Cable row', loc: g.id);
      final d = await _machine(tester, 'Dip station', loc: g.id);
      await _pairDb(tester, uidA, nfcKindMachine, a.id); // already paired
      await _app(tester, home: PairingWizardScreen(location: g));
      await _until(tester, _key('wizard-overview'));
      expect(find.text('1 of 4 paired'), findsOneWidget);
      expect(_key('wizard-done-${a.id}'), findsOneWidget);

      await _tap(tester, _key('wizard-next-unpaired'));
      await _until(tester, _key('wizard-machine'));
      expect(find.text('Bench'), findsOneWidget); // the first unpaired
      expect(find.text('2 of 4'), findsOneWidget);
      expect(fake.listeners, 1);
      fake.tap(uidB);
      await _until(tester, find.text('Paired'));
      expect(await _io(tester, () => NfcTagDb.instance.countFor(nfcKindMachine, b.id)), 1);
      await tester.pump(wizardAdvanceDelay); // saves and moves on by itself
      await _until(tester, find.text('Cable row'));
      expect(find.text('3 of 4'), findsOneWidget);

      await _tap(tester, _key('wizard-skip')); // Cable row stays unpaired
      expect(find.text('Dip station'), findsOneWidget);
      expect(find.text('4 of 4'), findsOneWidget);
      await _tap(tester, _key('wizard-back'));
      expect(find.text('Cable row'), findsOneWidget);
      fake.tap(uidC);
      await _until(tester, find.text('Paired'));
      await tester.pump(wizardAdvanceDelay);
      await _until(tester, find.text('Dip station'));

      await _tap(tester, _key('wizard-finish'));
      await _until(tester, _key('wizard-overview'));
      expect(find.text('3 of 4 paired'), findsOneWidget);
      expect(_key('wizard-done-${c.id}'), findsOneWidget);
      expect(_key('wizard-done-${d.id}'), findsNothing);
      expect(fake.listeners, 0); // reading stops with the flow
    });

    testWidgets('the last machine paired ends the flow; a tag of another machine asks first', (tester) async {
      final g = await _gym(tester, 'Iron');
      final a = await _machine(tester, 'Abductor', loc: g.id);
      final elsewhere = await _machine(tester, 'Treadmill');
      await _pairDb(tester, uidB, nfcKindMachine, elsewhere.id);
      await _app(tester, home: PairingWizardScreen(location: g));
      await _until(tester, _key('wizard-overview'));
      await _tap(tester, _key('wizard-next-unpaired'));
      await _until(tester, _key('wizard-machine'));
      fake.tap(uidB);
      await _until(tester, _key('wizard-move'));
      expect(find.textContaining('paired with Treadmill'), findsOneWidget);
      await _tap(tester, _key('wizard-move'));
      await _until(tester, find.text('Paired'));
      await tester.pump(wizardAdvanceDelay);
      await _until(tester, _key('wizard-overview'));
      expect(find.text('1 of 1 paired'), findsOneWidget);
      expect(find.text('All paired - done'), findsOneWidget);
      expect((await _io(tester, () => NfcTagDb.instance.find(uidB)))!.targetId, a.id);
    });

    testWidgets('locations: "Pair all machines" opens the wizard, the editor pairs a gym tag', (tester) async {
      final g = await _gym(tester, 'Iron');
      await _machine(tester, 'Abductor', loc: g.id);
      await _app(tester, home: LocationsScreen(loader: () async => (locations: [g], machineCounts: {g.id: 1})));
      await _until(tester, _key('location-pair-all-${g.id}'));
      await _tap(tester, _key('location-pair-all-${g.id}'));
      await _until(tester, _key('wizard-overview'));
      expect(find.text('0 of 1 paired'), findsOneWidget);
      final ctx = await _app(tester);
      showGymEditor(ctx, initial: g);
      await _until(tester, _key('location-pair-nfc'));
      await _tap(tester, _key('location-pair-nfc'));
      await _until(tester, _key('pair-waiting'));
      expect(find.text('Pair gym tag'), findsWidgets);
      fake.tap(uidC);
      await _until(tester, _key('pair-done'));
      final t = await _io(tester, () => NfcTagDb.instance.find(uidC));
      expect((t!.kind, t.targetId), (nfcKindLocation, g.id));
    });
  });

  // ------------------------------------------------------- scan handling

  group('scan handling', () {
    testWidgets('a gym tag checks in: sheet, Start a workout here (at the gym by the check-in)', (tester) async {
      final g = await _gym(tester, 'Iron Temple');
      final ctx = await _app(tester);
      Workout? opened;
      final h = NfcScanHandler(ctx, openWorkout: (_, w) async => opened = w, fix: () async => null);
      h.handle(LocationScanned(uidA, g, NfcTag(uid: uidA, kind: nfcKindLocation, targetId: g.id)));
      await _until(tester, _key('checkin-sheet'));
      expect(find.text('Checked in at Iron Temple'), findsOneWidget);
      expect(CurrentLocation.locationId, g.id);
      expect(await _io(tester, () => NfcCheckinDb.instance.latest()), isNotNull);
      await _tap(tester, _key('checkin-start'));
      await settleReal(tester, done: () => opened != null);
      expect(opened!.isRunning, isTrue);
      expect(opened!.gymId, g.id);
      expect(opened!.atGym, isTrue); // verified by the check-in (WorkoutDb.begin)
    });

    testWidgets('with a workout running the check-in offers Continue workout', (tester) async {
      final g = await _gym(tester, 'Iron Temple');
      final w = Workout.plan(name: 'Push')..begin();
      await _io(tester, () => WorkoutDb.instance.save(w));
      final ctx = await _app(tester);
      Workout? opened;
      NfcScanHandler(
        ctx,
        openWorkout: (_, x) async => opened = x,
      ).handle(LocationScanned(uidA, g, NfcTag(uid: uidA, kind: nfcKindLocation, targetId: g.id)));
      await _until(tester, _key('checkin-continue'));
      expect(find.textContaining('Push - started'), findsOneWidget);
      await _tap(tester, _key('checkin-continue'));
      await settleReal(tester, done: () => opened != null);
      expect(opened!.id, w.id);
    });

    testWidgets('the Timeline chip shows the check-in; tapping it offers Check out', (tester) async {
      final g = await _gym(tester, 'Iron Temple');
      await _io(tester, () => CurrentLocation.checkIn(g.id));
      await _app(
        tester,
        home: Scaffold(
          body: Center(child: CheckedInChip(onTap: () {})),
        ),
      );
      await _until(tester, find.text('Checked in at Iron Temple'));
      final ctx = tester.element(find.byType(CheckedInChip));
      NfcScanHandler(ctx).showCurrent();
      await _until(tester, _key('checkin-out'));
      expect(find.textContaining('ends by itself after 6 hours'), findsOneWidget);
      await _tap(tester, _key('checkin-out'));
      await settleReal(tester, done: () => CurrentLocation.locationId == null);
      await _gone(tester, find.text('Checked in at Iron Temple')); // sheet and chip
    });

    testWidgets('a machine during a workout: its exercises by last use with the last weights, one tap adds', (
      tester,
    ) async {
      final m = await _machine(tester, 'Leg machine');
      Exercise ex(String name, int reps, double kg) =>
          Exercise(name: name, machineId: m.id, equipment: m.name, reps: reps, sets: 3, weightKg: kg);
      final old = Workout.plan(name: 'Legs A', now: DateTime(2026, 9, 1, 18))..begin(DateTime(2026, 9, 1, 18));
      old.exercises.add(ex('Leg press', 10, 60));
      old.finish(DateTime(2026, 9, 1, 19));
      final newer = Workout.plan(name: 'Legs B', now: DateTime(2026, 9, 5, 18))..begin(DateTime(2026, 9, 5, 18));
      newer.exercises.addAll([ex('Leg press', 12, 70), ex('Calf raise', 15, 40)]);
      newer.finish(DateTime(2026, 9, 5, 19));
      final running = Workout.plan(name: 'Today')..begin();
      await _io(tester, () async {
        for (final w in [old, newer, running]) {
          await WorkoutDb.instance.save(w);
        }
      });
      final ctx = await _app(tester);
      NfcScanHandler(ctx).handle(MachineScanned(uidA, m, NfcTag(uid: uidA, kind: nfcKindMachine, targetId: m.id)));
      await _until(tester, _key('machine-scan-sheet'));
      expect(find.text('Add to Today - tap one'), findsOneWidget);
      // Most recently used first, with the last weights.
      expect(find.descendant(of: _key('machine-option-0'), matching: find.text('Leg press')), findsOneWidget);
      expect(find.descendant(of: _key('machine-option-1'), matching: find.text('Calf raise')), findsOneWidget);
      expect(find.textContaining('Last 12x3 @ 70'), findsOneWidget);
      expect(_key('machine-new-exercise'), findsOneWidget);
      await _tap(tester, _key('machine-option-0'));
      await _until(tester, find.text('Added Leg press to Today'));
      final saved = (await _io(tester, () => WorkoutDb.instance.running()))!;
      expect(saved.exercises.single.name, 'Leg press');
      expect(saved.exercises.single.setList.map((s) => (s.reps, s.weightKg)), [(12, 70.0), (12, 70.0), (12, 70.0)]);
      expect(saved.exercises.single.machineId, m.id);
    });

    testWidgets('one known exercise is added at once (Undo), onto the open workout page', (tester) async {
      final m = await _machine(tester, 'Pec deck');
      final old = Workout.plan(name: 'Chest', now: DateTime(2026, 9, 2, 18))..begin(DateTime(2026, 9, 2, 18));
      old.exercises.add(Exercise(name: 'Fly', machineId: m.id, equipment: m.name, reps: 12, sets: 3, weightKg: 30));
      old.finish(DateTime(2026, 9, 2, 19));
      final w = Workout.plan(name: 'Push')..begin();
      await _io(tester, () async {
        await WorkoutDb.instance.save(old);
        await WorkoutDb.instance.save(w);
      });
      await _app(tester, home: SessionScreen(workout: w));
      await settleReal(tester);
      expect(OpenSession.current?.workout.id, w.id);
      expect(fake.listeners, 1); // the workout page is NFC-aware
      final ctx = tester.element(find.byType(SessionScreen));
      NfcScanHandler(ctx).handle(MachineScanned(uidA, m, NfcTag(uid: uidA, kind: nfcKindMachine, targetId: m.id)));
      await _until(tester, find.text('Added Fly to Push'));
      expect(w.exercises.single.name, 'Fly'); // the object on screen
      expect(find.textContaining('1. Fly'), findsOneWidget);
      await _tap(tester, find.text('UNDO'));
      await settleReal(tester, done: () => w.exercises.isEmpty);
      expect((await _io(tester, () => WorkoutDb.instance.byId(w.id)))!.exercises, isEmpty);
    });

    testWidgets('a machine with no exercises yet opens "new exercise" on that machine', (tester) async {
      final m = await _machine(tester, 'Hack squat');
      final w = Workout.plan(name: 'Legs')..begin();
      await _io(tester, () => WorkoutDb.instance.save(w));
      final ctx = await _app(tester);
      NfcScanHandler(ctx).handle(MachineScanned(uidA, m, NfcTag(uid: uidA, kind: nfcKindMachine, targetId: m.id)));
      await _until(tester, _key('flow-machine-card'));
      expect(tester.state<ExerciseFlowState>(find.byType(ExerciseFlow)).step, FlowStep.equipment);
      expect(find.descendant(of: _key('flow-machine-card'), matching: find.text('Hack squat')), findsOneWidget);
    });

    testWidgets('no workout running: Start a workout with the machine (its exercise in it), or Just look', (
      tester,
    ) async {
      final g = await _gym(tester, 'Iron');
      final m = await _machine(tester, 'Pec deck', loc: g.id, note: 'Seat 3');
      final old = Workout.plan(name: 'Chest', now: DateTime(2026, 9, 2, 18))..begin(DateTime(2026, 9, 2, 18));
      old.exercises.add(Exercise(name: 'Fly', machineId: m.id, equipment: m.name, reps: 12, sets: 3, weightKg: 30));
      old.finish(DateTime(2026, 9, 2, 19));
      await _io(tester, () => WorkoutDb.instance.save(old));
      final ctx = await _app(tester);
      Workout? opened;
      final h = NfcScanHandler(ctx, openWorkout: (_, w) async => opened = w, fix: () async => null);
      final tag = NfcTag(uid: uidA, kind: nfcKindMachine, targetId: m.id);
      h.handle(MachineScanned(uidA, m, tag));
      await _until(tester, _key('machine-start-sheet'));
      expect(find.text('Start a workout with Pec deck'), findsOneWidget);
      expect(find.text('My settings: Seat 3'), findsOneWidget);
      await _tap(tester, _key('machine-look'));
      await _until(tester, _key('machine-name')); // the machine itself
      Navigator.of(ctx).pop();
      await tester.pumpAndSettle();
      h.handle(MachineScanned(uidA, m, tag));
      await _until(tester, _key('machine-start'));
      await _tap(tester, _key('machine-start'));
      await settleReal(tester, done: () => opened != null);
      expect(opened!.isRunning, isTrue);
      expect(opened!.gymId, g.id); // the machine's location
      expect(opened!.exercises.single.name, 'Fly');
    });

    testWidgets('"Open the machine" off: only its name, with Open', (tester) async {
      final m = await _machine(tester, 'Pec deck');
      await _io(tester, () => NfcPrefs.setOpenMachine(false));
      final ctx = await _app(tester);
      NfcScanHandler(ctx).handle(MachineScanned(uidA, m, NfcTag(uid: uidA, kind: nfcKindMachine, targetId: m.id)));
      await _until(tester, find.text('OPEN'));
      expect(find.text('Pec deck'), findsOneWidget);
      expect(_key('machine-start-sheet'), findsNothing);
      await _tap(tester, find.text('OPEN'));
      await _until(tester, _key('machine-start-sheet'));
    });

    testWidgets('a new tag: pair it to a machine (search) or a location; ignore does nothing', (tester) async {
      final g = await _gym(tester, 'Iron');
      await _machine(tester, 'Abductor');
      final m = await _machine(tester, 'Leg press');
      final ctx = await _app(tester);
      final h = NfcScanHandler(ctx);
      h.handle(const UnknownTag(uidA));
      await _until(tester, _key('new-tag-sheet'));
      expect(find.text('Tag ...c3d4e5f6'), findsOneWidget);
      expect(find.textContaining('not paired yet'), findsOneWidget);
      await _tap(tester, _key('new-tag-machine'));
      await _until(tester, _key('machine-pick-${m.id}')); // the list has loaded
      await tester.enterText(_key('machine-pick-search'), 'leg');
      await tester.pump();
      expect(_key('machine-pick-${m.id}'), findsOneWidget);
      expect(find.text('Abductor'), findsNothing);
      await _tap(tester, _key('machine-pick-${m.id}'));
      await _until(tester, find.text('Tag ...c3d4e5f6 paired with Leg press'));
      expect((await _io(tester, () => NfcTagDb.instance.find(uidA)))!.targetId, m.id);

      h.handle(const UnknownTag(uidB));
      await _until(tester, _key('new-tag-location'));
      await _tap(tester, _key('new-tag-location'));
      await _until(tester, _key('location-pick-${g.id}'));
      await _tap(tester, _key('location-pick-${g.id}'));
      await settleReal(tester, done: () => find.textContaining('paired with Iron').evaluate().isNotEmpty);
      expect((await _io(tester, () => NfcTagDb.instance.find(uidB)))!.kind, nfcKindLocation);

      h.handle(const UnknownTag(uidC));
      await _until(tester, _key('new-tag-ignore'));
      await _tap(tester, _key('new-tag-ignore'));
      await _gone(tester, _key('new-tag-sheet'));
      expect(await _io(tester, () => NfcTagDb.instance.find(uidC)), isNull);
    });

    testWidgets('a newer scan replaces the open result sheet', (tester) async {
      final ctx = await _app(tester);
      final h = NfcScanHandler(ctx);
      h.handle(const UnknownTag(uidA));
      await _until(tester, find.text('Tag ...c3d4e5f6'));
      h.handle(const UnknownTag(uidB));
      await _until(tester, find.text('Tag ...ddccbbaa'));
      await settleReal(tester);
      expect(_key('new-tag-sheet'), findsOneWidget);
      expect(find.text('Tag ...c3d4e5f6'), findsNothing);
    });
  });

  // --------------------------------------------- foreground + cold start

  group('foreground reader and cold start', () {
    testWidgets('reading is on only while an NFC-aware page is the visible one', (tester) async {
      final ctx = await _app(
        tester,
        home: const NfcForeground(child: Scaffold(body: Text('aware'))),
      );
      expect(fake.listeners, 1);
      expect(NfcReader.listening, isTrue);
      Navigator.of(ctx).push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('other'))));
      await tester.pumpAndSettle();
      expect(fake.listeners, 0); // covered: reader mode off
      Navigator.of(ctx).pop();
      await tester.pumpAndSettle();
      expect(fake.listeners, 1);
      // A tap here goes to the app-wide intake (queued until unlock).
      fake.tap(uidA);
      await settleReal(tester, done: () => NfcIntake.instance.pending.isNotEmpty);
      expect(NfcIntake.instance.pending, [uidA]);
      // The app in the background: off.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(fake.listeners, 0);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(fake.listeners, 1);
      await tester.pumpWidget(const SizedBox());
      expect(fake.listeners, 0);
    });

    testWidgets('a cold-start tag waits for unlock, then shows its sheet; a stale one says what it was', (
      tester,
    ) async {
      final m = await _machine(tester, 'Old rower');
      await _pairDb(tester, uidA, nfcKindMachine, m.id);
      await _io(tester, () => MachineDb.instance.softDelete(m));
      fake = FakeNfcService(coldStartTag: uidA);
      NfcService.current = fake;
      final intake = NfcIntake(service: fake);
      NfcIntake.instance = intake;
      final ctx = await _app(tester);
      final h = NfcScanHandler(ctx);
      await _io(tester, () => intake.attach(h.handle));
      await _io(tester, intake.start);
      expect(intake.pending, [uidA]); // locked: nothing shown yet
      expect(_key('new-tag-sheet'), findsNothing);
      intake.unlock(); // the shell unlocks after login (not awaited: the sheet stays open)
      await _until(tester, _key('new-tag-sheet'));
      expect(find.textContaining('Old rower, which was deleted'), findsOneWidget);
      await _tap(tester, _key('new-tag-ignore'));
      await _gone(tester, _key('new-tag-sheet'));
      expect(intake.pending, isEmpty);
    });
  });

  // ------------------------------------------------------- settings, privacy

  group('settings -> NFC', () {
    testWidgets('status: on / off with the system settings / not supported', (tester) async {
      await _app(tester, home: NfcSettingsScreen(loader: () async => (tags: <TagRow>[])));
      await _until(tester, find.text('NFC is on'));
      expect(_key('nfc-no-tags'), findsOneWidget);
      fake.state = NfcAvailability.supported;
      await _app(
        tester,
        home: NfcSettingsScreen(key: UniqueKey(), loader: () async => (tags: <TagRow>[])),
      );
      await _until(tester, find.text('NFC is off'));
      await _tap(tester, _key('nfc-open-settings'));
      expect(fake.settingsOpened, 1);
      fake.state = NfcAvailability.unavailable;
      await _app(
        tester,
        home: NfcSettingsScreen(key: UniqueKey(), loader: () async => (tags: <TagRow>[])),
      );
      await _until(tester, find.text('Not supported'));
    });

    testWidgets('"Open the machine when I tap a sticker": default on, saved per user', (tester) async {
      await _app(tester, home: NfcSettingsScreen(loader: () async => (tags: <TagRow>[])));
      await settleReal(tester);
      expect(tester.widget<SwitchListTile>(_key('nfc-open-machine')).value, isTrue);
      await _tap(tester, _key('nfc-open-machine'));
      expect(NfcPrefs.openMachine.value, isFalse);
      final p = await _io(tester, SharedPreferences.getInstance);
      expect(p.getBool('nfc_open_machine_${Scope.uid}'), isFalse);
      NfcPrefs.openMachine.value = true;
      await _io(tester, NfcPrefs.load);
      expect(NfcPrefs.openMachine.value, isFalse);
      Scope.uid = '${Scope.uid}-other';
      await _io(tester, NfcPrefs.load);
      expect(NfcPrefs.openMachine.value, isTrue); // another user: the default
    });

    testWidgets('paired tags are listed; hold-drag to the bin unpairs, Undo pairs it again', (tester) async {
      final g = await _gym(tester, 'Iron');
      final m = await _machine(tester, 'Leg press');
      await _pairDb(tester, uidA, nfcKindMachine, m.id);
      await _pairDb(tester, uidB, nfcKindLocation, g.id);
      await _app(tester, home: const NfcSettingsScreen());
      await _until(tester, _key('nfc-tag-$uidA'));
      expect(find.text('Leg press'), findsOneWidget);
      expect(find.text('Iron'), findsOneWidget);
      expect(find.text('Places (check in)'), findsOneWidget);
      final from = tester.getCenter(_key('nfc-tag-$uidA'));
      final gesture = await tester.startGesture(from);
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      await tester.pumpAndSettle();
      final bin = tester.getCenter(_key('dustbin'));
      for (var i = 1; i <= 8; i++) {
        await gesture.moveTo(Offset.lerp(from, bin, i / 8)!);
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await settleReal(tester, done: () => find.text('Unpaired tag ...c3d4e5f6').evaluate().isNotEmpty);
      await _gone(tester, _key('nfc-tag-$uidA'));
      expect(await _io(tester, () => NfcTagDb.instance.find(uidA)), isNull);
      await _tap(tester, find.text('UNDO'));
      await _until(tester, _key('nfc-tag-$uidA'));
      expect((await _io(tester, () => NfcTagDb.instance.find(uidA)))!.targetId, m.id);
    });

    testWidgets('the privacy page says NFC tags stay on this phone', (tester) async {
      await _app(tester, home: const PrivacyScreen());
      await settleReal(tester);
      expect(_key('privacy-nfc'), findsOneWidget);
      expect(find.textContaining('NFC tags stay on this phone'), findsOneWidget);
    });
  });

  // -------------------------------------------------------------- pure

  test('machine exercises: newest first, one per name, defs never logged last', () {
    final m = Machine(id: 'm1', name: 'Cable');
    Workout w(String date, List<Exercise> ex, {bool planned = false}) {
      final x = Workout.plan(name: date, now: DateTime.parse('${date}T18:00:00'));
      if (!planned) x.begin(DateTime.parse('${date}T18:00:00'));
      return x..exercises.addAll(ex);
    }

    final list = machineExercises(m, [
      w('2026-09-01', [Exercise(name: 'Row', machineId: 'm1', weightKg: 40)]),
      w('2026-09-03', [
        Exercise(name: 'Face pull', equipment: 'cable', weightKg: 15),
        Exercise(name: 'Curl', machineId: 'other'),
      ]),
      w('2026-09-04', [Exercise(name: 'Row', machineId: 'm1', weightKg: 45)], planned: true), // planned: never last
    ], []);
    expect(list.map((e) => e.name), ['Face pull', 'Row']);
    expect(list.last.last!.setList.first.weightKg, 40);
    expect(list.first.lastDate, '2026-09-03');
  });

  // ------------------------------------------------------------ goldens

  group('goldens', () {
    setUpAll(loadRealFonts);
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

    final iron = Gym(id: 'iron', name: 'Iron Temple', lat: 28.6, lon: 77.2);
    final press = Machine(
      id: 'm-press',
      name: 'Chest press machine',
      locationId: 'iron',
      weight: MachineWeight(stepKg: 4, minKg: 8, maxKg: 96),
      muscles: ['chest_mid', 'triceps'],
      settingsNote: 'Seat 4, handles wide',
    );

    for (final b in Brightness.values) {
      final dark = b == Brightness.dark ? '_dark' : '';
      testWidgets('pair sheet ${b.name}', (tester) async {
        final ctx = await _app(tester, b: b);
        showPairTagSheet(ctx, kind: nfcKindMachine, targetId: 'm-press', targetName: 'Chest press machine');
        await _until(tester, _key('pair-waiting'));
        await tester.pumpAndSettle();
        await golden(tester, 'nfc_pair_sheet$dark');
      });

      testWidgets('check-in sheet ${b.name}', (tester) async {
        final ctx = await _app(tester, b: b);
        showModalBottomSheet<void>(
          context: ctx,
          isScrollControlled: true,
          showDragHandle: true,
          builder: (_) => CheckedInSheet(gym: iron),
        );
        await tester.pumpAndSettle();
        await golden(tester, 'nfc_checkin_sheet$dark');
      });

      testWidgets('settings NFC ${b.name}', (tester) async {
        final t1 = NfcTag(uid: '04a1b2c3d4e5f6', kind: nfcKindLocation, targetId: 'iron');
        final t2 = NfcTag(uid: '04ffeeddccbbaa', kind: nfcKindMachine, targetId: 'm-press');
        final t3 = NfcTag(uid: '0102030405060708', kind: nfcKindMachine, targetId: 'gone');
        await _app(
          tester,
          b: b,
          home: NfcSettingsScreen(
            loader: () async => (
              tags: <TagRow>[
                (tag: t1, name: 'Iron Temple', icon: Icons.fitness_center),
                (tag: t2, name: 'Chest press machine', icon: Icons.precision_manufacturing_outlined),
                (tag: t3, name: null, icon: Icons.help_outline),
              ],
            ),
          ),
        );
        await settleReal(tester, done: () => find.text('NFC is on').evaluate().isNotEmpty);
        await tester.pumpAndSettle();
        await golden(tester, 'nfc_settings$dark');
      });
    }

    testWidgets('pair sheet: done', (tester) async {
      await _io(tester, () => MachineDb.instance.save(press));
      final ctx = await _app(tester);
      showPairTagSheet(ctx, kind: nfcKindMachine, targetId: 'm-press', targetName: 'Chest press machine');
      await _until(tester, _key('pair-waiting'));
      fake.tap(uidA);
      await _until(tester, _key('pair-done'));
      await tester.pumpAndSettle();
      await golden(tester, 'nfc_pair_done');
    });

    testWidgets('wizard: overview and flow', (tester) async {
      final ms = [
        press,
        Machine(id: 'm-row', name: 'Seated row', locationId: 'iron'),
        Machine(id: 'm-leg', name: 'Leg press', locationId: 'iron'),
        Machine(id: 'm-tread', name: 'Treadmill', kind: MachineKind.cardio, locationId: 'iron'),
      ];
      await _app(
        tester,
        home: PairingWizardScreen(location: iron, loader: () async => ms, counts: () async => {'m-press': 2}),
      );
      await _until(tester, _key('wizard-overview'));
      await tester.pumpAndSettle();
      await golden(tester, 'nfc_wizard');
      await _tap(tester, _key('wizard-next-unpaired'));
      await _until(tester, _key('wizard-machine'));
      await tester.pumpAndSettle();
      await golden(tester, 'nfc_wizard_flow');
    });

    testWidgets('wizard flow dark', (tester) async {
      await _app(
        tester,
        b: Brightness.dark,
        home: PairingWizardScreen(
          location: iron,
          loader: () async => [press, Machine(id: 'm-row', name: 'Seated row')],
          counts: () async => {},
        ),
      );
      await _until(tester, _key('wizard-overview'));
      await _tap(tester, _key('wizard-next-unpaired'));
      await _until(tester, _key('wizard-machine'));
      await tester.pumpAndSettle();
      await golden(tester, 'nfc_wizard_flow_dark');
    });

    testWidgets('machine scan sheet', (tester) async {
      final ctx = await _app(tester);
      final w = Workout.plan(name: 'Push day', now: DateTime(2026, 10, 9, 18))..begin(DateTime(2026, 10, 9, 18));
      showModalBottomSheet<void>(
        context: ctx,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => MachineScanSheet(
          machine: press,
          workout: w,
          options: [
            MachineExercise(
              name: 'Chest press',
              last: Exercise(name: 'Chest press', reps: 10, sets: 3, weightKg: 40),
              lastDate: '2026-10-06',
            ),
            MachineExercise(
              name: 'Incline press',
              last: Exercise(name: 'Incline press', reps: 8, sets: 4, weightKg: 32),
              lastDate: '2026-09-29',
            ),
            const MachineExercise(name: 'Close-grip press'),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await golden(tester, 'nfc_machine_scan');
    });

    testWidgets('machine start and new tag sheets', (tester) async {
      final ctx = await _app(tester);
      showModalBottomSheet<void>(
        context: ctx,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => MachineStartSheet(machine: press),
      );
      await tester.pumpAndSettle();
      await golden(tester, 'nfc_machine_start');
      Navigator.of(ctx).pop();
      await tester.pumpAndSettle();
      showModalBottomSheet<void>(
        context: ctx,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => const NewTagSheet(uid: '04a1b2c3d4e5f6'),
      );
      await tester.pumpAndSettle();
      await golden(tester, 'nfc_new_tag');
    });

    testWidgets('timeline header with the check-in chip', (tester) async {
      NfcPlaces.remember(iron);
      CurrentLocation.clock = () => DateTime.now();
      CurrentLocation.state.value = (locationId: 'iron', since: DateTime.now().toUtc());
      await _app(
        tester,
        height: 200,
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: CheckedInChip(onTap: () {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await golden(tester, 'nfc_checked_in_chip');
    });
  });
}
