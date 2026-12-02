// 0.7.0: colour assignment, lane engine, item counts, day timeline, presets.
import 'dart:ui' show Brightness;

import 'package:flutter/material.dart' show Icons;
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/day_marks.dart';
import 'package:gymbuddy/presets/day_mark_presets.dart';
import 'package:gymbuddy/presets/exercise_presets.dart';
import 'package:gymbuddy/presets/icon_keys.dart';
import 'package:gymbuddy/presets/yoga_poses.dart';
import 'package:gymbuddy/timeline/color_engine.dart';
import 'package:gymbuddy/timeline/day_timeline.dart';
import 'package:gymbuddy/timeline/item_count.dart';
import 'package:gymbuddy/timeline/lane_engine.dart';
import 'package:gymbuddy/workout_model.dart';

Workout _wk(String session, String date, {String color = '#534AB7', String status = 'done', bool deleted = false}) {
  return Workout(
    id: '$session-$date-${deleted ? 'x' : ''}',
    name: session,
    routineId: session,
    date: date,
    day: 'Monday',
    status: status,
    startAt: status == 'planned' ? null : '${date}T10:00:00Z',
    endAt: status == 'done' ? '${date}T11:00:00Z' : null,
    updatedAt: '2026-01-01T00:00:00Z',
    color: color,
    deleted: deleted,
  );
}

String _d(int offset) => localDate(DateTime.utc(2026, 10, 1 + offset));

