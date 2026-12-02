// Golden images of 0.11.0 (ADDENDUM V Phase 2): the Reminders settings
// sections, the notification-permission explanation, the presence
// disclosure, the travel provider section, the Progress "Gym time" card
// (data / empty / scrubbed) and the Timeline chip + hero ETA line, light and
// dark, with real fonts. Regenerate:
//   flutter test --update-goldens test/v110_golden_test.dart
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/native/native.dart';
import 'package:gymbuddy/progress/progress_model.dart';
import 'package:gymbuddy/progress_ui/gym_time_card.dart';
import 'package:gymbuddy/reminders/gym_score.dart';
import 'package:gymbuddy/reminders/reminder_models.dart';
import 'package:gymbuddy/reminders/reminder_scheduler.dart';
import 'package:gymbuddy/reminders/target_times.dart';
import 'package:gymbuddy/reminders_ui/reminder_hub.dart';
import 'package:gymbuddy/reminders_ui/reminder_widgets.dart';
import 'package:gymbuddy/reminders_ui/reminders_screen.dart';
import 'package:gymbuddy/today_screen.dart';
import 'package:gymbuddy/travel/travel_models.dart';
import 'package:gymbuddy/workout_model.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'reminder_fakes.dart';
import 'today_fakes.dart';
import 'today_golden_test.dart' show loadRealFonts;
import 'v110_ui_test.dart' show GlanceSource, history;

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

/// A configured hub: reminders on, a target, a Monday target of its own,
/// weekly weigh-ins and photos, presence on (step 2 still open), TomTom
/// chosen but not allowed yet.
Future<ReminderHub> _hub() async {
  final h = ReminderHub.memory(
    source: MemoryReminderDataSource(workoutList: history(_now), gymList: [ironTemple()]),
    clock: () => _now,
  );
  await h.scheduler.saveSettings(
    const ReminderSettings(
      enabled: true,
      weighIn: WeighInFrequency.weekly,
      photoEnabled: true,
      presenceEnabled: true,
    ),
  );
  await h.scheduler.saveTargets(const TargetTimes(global: 19 * 60, perWeekday: {1: 18 * 60 + 30}));
  await h.travelSettings.save('u1', const TravelSettings(provider: TravelProviderId.tomtom));
  final n = NativeNotifications.current as FakeNativeNotifications;
  n.permission = NativePermission.granted;
  final p = NativePresence.current as FakeNativePresence;
  p.status = const LocationPermissionStatus(
    foreground: NativePermission.granted,
    precise: true,
    sdk: 34,
    backgroundViaSettings: true,
  );
  (NativeWidgets.current as FakeNativeWidgets).counts = const WidgetCounts(streak: 1);
  return h;
}

GymTimeData _gymData({bool empty = false, bool target = true}) {
  final ws = <Workout>[];
  if (!empty) {
    const offsets = [25, 14, -6, 3, 41, 8, -12, 0, 18, -3, 6, 2, -20, 9, 1, -4, 12, 5];
    for (var i = 0; i < offsets.length; i++) {
      final day = DateTime(2026, 8, 20).add(Duration(days: i * 3));
      ws.add(doneAt(DateTime(day.year, day.month, day.day, 19, 0).add(Duration(minutes: offsets[i]))));
    }
  }
  final report = buildGymReport(workouts: ws, targets: TargetTimes(global: target ? 19 * 60 : null), now: _now);
  return GymTimeData(
    report: report,
    hasTarget: target,
    targetMinutes: target ? 19 * 60 : null,
    learnedMinutes: 19 * 60 + 6,
    learnedSamples: ws.length,
  );
}

