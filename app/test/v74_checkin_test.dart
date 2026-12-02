// 0.7.4: add a photo, video, voice note, note or body weight to ANY finished
// workout after the fact (the workout page the pencil opens). Reuses the
// check-in sheet and the local-only media store; the workout is saved dirty.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/checkin_flow.dart';
import 'package:gymbuddy/media_view.dart' show PhotoThumb;
import 'package:gymbuddy/session_screen.dart';
import 'package:gymbuddy/voice.dart';
import 'package:gymbuddy/workout_db.dart';
import 'package:gymbuddy/workout_model.dart';
import 'test_support.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// A workout finished three weeks ago, already synced (not dirty).
Workout _old() {
  final s = DateTime(2026, 9, 14, 18);
  return Workout.plan(name: 'Old push', now: s)
    ..begin(s)
    ..finish(s.add(const Duration(minutes: 50)))
    ..dirty = false;
}

Future<void> _open(WidgetTester tester, Workout w) async {
  tester.view.physicalSize = const Size(1080, 2340);
  tester.view.devicePixelRatio = 2.625;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(home: SessionScreen(workout: w)));
  await settleReal(tester, done: () => find.byKey(const ValueKey('checkin-card')).evaluate().isNotEmpty);
  await tester.pumpAndSettle();
}

/// Lets the real (sqlite ffi) DB / file work happen, then pumps frames
/// (a media thumbnail may show a spinner while its file loads).
Future<void> _io(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _add(WidgetTester tester, CheckinPart p) async {
  final chip = find.byKey(ValueKey('add-${p.name}'));
  await tester.ensureVisible(chip);
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(chip);
  // the sheet opens once the capture / last body weight lookup finished
  await settleReal(tester, done: () => find.byKey(const ValueKey('checkin-save')).evaluate().isNotEmpty);
  await _io(tester);
}

/// Saves the sheet and waits (real time) until it closed and, when given,
/// until [shown] appears on the workout page (the page reloads asynchronously).
Future<void> _save(WidgetTester tester, [Finder? shown]) async {
  await tester.tap(find.byKey(const ValueKey('checkin-save')));
  await settleReal(tester, done: () => find.byKey(const ValueKey('checkin-save')).evaluate().isEmpty);
  if (shown != null) await settleReal(tester, done: () => shown.evaluate().isNotEmpty);
  await _io(tester);
}

void main() {
  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    // Open the shared DB handle outside the widget tests' fake-async zones.
    await WorkoutDb.instance.logged();
  });
  final photo = CheckinCapture.photo, video = CheckinCapture.video;
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() {
    CheckinCapture.photo = photo;
    CheckinCapture.video = video;
  });

  testWidgets('every finished workout shows the add actions (no check-in yet)', (tester) async {
    await _open(tester, _old());
    expect(find.byKey(const ValueKey('checkin-card')), findsOneWidget);
    for (final p in CheckinPart.values) {
      expect(find.byKey(ValueKey('add-${p.name}')), findsOneWidget, reason: p.name);
    }
    expect(find.text('Voice note'), findsOneWidget);
  });

  testWidgets('add a PHOTO to an old workout: camera, save, shown, dirty', (tester) async {
    final w = _old();
    final ref = MediaRef(kind: kindPhoto, bytes: 1000);
    CheckinCapture.photo = () async => (ref: ref, error: null);
    await _open(tester, w);
    await _add(tester, CheckinPart.photo);
    expect(find.text('Add photo'), findsOneWidget);
    await _save(tester, find.byType(PhotoThumb));
    expect(w.checkin!.photos.single.id, ref.id);
    expect(w.dirty, isTrue);
    expect(find.byType(PhotoThumb), findsOneWidget);
  });

  testWidgets('add a VIDEO', (tester) async {
    final w = _old();
    CheckinCapture.video = () async => (ref: MediaRef(kind: kindVideo, bytes: 5000, durationS: 12), error: null);
    await _open(tester, w);
    await _add(tester, CheckinPart.video);
    await _save(tester, find.text('Video  12s'));
    expect(w.checkin!.videos, hasLength(1));
    expect(w.dirty, isTrue);
    expect(find.text('Video  12s'), findsOneWidget);
  });

  testWidgets('add a VOICE note (the recorder of the check-in)', (tester) async {
    final w = _old();
    await _open(tester, w);
    await _add(tester, CheckinPart.voice);
    expect(find.text('Add voice note'), findsOneWidget);
    expect(find.byKey(const ValueKey('checkin-note')), findsNothing); // just the recorder
    final rec = tester.widget<VoiceRecorder>(find.byType(VoiceRecorder));
    rec.onRecorded(MediaRef(kind: kindVoice, bytes: 800, durationS: 4));
    await tester.pump();
    await _save(tester, find.byType(VoicePlayer));
    expect(w.checkin!.voice, hasLength(1));
    expect(w.dirty, isTrue);
    expect(find.byType(VoicePlayer), findsOneWidget);
  });

  testWidgets('add a text NOTE', (tester) async {
    final w = _old();
    await _open(tester, w);
    await _add(tester, CheckinPart.note);
    expect(find.byType(VoiceRecorder), findsNothing); // just the text
    await tester.enterText(find.byKey(const ValueKey('checkin-note')), 'Shoulder felt fine');
    await _save(tester, find.text('Shoulder felt fine'));
    expect(w.checkin!.note, 'Shoulder felt fine');
    expect(w.dirty, isTrue);
    expect(find.text('Shoulder felt fine'), findsOneWidget);
  });

  testWidgets('add BODY WEIGHT, then a photo keeps the weight', (tester) async {
    final w = _old();
    CheckinCapture.photo = () async => (ref: MediaRef(kind: kindPhoto, bytes: 10), error: null);
    await _open(tester, w);
    await _add(tester, CheckinPart.weight);
    await tester.tap(find.text('Tap -/+ or here to log your weight'));
    await tester.pump();
    await _save(tester, find.text('70.0 kg'));
    expect(w.checkin!.bodyWeightKg, 70);
    expect(w.dirty, isTrue);
    expect(find.text('70.0 kg'), findsOneWidget);
    await _add(tester, CheckinPart.photo);
    await _save(tester);
    expect((w.checkin!.bodyWeightKg, w.checkin!.photos.length), (70, 1));
  });

  testWidgets('cancel adds nothing', (tester) async {
    final w = _old();
    await _open(tester, w);
    await _add(tester, CheckinPart.note);
    await tester.enterText(find.byKey(const ValueKey('checkin-note')), 'never mind');
    await tester.tap(find.byKey(const ValueKey('checkin-skip')));
    await settleReal(tester, done: () => find.byKey(const ValueKey('checkin-skip')).evaluate().isEmpty);
    await _io(tester);
    expect(w.checkin, isNull);
    expect(w.dirty, isFalse);
  });
}
