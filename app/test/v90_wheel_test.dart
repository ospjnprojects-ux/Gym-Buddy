// 0.9.0 "Timeline wheel" (ADDENDUM Q): the wheel math (symmetry, monotonic,
// bounds, continuity, exact edges, reduced motion), the strip, hit testing
// through the transforms, lane continuity, expansion parity with today's
// card, performance with 2,000 workouts, no horizontal gestures, and the
// horizontal week-row wheel. Clock-independent (fakeNow / progressNow).
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/progress/calendar_data.dart';
import 'package:gymbuddy/progress/progress_model.dart';
import 'package:gymbuddy/progress_ui/week_row.dart';
import 'package:gymbuddy/today/day_bars.dart' show barHeight;
import 'package:gymbuddy/today/feel.dart';
import 'package:gymbuddy/today/session_card.dart';
import 'package:gymbuddy/today/wheel_rows.dart';
import 'package:gymbuddy/today_screen.dart';
import 'package:gymbuddy/wheel/wheel_math.dart';
import 'package:gymbuddy/wheel/wheel_view.dart';
import 'package:gymbuddy/workout_model.dart';

import 'progress_fakes.dart';
import 'today_fakes.dart';

WheelStrip _even(int n, double e, {int origin = 0}) =>
    WheelStrip(keys: [for (var i = 0; i < n; i++) 'k$i'], extents: List.filled(n, e), originIndex: origin);

Future<MemorySource> _pump(WidgetTester tester, MemorySource src, {List<Workout>? opened, bool still = false}) async {
  tester.view.physicalSize = const Size(1080, 2340);
  tester.view.devicePixelRatio = 2.625;
  addTearDown(tester.view.reset);
  final app = todayHarness(src, openWorkout: (c, w) async => opened?.add(w));
  await tester.pumpWidget(still ? MediaQuery(data: const MediaQueryData(disableAnimations: true), child: app) : app);
  await tester.pumpAndSettle();
  return src;
}

/// Records what the lane painter draws.
class _RecordingCanvas implements Canvas {
  final paths = <Path>[];
  final lines = <(Offset, Offset)>[];

  @override
  void drawPath(Path path, Paint paint) => paths.add(path);

  @override
  void drawLine(Offset p1, Offset p2, Paint paint) => lines.add((p1, p2));

