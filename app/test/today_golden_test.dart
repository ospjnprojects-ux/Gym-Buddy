// Golden images of the Timeline WHEEL (visual QA, ADDENDUM L / Q). Real
// Roboto and Material Icons fonts from the Flutter SDK cache, so text is
// legible. Regenerate: flutter test --update-goldens test/today_golden_test.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart' hide testWidgets;
import 'package:flutter_test/flutter_test.dart' as flutter_test show testWidgets;
import 'package:gymbuddy/today_screen.dart';
import 'package:gymbuddy/workout_model.dart';

import 'today_fakes.dart';

Future<ByteData> _font(String path) async => ByteData.sublistView(await File(path).readAsBytes());

Future<void> loadRealFonts() async {
  final root = Platform.environment['FLUTTER_ROOT'] ?? r'C:\src\flutter';
  final dir = '$root/bin/cache/artifacts/material_fonts';
  final roboto = FontLoader('Roboto');
  for (final f in ['regular', 'medium', 'bold', 'black', 'light']) {
    roboto.addFont(_font('$dir/roboto-$f.ttf'));
  }
  await roboto.load();
  await (FontLoader('MaterialIcons')..addFont(_font('$dir/materialicons-regular.otf'))).load();
  await loadScriptFonts();
}

/// Devanagari + Telugu for the yoga text (0.8.1): Nirmala UI from
/// C:\Windows\Fonts (Nirmala.ttf / NirmalaB.ttf, else the Nirmala.ttc
/// collection), registered as 'Nirmala UI' - the golden themes list it as a
/// fallback ([goldenTheme]); on a phone Android's own fonts do this. Skipped
/// gracefully when absent (the script glyphs then show as boxes).
Future<bool> loadScriptFonts() async {
  const dir = r'C:\Windows\Fonts';
  final files = [
    for (final f in ['Nirmala.ttf', 'NirmalaB.ttf'])
      if (File('$dir/$f').existsSync()) '$dir/$f',
  ];
  if (files.isEmpty && File('$dir/Nirmala.ttc').existsSync()) files.add('$dir/Nirmala.ttc');
  if (files.isEmpty) return false;
  final loader = FontLoader('Nirmala UI');
  for (final f in files) {
    loader.addFont(_font(f));
  }
  try {
    await loader.load();
    return true;
  } catch (_) {
    return false;
  }
}

const _dpr = 1.25;

