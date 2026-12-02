// 0.13.2 (ADDENDUM G1) health gems UI: the header chip, the Gems screen
// (balance, how you earn, ledger newest first, first-open note, empty state),
// the finish flow (slide to stop -> reward haptic + reward screen -> check-in
// photo -> '+5' pop), short sessions, reduced motion; since 0.17.0 no chip
// in the header.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/checkin_flow.dart';
import 'package:gymbuddy/gems/gem_engine.dart';
import 'package:gymbuddy/gems/gem_reward.dart';
import 'package:gymbuddy/gems/gem_store.dart';
import 'package:gymbuddy/gems/gem_widgets.dart';
import 'package:gymbuddy/gems/gems_screen.dart';
import 'package:gymbuddy/haptics.dart';
import 'package:gymbuddy/home_shell.dart' show VaultHeader;
import 'package:gymbuddy/session_screen.dart';
import 'package:gymbuddy/streaks.dart';
import 'package:gymbuddy/vault_ui/vault_holder.dart';
import 'package:gymbuddy/workout_db.dart';
import 'package:gymbuddy/workout_model.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'test_support.dart';

Gems _gems({List<GemEntry> initial = const []}) => Gems(
  store: MemoryGemStore(initial),
  clock: () => DateTime.utc(2026, 10, 28, 19),
  context: () async => (history: <Workout>[], weeklyGoal: 3, rules: const StreakRules(gymRequired: false)),
);

GemEntry _e(String key, int delta, String reason, DateTime at) =>
    GemEntry(id: key, key: key, at: at, delta: delta, reason: reason, workoutId: 'a');

void _phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 2340);
  tester.view.devicePixelRatio = 2.625;
  addTearDown(tester.view.reset);
}