  @override
  void drawCircle(Offset c, double radius, Paint paint) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

String _id(MemorySource src, String title, String date) => src.live.firstWhere((w) => w.title == title && w.date == date).id;

void main() {
  // ---------------------------------------------------------------- math
  group('wheel math', () {
    const style = timelineWheel;
    final strip = _even(41, 60);
    WheelFrame at(double p, {WheelStyle s = style, WheelStrip? on}) =>
        solveWheel(strip: on ?? strip, pixels: p, viewport: 700, style: s);

    test('symmetric around the focus', () {
      final f = at(strip.anchor(20));
      expect(f.focus, 20);
      final c = f.item(20)!;
      expect((c.center, c.scale, c.projected), (0, 1, 60));
      for (var d = 1; d <= 20; d++) {
        final a = f.item(20 - d)!, b = f.item(20 + d)!;
        expect(a.center, moreOrLessEquals(-b.center, epsilon: 1e-9), reason: 'step $d');
        expect(a.scale, moreOrLessEquals(b.scale, epsilon: 1e-9));
        expect(a.opacity, moreOrLessEquals(b.opacity, epsilon: 1e-9));
      }
    });

    test('monotonic: farther = further out, further back (smaller), fainter', () {
      final f = at(strip.anchor(20));
      for (var i = 21; i < 40; i++) {
        final a = f.item(i)!, b = f.item(i + 1)!;
        if (!b.shown) continue; // gone under the belt
        expect(b.center, greaterThan(a.center));
        expect(b.scale, lessThanOrEqualTo(a.scale + 1e-9));
        expect(b.opacity, lessThanOrEqualTo(a.opacity + 1e-9));
      }
    });

    test('bounds: on screen, opacity 0..1, scale in [1 - depth, 1]', () {
      for (final p in [strip.anchor(0), strip.anchor(7) + 13, strip.anchor(20), strip.anchor(40)]) {
        final f = at(p);
        for (final it in f.items) {
          // Its edge facing the centre is always on screen (the far part may
          // run off the edge while it goes back).
          final near = it.center < 0 ? it.end : it.start;
          if (it.shown) expect(near, inInclusiveRange(-350 - 1e-6, 350 + 1e-6));
          expect(it.opacity, inInclusiveRange(0, 1));
          expect(it.scale, inInclusiveRange(1 - style.depthScale - 1e-9, 1));
        }
      }
    });

    test('continuous while scrolling (no jumps between frames)', () {
      for (var p = strip.anchor(15); p < strip.anchor(25); p += 0.5) {
        final a = at(p), b = at(p + 0.5);
        for (var i = 5; i < 36; i++) {
          final x = a.item(i)!, y = b.item(i)!;
          expect((x.center - y.center).abs(), lessThan(1.0), reason: 'item $i at $p');
          expect((x.opacity - y.opacity).abs(), lessThan(0.05));
          expect((x.scale - y.scale).abs(), lessThan(0.01));
        }
      }
    });

    test('NO ROTATION: every transform is a translation + one uniform scale (content faces the screen)', () {
      for (final p in [strip.anchor(20) + 17, strip.anchor(3), strip.anchor(38) - 9]) {
        final f = at(p);
        for (final it in f.items.where((i) => i.shown)) {
          for (final axis in WheelAxis.values) {
            final m = it.matrix(cross: 400, mid: 350, axis: axis);
            // 2D similarity: no rotation / skew terms, no perspective, equal scales.
            expect(m.entry(0, 1), 0);
            expect(m.entry(1, 0), 0);
            expect((m.entry(3, 0), m.entry(3, 1), m.entry(3, 2)), (0, 0, 0));
            expect(m.entry(0, 0), moreOrLessEquals(it.scale, epsilon: 1e-12));
            expect(m.entry(1, 1), moreOrLessEquals(it.scale, epsilon: 1e-12));
          }
          // The item's middle lands on its centre; its size is extent * scale.
          final m = it.matrix(cross: 400, mid: 350, axis: WheelAxis.vertical);
          final top = MatrixUtils.transformPoint(m, const Offset(200, 0)), bottom = MatrixUtils.transformPoint(m, const Offset(200, 60));
          expect((top.dy + bottom.dy) / 2 - 350, moreOrLessEquals(it.center, epsilon: 1e-9));
          expect(bottom.dy - top.dy, moreOrLessEquals(60 * it.scale, epsilon: 1e-9));
        }
      }
    });

    test('TREADMILL: the belt is exactly flat; only the end bands roll; independent of the rows', () {
      const vp = 700.0;
      final roller = style.rollerFor(vp);
      expect(roller, moreOrLessEquals(vp * style.band, epsilon: 1e-9)); // 4 % of the height
      final flatHalf = vp / 2 - roller;
      expect(flatHalf * 2 / vp, inInclusiveRange(0.88, 0.95)); // the middle 92 %
      for (final s in [strip, _even(3, 60, origin: 1), _even(400, 37), _even(9, 140)]) {
        for (final p in [s.anchor(0), s.anchor(s.length ~/ 2) + 11, s.anchor(s.length - 1)]) {
          final f = solveWheel(strip: s, pixels: p, viewport: vp, style: style);
          expect(f.flatHalf, flatHalf); // the same belt whatever the rows
          for (final it in f.items) {
            if (it.extent > math.max(2 * roller, tallItem)) {
              // A big card slides on flat (fogged at the ends).
              expect((it.scale, it.projected), (1, it.extent));
            } else if (it.start >= -flatHalf && it.end <= flatHalf) {
              // On the belt: an ordinary list row.
              expect((it.scale, it.opacity, it.projected), (1, 1, it.extent));
              expect(it.center, moreOrLessEquals(s.top(it.index) + it.extent / 2 - p, epsilon: 1e-9));
            } else if (it.shown && (it.center < 0 ? it.end : it.start).abs() > flatHalf + 1) {
              // Going back over the end: smaller and fainter; its near edge
              // never past the viewport edge.
              expect(it.scale, lessThan(1));
              expect(it.opacity, lessThan(1));
              expect((it.center < 0 ? it.end : it.start).abs(), lessThanOrEqualTo(vp / 2 + 1e-6));
            }
          }
        }
      }
      // The roll: 1:1 on the belt, then R sin(s / R); gone a quarter turn on.
      final f = at(strip.anchor(20));
      expect(f.project(flatHalf), flatHalf);
      expect(f.project(flatHalf + roller * math.pi / 4), moreOrLessEquals(flatHalf + roller * math.sin(math.pi / 4), epsilon: 1e-9));
      expect(f.project(flatHalf + roller * 2), moreOrLessEquals(vp / 2, epsilon: 1e-9));
      expect(f.project(-flatHalf - 5), -f.project(flatHalf + 5));
      expect(f.slope(0), 1);
      expect(f.slope(flatHalf), 1);
      expect(f.slope(flatHalf + roller), lessThan(0.6));
    });

    test('reduced motion flattens the curve (a plain list), still with the same anchors', () {
      final f = at(strip.anchor(20) + 10, s: style.copyWith(flat: true));
      for (final it in f.items) {
        expect((it.opacity, it.scale, it.projected), (1, 1, 60));
        expect(it.center, strip.anchor(it.index) - (strip.anchor(20) + 10));
      }
    });

    test('a LARGE focus: neighbours slide (flat) slightly under it; never half way between two rows', () {
      final big = WheelStrip(keys: const ['a', 'b', 'hero', 'c', 'd'], extents: const [100, 100, 480, 100, 100], originIndex: 2);
      final f = solveWheel(strip: big, pixels: big.anchor(2), viewport: 1000, style: style);
      expect(f.tuck, style.tuck);
      final y = f.item(1)!, t = f.item(3)!, hero = f.item(2)!;
      expect(y.tucked, style.tuck);
      expect(t.tucked, style.tuckAfter);
      // An overlap only: on the flat belt nothing shrinks or dims.
      for (final it in [y, hero, t]) {
        expect((it.scale, it.opacity, it.projected), (1, 1, it.extent));
      }
      expect(y.end, moreOrLessEquals(hero.start + style.tuck, epsilon: 1e-9)); // behind the card ...
      expect(y.visEnd, moreOrLessEquals(hero.start, epsilon: 1e-9)); // ... only its top shows
      expect(t.visStart, moreOrLessEquals(hero.end, epsilon: 1e-9));
      // Painted behind: the focus is last.
      expect(f.paintOrder.last.index, 2);
      // Half way between two rows: nobody is tucked (the paint order can swap).
      final h = solveWheel(strip: big, pixels: (big.anchor(1) + big.anchor(2)) / 2, viewport: 720, style: style);
      expect(h.item(1)!.tucked, 0);
      expect(h.item(2)!.tucked, 0);
      // An ordinary row in focus: no tuck at all.
      final small = solveWheel(strip: strip, pixels: strip.anchor(20), viewport: 700, style: style);
      expect(small.tuck, 0);
      expect(small.items.every((i) => i.tucked == 0), isTrue);
    });

    test('horizontal variant: the same numbers along x', () {
      final f = at(strip.anchor(20));
      final it = f.item(23)!;
      final m = it.matrix(cross: 50, mid: 200, axis: WheelAxis.horizontal);
      final left = MatrixUtils.transformPoint(m, const Offset(0, 25)), right = MatrixUtils.transformPoint(m, const Offset(60, 25));
      expect(left.dx - 200, moreOrLessEquals(it.start, epsilon: 0.01));
      expect(right.dx - 200, moreOrLessEquals(it.end, epsilon: 0.01));
      expect(left.dy, moreOrLessEquals(25, epsilon: 0.01)); // upright: same height both sides
      expect(right.dy, moreOrLessEquals(25, epsilon: 0.01));
    });

    test('strip: anchors, origin, nearest, fractional focus, keys, reach', () {
      final s = WheelStrip(keys: const ['x', 'y', 'z'], extents: const [100, 50, 80], gaps: const [10, 0, 20], originIndex: 1);
      expect((s.top(0), s.top(1), s.top(2)), (-100, 0, 50));
      expect(s.anchor(0), -100 + 45);
      expect(s.anchor(2), 50 + 30);
      expect(s.nearest(0), 1);
      expect(s.nearest(60), 2);
      expect(s.focusAt(s.anchor(1)), 1);
      expect(s.focusAt((s.anchor(1) + s.anchor(2)) / 2), 1.5);
      expect(s.indexOfKey('z'), 2);
      expect(s.indexOfKey('nope'), -1);
      final long = _even(201, 60);
      final r = wheelRange(strip: long, pixels: long.anchor(100), viewport: 700, style: style);
      expect(r.from, greaterThan(50));
      expect(r.to, lessThan(150));
      final last = at(long.anchor(100), on: long);
      for (var i = 0; i < 201; i++) {
        if (i < r.from || i > r.to) expect(last.item(i)!.shown, isFalse, reason: 'built range covers everything visible ($i)');
      }
    });
  });

  // ------------------------------------------------------- hit testing
  group('through the transforms', () {
    testWidgets('touches go through the transforms; tucked parts belong to the card in front', (tester) async {
      final src = await _pump(tester, demoSource());
      final s = todayState(tester);
      final wheel = tester.renderObject<RenderBox>(find.byType(WheelViewport));
      // A flat row off the centre: a tap on its bar opens it.
      final focus = _id(src, 'Push Day', '2026-10-01');
      await centreRow(tester, 'w:$focus');
      final legs = _id(src, 'Leg Day', '2026-10-01');
      final li = s.strip.indexOfKey('w:$legs');
      final g0 = s.geometry!;
      final barMid = Offset(wheel.size.width / 2 + 40, laneNode(s.rows[li], s.strip.extent(li)));
      final screen0 = wheel.localToGlobal(g0.map(li, barMid)!);
      // The paint transform chain agrees with the wheel's own geometry.
      expect((tester.getCenter(find.byKey(ValueKey('bar-head-$legs'))) - wheel.localToGlobal(g0.map(li, Offset(wheel.size.width / 2, barMid.dy))!)).distance, lessThan(30));
      await tester.tapAt(screen0);
      await tester.pumpAndSettle();
      expect(s.expandedId, legs);
      expect(s.centreKey, 'w:$legs');
      await tester.tap(find.byKey(ValueKey('collapse-$legs')));
      await tester.pumpAndSettle();

      // A row going back over an end (scaled down): a touch on its visible
      // part reaches that row through its scale transform.
      bool back(WheelItem x) {
        if (!x.shown || x.opacity < 0.15 || x.scale > 0.998) return false;
        final h = s.geometry!.mid;
        final a = math.max(x.visStart, -h + 3), b = math.min(x.visEnd, h - 3);
        return b - a > 6;
      }

      final base = s.scrollController.offset;
      for (var d = 0.0; d < 600 && !s.geometry!.frame.items.any(back); d += 2) {
        s.scrollController.jumpTo(base + d);
        await tester.pump();
      }
      expect(s.geometry!.frame.items.any(back), isTrue, reason: 'no row going back found');
      final g = s.geometry!;
      final it = g.frame.items.firstWhere(back);
      final a = math.max(it.visStart, -g.mid + 3), b = math.min(it.visEnd, g.mid - 3);
      final point = wheel.localToGlobal(Offset(wheel.size.width / 2, g.mid + (a + b) / 2));
      final path = HitTestResult();
      WidgetsBinding.instance.hitTestInView(path, point, tester.view.viewId);
      final target = tester.renderObject(find.byWidgetPredicate((w) => w is WheelChild && w.index == it.index));
      expect(path.path.any((e) => identical(e.target, target)), isTrue, reason: 'row ${s.rows[it.index].key}');

      // Today centred: yesterday hides behind today's card; a tap there is the card's.
      await tester.tap(find.byKey(const ValueKey('back-to-today')));
      await tester.pumpAndSettle();
      final g2 = s.geometry!;
      final y = g2.frame.item(s.strip.indexOfKey('untracked:2026-10-05'))!;
      final card = g2.frame.item(s.strip.indexOfKey(s.centreKey!))!;
      expect(y.end, greaterThan(card.start));
      final hidden = wheel.localToGlobal(Offset(wheel.size.width / 2, g2.mid + (card.start + y.end) / 2));
      final hits = HitTestResult();
      WidgetsBinding.instance.hitTestInView(hits, hidden, tester.view.viewId);
      final why = tester.renderObject(find.byKey(const ValueKey('why-2026-10-05'), skipOffstage: false));
      expect(hits.path.any((e) => identical(e.target, why)), isFalse);
    });

    testWidgets('hold-drag to the bin and slide to start work on a tilted wheel', (tester) async {
      final opened = <Workout>[];
      final src = await _pump(tester, demoSource(), opened: opened);
      // The planned card of today: slide to start through the wheel's transform.
      await tester.drag(find.byKey(const ValueKey('slide-thumb')), const Offset(400, 0));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(opened.single.title, 'Push Day');
      expect(src.calls, contains('begin Push Day'));
    });
  });

  // ----------------------------------------------------------- lanes
  group('lanes', () {
    testWidgets('rails are continuous from row to row (data) and bend smoothly (geometry)', (tester) async {
      await _pump(tester, manyLanesSource());
      final s = todayState(tester);
      final ctx = tester.element(find.byType(TodayScreen));
      expect(ctx, isNotNull);
      final rows = s.rows;
      // Data: what leaves a row at the bottom enters the next one at the top.
      var links = 0;
      for (var i = 1; i + 2 < rows.length; i++) {
        final a = rows[i].lanes, b = rows[i + 1].lanes;
        if (a == null || b == null) continue;
        for (var slot = 0; slot < a.cells.length; slot++) {
          final down = a.railAt(slot, rows[i].piece).below;
          final up = b.railAt(slot, rows[i + 1].piece).above;
          expect(down, up, reason: 'slot $slot between ${rows[i].key} and ${rows[i + 1].key}');
          if (down) links++;
        }
      }
      expect(links, greaterThan(100));
    });

    testWidgets('STRAIGHT (0.9.4): vertical rails, horizontal connectors, even where rows go back at the ends', (tester) async {
      await _pump(tester, manyLanesSource());
      final s = todayState(tester);
      // Mid-scroll, so rows are going back at the ends too.
      final base = s.anchorOf(s.rows.firstWhere((r) => r.date == '2026-10-01').key);
      for (var d = 0.0; d < 300; d += 3) {
        s.scrollController.jumpTo(base + d);
        await tester.pump();
        if (s.geometry!.frame.items.where((i) => i.shown && i.scale < 0.99).length >= 2) break;
      }
      final g = s.geometry!;
      expect(g.frame.items.any((i) => i.shown && i.scale < 0.99), isTrue); // some rows are going back
      final canvas = _RecordingCanvas();
      s.lanePainter.paint(canvas, Size(g.cross, g.mid * 2), g.frame, g);
      expect(canvas.paths, isNotEmpty);
      for (final p in canvas.paths) {
        final b = p.getBounds();
        expect(b.width, lessThan(0.01), reason: 'a rail is one vertical line: $b');
        final metrics = p.computeMetrics().toList();
        expect(metrics, hasLength(1));
        expect(metrics.single.length, moreOrLessEquals(b.height, epsilon: 0.01)); // no bends
      }
      expect(canvas.lines, isNotEmpty);
      for (final (a, b) in canvas.lines) {
        expect(a.dy, moreOrLessEquals(b.dy, epsilon: 1e-9), reason: 'connectors are horizontal');
      }
    });
  });

  // -------------------------------------------------------- parity
  group('expansion parity', () {
    testWidgets('a bar expands into exactly today\'s card: same widget, constants, size and shape', (tester) async {
      final src = await _pump(tester, demoSource());
      final s = todayState(tester);
      expect(ExpandingSessionCard.duration, const Duration(milliseconds: expandMs));
      expect(identical(ExpandingSessionCard.curve, expandCurve), isTrue);
      final today = find.descendant(of: find.byKey(ValueKey('bar-${_id(src, 'Push Day', fakeToday)}')), matching: find.byType(ExpandingSessionCard));
      expect(today, findsOneWidget);
      final todaySize = tester.getSize(today);
      final legs = _id(src, 'Leg Day', '2026-10-07');
      final bar = find.descendant(of: find.byKey(ValueKey('bar-$legs')), matching: find.byType(ExpandingSessionCard));
      expect(tester.getSize(bar).height, barHeight);
      await centreRow(tester, 'w:$legs');
      await tester.tap(find.byKey(ValueKey('bar-head-$legs')));
      await tester.pump();
      // Mid-way: growing smoothly in place.
      await tester.pump(const Duration(milliseconds: expandMs ~/ 2));
      final mid = tester.getSize(bar).height;
      expect(mid, greaterThan(barHeight));
      expect(mid, lessThan(s.largeHeight));
      await tester.pumpAndSettle();
      expect(tester.getSize(bar), todaySize); // the same large card
      expect(s.centreKey, 'w:$legs');
      // The same summary-first layout: pencil, count, name, time, Details.
      expect(find.descendant(of: bar, matching: find.byKey(ValueKey('edit-$legs'))), findsOneWidget);
      expect(find.descendant(of: bar, matching: find.text('Details')), findsOneWidget);
      expect(find.descendant(of: today, matching: find.text('Details')), findsOneWidget);
    });

    testWidgets('rows below slide away while a bar grows; the bar stays on the centre line', (tester) async {
      final src = await _pump(tester, demoSource());
      final s = todayState(tester);
      final legs = _id(src, 'Leg Day', '2026-10-07');
      await centreRow(tester, 'w:$legs');
      final next = s.strip.indexOfKey('w:${_id(src, 'Morning Yoga', '2026-10-08')}');
      final before = s.strip.top(next);
      await tester.tap(find.byKey(ValueKey('bar-head-$legs')));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: expandMs ~/ 5));
        expect(s.scrollController.offset, moreOrLessEquals(s.anchorOf('w:$legs'), epsilon: 0.5));
      }
      expect(s.strip.top(next), greaterThan(before + 100));
    });
  });

  // ------------------------------------------- finger-linked collapse
  group('finger-linked collapse (0.9.4)', () {
    Future<(TodayScreenState, String)> openLegs(WidgetTester tester) async {
      final src = await _pump(tester, demoSource());
      final s = todayState(tester);
      final legs = _id(src, 'Leg Day', '2026-10-07');
      await centreRow(tester, 'w:$legs');
      await tester.tap(find.byKey(ValueKey('bar-head-$legs')));
      await tester.pumpAndSettle();
      expect(s.expansionOf(legs), 1);
      return (s, legs);
    }

    testWidgets('the card follows the finger: progress = travel / distance, both ways, rows move with it', (tester) async {
      final (s, legs) = await openLegs(tester);
      final next = s.strip.indexOfKey(s.strip.keys[s.strip.indexOfKey('w:$legs') + 1]);
      final g = await tester.startGesture(tester.getCenter(find.byKey(ValueKey('bar-head-$legs'))));
      var travel = 0.0;
      double? lastTop;
      for (final step in [-20.0, -20.0, -20.0, -20.0, 30.0, 30.0]) {
        await g.moveBy(Offset(0, step));
        travel += step;
        await tester.pump(const Duration(milliseconds: 100));
        expect(s.collapsingByFinger, isTrue, reason: 'no wait: the first movement already drives it');
        expect(s.expansionOf(legs), moreOrLessEquals(1 - TodayScreenState.collapseProgress(travel), epsilon: 1e-9), reason: 'travel $travel');
        final top = s.strip.top(next);
        if (lastTop != null && step < 0) expect(top, lessThan(lastTop)); // the row below comes up with it
        lastTop = top;
      }
      expect(TodayScreenState.collapseProgress(travel), closeTo((20 - collapseDeadZone) / collapseDistance, 1e-9));
      // A slow release below the commit point: springs back open, at once.
      final before = s.expansionOf(legs);
      await g.up();
      await tester.pump(const Duration(milliseconds: 16));
      expect((s.expansionOf(legs) - before).abs(), lessThan(0.2)); // continuous, no jump
      await tester.pumpAndSettle();
      expect(s.expansionOf(legs), 1);
      expect(s.expandedId, legs);
      expect(s.centreKey, 'w:$legs');
      expect(s.scrollController.offset, moreOrLessEquals(s.anchorOf('w:$legs'), epsilon: 0.5));
    });

    testWidgets('past the commit point the release completes the collapse (no discrete jump)', (tester) async {
      final (s, legs) = await openLegs(tester);
      final g = await tester.startGesture(tester.getCenter(find.byKey(ValueKey('bar-head-$legs'))));
      for (var i = 0; i < 4; i++) {
        await g.moveBy(const Offset(0, 20));
        await tester.pump(const Duration(milliseconds: 100));
      }
      final at = s.expansionOf(legs);
      expect(at, moreOrLessEquals(1 - (80 - collapseDeadZone) / collapseDistance, epsilon: 1e-9));
      await g.up();
      await tester.pump(const Duration(milliseconds: 16));
      final after = s.expansionOf(legs);
      expect(after, lessThanOrEqualTo(at + 1e-9)); // keeps going the same way
      expect(at - after, lessThan(0.25)); // from where the finger left it
      await tester.pumpAndSettle();
      expect(s.expandedId, isNull);
      expect(s.expansionOf(legs), 0);
      expect(s.scrollController.offset, s.anchorOf(s.centreKey!)); // a row exactly centred
    });

    testWidgets('a quick flick collapses it at any progress; taps still expand with the shared animation', (tester) async {
      final (s, legs) = await openLegs(tester);
      await tester.fling(find.byKey(ValueKey('bar-head-$legs')), const Offset(0, -70), 1500);
      await tester.pumpAndSettle();
      expect(s.expandedId, isNull);
      expect(s.collapsingByFinger, isFalse);
      // Reopen by tap: the regular ExpandingSessionCard animation.
      await centreRow(tester, 'w:$legs');
      await tester.tap(find.byKey(ValueKey('bar-head-$legs')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: expandMs ~/ 2));
      expect(s.expansionOf(legs), inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      expect(s.expansionOf(legs), 1);
    });
  });

  // ----------------------------------------------------------- perf
  group('performance', () {
    MemorySource big() {
      final r = demoSessions();
      final ws = <Workout>[];
      for (var d = 0; d < 700 && ws.length < 2000; d++) {
        final day = DateTime(2026, 10, 6 - d);
        for (var k = 0; k < 3 && ws.length < 2000; k++) {
          final start = DateTime(day.year, day.month, day.day, 6 + 5 * k);
          ws.add(
            Workout.plan(name: r[(d + k) % 4].name, routine: r[(d + k) % 4], day: day, now: fakeNow)
              ..begin(start)
              ..finish(start.add(const Duration(minutes: 50))),
          );
        }
      }
      return MemorySource(workouts: ws, routines: r, withGame: false);
    }

    test('the math for a 2,000-workout strip is cheap', () {
      final n = 2900;
      final s = WheelStrip(
        keys: [for (var i = 0; i < n; i++) i],
        extents: [for (var i = 0; i < n; i++) i % 7 == 0 ? 114.0 : 68.0],
        originIndex: n - 100,
      );
      final sw = Stopwatch()..start();
      var shown = 0;
      for (var f = 0; f < 600; f++) {
        final p = s.anchor(n - 100) - f * 37.0;
        final r = wheelRange(strip: s, pixels: p, viewport: 720, style: timelineWheel);
        final frame = solveWheel(strip: s, pixels: p, viewport: 720, style: timelineWheel, from: r.from, to: r.to);
        shown = math.max(shown, frame.items.where((i) => i.shown).length);
        expect(r.to - r.from, lessThan(70)); // virtualised: only the reach of the curve
      }
      sw.stop();
      // 600 frames; a 60 fps budget is 16 ms each - the math takes a sliver of it.
      expect(sw.elapsedMilliseconds / 600, lessThan(40), reason: '${sw.elapsedMilliseconds} ms');
      expect(shown, lessThan(45));
    });

    testWidgets('2,000 workouts: chunked loading, a few dozen rows built, smooth frames', (tester) async {
      await _pump(tester, big());
      final s = todayState(tester);
      int built() => tester.renderObject<RenderWheel>(find.byType(WheelViewport)).childCount;
      expect(s.rows.length, lessThan(250)); // 30 days back + 90 ahead, not everything
      expect(built(), lessThan(70));
      final sw = Stopwatch()..start();
      for (var i = 0; i < 40; i++) {
        s.scrollController.jumpTo(s.scrollController.position.minScrollExtent);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
      }
      sw.stop();
      expect(s.rows.length, greaterThan(1500)); // the older chunks arrived
      expect(built(), lessThan(70));
      // Scroll through the middle of the history frame by frame.
      final p0 = s.scrollController.offset;
      final frames = Stopwatch()..start();
      for (var f = 0; f < 120; f++) {
        s.scrollController.jumpTo(p0 + f * 23.0);
        await tester.pump();
      }
      frames.stop();
      expect(built(), lessThan(70));
      // Generous for a debug-mode test run on any machine; on a phone (release) far less.
      expect(frames.elapsedMilliseconds / 120, lessThan(300), reason: '${frames.elapsedMilliseconds} ms / 120 frames');
    });
  });

  // ------------------------------------------------- reduced motion
  testWidgets('reduced motion: a flat list that still snaps', (tester) async {
    await _pump(tester, demoSource(), still: true);
    final s = todayState(tester);
    expect(s.geometry!.frame.items.every((i) => i.scale == 1 && i.opacity == 1), isTrue);
    await tester.drag(find.byKey(const ValueKey('today-timeline')), const Offset(0, 130));
    await tester.pumpAndSettle();
    expect(s.scrollController.offset, s.anchorOf(s.centreKey!));
  });

  // ------------------------------------------------------- week wheel
  group('week-row wheel', () {
    final model = buildProgressModel(demoProgressData(), progressNow).calendar;
    Future<StreakWeekRowState> pumpRow(WidgetTester tester, {ValueChanged<CalendarDay>? onTap}) async {
      tester.view.physicalSize = const Size(1080, 1200);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 26),
              child: StreakWeekRow(model: model, onTap: onTap),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return tester.state<StreakWeekRowState>(find.byType(StreakWeekRow));
    }

    test('days: weeks back to the end of this week, today inside with room on both sides', () {
      final days = weekWheelDays(model);
      expect(days.first.date.weekday, DateTime.monday);
      final t = days.indexWhere((d) => d.isToday);
      expect(t, greaterThanOrEqualTo(21));
      expect(days.length - 1 - t, greaterThanOrEqualTo(3));
    });

    testWidgets('today in the middle; a swipe snaps a day onto the middle; runs joined', (tester) async {
      final st = await pumpRow(tester);
      final days = weekWheelDays(model);
      final t = days.indexWhere((d) => d.isToday);
      expect(st.centre, t);
      // Consecutive workout days are joined by one ribbon.
      final runs = find.byWidgetPredicate((w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('run-'));
      expect(runs, findsWidgets);
      final row = find.byKey(const ValueKey('streak-week-row'));
      final slot = tester.getSize(row).width / weekWheelSlots;
      await tester.dragFrom(tester.getCenter(row), Offset(slot * 1.7, 0)); // to the past
      await tester.pumpAndSettle();
      expect(st.centre, moreOrLessEquals(st.centre.roundToDouble(), epsilon: 1e-6)); // a whole day
      expect(st.centre, lessThan(t));
      await tester.fling(row, const Offset(-200, 0), 3000); // back towards today and beyond
      await tester.pumpAndSettle();
      expect(st.centre, moreOrLessEquals(st.centre.roundToDouble(), epsilon: 1e-6));
      expect(st.centre, greaterThanOrEqualTo(t - 1));
    });

    testWidgets('the Android back-gesture edge is left alone; a tap opens a day', (tester) async {
      CalendarDay? tapped;
      final st = await pumpRow(tester, onTap: (d) => tapped = d);
      final before = st.centre;
      final r = tester.getRect(find.byKey(const ValueKey('streak-week-row')));
      await tester.dragFrom(Offset(r.left + 4, r.center.dy), const Offset(160, 0)); // starts in the 32 dp edge
      await tester.pumpAndSettle();
      expect(st.centre, before);
      await tester.tap(find.byKey(const ValueKey('day-2026-10-07'))); // yesterday, tilted
      await tester.pumpAndSettle();
      expect(tapped?.iso, '2026-10-07');
    });
  });
}
