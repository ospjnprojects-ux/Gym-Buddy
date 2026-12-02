// ADDENDUM G1-C: the home-screen food widget's Dart side (fake native layer):
// data writes, the 'gymbuddy/widgets' updateFood call, the camera deep link
// (cold start and warm start through the reminder hub) and signed-out/stale taps.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/db.dart' show Scope;
import 'package:gymbuddy/food_model.dart';
import 'package:gymbuddy/native/native.dart';
import 'package:gymbuddy/nutrition_dash/food_scan_router.dart';
import 'package:gymbuddy/nutrition_dash/food_widget_sync.dart';
import 'package:gymbuddy/reminders_ui/reminder_hub.dart';

import 'g1c_fixtures.dart';

FakeNativeWidgets get _w => NativeWidgets.current as FakeNativeWidgets;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('food widget data', () {
    late ValueNotifier<int> changes;
    late List<FoodEntry> diary;
    late DateTime now;
    late int loads;

    FoodWidgetSync sync() => FoodWidgetSync(
      loadDay: (d) async {
        loads++;
        return diary.where((e) => e.date == d).toList();
      },
      goal: () async => 2000,
      clock: () => now,
      changes: changes,
    );

    setUp(() {
      changes = ValueNotifier(0);
      diary = fullDay();
      now = DateTime(2026, 11, 5, 18);
      loads = 0;
    });

    test('attach writes today; a burst of diary changes is one more write', () async {
      final s = sync()..attach();
      await pumpEventQueue();
      expect(_w.foods, hasLength(1));
      expect(loads, 1);
      expect(_w.lastFood!['kcal'], 1596);
      expect(_w.lastFood!['goal'], 2000);
      expect(_w.lastFood!['date'], '2026-11-05');
      diary.add(food('Banana', date: '2026-11-05', time: '21:00', kcal: 105, p: 1.3, c: 27, f: 0.4));
      changes.value++;
      changes.value++;
      changes.value++;
      await pumpEventQueue();
      expect(_w.foods, hasLength(2));
      expect(loads, 2, reason: 'three changes, one read');
      expect(_w.lastFood!['kcal'], 1701);
      expect(_w.snapshots, isEmpty, reason: 'never touches the shared widget snapshot');
      s.detach(signedOut: false);
      changes.value++;
      await pumpEventQueue();
      expect(_w.foods, hasLength(2), reason: 'detached: no more writes');
    });

    test('a new day: today is written, not yesterday', () async {
      final s = sync()..attach();
      await pumpEventQueue();
      now = DateTime(2026, 11, 6, 7);
      s.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await pumpEventQueue();
      expect(_w.lastFood!['date'], '2026-11-06');
      expect(_w.lastFood!['kcal'], 0);
      expect(_w.lastFood!['count'], 0);
      s.detach(signedOut: false);
    });

    test('signing out clears the widget (no previous user\'s day on the home screen)', () async {
      final s = sync()..attach();
      await pumpEventQueue();
      s.detach(signedOut: true);
      await pumpEventQueue();
      expect(_w.lastFood, isEmpty);
    });

    test('no database: nothing is written, nothing throws', () async {
      final s = FoodWidgetSync(loadDay: (_) async => throw StateError('no db'), goal: () async => 0, changes: changes)
        ..attach();
      await pumpEventQueue();
      expect(_w.foods, isEmpty);
      s.detach(signedOut: false);
    });
  });

  group('platform channel', () {
    const ch = MethodChannel('gymbuddy/widgets');
    final calls = <MethodCall>[];
    setUp(() {
      calls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(ch, (c) async {
        calls.add(c);
        if (c.method == 'installed') return {'streak': 1, 'food': 2};
        if (c.method == 'requestPin') return true;
        return null;
      });
    });
    tearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(ch, null));

    test('updateFood sends a JSON string; installed counts the food widget; pin "food"', () async {
      final w = PlatformNativeWidgets();
      await w.updateFood({'date': '2026-11-05', 'kcal': 12, 'protein': null});
      expect(calls.single.method, 'updateFood');
      expect(jsonDecode(calls.single.arguments as String), {'date': '2026-11-05', 'kcal': 12, 'protein': null});
      final n = await w.installed();
      expect(n.food, 2);
      expect(n.total, 3);
      expect(await w.requestPin(WidgetKind.food), isTrue);
      expect(calls.last.arguments, 'food');
    });

    test('an old native side (no plugin) is ignored', () async {
      await PlatformNativeWidgets(channel: const MethodChannel('gymbuddy/widgets_missing')).updateFood({'kcal': 1});
    });
  });

  group('camera deep link', () {
    late List<String> opened;
    late Completer<void> flowDone;
    late DateTime now;

    FoodScanRouter router({bool signedIn = true}) => FoodScanRouter(
      flow: (ctx, date) {
        opened.add(date);
        return flowDone.future;
      },
      signedIn: () => signedIn,
      clock: () => now,
    );

    setUp(() {
      opened = [];
      flowDone = Completer();
      now = DateTime(2026, 11, 5, 18, 30);
    });

    testWidgets('warm start: the hub hands the widget action to the scan flow, not the Timeline', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('home'))));
      final r = FoodScanRouter.instance = router();
      final hub = ReminderHub.memory(clock: () => now);
      await hub.handleAction(NotificationAction(origin: 'widget', action: FoodScanRouter.action, at: now));
      expect(opened, ['2026-11-05']);
      expect(r.lastOutcome, 'opened');
      expect(ReminderHub.intents.value, isNull);
      // A second tap while the scanner is open does not stack another one.
      expect(await r.request(at: now), isFalse);
      expect(r.lastOutcome, 'already_open');
      flowDone.complete();
      await tester.pumpAndSettle();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      final again = await r.request(at: now);
      expect(again, isTrue, reason: r.lastOutcome);
    });

    testWidgets('cold start: the queued tap is picked up when the home screen attaches the hub', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('home'))));
      FoodScanRouter.instance = router();
      final n = NativeNotifications.current as FakeNativeNotifications;
      n.deliver(NotificationAction(origin: 'widget', action: FoodScanRouter.action, at: now.subtract(const Duration(seconds: 20))));
      final hub = ReminderHub.memory(clock: () => now);
      await hub.takePendingActions();
      expect(opened, ['2026-11-05']);
    });

    testWidgets('a tap that waited too long (e.g. behind a login) is dropped', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('home'))));
      final r = router();
      expect(await r.request(at: now.subtract(const Duration(minutes: 5))), isFalse);
      expect(r.lastOutcome, 'stale');
      expect(opened, isEmpty);
    });

    testWidgets('signed out: the app just opens (no scanner)', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('login'))));
      final r = router(signedIn: false);
      expect(await r.request(at: now), isFalse);
      expect(r.lastOutcome, 'signed_out');
      expect(opened, isEmpty);
    });

    test('the default sign-in check follows the session scope', () {
      final r = FoodScanRouter();
      Scope.uid = '';
      expect(r.signedIn(), isFalse);
      Scope.uid = 'u1';
      expect(r.signedIn(), isTrue);
    });

    testWidgets('the default navigator lookup finds the app navigator', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('home'))));
      expect(rootNavigator(), isNotNull);
      expect(rootNavigator()!.overlay, isNotNull);
    });

    test('other widget actions still reach the hub as before', () async {
      FoodScanRouter.instance = router();
      final hub = ReminderHub.memory(clock: () => now);
      await hub.handleAction(const NotificationAction(origin: 'widget', action: 'tap', route: NotificationRoute.timeline));
      expect(ReminderHub.intents.value?.kind, ReminderIntentKind.timeline);
      expect(opened, isEmpty);
    });
  });
}
