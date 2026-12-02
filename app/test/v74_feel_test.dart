// "Timeline feel" (ADDENDUM N) as reworked by the 0.9.0 WHEEL (ADDENDUM
// Q): rigid physics with rows snapping onto the centre line, no horizontal
// gestures, the haptics policy (allow-list, rate limit, switches, audit,
// centre ticks), the session-colour background, the large-card layout
// (summary first, pencil top right, centred actions) and the Timeline name.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/haptics.dart';
import 'package:gymbuddy/main.dart';
import 'package:gymbuddy/theme.dart';
import 'package:gymbuddy/timeline/color_engine.dart';
import 'package:gymbuddy/today/backdrop.dart';
import 'package:gymbuddy/today/day_bars.dart';
import 'package:gymbuddy/today/feel.dart';
import 'package:gymbuddy/today/session_card.dart';
import 'package:gymbuddy/today/timeline_physics.dart';
import 'package:gymbuddy/today_screen.dart';
import 'package:gymbuddy/workout_model.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'today_fakes.dart';

/// Records every event that actually vibrated; the clock moves 50 ms per
/// question so the tick rate limit never hides an event (unless a test
/// drives the clock itself).
class RecordingHaptics extends Haptics {
  RecordingHaptics({super.clock}) : super(driver: (_) async {});
  final events = <HapticEvent>[];

  @override
  bool fire(HapticEvent e) {
    final ok = super.fire(e);
    if (ok) events.add(e);
    return ok;
  }
}

DateTime _t = DateTime(2026);
DateTime _step() => _t = _t.add(const Duration(milliseconds: 50));

late RecordingHaptics _rec;
late Haptics _old;

Future<MemorySource> _pump(
  WidgetTester tester,
  MemorySource src, {
  List<Workout>? opened,
  bool still = false,
  bool settle = true,
}) async {
  tester.view.physicalSize = const Size(1080, 2340);
  tester.view.devicePixelRatio = 2.625;
  addTearDown(tester.view.reset);
  final app = todayHarness(src, openWorkout: (c, w) async => opened?.add(w));
  await tester.pumpWidget(
    still ? MediaQuery(data: const MediaQueryData(disableAnimations: true), child: app) : app,
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100)); // running workouts pulse
    }
  }
  return src;
}

TodayScreenState _state(WidgetTester tester) => todayState(tester);
double _px(WidgetTester tester) => _state(tester).scrollController.offset;
final _view = find.byKey(const ValueKey('today-timeline'));
final _card = find.byKey(const ValueKey('hero-card'));

String _id(MemorySource src, String title, String date) => src.live.firstWhere((w) => w.title == title && w.date == date).id;

/// True when the wheel rests with a row exactly on the centre line.
bool _onAnchor(TodayScreenState s) {
  final p = s.scrollController.offset;
  return (s.anchorOf(s.centreKey!) - p).abs() < 0.5;
}