void main() {
  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await WorkoutDb.instance.logged(); // open the DB outside fake async
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));
  final photo = CheckinCapture.photo;
  tearDown(() => CheckinCapture.photo = photo);

  group('chip and Gems screen', () {
    testWidgets('the chip shows the balance and opens the Gems screen', (tester) async {
      _phone(tester);
      final g = Gems.instance = _gems(initial: [
        _e('workout:a', 10, gemReasonWorkout, DateTime.utc(2026, 10, 27, 18)),
        _e('photo:a', 5, gemReasonPhoto, DateTime.utc(2026, 10, 27, 18, 5)),
      ]);
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Center(child: GemChip()))));
      await tester.pumpAndSettle();
      expect(g.balance.value, 15);
      expect(find.text('15'), findsOneWidget);
      expect(tester.getSemantics(find.byKey(const ValueKey('gem-chip'))).label, contains('15 $gemName'));
      expect(tester.getSize(find.byKey(const ValueKey('gem-chip'))).height, greaterThanOrEqualTo(40));
      await tester.tap(find.byKey(const ValueKey('gem-chip')));
      await tester.pumpAndSettle();
      expect(find.byType(GemsScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('gems-balance-value')), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const ValueKey('gems-balance-value'))).data, '15');
      expect(find.byKey(const ValueKey('gems-intro')), findsOneWidget); // first open
      for (final r in gemEarnRules) {
        expect(find.text(r.label), findsWidgets);
      }
      // newest first
      await tester.scrollUntilVisible(find.byKey(const ValueKey('gem-entry-1')), 200);
      expect(find.descendant(of: find.byKey(const ValueKey('gem-entry-0')), matching: find.text('Check-in photo')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('gem-entry-1')), matching: find.text('Session finished')), findsOneWidget);
    });

    testWidgets('second open: no intro note while there are entries; empty ledger shows the empty state', (tester) async {
      _phone(tester);
      SharedPreferences.setMockInitialValues({'gems_intro_seen_': true});
      final g = _gems(initial: [_e('workout:a', 10, gemReasonWorkout, DateTime.utc(2026, 10, 27, 18))]);
      await tester.pumpWidget(MaterialApp(home: GemsScreen(gems: g)));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('gems-intro')), findsNothing);
      await tester.pumpWidget(MaterialApp(home: GemsScreen(key: const ValueKey('2'), gems: _gems())));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('gems-intro')), findsOneWidget);
      // Checked before scrolling: with the food rules (0.14.0) the list is
      // longer and the balance card leaves the lazy list when scrolled away.
      expect(tester.widget<Text>(find.byKey(const ValueKey('gems-balance-value'))).data, '0');
      await tester.scrollUntilVisible(find.byKey(const ValueKey('gems-empty')), 200);
      expect(find.byKey(const ValueKey('gems-empty')), findsOneWidget);
    });

    // 0.17.0 (G1-A): the strip and the chip at the top are gone; the
    // balance lives in the progress strip (g1a_home_test.dart).
    testWidgets('the top header carries no backup strip and no chip any more', (tester) async {
      _phone(tester);
      Gems.instance = _gems(initial: [_e('workout:a', 10, gemReasonWorkout, DateTime.utc(2026, 10, 27))]);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: VaultHeader(holder: VaultHolder.current)),
      ));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('vault-indicator')), findsNothing);
      expect(find.byKey(const ValueKey('gem-chip')), findsNothing);
      expect(find.text('10'), findsNothing);
    });
  });

  group('reward screen', () {
    testWidgets('counts up, lists the reasons, skippable by tap', (tester) async {
      _phone(tester);
      final added = [
        _e('workout:a', 10, gemReasonWorkout, DateTime.utc(2026, 10, 28)),
        _e('pr:a:1', 3, gemReasonPr, DateTime.utc(2026, 10, 28)),
        _e('streak:x', 2, gemReasonStreak, DateTime.utc(2026, 10, 28)),
      ];
      var closed = false;
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                await showGemReward(context, GemResult(added, 40));
                closed = true;
              },
              child: const Text('go'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('go'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('gem-reward')), findsOneWidget);
      expect(find.text('Session complete!'), findsOneWidget);
      await tester.pump(GemRewardScreen.duration);
      expect(tester.widget<Text>(find.byKey(const ValueKey('gem-reward-total'))).data, '+15');
      expect(find.text('40'), findsOneWidget); // the chip reached the new balance
      expect(find.byKey(const ValueKey('gem-reason-pr')), findsOneWidget);
      expect(find.byKey(const ValueKey('gem-reward-photo-hint')), findsOneWidget);
      await tester.tap(find.text('Session complete!'));
      await tester.pumpAndSettle();
      expect(closed, isTrue);
      expect(find.byKey(const ValueKey('gem-reward')), findsNothing);
    });

    testWidgets('reduced motion: the end frame at once', (tester) async {
      _phone(tester);
      await tester.pumpWidget(MaterialApp(
        builder: (c, child) => MediaQuery(data: MediaQuery.of(c).copyWith(disableAnimations: true), child: child!),
        home: GemRewardScreen(
          added: [_e('workout:a', 10, gemReasonWorkout, DateTime.utc(2026, 10, 28))],
          balanceBefore: 0,
          balanceAfter: 10,
        ),
      ));
      await tester.pump();
      expect(tester.widget<Text>(find.byKey(const ValueKey('gem-reward-total'))).data, '+10');
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('nothing earned: no screen', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => TextButton(onPressed: () => showGemReward(context, GemResult.none), child: const Text('go')),
        ),
      ));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(find.byType(GemRewardScreen), findsNothing);
    });
  });

  group('finish flow', () {
    Future<List<HapticStrength>> fakeHaptics() async {
      final played = <HapticStrength>[];
      var t = DateTime(2026);
      Haptics.instance = Haptics(driver: (s) async => played.add(s), clock: () => t = t.add(const Duration(seconds: 1)));
      return played;
    }

    Future<void> slideToStop(WidgetTester tester) async {
      final thumb = find.byKey(const ValueKey('slide-thumb'));
      await tester.ensureVisible(thumb);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.drag(thumb, const Offset(800, 0));
      await tester.pump();
    }

    testWidgets('slide to stop: reward haptic + reward screen, then the photo step, then +5', (tester) async {
      _phone(tester);
      final played = await fakeHaptics();
      final g = Gems.instance = _gems();
      final ref = MediaRef(kind: kindPhoto, bytes: 1000);
      CheckinCapture.photo = () async => (ref: ref, error: null);
      final w = Workout.start(DateTime.now().subtract(const Duration(minutes: 30)), 'Push');
      await tester.pumpWidget(MaterialApp(home: SessionScreen(workout: w)));
      await settleReal(tester, done: () => find.byKey(const ValueKey('slide-thumb')).evaluate().isNotEmpty);
      await slideToStop(tester);
      await settleReal(tester, done: () => find.byKey(const ValueKey('gem-reward')).evaluate().isNotEmpty);
      expect(w.isDone, isTrue); // saved before any reward
      expect(played, contains(HapticStrength.doublePulse));
      expect(played.where((s) => s == HapticStrength.doublePulse), hasLength(1));
      expect(g.balance.value, 12); // +10 session, +2 streak day
      expect(find.byKey(const ValueKey('checkin-photo')), findsNothing); // the photo comes after
      await tester.pump(GemRewardScreen.duration);
      await tester.tap(find.byKey(const ValueKey('gem-reward-continue')));
      await settleReal(tester, done: () => find.byKey(const ValueKey('checkin-photo')).evaluate().isNotEmpty);
      await tester.pump(const Duration(milliseconds: 600)); // the sheet slides in
      await tester.tap(find.byKey(const ValueKey('checkin-photo')));
      await settleReal(tester, minimum: const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('checkin-save')));
      await settleReal(tester, done: () => find.byKey(const ValueKey('gem-pop')).evaluate().isNotEmpty);
      expect(find.text('+5'), findsOneWidget);
      expect(g.balance.value, 17);
      await tester.pump(const Duration(seconds: 2)); // the pop goes away by itself
      expect(find.byKey(const ValueKey('gem-pop')), findsNothing);
      expect((await g.store.entries()).map((e) => e.key), containsAll(['photo:${w.id}', 'workout:${w.id}']));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('a 2 minute session: vibrates, no reward screen, straight to the check-in', (tester) async {
      _phone(tester);
      final played = await fakeHaptics();
      final g = Gems.instance = _gems();
      final w = Workout.start(DateTime.now().subtract(const Duration(minutes: 2)), 'Quick');
      await tester.pumpWidget(MaterialApp(home: SessionScreen(workout: w)));
      await settleReal(tester, done: () => find.byKey(const ValueKey('slide-thumb')).evaluate().isNotEmpty);
      await slideToStop(tester);
      await settleReal(tester, done: () => find.byKey(const ValueKey('checkin-photo')).evaluate().isNotEmpty);
      await tester.pump(const Duration(milliseconds: 600)); // the sheet slides in
      expect(find.byType(GemRewardScreen), findsNothing);
      expect(played, contains(HapticStrength.doublePulse));
      expect(g.balance.value ?? 0, 0);
      await tester.tap(find.byKey(const ValueKey('checkin-skip')));
      await settleReal(tester, done: () => find.byKey(const ValueKey('checkin-skip')).evaluate().isEmpty);
      expect(find.byKey(const ValueKey('gem-pop')), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('a broken wallet never blocks the finish or the check-in', (tester) async {
      _phone(tester);
      await fakeHaptics();
      Gems.instance = Gems(store: MemoryGemStore(), context: () async => throw StateError('no data'));
      final w = Workout.start(DateTime.now().subtract(const Duration(minutes: 30)), 'Push');
      await tester.pumpWidget(MaterialApp(home: SessionScreen(workout: w)));
      await settleReal(tester, done: () => find.byKey(const ValueKey('slide-thumb')).evaluate().isNotEmpty);
      await slideToStop(tester);
      await settleReal(tester, done: () => find.byKey(const ValueKey('checkin-photo')).evaluate().isNotEmpty);
      await tester.pump(const Duration(milliseconds: 600)); // the sheet slides in
      expect(w.isDone, isTrue);
      expect(find.byType(GemRewardScreen), findsNothing);
      await tester.tap(find.byKey(const ValueKey('checkin-skip')));
      await settleReal(tester, done: () => find.byKey(const ValueKey('checkin-skip')).evaluate().isEmpty);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