void main() {
  setUpAll(loadRealFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> golden(WidgetTester t, String name, [Finder? f]) =>
      expectLater(f ?? find.byKey(_shot), matchesGoldenFile('goldens/v110_$name.png'));

  // ------------------------------------------------------ reminders page

  const allSections = ['master', 'gymtime', 'before', 'checklist', 'measure', 'goals', 'presence', 'travel', 'widgets', 'status'];
  const darkSections = {'master', 'gymtime', 'presence', 'travel', 'status'};
  for (final b in Brightness.values) {
    testWidgets('golden reminders sections ${b.name}', (t) async {
      debugDisableShadows = false;
      try {
        await _size(t, const Size(412, 4400));
        final h = await _hub();
        await t.pumpWidget(_app(RemindersScreen(hub: h), b));
        await t.pumpAndSettle();
        for (final s in allSections) {
          if (b == Brightness.dark && !darkSections.contains(s)) continue;
          await golden(t, _n('rem_$s', b), find.byKey(ValueKey('rem-$s')));
        }
      } finally {
        debugDisableShadows = true;
      }
    });
  }

  testWidgets('golden reminders first run (fresh user: on by default since 0.12.3)', (t) async {
    await _size(t, const Size(412, 900));
    final h = ReminderHub.memory(clock: () => _now);
    await t.pumpWidget(_app(RemindersScreen(hub: h), Brightness.light));
    await t.pumpAndSettle();
    await golden(t, 'rem_first_run');
  });

  testWidgets('golden travel section: fixed minutes', (t) async {
    await _size(t, const Size(412, 4400));
    final h = await _hub();
    await h.travelSettings.save('u1', const TravelSettings());
    await t.pumpWidget(_app(RemindersScreen(hub: h), Brightness.light));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('travel-test')));
    await t.pumpAndSettle();
    await golden(t, 'rem_travel_fixed', find.byKey(const ValueKey('rem-travel')));
  });

  // ------------------------------------------------------------- dialogs

  for (final b in Brightness.values) {
    testWidgets('golden notification permission explanation ${b.name}', (t) async {
      await _size(t, const Size(412, 860));
      await t.pumpWidget(_app(_DialogHost((c) => showNotificationExplainer(c)), b));
      await _settle(t);
      await golden(t, _n('notif_explainer', b));
    });

    testWidgets('golden presence disclosure ${b.name}', (t) async {
      await _size(t, const Size(412, 860));
      await t.pumpWidget(_app(_DialogHost((c) => showPresenceDisclosure(c)), b));
      await _settle(t);
      await golden(t, _n('presence_disclosure', b));
    });
  }

  testWidgets('golden notification blocked explanation', (t) async {
    await _size(t, const Size(412, 860));
    await t.pumpWidget(_app(_DialogHost((c) => showNotificationExplainer(c, blocked: true)), Brightness.light));
    await _settle(t);
    await golden(t, 'notif_blocked');
  });

  // ------------------------------------------------------- gym time card

  Widget card(GymTimeData d, {int? sel}) => Scaffold(
    body: SingleChildScrollView(
      child: Builder(
        builder: (c) => ColoredBox(
          color: Theme.of(c).colorScheme.surface,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: GymTimeCard(data: d, emphasis: 0.8, initialSelected: sel),
          ),
        ),
      ),
    ),
  );

  for (final b in Brightness.values) {
    testWidgets('golden gym time card ${b.name}', (t) async {
      debugDisableShadows = false;
      try {
        await _size(t, const Size(412, 420));
        await t.pumpWidget(_app(card(_gymData()), b));
        await _settle(t);
        await golden(t, _n('gym_time_card', b), find.byKey(const ValueKey('graph-gym-time')));
      } finally {
        debugDisableShadows = true;
      }
    });

    testWidgets('golden gym time card empty ${b.name}', (t) async {
      debugDisableShadows = false;
      try {
        await _size(t, const Size(412, 300));
        await t.pumpWidget(_app(card(_gymData(empty: true, target: false)), b));
        await _settle(t);
        await golden(t, _n('gym_time_empty', b), find.byKey(const ValueKey('graph-gym-time')));
      } finally {
        debugDisableShadows = true;
      }
    });
  }

  testWidgets('golden gym time card scrubbed', (t) async {
    debugDisableShadows = false;
    try {
      await _size(t, const Size(412, 420));
      await t.pumpWidget(_app(card(_gymData(), sel: 4), Brightness.light));
      await _settle(t);
      await golden(t, 'gym_time_scrub', find.byKey(const ValueKey('graph-gym-time')));
    } finally {
      debugDisableShadows = true;
    }
  });

  // ------------------------------------------------------------- timeline

  Future<void> timeline(WidgetTester t, String name, MemorySource src, {Brightness b = Brightness.light, Size size = const Size(412, 860), double scale = 1, Future<void> Function()? act}) async {
    debugDisableShadows = false;
    try {
      await _size(t, size, dpr: 1.25);
      t.view.padding = const FakeViewPadding(top: 24 * 1.25);
      await t.pumpWidget(RepaintBoundary(key: _shot, child: todayHarness(src, brightness: b, textScale: scale)));
      await _settle(t);
      if (act != null) {
        await act();
        await _settle(t);
      }
      await golden(t, name);
    } finally {
      debugDisableShadows = true;
    }
  }

  for (final b in Brightness.values) {
    testWidgets('golden timeline hero ETA + bar chips ${b.name}', (t) async {
      await timeline(t, _n('timeline_eta', b), GlanceSource.demo(), b: b);
    });
  }

  testWidgets('golden timeline done workout card with its chip', (t) async {
    final src = GlanceSource.demo();
    await timeline(t, 'timeline_chip_card', src, act: () async {
      final s = t.state<TodayScreenState>(find.byType(TodayScreen));
      s.scrollController.jumpTo(s.anchorOf('w:${src.doneId}'));
      await t.pump();
      await _settle(t, 4);
      await t.tap(find.byKey(ValueKey('bar-head-${src.doneId}')));
    });
  });

  testWidgets('golden timeline empty today with ETA', (t) async {
    await timeline(t, 'timeline_empty_eta', GlanceSource.demo(empty: true));
  });

  testWidgets('golden timeline 360x640 text 1.3', (t) async {
    await timeline(t, 'timeline_small_1_3', GlanceSource.demo(), size: const Size(360, 640), scale: 1.3);
  });
}

/// The Reminders page behind a dialog opened by [open] (the real route,
/// with its scrim).
class _DialogHost extends StatefulWidget {
  const _DialogHost(this.open);
  final Future<void> Function(BuildContext c) open;

  @override
  State<_DialogHost> createState() => _DialogHostState();
}

class _DialogHostState extends State<_DialogHost> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.open(context));
  }

  @override
  Widget build(BuildContext context) => RemindersScreen(hub: ReminderHub.memory(clock: () => _now));
}