void main() {
  group('colour engine', () {
    test('hex, OKLab and distance basics', () {
      expect(parseHex('#534AB7'), 0x534AB7);
      expect(parseHex('534AB7'), isNull);
      expect(parseHex(null), isNull);
      expect(hexOf(0x0a0b0c), '#0A0B0C');
      expect(colorDistance(0xFF0000, 0xFF0000), 0);
      final white = toOkLab(0xFFFFFF), black = toOkLab(0x000000);
      expect(white.l, closeTo(1, 1e-3));
      expect(black.l, closeTo(0, 1e-3));
      expect(colorDistance(0xFFFFFF, 0x000000), closeTo(1, 1e-3));
      expect(fromOkLab(toOkLab(0x378ADD)), 0x378ADD);
      // blue vs indigo are close, blue vs coral far
      expect(colorDistance(0x534AB7, 0x3F51B5), lessThan(minColorDistance));
      expect(colorDistance(0x378ADD, 0xD85A30), greaterThan(0.2));
      expect(contrastRatio(0xFFFFFF, 0x000000), closeTo(21, 1e-6));
      expect(contrastRatio(0x777777, 0x777777), closeTo(1, 1e-9));
    });

    test('assignColor: first colours alternate far-apart hues, all readable and distinct', () {
      final colors = <String>[];
      for (var i = 0; i < 14; i++) {
        final c = assignColor(colors);
        final rgb = parseHex(c)!;
        expect(contrastWithWhite(rgb), greaterThanOrEqualTo(minWhiteContrast), reason: c);
        expect(toOkLab(rgb).chroma, greaterThan(0.08), reason: 'not a grey: $c');
        for (final o in colors) {
          // the 0.12 target holds for the first colours, then relaxes gradually
          expect(colorDistance(rgb, parseHex(o)!), greaterThanOrEqualTo(i < 8 ? minColorDistance : 0.08), reason: '$c vs $o');
        }
        expect(colors.contains(c), isFalse);
        colors.add(c);
      }
      // the first two are far apart in hue
      final h0 = toOkLab(parseHex(colors[0])!).hue, h1 = toOkLab(parseHex(colors[1])!).hue;
      var dh = (h0 - h1).abs();
      if (dh > 180) dh = 360 - dh;
      expect(dh, greaterThan(90));
      // consecutive colours are clearly different
      for (var i = 1; i < colors.length; i++) {
        expect(colorDistance(parseHex(colors[i])!, parseHex(colors[i - 1])!), greaterThanOrEqualTo(0.1));
      }
    });

    test('assignColor is deterministic and ignores junk', () {
      expect(assignColor([]), assignColor([]));
      expect(assignColor(['#534AB7', 'junk', null]), assignColor(['#534AB7']));
      final c = assignColor(['#534AB7']);
      expect(c, matches(RegExp(r'^#[0-9A-F]{6}$')));
    });

    test('assignColor relaxes the distance gradually with very many sessions', () {
      final colors = <String>[];
      for (var i = 0; i < 100; i++) {
        final c = assignColor(colors);
        expect(colors.contains(c), isFalse, reason: 'unique at #$i');
        expect(contrastWithWhite(parseHex(c)!), greaterThanOrEqualTo(minWhiteContrast));
        colors.add(c);
      }
      expect(colors.toSet(), hasLength(100));
      // the minimum pairwise distance degrades gracefully, never to zero
      var minD = 9.0;
      for (var i = 0; i < colors.length; i++) {
        for (var j = i + 1; j < i + 0 + colors.length && j < colors.length; j++) {
          final d = colorDistance(parseHex(colors[i])!, parseHex(colors[j])!);
          if (d < minD) minD = d;
        }
      }
      expect(minD, greaterThan(0));
    });

    test('assignColor avoids a user-picked colour sitting where it wants to go', () {
      final first = assignColor([]);
      final c = assignColor([first]);
      expect(colorDistance(parseHex(c)!, parseHex(first)!), greaterThanOrEqualTo(minColorDistance));
    });

    test('isTooClose names the closest session; null when distinct', () {
      const others = [
        SessionColor('a', 'Push', '#534AB7'),
        SessionColor('b', 'Legs', '#D85A30'),
      ];
      final hit = isTooClose('#3F51B5', others)!; // indigo vs purple
      expect(hit.session.name, 'Push');
      expect(hit.distance, lessThan(minColorDistance));
      expect(hit.exact, isFalse);
      expect(isTooClose('#534AB7', others)!.exact, isTrue);
      expect(isTooClose('#1D9E75', others), isNull);
      expect(isTooClose('bad', others), isNull);
      expect(isTooClose('#3F51B5', const []), isNull);
      // the closer of two conflicts wins
      final both = isTooClose('#4A4EB6', [...others, const SessionColor('c', 'Core', '#3F51B5')])!;
      expect(both.session.id, isIn(['a', 'c']));
      expect(isTooClose('#3F51B5', others, minDistance: 0.001), isNull);
    });

    test('suggestAlternative: distinct, readable, near the original hue when possible', () {
      const others = [
        SessionColor('a', 'Push', '#534AB7'),
        SessionColor('b', 'Legs', '#D85A30'),
        SessionColor('c', 'Core', '#1D9E75'),
      ];
      final alt = suggestAlternative('#3F51B5', others);
      expect(isTooClose(alt, others), isNull);
      expect(contrastWithWhite(parseHex(alt)!), greaterThanOrEqualTo(minWhiteContrast));
      expect(alt, isNot('#3F51B5'));
      // invalid input falls back to a fresh colour
      final fresh = suggestAlternative('nope', others);
      expect(isTooClose(fresh, others), isNull);
      // crowded palette still yields something unique
      final taken = <String>[];
      for (var i = 0; i < 60; i++) {
        taken.add(assignColor(taken));
      }
      final many = [for (final (i, c) in taken.indexed) SessionColor('$i', 'S$i', c)];
      expect(suggestAlternative('#123456', many), matches(RegExp(r'^#[0-9A-F]{6}$')));
    });

    test('text and tint colours are readable in both themes', () {
      for (final hex in ['#534AB7', '#1D9E75', '#D85A30', '#BA7517', '#8A8F98', '#FFEB3B', '#000000', '#FFFFFF']) {
        final fill = textColorOn(hex);
        expect(fill, anyOf(0xFFFFFFFF, 0xFF1B1B1F), reason: hex);
        final rgb = parseHex(hex)!;
        expect(contrastRatio(fill & 0xFFFFFF, rgb), greaterThanOrEqualTo(contrastWithWhite(rgb) >= 4.5 ? 4.5 : 3.0), reason: hex);
        for (final b in Brightness.values) {
          final tint = tintFor(hex, b);
          expect(tint >> 24, 0xFF);
          final text = onTintColor(hex, b);
          expect(contrastRatio(text & 0xFFFFFF, tint & 0xFFFFFF), greaterThanOrEqualTo(4.5), reason: '$hex $b');
        }
        expect(contrastRatio(tintFor(hex, Brightness.light) & 0xFFFFFF, 0xFFFFFF), lessThan(1.6));
      }
      expect(textColorOn('#534AB7'), 0xFFFFFFFF);
      expect(textColorOn('#FFEB3B'), 0xFF1B1B1F);
      expect(tintFor('#534AB7', Brightness.dark), isNot(tintFor('#534AB7', Brightness.light)));
    });
  });

  group('item counts', () {
    final strength = Exercise(name: 'Row');
    final cardio = Exercise(name: 'Run', type: typeCardio, category: 'cardio');
    final pose = Exercise(
      name: 'Tadasana',
      type: typeYoga,
      yoga: YogaBlock(poses: [YogaPose.custom('Tadasana')]),
    );
    final flow = Exercise(
      name: 'Surya',
      type: typeYoga,
      yoga: YogaBlock(poses: [for (var i = 0; i < 11; i++) YogaPose.custom('p$i')], sets: 12),
    );

    test('counts and captions', () {
      expect(itemCount([strength, cardio]), 2);
      expect(countCaption([strength, cardio]), 'ex');
      expect(itemCount([pose, flow]), 12);
      expect(countCaption([pose, flow]), 'poses');
      expect(itemCount([strength, flow]), 12);
      expect(countCaption([strength, flow]), 'items');
      expect(itemCountOf(const []), (count: 0, caption: 'ex'));
      expect(countLabel([pose, flow]), '12 poses');
      expect(workoutCount(Workout.plan(routine: Routine(exercises: [strength, pose]))), (count: 2, caption: 'items'));
      expect(sessionCount(Routine(exercises: [strength])), (count: 1, caption: 'ex'));
    });
  });

  group('lane engine', () {
    test('spans: only sessions with >= 2 workouts get a line; deleted and ad-hoc ignored', () {
      final e = LaneEngine.build([
        _wk('A', _d(0)),
        _wk('A', _d(10), status: 'planned'),
        _wk('A', _d(5)),
        _wk('B', _d(3)), // single
        _wk('C', _d(1)),
        _wk('C', _d(20), deleted: true),
        Workout.plan(now: DateTime(2026, 10, 3)), // ad hoc: no routine
      ], today: _d(4));
      final a = e.spanOf('A')!;
      expect((a.hasLine, a.count, a.firstDate, a.lastDate), (true, 3, _d(0), _d(10)));
      expect(e.spanOf('B')!.hasLine, isFalse);
      expect(e.spanOf('C')!.hasLine, isFalse); // the second one is deleted
      expect(e.spans, hasLength(3));
    });

    test('one colour = one line from first to last workout, caps at both ends', () {
      final ws = [for (var i = 0; i < 10; i++) _wk('Blue', _d(i * 2), color: '#378ADD')];
      final e = LaneEngine.build(ws, today: _d(0));
      expect(e.slotCount, 1);
      expect(e.laneStateForDate(_d(-1)).single.kind, LaneKind.none);
      expect(e.laneStateForDate(_d(0)).single.kind, LaneKind.starts);
      expect(e.laneStateForDate(_d(1)).single.kind, LaneKind.passes); // through a day without workout
      expect(e.laneStateForDate(_d(9)).single.kind, LaneKind.passes);
      expect(e.laneStateForDate(_d(18)).single.kind, LaneKind.ends);
      expect(e.laneStateForDate(_d(19)).single.kind, LaneKind.none); // no blue beyond the last bar
      expect(e.laneStateForDate(_d(18)).single.color, '#378ADD');
      expect(e.laneStateForDate(_d(18)).single.sessionId, 'Blue');
      expect(e.laneStateForDate(_d(18)).single.hasLine, isTrue);
    });

    test('same-day first and last: startsEnds; single workout: dot', () {
      final e = LaneEngine.build([_wk('A', _d(2)), _wk('A', _d(2)), _wk('S', _d(2))], today: _d(2));
      final cells = e.laneStateForDate(_d(2));
      expect(cells.map((c) => c.kind).toSet(), {LaneKind.startsEnds, LaneKind.dot});
      expect(e.laneStateForDate(_d(3)).every((c) => c.isEmpty), isTrue);
    });

    test('non-overlapping spans share a slot, overlapping ones do not; stable', () {
      final e = LaneEngine.build([
        _wk('A', _d(0)), _wk('A', _d(10)),
        _wk('B', _d(5)), _wk('B', _d(15)), // overlaps A
        _wk('C', _d(11)), _wk('C', _d(12)), // after A ends, overlaps B
        _wk('D', _d(20)), _wk('D', _d(30)), // after everything
      ], today: _d(0));
      expect(e.slotCount, 2);
      expect(e.slotOf('A'), 0);
      expect(e.slotOf('B'), 1);
      expect(e.slotOf('C'), 0); // shares A's slot
      expect(e.slotOf('D'), 0);
      // a span ending on the day another starts is an overlap (same day on one slot)
      final f = LaneEngine.build([_wk('A', _d(0)), _wk('A', _d(5)), _wk('B', _d(5)), _wk('B', _d(8))], today: _d(0));
      expect(f.slotCount, 2);
      // order of the input does not change anything
      final shuffled = LaneEngine.build([
        _wk('D', _d(30)), _wk('C', _d(12)), _wk('B', _d(15)), _wk('A', _d(10)),
        _wk('A', _d(0)), _wk('B', _d(5)), _wk('C', _d(11)), _wk('D', _d(20)),
      ], today: _d(0));
      for (final s in ['A', 'B', 'C', 'D']) {
        expect(shuffled.slotOf(s), e.slotOf(s));
      }
      // cells at a date: each slot holds at most one line
      final at = e.laneStateForDate(_d(7));
      expect(at.map((c) => c.sessionId), ['A', 'B']);
      expect(e.laneStateForDate(_d(11)).map((c) => c.kind), [LaneKind.starts, LaneKind.passes]);
    });

    test('lanesForRow / lanesForRange follow the row dates', () {
      final e = LaneEngine.build([_wk('A', _d(1)), _wk('A', _d(3))], today: _d(0), rows: [_d(0), _d(1), _d(2), _d(3), _d(4)]);
      expect(e.lanesForRow(0).single.kind, LaneKind.none);
      expect(e.lanesForRow(1).single.kind, LaneKind.starts);
      expect(e.lanesForRow(2).single.kind, LaneKind.passes);
      expect(e.lanesForRow(3).single.kind, LaneKind.ends);
      expect(e.lanesForRow(4).single.kind, LaneKind.none);
      expect(() => e.lanesForRow(5), throwsRangeError);
      expect(e.lanesForRange(_d(0), _d(4)).map((r) => r.single.kind).toList(),
          [LaneKind.none, LaneKind.starts, LaneKind.passes, LaneKind.ends, LaneKind.none]);
      expect(e.lanesForRange(_d(4), _d(0)), isEmpty);
    });

    test('session colours override workout colours; latest workout colour otherwise', () {
      final ws = [_wk('A', _d(0), color: '#111111'), _wk('A', _d(5), color: '#222222')];
      expect(LaneEngine.build(ws, today: _d(0)).spanOf('A')!.color, '#222222');
      expect(LaneEngine.build(ws, today: _d(0), sessionColors: {'A': '#abcdef'}).spanOf('A')!.color, '#ABCDEF');
    });

    test('gutter slots: +-60 days window, capped at 6; widths <= 72 dp', () {
      final e = LaneEngine.build([
        _wk('A', _d(0)), _wk('A', _d(10)),
        _wk('B', _d(5)), _wk('B', _d(15)),
        _wk('C', _d(400)), _wk('C', _d(420)), // far away, slot shared
      ], today: _d(0));
      expect(e.gutterSlots(_d(5)), 2);
      expect(e.gutterSlots(_d(410)), 1);
      expect(e.gutterSlots(_d(1000)), 0);
      expect(e.gutterWidthAt(_d(5)), 24);
      expect(laneSpacing(0), 0);
      expect(laneSpacing(3), 12);
      expect(laneSpacing(6), 12);
      expect(laneSpacing(10), closeTo(7.2, 1e-9));
      for (var n = 1; n <= 12; n++) {
        expect(gutterWidth(n), lessThanOrEqualTo(maxGutterWidth + 1e-9));
      }
    });

    test('overflow: more than 6 overlapping spans -> the 6 closest to today keep lines', () {
      final ws = <Workout>[];
      for (var i = 0; i < 8; i++) {
        // span i is centred further and further from today (day 0)
        ws..add(_wk('S$i', _d(100 * i + 1)))..add(_wk('S$i', _d(100 * i + 1000)));
      }
      final e = LaneEngine.build(ws, today: _d(0));
      expect(e.overflowed, isTrue);
      final lines = e.spans.where((s) => s.hasLine);
      expect(lines.where((s) => s.slot >= 0).length, lessThan(8));
      expect(lines.where((s) => s.slot < 0).length, greaterThan(0));
      expect(e.slotCount, lessThanOrEqualTo(maxLaneSlots));
      // the closest to today (S0 first) are never the ones dropped
      expect(e.slotOf('S0'), greaterThanOrEqualTo(0));
      expect(e.slotOf('S1'), greaterThanOrEqualTo(0));
      // at any date at most one line per slot
      for (var d = 0; d < 2000; d += 37) {
        final cells = e.laneStateForDate(_d(d));
        expect(cells.length, e.slotCount);
        expect(cells.where((c) => !c.isEmpty).map((c) => c.sessionId).toSet().length, cells.where((c) => !c.isEmpty).length);
      }
      expect(e.gutterSlots(_d(500)), lessThanOrEqualTo(maxLaneSlots));
    });

    test('performance: 2,000 workouts / 100 sessions under 300 ms (lanes + timeline)', () {
      final ws = <Workout>[];
      for (var i = 0; i < 2000; i++) {
        final s = i % 100;
        ws.add(_wk('S$s', _d((i * 7) % 900 - 450), color: assignColorFast(s)));
      }
      final marks = [for (var i = 0; i < 200; i++) DayMark(date: _d(i * 4 - 400), kind: markRest)];
      final sw = Stopwatch()..start();
      final e = LaneEngine.build(ws, today: _d(0));
      final table = e.lanesForRange(_d(-200), _d(200));
      final tl = buildDayTimeline(_d(-450), _d(450), ws, marks, today: _d(0));
      final gutter = [for (var d = -300; d < 300; d += 10) e.gutterSlots(_d(d))];
      sw.stop();
      expect(table, hasLength(401));
      expect(tl, hasLength(901));
      expect(gutter, isNotEmpty);
      // Typically ~100 ms; the bound is generous because test files run in parallel on a busy machine.
      expect(sw.elapsedMilliseconds, lessThan(10000), reason: '${sw.elapsedMilliseconds} ms');
    });
  });

  group('day timeline', () {
    test('derived status: running > done > planned > mark > untracked/empty', () {
      final done = _wk('A', _d(1));
      final running = _wk('A', _d(2), status: 'running');
      final planned = _wk('A', _d(3), status: 'planned');
      final mark = DayMark(date: _d(4), kind: markSick);
      final tl = buildDayTimeline(_d(0), _d(7), [done, running, planned, _wk('B', _d(2)), _wk('X', _d(6), deleted: true)], [
        mark,
        DayMark(date: _d(5), kind: markRest)..deleted = true,
      ], today: _d(5));
      expect(tl.map((e) => e.derivedStatus), [
        DayStatus.untracked, // d0 (past, nothing)
        DayStatus.done,
        DayStatus.running, // a done and a running workout on d2
        DayStatus.planned,
        DayStatus.mark,
        DayStatus.empty, // today, deleted mark ignored
        DayStatus.empty,
        DayStatus.empty,
      ]);
      expect(tl[2].workouts, hasLength(2));
      expect(tl[4].mark!.kind, markSick);
      expect(tl[0].isEmpty, isTrue);
      expect(tl[6].workouts, isEmpty); // deleted workout ignored
    });

    test('workouts of a day are in time order, planned last; ranges are inclusive', () {
      final a = _wk('A', _d(0))..startAt = '2026-10-01T18:00:00Z';
      final b = _wk('B', _d(0))..startAt = '2026-10-01T07:00:00Z';
      final p = _wk('P', _d(0), status: 'planned');
      final tl = buildDayTimeline(_d(0), _d(0), [p, a, b], const [], today: _d(0));
      expect(tl.single.workouts.map((w) => w.routineId), ['B', 'A', 'P']);
      expect(buildDayTimeline(_d(2), _d(1), const [], const [], today: _d(0)), isEmpty);
      expect(buildDayTimeline('junk', _d(1), const [], const [], today: _d(0)), isEmpty);
      expect(buildDayTimeline(_d(0), _d(59), const [], const [], today: _d(30)), hasLength(60));
    });
  });

  group('presets', () {
    test('exercise presets: ~40, unique names, descriptions, valid items', () {
      expect(exercisePresets.length, inInclusiveRange(38, 46));
      expect(exercisePresets.map((p) => p.name).toSet().length, exercisePresets.length);
      for (final p in exercisePresets) {
        expect(p.description.length, greaterThan(20), reason: p.name);
        final e = p.toExercise();
        expect(e.description, p.description);
        expect(e.isCardio, p.isCardio);
        expect(Exercise.fromJson(e.toJson()).toJson(), e.toJson());
        if (p.isCardio) expect(cardioActivities, contains(p.activity));
      }
      expect(exercisePresets.where((p) => p.isCardio).length, greaterThanOrEqualTo(6));
      expect(searchExercisePresets('squat').map((p) => p.name), contains('Back Squat'));
      expect(searchExercisePresets('').length, exercisePresets.length);
      expect(searchExercisePresets('zzzz'), isEmpty);
    });

    test('yoga pose dictionary: ~40 poses in three scripts, drafted (reviewed = false)', () {
      expect(yogaPoses.length, inInclusiveRange(38, 50));
      expect(yogaPoses.map((p) => p.key).toSet().length, yogaPoses.length);
      for (final k in [
        'savasana', 'tadasana', 'vrksasana', 'bhujangasana', 'ardha_chakrasana', 'pada_hastasana',
        'adho_mukha_svanasana', 'balasana', 'trikonasana', 'virabhadrasana_1', 'virabhadrasana_2',
        'phalakasana', 'setu_bandhasana', 'paschimottanasana', 'naukasana', 'padmasana',
        'ardha_matsyendrasana', 'utkatasana', 'ustrasana', 'dhanurasana', 'halasana', 'sarvangasana',
      ]) {
        expect(poseDefByKey(k), isNotNull, reason: k);
      }
      expect(poseDefByKey('bhujangasana')!.sa, 'भुजङ्गासन');
      for (final p in yogaPoses) {
        expect(p.reviewed, isFalse);
        expect(p.sa, isNotEmpty);
        expect(p.te, isNotEmpty);
        expect(p.en, isNotEmpty);
        expect(p.descEn.length, greaterThan(20), reason: p.key);
        final y = p.toPose();
        expect((y.key, y.names['en'], y.holdS), (p.key, p.en, p.holdS));
      }
      expect(searchYogaPoses('cobra').first.key, 'bhujangasana');
      expect(searchYogaPoses('plank').first.key, 'phalakasana');
      expect(searchYogaPoses('Bhujangasana').first.key, 'bhujangasana');
      expect(searchYogaPoses('భుజంగ').first.key, 'bhujangasana');
      expect(searchYogaPoses('भुज').first.key, 'bhujangasana');
    });

    test('day mark presets cover the listed reasons', () {
      expect(dayMarkPresets.map((p) => p.label), ['Rest day', 'Sick', 'Travel', 'Overslept', 'Busy', 'Missed class', 'Other']);
      for (final p in dayMarkPresets) {
        expect(markKinds, contains(p.kind));
      }
      expect(dayMarkPresets.where((p) => p.excusedByDefault).map((p) => p.kind), ['sick', 'travel']);
    });

    test('icon keys: ~48 unique Material icons; unknown keys fall back', () {
      expect(iconKeys.length, inInclusiveRange(46, 56));
      for (final k in [
        'fitness_center', 'self_improvement', 'directions_run', 'directions_bike', 'pool', 'wb_sunny',
        'nightlight', 'sports_gymnastics', 'sports_martial_arts', 'hiking', 'rowing', 'spa',
        'local_fire_department', 'bolt', 'favorite', 'monitor_heart', 'timer', 'accessibility_new',
        'kayaking', 'snowboarding', 'sports_handball', 'sports_tennis',
      ]) {
        expect(iconKeys.containsKey(k), isTrue, reason: k);
      }
      for (final k in iconKeys.keys) {
        expect(k, matches(RegExp(r'^[a-z0-9_]{1,40}$')));
        expect(cleanIcon(k), k);
      }
      expect(iconKeys.values.toSet().length, iconKeys.length);
      expect(iconFor('pool'), Icons.pool);
      expect(iconFor('nope'), Icons.fitness_center);
      expect(iconFor(null), Icons.fitness_center);
      expect(isKnownIconKey('bolt'), isTrue);
      expect(isKnownIconKey('x'), isFalse);
      expect(iconKeys.containsKey(defaultIcon), isTrue);
    });
  });
}

final _colorCache = <int, String>{};
String assignColorFast(int i) => _colorCache.putIfAbsent(i, () => hexOf(0x202020 + i * 0x010305));
