// 0.6.2 bug-fix release: history edit + delete, media cleanup on delete,
// notes hold-drag delete, set-removal Undo, robustness fixes.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'test_support.dart';
import 'package:gymbuddy/db.dart';
import 'package:gymbuddy/media_store.dart';
import 'package:gymbuddy/screens.dart';
import 'package:gymbuddy/session_details_sheet.dart';
import 'package:gymbuddy/session_screen.dart';
import 'package:gymbuddy/streaks.dart';
import 'package:gymbuddy/workout_history.dart';
import 'package:gymbuddy/workout_model.dart';

Workout _done({bool manual = true, DateTime? start, Duration length = const Duration(hours: 1)}) {
  final s = start ?? DateTime(2026, 10, 3, 18);
  return Workout.plan(name: 'Push', now: s)
    ..manual = manual
    ..begin(s)
    ..finish(s.add(length));
}

final _gym = Gym(id: 'g1', name: 'Iron Temple', lat: 28.6139, lon: 77.2090);

MediaRef _ref(String id, String kind, {String? created}) =>
    MediaRef(id: id, kind: kind, createdAt: created ?? '2026-10-01T00:00:00Z');

Future<void> _dragToBin(WidgetTester tester, Finder f, {double up = -20}) async {
  final g = await tester.startGesture(tester.getCenter(f));
  await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
  await g.moveBy(Offset(0, up));
  await tester.pump(const Duration(milliseconds: 300)); // bin slides in
  await g.moveTo(tester.getCenter(find.byKey(const ValueKey('dustbin'))));
  await tester.pump();
  await g.up();
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('editing a finished session', () {
    test('date, times, estimate and name change; derived fields follow', () {
      final w = _done();
      editFinishedSession(
        w,
        name: '  Legs  ',
        date: DateTime(2026, 10, 1),
        startMinute: 7 * 60,
        endMinute: 8 * 60 + 30,
        estimatedMin: 75,
      );
      expect((w.name, w.date, w.day, w.status), ('Legs', '2026-10-01', 'Thursday', statusDone));
      expect(localTime(w.startAt), '07:00');
      expect(localTime(w.endAt), '08:30');
      expect(w.elapsed(), const Duration(minutes: 90));
      expect(w.estimatedMin, 75);
    });

    test('an end before the start crosses midnight; empty name keeps the old one', () {
      final w = _done();
      editFinishedSession(
        w,
        name: ' ',
        date: DateTime(2026, 10, 2),
        startMinute: 23 * 60,
        endMinute: 30,
        estimatedMin: 0,
      );
      expect(w.name, 'Push');
      expect(w.date, '2026-10-02'); // the day it began
      expect(w.elapsed(), const Duration(minutes: 90));
      expect(w.estimatedMin, isNull);
    });

    test('manual session: a gym = at the gym; none = not', () {
      final w = _done();
      editFinishedSession(w, name: 'x', date: DateTime(2026, 10, 3), startMinute: 600, endMinute: 660, gym: _gym);
      expect((w.gymId, w.gymName, w.atGym), ('g1', 'Iron Temple', true));
      editFinishedSession(w, name: 'x', date: DateTime(2026, 10, 3), startMinute: 600, endMinute: 660);
      expect((w.gymId, w.atGym), (null, false));
    });

    test('tracked session: at_gym recomputed from the start GPS fix', () {
      final w = _done(manual: false)
        ..startLat = 28.6140
        ..startLon = 77.2091;
      editFinishedSession(w, name: 'x', date: DateTime(2026, 10, 3), startMinute: 600, endMinute: 660, gym: _gym);
      expect(w.atGym, isTrue);
      final far = Gym(id: 'g2', name: 'Far', lat: 10, lon: 10);
      editFinishedSession(w, name: 'x', date: DateTime(2026, 10, 3), startMinute: 600, endMinute: 660, gym: far);
      expect(w.atGym, isFalse);
      // ...unless the fix lies in another saved gym.
      editFinishedSession(
        w,
        name: 'x',
        date: DateTime(2026, 10, 3),
        startMinute: 600,
        endMinute: 660,
        gym: far,
        savedGyms: [_gym, far],
      );
      expect(w.atGym, isTrue);
    });

    test('streaks follow the edited date and length', () {
      final a = _done(start: DateTime(2026, 10, 1, 18))..setGym(_gym);
      final b = _done(start: DateTime(2026, 10, 5, 18))..setGym(_gym);
      const r = StreakRules(restDays: 1, minMinutes: 20);
      final today = DateTime(2026, 10, 5, 20);
      expect(computeStreaks([a, b], r, today: today).current, 1); // gap of 4 days
      editFinishedSession(a, name: 'a', date: DateTime(2026, 10, 4), startMinute: 600, endMinute: 660, gym: _gym);
      expect(computeStreaks([a, b], r, today: today).current, 2);
      editFinishedSession(a, name: 'a', date: DateTime(2026, 10, 4), startMinute: 600, endMinute: 610, gym: _gym);
      expect(computeStreaks([a, b], r, today: today).current, 1); // 10 min < 20
    });

    test('a gym deleted from the saved list stays selectable', () {
      final w = _done()..setGym(_gym);
      expect(currentGym(w, const [])!.name, 'Iron Temple');
      expect(currentGym(w, [_gym]), same(_gym));
      expect(currentGym(_done(), [_gym]), isNull);
    });

    testWidgets('done session screen: edit date, time & gym sheet applies changes', (tester) async {
      final w = _done();
      await tester.pumpWidget(MaterialApp(home: SessionScreen(workout: w)));
      await tester.pump();
      expect(find.text('Hold and drag this card up to delete the workout'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('edit-details')));
      // the screen loads saved gyms from the (real, sqlite ffi) DB before the sheet opens
      await settleReal(tester, done: () => find.text('Edit workout').evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      expect(find.text('Edit workout'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('edit-name')), 'Pull');
      await tester.ensureVisible(find.text('No location'));
      await tester.tap(find.text('No location'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('edit-save')));
      await settleReal(tester, done: () => w.name == 'Pull');
      await tester.pumpAndSettle();
      expect(w.name, 'Pull');
      expect(find.text('Pull'), findsOneWidget); // header refreshed
      await tester.pump(const Duration(seconds: 5)); // snackbar
    });

    testWidgets('the sheet refuses equal start and end times', (tester) async {
      final w = _done();
      final start = w.startAt;
      w.endAt = start;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: SessionDetailsSheet(workout: w))));
      await tester.tap(find.byKey(const ValueKey('edit-save')));
      await tester.pump();
      expect(find.byKey(const ValueKey('edit-error')), findsOneWidget);
      expect(w.endAt, start); // untouched by the refused save
    });
  });

  group('set strip Undo', () {
    test('restoreSet puts it back once, at its place', () {
      final l = [SetEntry(reps: 1), SetEntry(reps: 2)];
      final s = SetEntry(reps: 9);
      expect(restoreSet(l, s, 1), isTrue);
      expect(l.map((e) => e.reps), [1, 9, 2]);
      expect(restoreSet(l, s, 0), isFalse); // already there
      expect(restoreSet([SetEntry()], SetEntry(reps: 5), 99), isTrue); // clamped
    });
    // The set strip widget was replaced by the set bars in 0.8.0 (lib/set_bars.dart
    // has its own add / remove / Undo tests).
  });

  group('media bookkeeping (pure)', () {
    test('mediaUsage: live refs win over deleted owners', () {
      final p = _ref('aaaaaaaa-1', kindPhoto), v = _ref('aaaaaaaa-2', kindVoice);
      final shared = _ref('aaaaaaaa-3', kindPhoto);
      final u = mediaUsage([
        (deleted: false, media: [shared]),
        (deleted: true, media: [p, shared]),
        (deleted: true, media: [v]),
      ]);
      expect(u.referenced, {'aaaaaaaa-3'});
      expect(u.fromDeleted.map((m) => m.id), ['aaaaaaaa-1', 'aaaaaaaa-2']);
    });

    test('orphans: only old, pending, unreferenced rows', () {
      final now = DateTime.utc(2026, 10, 6, 12);
      final rows = [
        MediaRow(_ref('aaaaaaaa-1', kindPhoto, created: '2026-10-06T00:00:00Z')), // old orphan
        MediaRow(_ref('aaaaaaaa-2', kindPhoto, created: '2026-10-06T11:00:00Z')), // too young
        MediaRow(_ref('aaaaaaaa-3', kindPhoto, created: '2026-10-01T00:00:00Z')), // referenced
        MediaRow(_ref('aaaaaaaa-4', kindVoice), state: mediaUploaded), // not pending
      ];
      expect(orphanedMedia(rows, {'aaaaaaaa-3'}, now: now).map((r) => r.ref.id), ['aaaaaaaa-1']);
    });

    test('tombstoned: skips referenced and already queued/gone', () {
      final l = [for (var i = 1; i <= 4; i++) _ref('aaaaaaaa-$i', kindPhoto)];
      final out = tombstonedMedia(l, {'aaaaaaaa-1'}, {
        'aaaaaaaa-2': mediaDelete,
        'aaaaaaaa-3': mediaGone,
        'aaaaaaaa-4': mediaUploaded,
      });
      expect(out.map((m) => m.id), ['aaaaaaaa-4']);
    });
  });

  group('history and notes: single delete gesture', () {
    testWidgets('history list: hint, hold-drag to the bin deletes', (tester) async {
      final a = _done()..name = 'Alpha';
      final b = _done(start: DateTime(2026, 10, 2, 18))..name = 'Beta';
      final deleted = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: WorkoutHistoryScreen(
            loader: () async => [a, b].where((w) => !deleted.contains(w.id)).toList(),
            onDelete: (_, w) async {
              deleted.add(w.id);
              return true;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('history-hint')), findsOneWidget);
      expect(find.byIcon(Icons.delete_outline), findsNothing); // no delete buttons
      await _dragToBin(tester, find.text('Beta'));
      expect(deleted, [b.id]);
      expect(find.text('Beta'), findsNothing);
      expect(find.text('Alpha'), findsOneWidget);
    });

    testWidgets('notes: no Delete button in the editor', (tester) async {
      await tester.pumpWidget(MaterialApp(home: NoteEditor(note: Note.create())));
      expect(find.text('Delete'), findsNothing);
      expect(find.byIcon(Icons.delete_outline), findsNothing);
      expect(find.byKey(const ValueKey('note-save')), findsOneWidget);
    });
  });
}
