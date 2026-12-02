// 0.12.1 bug: collapsing the streak calendar from the month to the week view
// drew the date cells outside the collapsing card. Frame-by-frame goldens of
// the collapse / expand (real fonts) plus a paint check: no day cell may be
// painted outside the card's rect in any frame.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/progress/progress_model.dart';
import 'package:gymbuddy/progress_ui/streak_calendar.dart';

import 'progress_fakes.dart';
import 'today_fakes.dart' show goldenTheme;
import 'today_golden_test.dart' show loadRealFonts;

const _dpr = 2.0;
const _shot = ValueKey('shot');

Widget _app(Widget card) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: goldenTheme(Brightness.light),
  home: Scaffold(
    body: RepaintBoundary(
      key: _shot,
      child: Builder(
        builder: (c) => ColoredBox(
          color: Theme.of(c).colorScheme.surface,
          child: Column(
            children: [
              const SizedBox(height: 8),
              card,
              // A neighbour below the card: anything painted over it is overflow.
              Container(height: 300, color: const Color(0xFFFFE0E0)),
            ],
          ),
        ),
      ),
    ),
  ),
);

void main() {
  setUpAll(loadRealFonts);
  final model = buildProgressModel(demoProgressData(), progressNow);

  Future<void> setUp(WidgetTester tester, {required bool expanded}) async {
    tester.view.physicalSize = const Size(412, 760) * _dpr;
    tester.view.devicePixelRatio = _dpr;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(StreakCalendarCard(model: model.calendar, initiallyExpanded: expanded)));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  StreakCalendarCardState state(WidgetTester t) => t.state(find.byType(StreakCalendarCard));

  /// Every painted day-cell rect (in global coordinates) must lie inside the
  /// card's visible rect: each day cell's box clipped by all its ancestors'
  /// clips must not reach past the card.
  final problems = <String>[];
  tearDown(problems.clear);

  void expectCellsInsideCard(WidgetTester tester, String when) {
    final card = tester.getRect(find.byKey(const ValueKey('streak-calendar')));
    final cells = find.byWidgetPredicate(
      (w) => w is InkResponse && w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('day-'),
    );
    for (final e in cells.evaluate()) {
      final ro = e.renderObject! as RenderBox;
      if (!ro.attached || !ro.hasSize) continue;
      final visible = visibleRect(ro);
      if (visible == null || visible.isEmpty) continue;
      if (!(card.inflate(0.5).contains(visible.topLeft) && card.inflate(0.5).contains(visible.bottomRight))) {
        problems.add('$when: ${(e.widget.key! as ValueKey<String>).value} paints at $visible outside the card $card');
      }
    }
  }

  testWidgets('collapse month -> week: nothing paints outside the card (every frame)', (tester) async {
    debugDisableShadows = false;
    try {
      await setUp(tester, expanded: true);
      state(tester).toggle(false);
      for (var ms = 0; ms <= 600; ms += 20) {
        await tester.pump(const Duration(milliseconds: 20));
        expectCellsInsideCard(tester, 'collapse +${ms + 20}ms');
        if (ms == 40 || ms == 120 || ms == 200 || ms == 300 || ms == 400) {
          await expectLater(find.byKey(_shot), matchesGoldenFile('goldens/calendar_collapse_${ms + 20}.png'));
        }
      }
      expect(tester.takeException(), isNull);
      expect(problems.take(6), isEmpty, reason: '${problems.length} overflowing cell frames');
    } finally {
      debugDisableShadows = true;
    }
  });

  testWidgets('expand week -> month: nothing paints outside the card (every frame)', (tester) async {
    debugDisableShadows = false;
    try {
      await setUp(tester, expanded: false);
      state(tester).toggle(true);
      for (var ms = 0; ms <= 600; ms += 20) {
        await tester.pump(const Duration(milliseconds: 20));
        expectCellsInsideCard(tester, 'expand +${ms + 20}ms');
        if (ms == 40 || ms == 120 || ms == 200 || ms == 300) {
          await expectLater(find.byKey(_shot), matchesGoldenFile('goldens/calendar_expand_${ms + 20}.png'));
        }
      }
      expect(tester.takeException(), isNull);
      expect(problems.take(6), isEmpty, reason: '${problems.length} overflowing cell frames');
    } finally {
      debugDisableShadows = true;
    }
  });

  testWidgets('swipe up collapse: no overflow, no exception', (tester) async {
    await setUp(tester, expanded: true);
    final g = await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('streak-calendar'))));
    for (var i = 0; i < 8; i++) {
      await g.moveBy(const Offset(0, -8));
      await tester.pump(const Duration(milliseconds: 16));
      expectCellsInsideCard(tester, 'swipe move $i');
    }
    await g.up();
    for (var ms = 0; ms <= 600; ms += 20) {
      await tester.pump(const Duration(milliseconds: 20));
      expectCellsInsideCard(tester, 'swipe collapse +${ms + 20}ms');
    }
    expect(state(tester).expanded, isFalse);
    expect(problems.take(6), isEmpty, reason: '${problems.length} overflowing cell frames');
    expect(tester.takeException(), isNull);
  });
}

/// The rect of [ro] that can actually reach the screen: its paint bounds in
/// global coordinates intersected with every ancestor's clip.
Rect? visibleRect(RenderBox ro) {
  var rect = MatrixUtils.transformRect(ro.getTransformTo(null), Offset.zero & ro.size);
  RenderObject? child = ro;
  RenderObject? p = ro.parent;
  while (p != null) {
    final clip = p.describeApproximatePaintClip(child!);
    if (clip != null) {
      final g = MatrixUtils.transformRect(p.getTransformTo(null), clip);
      rect = rect.intersect(g);
      if (rect.width <= 0 || rect.height <= 0) return Rect.zero;
    }
    if (p is RenderOpacity && p.opacity == 0) return Rect.zero;
    child = p;
    p = p.parent;
  }
  return rect;
}
