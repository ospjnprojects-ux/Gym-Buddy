// Streak settings page (0.7.3): steppers, weekly rest chips, excused chips,
// rest budget meter, live preview, reset. Clock-free ("today" is injected).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/day_marks.dart';
import 'package:gymbuddy/streak_settings.dart';
import 'package:gymbuddy/streaks.dart';
import 'package:gymbuddy/workout_model.dart';

Workout _w(int day, {int min = 30}) {
  final start = DateTime(2026, 10, day, 18);
  return Workout(
    id: 'w$day',
    name: 'W',
    date: localDate(start),
    day: weekdays[start.weekday - 1],
    status: statusDone,
    startAt: start.toUtc().toIso8601String(),
    endAt: start.add(Duration(minutes: min)).toUtc().toIso8601String(),
    updatedAt: '2026-01-01T00:00:00Z',
    atGym: true,
  );
}

Finder _tap(String key, IconData icon) =>
    find.descendant(of: find.byKey(ValueKey(key)), matching: find.byIcon(icon));

void main() {
  // Thu 1 + Fri 2 worked, Sat 3 untracked, Sun 4 weekly rest, Mon 5 untracked,
  // Tue 6 (today) worked: 3 off days in a row broke the streak before today.
  Future<List<StreakRules>> pump(WidgetTester tester, {StreakRules? initial, List<DayMark>? marks}) async {
    tester.view.physicalSize = const Size(1080, 14000);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    final saved = <StreakRules>[];
    await tester.pumpWidget(
      MaterialApp(
        home: StreakSettingsScreen(
          initial: initial ?? const StreakRules(),
          loadWorkouts: () async => [_w(1), _w(2), _w(6)],
          loadMarks: () async => marks ?? <DayMark>[],
          today: DateTime(2026, 10, 6, 12),
          onSaved: (r) async => saved.add(r),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return saved;
  }

  testWidgets('shows every rule, the meter and the preview under the defaults', (tester) async {
    await pump(tester);
    for (final k in [
      'streak-break-after',
      'streak-max-rest',
      'streak-rest-budget',
      'streak-fixed-weekdays',
      'streak-excused',
      'streak-min-minutes',
      'streak-gym',
      'streak-defaults',
      'weekday-none',
      'weekday-7',
      'excused-sick',
      'excused-travel',
    ]) {
      expect(find.byKey(ValueKey(k)), findsOneWidget, reason: k);
    }
    expect(find.byKey(const ValueKey('excused-rest')), findsNothing); // rest always uses the budget
    expect(find.text('rest days used this month: 1 of 6'), findsOneWidget); // the Sunday
    expect(find.text('With these rules your current streak would be 1 day'), findsOneWidget);
    expect(tester.widget<ChoiceChip>(find.byKey(const ValueKey('weekday-7'))).selected, isTrue);
    expect(tester.widget<FilterChip>(find.byKey(const ValueKey('excused-sick'))).selected, isTrue);
    expect(tester.widget<FilterChip>(find.byKey(const ValueKey('excused-busy'))).selected, isFalse);
    // defaults: the reset button is disabled
    expect(tester.widget<TextButton>(find.byKey(const ValueKey('streak-defaults'))).onPressed, isNull);
  });

  testWidgets('break-after stepper: live preview, "was" hint and saved rules', (tester) async {
    final saved = await pump(tester);
    await tester.tap(_tap('streak-break-after', Icons.add));
    await tester.pumpAndSettle();
    expect(find.text('With these rules your current streak would be 3 days'), findsOneWidget);
    expect(find.textContaining('was 1 with your old rules'), findsOneWidget);
    expect(saved.last.breakAfterOffDays, 4);
    for (var i = 0; i < 2; i++) {
      await tester.tap(_tap('streak-break-after', Icons.remove));
      await tester.pumpAndSettle();
    }
    expect(saved.last.breakAfterOffDays, 2);
    expect(find.text('With these rules your current streak would be 1 day'), findsOneWidget);
  });

  testWidgets('weekly rest day chips (Sunday default, None) move the rest budget meter', (tester) async {
    final saved = await pump(tester);
    // The chips are one horizontally scrolling row (0.8.0): scroll them into view.
    await _tapChip(tester, find.byKey(const ValueKey('weekday-none')));
    expect(saved.last.weeklyRestWeekday, isNull);
    expect(find.text('rest days used this month: 0 of 6'), findsOneWidget);
    await _tapChip(tester, find.byKey(const ValueKey('weekday-1'))); // Monday 5th is a rest day
    expect(saved.last.weeklyRestWeekday, DateTime.monday);
    expect(find.text('rest days used this month: 1 of 6'), findsOneWidget);
    expect(tester.widget<ChoiceChip>(find.byKey(const ValueKey('weekday-7'))).selected, isFalse);
  });

  testWidgets('budget stepper and meter; max-rest stepper; marks fill the meter', (tester) async {
    final saved = await pump(
      tester,
      marks: [DayMark(date: '2026-10-03', kind: markRest)],
    );
    // Sat 3 rest + Sun 4 rest (weekly) = 2 in a row
    expect(find.text('rest days used this month: 2 of 6'), findsOneWidget);
    await tester.tap(_tap('streak-rest-budget', Icons.remove));
    await tester.pumpAndSettle();
    expect(saved.last.restPerMonth, 5);
    expect(find.text('rest days used this month: 2 of 5'), findsOneWidget);
    for (var i = 0; i < 2; i++) {
      await tester.tap(_tap('streak-max-rest', Icons.remove));
      await tester.pumpAndSettle();
    }
    expect(saved.last.maxRestInARow, 0);
    expect(find.text('rest days used this month: 0 of 5'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
  });

  testWidgets('excused chips, minutes, gym switch and the reset button', (tester) async {
    final saved = await pump(tester);
    await _tapChip(tester, find.byKey(const ValueKey('excused-busy')));
    expect(saved.last.excusedKinds, {markSick, markTravel, markBusy});
    await _tapChip(tester, find.byKey(const ValueKey('excused-sick')));
    expect(saved.last.excusedKinds, {markTravel, markBusy});
    await tester.tap(_tap('streak-min-minutes', Icons.add));
    await tester.pumpAndSettle();
    expect(saved.last.minMinutes, 25);
    await tester.tap(find.byKey(const ValueKey('streak-gym-switch')));
    await tester.pumpAndSettle();
    expect(saved.last.gymRequired, isFalse);
    // 40 minutes: no workout (30 min) qualifies any more
    for (var i = 0; i < 3; i++) {
      await tester.tap(_tap('streak-min-minutes', Icons.add));
      await tester.pumpAndSettle();
    }
    expect(find.text('With these rules your current streak would be 0 days'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('streak-defaults')));
    await tester.pumpAndSettle();
    expect(saved.last, const StreakRules());
    expect(find.text('With these rules your current streak would be 1 day'), findsOneWidget);
  });

  test('rulesSummary describes the rules in one line', () {
    expect(rulesSummary(const StreakRules()), 'breaks after 3 off days  -  rest Sun  -  20+ min  -  at a gym');
    expect(
      rulesSummary(const StreakRules(breakAfterOffDays: 1, weeklyRestWeekday: null, gymRequired: false)),
      'breaks after 1 off day  -  20+ min  -  anywhere',
    );
  });
}

/// Scrolls a chip of a horizontal chip row into view, then taps it.
Future<void> _tapChip(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}