Future<void> _size(WidgetTester tester, Size logical, {double dpr = _dpr}) async {
  tester.view.physicalSize = logical * dpr;
  tester.view.devicePixelRatio = dpr;
  tester.view.padding = FakeViewPadding(top: 24 * dpr);
  addTearDown(tester.view.reset);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

TodayScreenState _state(WidgetTester tester) => tester.state<TodayScreenState>(find.byType(TodayScreen));

/// Puts row [key] on the centre line.
Future<void> _centre(WidgetTester tester, String key) async {
  final s = _state(tester);
  s.scrollController.jumpTo(s.anchorOf(key));
  await _settle(tester);
}

String _id(MemorySource src, String title, String date) => src.live.firstWhere((w) => w.title == title && w.date == date).id;

Future<void> _golden(WidgetTester tester, String name) =>
    expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/$name.png'));

void main() {
  setUpAll(loadRealFonts);
  // Real (blurred) shadows, as on a phone; restored before the test ends.
  void testWidgets(String name, Future<void> Function(WidgetTester) body) => flutter_test.testWidgets(
    name,
    (tester) async {
      debugDisableShadows = false;
      try {
        await body(tester);
      } finally {
        debugDisableShadows = true;
      }
    },
  );
  const phone = Size(412, 892);

  testWidgets('today centred: yesterday sliver behind, tomorrow peek, 4 lanes', (tester) async {
    await _size(tester, phone);
    await tester.pumpWidget(todayHarness(demoSource()));
    await _settle(tester);
    expect(_state(tester).gutterSlots, 4);
    await _golden(tester, 'today_planned');
  });

  // At a phone's real density (3x): the lanes straight and clean, the rows
  // at the ends upright and crisp.
  testWidgets('dpr 3: today centred, and history mid-scroll with many lanes', (tester) async {
    await _size(tester, phone, dpr: 3);
    await tester.pumpWidget(todayHarness(demoSource()));
    await _settle(tester);
    await _golden(tester, 'today_planned_dpr3');
    await tester.pumpWidget(todayHarness(manyLanesSource(), key: const ValueKey('many')));
    await _settle(tester);
    final s = _state(tester);
    final a = s.anchorOf(s.rows.firstWhere((r) => r.date == '2026-10-01').key);
    final b = s.anchorOf(s.rows.lastWhere((r) => r.date == '2026-10-01').key);
    s.scrollController.jumpTo((a + b) / 2 + 17);
    await tester.pump();
    await _golden(tester, 'today_many_lanes_dpr3');
  });

  testWidgets('today done', (tester) async {
    await _size(tester, phone);
    await tester.pumpWidget(todayHarness(demoSource(todayDone: true)));
    await _settle(tester);
    await _golden(tester, 'today_done');
  });

  testWidgets('mid-scroll between today and yesterday', (tester) async {
    await _size(tester, phone);
    await tester.pumpWidget(todayHarness(demoSource()));
    await _settle(tester);
    final s = _state(tester);
    final a = s.anchorOf(s.centreKey!), b = s.anchorOf('untracked:2026-10-05');
    s.scrollController.jumpTo(a + (b - a) * 0.45);
    await tester.pump();
    await _golden(tester, 'today_mid_scroll');
  });

  // A past bar expands EXACTLY like today's card: summary first (pencil top
  // right, centred Repeat today, the background tinted with the session
  // colour), then the details opened by a tap on the summary.
  Future<void> expandedBar(WidgetTester tester, Brightness b, String name) async {
    await _size(tester, phone);
    final src = demoSource();
    await tester.pumpWidget(todayHarness(src, brightness: b));
    await _settle(tester);
    final id = _id(src, 'Morning Yoga', '2026-10-03');
    await _centre(tester, 'w:$id');
    await tester.tap(find.byKey(ValueKey('bar-head-$id')));
    await _settle(tester);
    await _golden(tester, name);
    await tester.tap(find.byKey(ValueKey('summary-$id')));
    await _settle(tester);
    await _golden(tester, '${name}_details');
  }

  testWidgets('expanded past bar: summary, details (light)', (tester) => expandedBar(tester, Brightness.light, 'today_expanded'));

  testWidgets('expanded past bar: summary, details (dark)', (tester) => expandedBar(tester, Brightness.dark, 'today_expanded_dark'));

  testWidgets('expanded planned bar: pencil in the same place, slide at the bottom', (tester) async {
    await _size(tester, phone);
    final src = demoSource();
    await tester.pumpWidget(todayHarness(src));
    await _settle(tester);
    final id = _id(src, 'Leg Day', '2026-10-07');
    await _centre(tester, 'w:$id');
    await tester.tap(find.byKey(ValueKey('bar-head-$id')));
    await _settle(tester);
    await _golden(tester, 'today_expanded_planned');
  });

  // 0.9.4: the open card collapses WITH the finger - frames held mid-drag.
  testWidgets('drag-collapse sequence: 25, 50, 75 % following the finger', (tester) async {
    await _size(tester, phone);
    final src = demoSource();
    await tester.pumpWidget(todayHarness(src));
    await _settle(tester);
    final id = _id(src, 'Leg Day', '2026-10-07');
    await _centre(tester, 'w:$id');
    await tester.tap(find.byKey(ValueKey('bar-head-$id')));
    await _settle(tester);
    final s = _state(tester);
    final g = await tester.startGesture(tester.getCenter(find.byKey(ValueKey('bar-head-$id'))));
    var travel = 0.0;
    for (final pct in [25, 50, 75]) {
      // Finger travel for this progress: the dead zone + pct of the distance.
      final want = 4 + 120 * pct / 100;
      await g.moveBy(Offset(0, -(want - travel)));
      travel = want;
      await tester.pump(const Duration(milliseconds: 100));
      expect(s.expansionOf(id), moreOrLessEquals(1 - pct / 100, epsilon: 1e-6));
      await _golden(tester, 'today_drag_collapse_$pct');
    }
    await g.up();
    await _settle(tester);
    await _golden(tester, 'today_drag_collapse_done');
  });

  testWidgets('two workouts today: consecutive large rows under TODAY', (tester) async {
    await _size(tester, phone);
    final src = demoSource(twoToday: true);
    await tester.pumpWidget(todayHarness(src));
    await _settle(tester);
    await _golden(tester, 'today_two');
    // Scroll up to the other one (the done morning yoga).
    await _centre(tester, 'w:${_id(src, 'Morning Yoga', fakeToday)}');
    await _golden(tester, 'today_two_first');
  });

  testWidgets('small phone, two workouts today', (tester) async {
    await _size(tester, const Size(360, 640));
    await tester.pumpWidget(todayHarness(demoSource(twoToday: true)));
    await _settle(tester);
    await _golden(tester, 'today_small_two');
  });

  testWidgets('untracked past day + rail through a rest day with caps', (tester) async {
    await _size(tester, phone);
    await tester.pumpWidget(todayHarness(demoSource()));
    await _settle(tester);
    await _centre(tester, 'untracked:2026-10-05');
    await _golden(tester, 'today_untracked');
    await _centre(tester, 'mark:2026-10-02');
    await _golden(tester, 'today_rail_rest');
  });

  testWidgets('future: end caps and planned bars', (tester) async {
    await _size(tester, phone);
    final src = demoSource();
    await tester.pumpWidget(todayHarness(src));
    await _settle(tester);
    await _centre(tester, 'w:${_id(src, 'Morning Yoga', '2026-10-08')}');
    await _golden(tester, 'today_future');
  });

  testWidgets('many lanes', (tester) async {
    await _size(tester, phone);
    await tester.pumpWidget(todayHarness(manyLanesSource()));
    await _settle(tester);
    await _centre(tester, _state(tester).rows.firstWhere((r) => r.date == '2026-10-02').key);
    await _golden(tester, 'today_many_lanes');
  });

  testWidgets('one workout only: a flat page with one big card', (tester) async {
    await _size(tester, phone);
    final r = demoSessions()[1];
    final w = Workout.plan(name: r.name, routine: r, day: DateTime(2026, 10, 6), now: fakeNow);
    await tester.pumpWidget(todayHarness(MemorySource(workouts: [w], routines: [r])));
    await _settle(tester);
    await _golden(tester, 'today_one_workout');
  });

  testWidgets('many rows mid-scroll: flat belt, rows rolling over the ends', (tester) async {
    await _size(tester, phone);
    final src = demoSource();
    await tester.pumpWidget(todayHarness(src));
    await _settle(tester);
    final s = _state(tester);
    final a = s.anchorOf('w:${_id(src, 'Leg Day', '2026-10-01')}');
    final b = s.anchorOf('mark:2026-10-02');
    s.scrollController.jumpTo(a + (b - a) * 0.5);
    await tester.pump();
    await _golden(tester, 'today_belt_scroll');
  });

  testWidgets('empty first run', (tester) async {
    await _size(tester, phone);
    await tester.pumpWidget(todayHarness(MemorySource()));
    await _settle(tester);
    await _golden(tester, 'today_empty');
  });

  testWidgets('dark mode', (tester) async {
    await _size(tester, phone);
    await tester.pumpWidget(todayHarness(demoSource(), brightness: Brightness.dark));
    await _settle(tester);
    await _golden(tester, 'today_dark');
  });

  testWidgets('dark mode, past', (tester) async {
    await _size(tester, phone);
    final src = demoSource();
    await tester.pumpWidget(todayHarness(src, brightness: Brightness.dark));
    await _settle(tester);
    await _centre(tester, 'w:${_id(src, 'Push Day', '2026-10-01')}');
    await _golden(tester, 'today_dark_past');
  });

  testWidgets('small phone 360x640', (tester) async {
    await _size(tester, const Size(360, 640));
    await tester.pumpWidget(todayHarness(demoSource()));
    await _settle(tester);
    await _golden(tester, 'today_small');
  });

  testWidgets('small phone empty', (tester) async {
    await _size(tester, const Size(360, 640));
    await tester.pumpWidget(todayHarness(MemorySource()));
    await _settle(tester);
    await _golden(tester, 'today_small_empty');
  });

  testWidgets('text scale 1.3', (tester) async {
    await _size(tester, phone);
    await tester.pumpWidget(todayHarness(demoSource(), textScale: 1.3));
    await _settle(tester);
    await _golden(tester, 'today_text_1_3');
  });

  testWidgets('running workout', (tester) async {
    await _size(tester, phone);
    await tester.pumpWidget(todayHarness(demoSource(todayRunning: true)));
    await _settle(tester);
    await _golden(tester, 'today_running');
  });

  testWidgets('today details open', (tester) async {
    await _size(tester, phone);
    await tester.pumpWidget(todayHarness(demoSource()));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('hero-name')));
    await _settle(tester);
    await _golden(tester, 'today_hero_details');
  });
}