void main() {
  setUp(() {
    _rec = RecordingHaptics(clock: _step);
    _old = Haptics.debugReplace(_rec);
  });
  tearDown(() => Haptics.debugReplace(_old));

  // ------------------------------------------------------------- physics
  group('physics (pure)', () {
    test('fling steps: none below the threshold, one row per flick, capped', () {
      expect(flingSteps(flingMinVelocity - 1), 0);
      expect(flingSteps(flingMinVelocity), 1);
      expect(flingSteps(flingMinVelocity + velocityPerExtraRow - 1), 1);
      expect(flingSteps(flingMinVelocity + velocityPerExtraRow), 2);
      expect(flingSteps(30000), maxFlingRows);
    });

    const snaps = [-900.0, -830.0, -760.0, -690.0, -300.0, 0.0, 400.0, 470.0, 540.0];

    test('slow release: back to the origin inside the leave distance, else nearest', () {
      double r(double p, {double? origin}) =>
          snapRelease(snaps: snaps, pixels: p, velocity: 0, viewport: 700, origin: origin);
      expect(r(-830 + leaveDistance - 1, origin: -830), -830); // springs back
      expect(r(-830 - leaveDistance + 1, origin: -830), -830);
      expect(r(-790, origin: -830), -760); // past the threshold: nearest
      expect(r(-805), -830);
      expect(r(380), 400);
    });

    test('a flick travels one row; a hard one a few, never many', () {
      double r(double p, double v) => snapRelease(snaps: snaps, pixels: p, velocity: v, viewport: 700);
      expect(r(-830, -900), -900); // towards the past (smaller offsets)
      expect(r(-900, 900), -830);
      expect(r(400, 900), 470);
      expect(r(400, flingMinVelocity + velocityPerExtraRow), 540); // two rows
      expect(r(-900, 30000), 0); // capped (5 rows ahead: -830 .. 0)
    });

    test('today is a hard stop: a fling never skips over it', () {
      expect(snapRelease(snaps: snaps, pixels: -300, velocity: 30000, viewport: 700, focus: 0), 0);
      expect(snapRelease(snaps: snaps, pixels: 400, velocity: -30000, viewport: 700, focus: 0), 0);
      expect(snapRelease(snaps: snaps, pixels: -830, velocity: 30000, viewport: 700, focus: 0), 0);
    });

    test('a row taller than the screen has a free middle', () {
      const tall = [-2000.0, 0.0];
      expect(snapRelease(snaps: tall, pixels: -1000, velocity: 0, viewport: 700), -1000);
      final f = snapRelease(snaps: tall, pixels: -1000, velocity: 2000, viewport: 700);
      expect(f, closeTo(-1000 + 2000 * freeFlingSeconds, 0.01));
    });

    test('snap spring: critically damped, lands exactly, never overshoots', () {
      for (final v in [-20000.0, -3000.0, 0.0, 500.0]) {
        final s = SnapSimulation(from: 300, target: 0, velocity: v);
        var prev = 300.0;
        var t = 0.0;
        while (!s.isDone(t)) {
          final x = s.x(t);
          expect(x, greaterThanOrEqualTo(-1e-6), reason: 'v=$v t=$t'); // never crosses the target
          expect(x, lessThanOrEqualTo(prev + 1e-6), reason: 'no drift away (v=$v)');
          prev = x;
          t += 1 / 120;
          expect(t, lessThan(1.0), reason: 'settles within a second');
        }
        expect(s.x(t), 0); // exactly on target
        expect(s.dx(t), 0);
      }
      // Stiff: a 300 px landing takes about a third of a second.
      final s = SnapSimulation(from: 300, target: 0, velocity: 0);
      expect(s.isDone(0.25), isFalse);
      expect(s.isDone(0.5), isTrue);
      expect(SpringDescription.withDampingRatio(mass: snapMass, stiffness: snapStiffness).damping,
          closeTo(2 * 1.0 * 28.6356, 0.01)); // critical: c = 2*sqrt(k*m)
    });

    test('timeline physics: dead zone, no overscroll, programmatic scrolls are not snapped', () {
      final feel = TimelineFeel();
      final p = TimelinePhysics(feel: feel);
      expect(p.dragStartDistanceMotionThreshold, dragDeadZone);
      final m = FixedScrollMetrics(
        minScrollExtent: -1000,
        maxScrollExtent: 1000,
        pixels: 1000,
        viewportDimension: 700,
        axisDirection: AxisDirection.down,
        devicePixelRatio: 2,
      );
      expect(p.applyBoundaryConditions(m, 1020), 20); // clamped: no bounce
      expect(p.createBallisticSimulation(m, 0), isNull); // a jump stays put
      feel.resolve = (px, v) => 400;
      expect(p.createBallisticSimulation(m, 0), isNull); // still no finger
      feel.beginDrag();
      final sim = p.createBallisticSimulation(m, 0)!;
      expect(sim.x(10), 400); // the finger's release snaps
    });

    test('centre tracker: workout rows tick once as they reach the centre; landing on today = snap', () {
      final t = CentreTracker()..settle('today');
      expect(t.cross('today', RowFeel.today), isFalse);
      expect(t.cross('w:a', RowFeel.workout), isTrue);
      expect(t.cross('w:a', RowFeel.workout), isFalse); // no repeat while it stays
      expect(t.cross('rest', RowFeel.quiet), isFalse); // rest / untracked: silent
      expect(t.cross('w:a', RowFeel.workout), isTrue); // back again
      expect(t.land('w:a', RowFeel.workout), isFalse); // its tick already played
      expect(t.cross('today', RowFeel.today), isFalse); // crossing today: no tick
      expect(t.land('today', RowFeel.today), isTrue); // landing there: the medium snap
      expect(t.land('today', RowFeel.today), isFalse); // already there
    });
  });

  // -------------------------------------------------------- haptics policy
  group('haptics service', () {
    test('allow-list: named strengths; everything else is silent', () {
      final played = <HapticStrength>[];
      final h = Haptics(driver: (s) async => played.add(s), clock: _step);
      for (final e in HapticEvent.values) {
        h.fire(e);
      }
      expect(played, [
        HapticStrength.light, // tab
        HapticStrength.tick, // a workout row reaches the centre
        HapticStrength.medium, // landed on today
        HapticStrength.heavy, // slide complete
        HapticStrength.light, // bin hover
        HapticStrength.medium, // bin drop
        HapticStrength.medium, // nfc read
        HapticStrength.doublePulse, // reward: a session was just finished (0.13.2)
        HapticStrength.heavy, // set step
        HapticStrength.medium, // set move
        HapticStrength.heavy, // section change
      ]);
      for (final e in [HapticEvent.tap, HapticEvent.cue, HapticEvent.celebration]) {
        expect(Haptics.allowList.containsKey(e), isFalse, reason: '$e must stay silent');
        expect(h.fire(e), isFalse);
      }
    });

    test('rate limit: scroll ticks at least 40 ms apart', () {
      var now = DateTime(2026);
      final played = <HapticStrength>[];
      final h = Haptics(driver: (s) async => played.add(s), clock: () => now);
      expect(h.fire(HapticEvent.timelineBarEnter), isTrue);
      now = now.add(const Duration(milliseconds: tickMinGapMs - 1));
      expect(h.fire(HapticEvent.timelineBarEnter), isFalse);
      now = now.add(const Duration(milliseconds: 1));
      expect(h.fire(HapticEvent.timelineBarEnter), isTrue);
      expect(h.fire(HapticEvent.binDrop), isTrue); // other events have their own clock
      expect(played, hasLength(3));
    });

    test('switches: master silences all, Timeline only the timeline events; persisted', () async {
      SharedPreferences.setMockInitialValues({});
      final played = <HapticStrength>[];
      final h = Haptics(driver: (s) async => played.add(s), clock: _step);
      await h.setTimeline(false);
      expect(h.fire(HapticEvent.timelineBarEnter), isFalse);
      expect(h.fire(HapticEvent.snapFocus), isFalse);
      expect(h.fire(HapticEvent.tab), isTrue);
      await h.setEnabled(false);
      expect(h.fire(HapticEvent.tab), isFalse);
      expect(h.fire(HapticEvent.slideComplete), isFalse);
      final again = Haptics(driver: (s) async {});
      await again.load();
      expect((again.enabled.value, again.timeline.value), (false, false));
    });

    test('no motor / no platform: a throwing driver is a silent no-op', () {
      final h = Haptics(driver: (s) => throw StateError('no vibrator'), clock: _step);
      expect(() => h.fire(HapticEvent.binDrop), returnsNormally);
      final h2 = Haptics(driver: (s) => Future.error(StateError('no vibrator')), clock: _step);
      expect(() => h2.fire(HapticEvent.binDrop), returnsNormally);
    });

    test('AUDIT: only lib/haptics.dart talks to HapticFeedback / vibration', () {
      final bad = <String>[];
      final pattern = RegExp(r'HapticFeedback|Vibration\b|vibrate\(|hapticFeedbackOnStart:\s*true');
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
        final path = f.path.replaceAll(r'\', '/');
        if (!path.endsWith('.dart') || path.endsWith('lib/haptics.dart')) continue;
        final lines = f.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          if (pattern.hasMatch(lines[i])) bad.add('$path:${i + 1}: ${lines[i].trim()}');
        }
      }
      expect(bad, isEmpty, reason: 'route haptics through Haptics.play(HapticEvent.x)');
      // 0.13.2: the reward double pulse is used at exactly one place, the
      // moment a session is finished (session_screen.dart _stop).
      final reward = <String>[];
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
        final path = f.path.replaceAll(r'\', '/');
        if (!path.endsWith('.dart') || path.endsWith('lib/haptics.dart')) continue;
        if (f.readAsStringSync().contains('HapticEvent.reward')) reward.add(path);
      }
      expect(reward, ['lib/session_screen.dart']);
      expect(Haptics.allowList[HapticEvent.reward], HapticStrength.doublePulse);
      // Long-press tooltips must not vibrate either.
      expect(appTheme(Brightness.light).tooltipTheme.enableFeedback, isFalse);
    });

    testWidgets('bottom tabs: LIGHT on a change, nothing on the same tab; tab is called Timeline', (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({'current_user': '{"id":"7","username":"sam"}'});
      await tester.pumpWidget(const GymBuddyApp());
      await tester.pumpAndSettle();
      expect(find.descendant(of: find.byType(NavigationBar), matching: find.text('Timeline')), findsOneWidget);
      expect(find.descendant(of: find.byType(NavigationBar), matching: find.text('Today')), findsNothing);
      _rec.events.clear();
      await tester.tap(find.text('Timeline'));
      await tester.pumpAndSettle();
      expect(_rec.events, isEmpty);
      await tester.tap(find.text('Progress'));
      await tester.pumpAndSettle();
      expect(_rec.events, [HapticEvent.tab]);
    });
  });

  // ------------------------------------------------------ wheel gestures
  group('wheel gestures', () {
    testWidgets('a small drag on today\'s card springs back to it, silently', (tester) async {
      await _pump(tester, demoSource());
      final home = _px(tester);
      final g = await tester.startGesture(tester.getCenter(_card));
      for (var i = 0; i < 4; i++) {
        await g.moveBy(const Offset(0, -6));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await g.up();
      await tester.pumpAndSettle();
      expect(_px(tester), home);
      expect(_rec.events, isEmpty);
    });

    testWidgets('every release lands with a row exactly on the centre line', (tester) async {
      await _pump(tester, demoSource());
      final s = _state(tester);
      for (final d in [37.0, -90.0, 140.0, 260.0, -45.0, 610.0]) {
        await tester.drag(_view, Offset(0, d));
        await tester.pumpAndSettle();
        expect(_onAnchor(s), isTrue, reason: 'resting at ${_px(tester)} after $d');
      }
    });

    testWidgets('a flick turns the wheel one row; a fling never skips today', (tester) async {
      final src = await _pump(tester, demoSource());
      final s = _state(tester);
      await centreRow(tester, 'w:${_id(src, 'Push Day', '2026-10-01')}');
      final before = s.strip.indexOfKey(s.centreKey!);
      await tester.fling(_view, const Offset(0, -60), 1200);
      await tester.pumpAndSettle();
      expect(s.strip.indexOfKey(s.centreKey!), before + 1);
      // A huge fling towards the future stops on today.
      await tester.fling(_view, const Offset(0, -300), 20000);
      await tester.pumpAndSettle();
      expect(s.centreKey, 'w:${_id(src, 'Push Day', fakeToday)}');
    });

    testWidgets('workout rows tick as they reach the centre; rest days are silent; today = medium snap', (tester) async {
      final src = await _pump(tester, demoSource());
      final s = _state(tester);
      await centreRow(tester, 'w:${_id(src, 'Leg Day', '2026-10-01')}');
      _rec.events.clear();
      // Slowly towards today: Fri 2 Oct (rest) .. Sat (yoga) .. Sun (run) .. Mon (untracked) .. today.
      final g = await tester.startGesture(tester.getCenter(_view));
      for (var i = 0; i < 60; i++) {
        await g.moveBy(const Offset(0, -10));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await g.up();
      await tester.pumpAndSettle();
      final ticks = _rec.events.where((e) => e == HapticEvent.timelineBarEnter).length;
      expect(ticks, greaterThanOrEqualTo(2)); // Morning Yoga, Easy Run
      expect(_rec.events.toSet().difference({HapticEvent.timelineBarEnter, HapticEvent.snapFocus}), isEmpty);
      // Then onto today from the untracked day: the medium snap.
      await centreRow(tester, 'untracked:2026-10-05');
      _rec.events.clear();
      await tester.drag(_view, const Offset(0, -320));
      await tester.pumpAndSettle();
      expect(s.centreKey, 'w:${_id(src, 'Push Day', fakeToday)}');
      expect(_rec.events, [HapticEvent.snapFocus]);
    });

    testWidgets('jumps are silent', (tester) async {
      final src = await _pump(tester, demoSource());
      await centreRow(tester, 'w:${_id(src, 'Leg Day', '2026-10-01')}');
      await centreRow(tester, 'w:${_id(src, 'Easy Run', '2026-10-04')}');
      expect(_rec.events, isEmpty);
    });

    testWidgets('sideways swipes do nothing on the Timeline', (tester) async {
      await _pump(tester, demoSource(twoToday: true));
      final s = _state(tester);
      final key = s.centreKey, px = _px(tester);
      for (final start in [tester.getCenter(_card.last), tester.getCenter(_view)]) {
        await tester.flingFrom(start, const Offset(-300, 0), 2000);
        await tester.pumpAndSettle();
        await tester.flingFrom(start, const Offset(300, 0), 2000);
        await tester.pumpAndSettle();
      }
      expect((s.centreKey, _px(tester)), (key, px));
      expect(_rec.events, isEmpty);
      expect(find.byType(PageView), findsNothing);
    });

    testWidgets('the Today button shows when away and brings today back with the medium snap', (tester) async {
      final src = await _pump(tester, demoSource());
      final s = _state(tester);
      final pill = find.byKey(const ValueKey('back-to-today'));
      expect(tester.widget<AnimatedOpacity>(find.ancestor(of: pill, matching: find.byType(AnimatedOpacity))).opacity, 0);
      await centreRow(tester, 'w:${_id(src, 'Push Day', '2026-10-01')}');
      await tester.pumpAndSettle();
      expect(tester.widget<AnimatedOpacity>(find.ancestor(of: pill, matching: find.byType(AnimatedOpacity))).opacity, 1);
      expect(find.descendant(of: pill, matching: find.byIcon(Icons.arrow_downward)), findsOneWidget);
      await tester.tap(pill);
      await tester.pumpAndSettle();
      expect(s.centreKey, 'w:${_id(src, 'Push Day', fakeToday)}');
      expect(_onAnchor(s), isTrue);
      expect(_rec.events, [HapticEvent.snapFocus]);
    });
  });

  // ----------------------------------------------------------- the tint
  group('session-colour background', () {
    test('a darker shade of the session colour, readable text in both themes', () {
      final colors = <String>[];
      for (var i = 0; i < 14; i++) {
        colors.add(assignColor(colors));
      }
      for (final b in Brightness.values) {
        final scheme = appTheme(b).colorScheme;
        final surface = scheme.surface.toARGB32();
        final inks = [scheme.onSurface.toARGB32(), scheme.onSurfaceVariant.toARGB32()];
        for (final c in [...colors, '#FFFF00', '#000080']) {
          final bg = timelineTint(c, b, surface: surface, inks: inks);
          for (final i in inks) {
            expect(contrastRatio(i & 0xFFFFFF, bg & 0xFFFFFF), greaterThanOrEqualTo(4.5), reason: '$c $b');
          }
          expect(bg, isNot(surface), reason: 'visible tint for $c ($b)');
          if (b == Brightness.light) {
            expect(relativeLuminance(bg & 0xFFFFFF), lessThan(relativeLuminance(surface & 0xFFFFFF)));
          }
          // Subtle: still close to the surface.
          expect(colorDistance(bg & 0xFFFFFF, surface & 0xFFFFFF), lessThan(0.12), reason: '$c $b');
        }
      }
      final deep = deepShade(0x378ADD);
      expect(toOkLab(deep).l, lessThan(toOkLab(0x378ADD).l));
      expect(timelineTint('junk', Brightness.light, surface: 0xFFFFFFFF, inks: const []), 0xFFFFFFFF);
    });

    testWidgets('follows the card on the centre line; eases; no animation with reduced motion', (tester) async {
      Color bg() => tester.widget<ColoredBox>(find.byKey(const ValueKey('timeline-backdrop'))).color;
      final src = demoSource();
      await _pump(tester, src);
      final ctx = tester.element(find.byType(TodayScreen));
      expect(bg(), timelineBackground(ctx, demoSessions()[0].color)); // today's card
      final legs = _id(src, 'Leg Day', '2026-10-07');
      await centreRow(tester, 'w:$legs');
      await tester.pumpAndSettle();
      final plain = Theme.of(ctx).colorScheme.surface;
      expect(bg(), plain); // a collapsed bar: no tint
      await tester.tap(find.byKey(ValueKey('bar-head-$legs')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: tintMs ~/ 3));
      final colour = timelineBackground(ctx, demoSessions()[2].color);
      expect(bg(), isNot(colour)); // still easing (with the expansion)
      await tester.pumpAndSettle();
      expect(bg(), colour);
      await tester.tap(find.byKey(ValueKey('collapse-$legs'))); // folded: back
      await tester.pumpAndSettle();
      expect(bg(), plain);

      await _pump(tester, demoSource(), still: true);
      final s2 = _state(tester);
      final legs2 = (s2.widget.source as MemorySource).live.firstWhere((w) => w.title == 'Leg Day' && w.date == '2026-10-07').id;
      await centreRow(tester, 'w:$legs2');
      await tester.tap(find.byKey(ValueKey('bar-head-$legs2')));
      await tester.pump();
      await tester.pump();
      expect(bg(), timelineBackground(tester.element(find.byType(TodayScreen)), demoSessions()[2].color));
      expect(s2.geometry!.frame.items.every((i) => i.scale == 1 && i.opacity == 1), isTrue); // reduced motion: a flat list
    });
  });

  // ------------------------------------------------- expanded card layout
  group('large card layout', () {
    Future<(Rect, Workout)> expand(WidgetTester tester, MemorySource src, String title, String date) async {
      final w = src.live.firstWhere((x) => x.title == title && x.date == date);
      await centreRow(tester, 'w:${w.id}');
      await tester.tap(find.byKey(ValueKey('bar-head-${w.id}')));
      await tester.pumpAndSettle();
      final body = tester.getRect(
        find.descendant(of: find.byKey(ValueKey('bar-${w.id}')), matching: find.byType(ExpandingSessionCard)),
      );
      return (body, w);
    }

    testWidgets('done: pencil 48 dp top right, centred Repeat today, summary first', (tester) async {
      final opened = <Workout>[];
      final src = demoSource();
      await _pump(tester, src, opened: opened);
      final (body, w) = await expand(tester, src, 'Easy Run', '2026-10-04');
      final pencil = tester.getRect(find.byKey(ValueKey('edit-${w.id}')));
      expect(pencil.width, greaterThanOrEqualTo(48));
      expect(pencil.height, greaterThanOrEqualTo(48));
      expect(body.right - pencil.right, lessThanOrEqualTo(10)); // right edge
      expect(pencil.top - body.top, lessThanOrEqualTo(16)); // in the top row
      expect(find.byTooltip('Edit workout'), findsWidgets);
      final repeat = tester.getRect(find.byKey(ValueKey('repeat-${w.id}')));
      final row = body.width - 36;
      expect(repeat.center.dx, moreOrLessEquals(body.center.dx, epsilon: 6)); // centred
      expect(repeat.width, greaterThanOrEqualTo(row * 2 / 3)); // >= the old button
      expect(repeat.width, lessThan(row)); // not full width
      expect(body.bottom - repeat.bottom, lessThanOrEqualTo(24)); // at the bottom
      // Summary: the time it took; the items only after a tap.
      expect(find.text('Done in 29m'), findsOneWidget);
      expect(find.text('Running'), findsNothing);
      await tester.tap(find.byKey(ValueKey('summary-${w.id}')));
      await tester.pumpAndSettle();
      expect(find.text('Running'), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('edit-${w.id}')));
      await tester.pumpAndSettle();
      expect(opened.single.id, w.id);
    });

    testWidgets('planned: the pencil in the same place, slide to start at the bottom', (tester) async {
      final src = demoSource();
      await _pump(tester, src);
      final (body, w) = await expand(tester, src, 'Leg Day', '2026-10-07');
      final pencil = tester.getRect(find.byKey(ValueKey('edit-${w.id}')));
      expect(body.right - pencil.right, lessThanOrEqualTo(10));
      expect(pencil.top - body.top, lessThanOrEqualTo(16));
      final slide = tester.getRect(find.byKey(ValueKey('slide-${w.id}')));
      expect(body.bottom - slide.bottom, lessThanOrEqualTo(24));
      expect(find.text('Open full page'), findsNothing); // the pencil replaces it
    });

    testWidgets('today: pencil top right; running = centred Continue; done = centred Repeat today', (tester) async {
      await _pump(tester, demoSource(todayRunning: true), settle: false);
      final card = tester.getRect(_card);
      final pencil = tester.getRect(find.byKey(const ValueKey('hero-edit')));
      expect(card.right - pencil.right, lessThanOrEqualTo(12));
      expect(pencil.top - card.top, lessThanOrEqualTo(16));
      final cont = tester.getRect(find.byKey(const ValueKey('hero-continue')));
      expect(cont.center.dx, moreOrLessEquals(card.center.dx, epsilon: 6));
      expect(cont.width, lessThan(card.width - 30));
      await tester.pumpWidget(const SizedBox()); // drop the pulsing screen
      await _pump(tester, demoSource(todayDone: true));
      final card2 = tester.getRect(_card);
      final rep = tester.getRect(find.byKey(const ValueKey('hero-repeat')));
      expect(rep.center.dx, moreOrLessEquals(card2.center.dx, epsilon: 6));
      expect(rep.width, greaterThanOrEqualTo(centredActionMin));
      expect(find.text('Repeat today'), findsOneWidget);
    });

    test('centred action width: at least two thirds of the row (old Repeat), never wider', () {
      for (final w in [240.0, 296.0, 340.0, 600.0]) {
        final c = centredActionWidth(w);
        expect(c, greaterThanOrEqualTo(w * 2 / 3));
        expect(c, lessThanOrEqualTo(w));
      }
    });
  });
}
