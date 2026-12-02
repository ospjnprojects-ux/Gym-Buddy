// Golden images of 0.12.3 (ADDENDUM Y): the friendly notification-permission
// sheet (ask / permanently denied) and the Reminders hub top (master card
// with the "Notifications are off" banner and the "Today" card that says
// what fires and why), plus the Daily check and status / background log
// sections. Light and dark, real fonts. Regenerate:
//   flutter test --update-goldens test/v123_golden_test.dart
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/native/native.dart';
import 'package:gymbuddy/reminders/reminder_models.dart';
import 'package:gymbuddy/reminders/reminder_scheduler.dart';
import 'package:gymbuddy/reminders/target_times.dart';
import 'package:gymbuddy/reminders/tick_log.dart';
import 'package:gymbuddy/reminders_ui/reminder_hub.dart';
import 'package:gymbuddy/reminders_ui/reminder_permission.dart';
import 'package:gymbuddy/reminders_ui/reminders_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'reminder_fakes.dart';
import 'today_fakes.dart' show goldenTheme;
import 'today_golden_test.dart' show loadRealFonts;
import 'v110_ui_test.dart' show history;

/// Thursday 8 October 2026, 12:00.
final _now = DateTime(2026, 10, 8, 12);
const _shot = ValueKey('shot');

Future<void> _size(WidgetTester t, Size logical, {double dpr = 2}) async {
  t.view.physicalSize = logical * dpr;
  t.view.devicePixelRatio = dpr;
  addTearDown(t.view.reset);
}

Future<void> _settle(WidgetTester t, [int n = 12]) async {
  for (var i = 0; i < n; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

String _n(String name, Brightness b) => b == Brightness.dark ? '${name}_dark' : name;

Widget _app(Widget home, Brightness b) => RepaintBoundary(
  key: _shot,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: goldenTheme(Brightness.light),
    darkTheme: goldenTheme(Brightness.dark),
    themeMode: b == Brightness.dark ? ThemeMode.dark : ThemeMode.light,
    home: home,
  ),
);

/// Default settings (on), a 19:00 target, usual Monday / Thursday workouts,
/// a food diary in use and one weigh-in already sent this morning.
Future<ReminderHub> _hub() async {
  final h = ReminderHub.memory(
    source: MemoryReminderDataSource(
      workoutList: history(_now),
      gymList: [ironTemple()],
      meals: {'2026-10-07'},
    ),
    clock: () => _now,
  );
  await h.scheduler.saveTargets(const TargetTimes(global: 19 * 60));
  await h.scheduler.log.add(
    LogEntry(key: 'weighin:2026-10-08', type: 'weigh_in', day: '2026-10-08', at: DateTime(2026, 10, 8, 7, 31), status: LogStatus.sent),
  );
  await addCrumbs(h.tickLog, [
    TickCrumb(at: DateTime(2026, 10, 8, 7, 31), reason: 'periodic', decision: 'sent', detail: 'Weigh-in (weighin:2026-10-08)'),
    TickCrumb(at: DateTime(2026, 10, 8, 7, 46), reason: 'periodic', decision: 'none', detail: 'nothing due, next 18:15'),
    TickCrumb(at: DateTime(2026, 10, 8, 11, 2), reason: 'due', decision: 'skip', detail: 'cleared weighin:2026-10-08: done'),
  ], _now);
  (NativeScheduler.current as FakeNativeScheduler).lastTick = DateTime(2026, 10, 8, 11, 47);
  return h;
}

class _SheetHost extends StatefulWidget {
  const _SheetHost({this.blocked = false});
  final bool blocked;

  @override
  State<_SheetHost> createState() => _SheetHostState();
}

class _SheetHostState extends State<_SheetHost> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => showReminderPermissionSheet(context, blocked: widget.blocked));
  }

  @override
  Widget build(BuildContext context) => const Scaffold(body: SizedBox.expand());
}

void main() {
  setUpAll(loadRealFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> golden(WidgetTester t, String name, [Finder? f]) =>
      expectLater(f ?? find.byKey(_shot), matchesGoldenFile('goldens/v123_$name.png'));

  for (final b in Brightness.values) {
    testWidgets('golden permission sheet ${b.name}', (t) async {
      await _size(t, const Size(412, 860));
      await t.pumpWidget(_app(const _SheetHost(), b));
      await _settle(t);
      expect(find.byKey(const ValueKey('perm-sheet')), findsOneWidget);
      await golden(t, _n('permission_sheet', b));
    });

    testWidgets('golden reminders hub ${b.name}', (t) async {
      debugDisableShadows = false;
      try {
        await _size(t, const Size(412, 5600));
        final h = await _hub();
        await t.pumpWidget(_app(RemindersScreen(hub: h), b));
        await t.pumpAndSettle();
        expect(find.byKey(const ValueKey('rem-banner')), findsOneWidget);
        await golden(t, _n('rem_master_banner', b), find.byKey(const ValueKey('rem-master')));
        await golden(t, _n('rem_today', b), find.byKey(const ValueKey('rem-today')));
        await golden(t, _n('rem_daily', b), find.byKey(const ValueKey('rem-daily-card')));
        await golden(t, _n('rem_status', b), find.byKey(const ValueKey('rem-status')));
      } finally {
        debugDisableShadows = true;
      }
    });
  }

  testWidgets('golden permission sheet, permanently denied', (t) async {
    await _size(t, const Size(412, 860));
    await t.pumpWidget(_app(const _SheetHost(blocked: true), Brightness.light));
    await _settle(t);
    await golden(t, 'permission_sheet_blocked');
  });

  testWidgets('golden status with the battery hint', (t) async {
    await _size(t, const Size(412, 5600));
    final h = await _hub();
    (NativeNotifications.current as FakeNativeNotifications).permission = NativePermission.granted;
    (NativeScheduler.current as FakeNativeScheduler).lastTick = DateTime(2026, 10, 6, 21, 10);
    await t.pumpWidget(_app(RemindersScreen(hub: h), Brightness.light));
    await t.pumpAndSettle();
    await golden(t, 'rem_status_battery', find.byKey(const ValueKey('rem-status')));
  });

  testWidgets('settings defaults used by the goldens', (t) async {
    expect(const ReminderSettings().enabled, isTrue);
  });
}
