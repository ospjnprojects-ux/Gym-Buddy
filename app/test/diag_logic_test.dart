// ADDENDUM D2-A problem reports, logic: fingerprint, breadcrumbs, the local
// ring (cap, repeats, eviction, persistence), the capture hooks, the native
// crash file of the last run and the consent modes.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/diagnostics/breadcrumbs.dart';
import 'package:gymbuddy/diagnostics/diag_prompt.dart' show PromptChoice;
import 'package:gymbuddy/diagnostics/diag_report.dart';
import 'package:gymbuddy/diagnostics/diag_store.dart';
import 'package:gymbuddy/diagnostics/diagnostics.dart';
import 'package:gymbuddy/native/native_diag.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'diag_fakes.dart';

DiagReport rep(String type, {String screen = 'S', String stack = '', DateTime? at, String kind = kindError}) =>
    DiagReport.build(
      kind: kind,
      errorType: type,
      message: 'm',
      stack: stack,
      screen: screen,
      breadcrumbs: const [],
      occurredAt: at ?? DateTime.utc(2026, 11, 7),
    );

/// Lets the fire-and-forget work (facts, memory, consent, sending) finish.
Future<void> drain() async {
  for (var i = 0; i < 60; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('fingerprint', () {
    const a = '#0      Foo.bar (package:flutter/src/x.dart:1:1)\n'
        '#1      FeedbackCompose._send (package:gymbuddy/feedback_screen.dart:221:5)\n'
        '#2      Other.x (package:gymbuddy/other.dart:3:3)';
    test('top app frame, without line numbers', () {
      expect(topAppFrame(a), 'FeedbackCompose._send (package:gymbuddy/feedback_screen.dart)');
      expect(topAppFrame('at com.gymbuddy.gymbuddy.LabelChannel.recognize(LabelChannel.kt:88)'),
          contains('com.gymbuddy.gymbuddy.LabelChannel.recognize'));
      expect(topAppFrame(''), '');
    });
    test('same type + top app frame + screen = same fingerprint across builds', () {
      final moved = a.replaceAll(':221:5', ':240:9');
      expect(fingerprintOf('StateError', a, 'Feedback'), fingerprintOf('StateError', moved, 'Feedback'));
      expect(fingerprintOf('StateError', a, 'Feedback'), isNot(fingerprintOf('StateError', a, 'Settings')));
      expect(fingerprintOf('StateError', a, 'Feedback'), isNot(fingerprintOf('TypeError', a, 'Feedback')));
      expect(fingerprintOf('E', a, 'S'), matches(RegExp(r'^[0-9a-f]{16}$')));
    });
  });

  group('breadcrumbs', () {
    test('ring of 30, names only (cleaned + redacted)', () {
      final b = Breadcrumbs(clock: () => DateTime.utc(2026));
      for (var i = 0; i < 45; i++) {
        b.add('route', 'push Screen$i');
      }
      expect(b.all.length, maxBreadcrumbs);
      expect(b.all.first.name, 'push Screen15');
      b.add('route', 'push /api/products/8906144570480?x="Aloo paratha"');
      expect(b.all.last.name, isNot(contains('8906144570480')));
      expect(b.all.last.name, isNot(contains('"')));
      b.add('action', '   ');
      expect(b.all.last.kind, 'route'); // empty names are skipped
    });

    testWidgets('the navigator observer records screen class names, not values', (tester) async {
      final key = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xFF000000),
          navigatorKey: key,
          navigatorObservers: [DiagNavigatorObserver()],
          pageRouteBuilder: <T>(s, b) => PageRouteBuilder<T>(settings: s, pageBuilder: (c, _, _) => b(c)),
          home: const _HomeScreen(),
        ),
      );
      await tester.pump();
      key.currentState!.push(PageRouteBuilder<void>(pageBuilder: (_, _, _) => const _SecretValueEditor(value: 'Aloo 8906144570480')));
      await tester.pumpAndSettle();
      expect(Breadcrumbs.instance.currentScreen, '_SecretValueEditor');
      key.currentState!.pop();
      await tester.pumpAndSettle();
      final names = Breadcrumbs.instance.all.map((c) => c.name).toList();
      expect(names, containsAllInOrder(['push _HomeScreen', 'push _SecretValueEditor', 'pop _SecretValueEditor']));
      expect(names.join(), isNot(contains('Aloo')));
      expect(Breadcrumbs.instance.currentScreen, '_HomeScreen');
    });
  });

  group('ring', () {
    test('capped at 200; oldest not-waiting entries go first', () {
      var now = DateTime.utc(2026, 11, 7);
      final s = DiagStore(clock: () => now);
      final keep = s.add(rep('Queued', at: now));
      s.setState([keep.clientId], DiagState.queued);
      for (var i = 0; i < 250; i++) {
        now = now.add(const Duration(minutes: 1));
        s.add(rep('E$i', at: now));
      }
      expect(s.length, maxReports);
      expect(s.byId(keep.clientId), isNotNull); // still waiting to be sent: kept
      expect(s.all.first.errorType, 'E249');
    });

    test('the same fingerprint within a few seconds is a repeat, not a new entry', () {
      final t = DateTime.utc(2026, 11, 7, 10);
      var now = t;
      final s = DiagStore(clock: () => now);
      final first = s.add(rep('Boom', at: t));
      now = t.add(const Duration(seconds: 2));
      final again = s.add(rep('Boom', at: now));
      expect(identical(first, again), isTrue);
      expect(first.repeats, 1);
      now = t.add(const Duration(minutes: 5));
      s.add(rep('Boom', at: now));
      expect(s.length, 2);
    });

    test('size-capped (~1 MB) even with big stacks', () {
      final s = DiagStore();
      for (var i = 0; i < 200; i++) {
        s.add(rep('E$i', stack: '#0 x (package:gymbuddy/a$i.dart:1:1)\n${'y' * 7900}', at: DateTime.utc(2026, 1, 1, 0, i)));
      }
      expect(s.length, lessThan(200));
      expect(s.length, greaterThan(50));
    });

    test('persists to its folder, reloads, a corrupt file reads as empty; never throws', () async {
      final dir = Directory.systemTemp.createTempSync('gb_diag_ring_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final s = DiagStore(dir: () async => dir);
      final r = s.add(rep('Saved'));
      s.setState([r.clientId], DiagState.queued);
      await s.flush();
      final again = DiagStore(dir: () async => dir);
      await again.load();
      expect(again.all.single.errorType, 'Saved');
      expect(again.all.single.state, DiagState.queued);
      File('${dir.path}/reports.json').writeAsStringSync('{not json');
      final broken = DiagStore(dir: () async => dir);
      await broken.load();
      expect(broken.length, 0);
    });

    test('adding is synchronous in memory (never waits for the disk)', () {
      final never = Completer<Directory?>();
      final s = DiagStore(dir: () => never.future);
      s.add(rep('Now'));
      expect(s.length, 1);
    });
  });

  group('capture', () {
    late FakeDiagServer server;
    late FlutterExceptionHandler? before;
    setUp(() {
      server = FakeDiagServer();
      Diagnostics.transportOverride = server;
      Diagnostics.clock = () => DateTime.utc(2026, 11, 7, 12);
      before = FlutterError.onError;
      FlutterError.onError = (_) {}; // the previous handler (kept quiet here)
    });
    tearDown(() {
      Diagnostics.uninstall();
      FlutterError.onError = before;
    });

    test('FlutterError, PlatformDispatcher and zone errors land in the ring with the screen', () async {
      Diagnostics.install();
      Breadcrumbs.instance.currentScreen = 'SettingsScreen';
      FlutterError.reportError(FlutterErrorDetails(exception: StateError('bad state at http://10.0.0.2:8000'), stack: StackTrace.current));
      PlatformDispatcher.instance.onError!(ArgumentError('x'), StackTrace.current);
      runZonedGuarded(() => throw const FormatException('nope'), Diagnostics.onZoneError);
      await drain();
      final types = Diagnostics.store.all.map((r) => r.errorType).toSet();
      expect(types, containsAll(['StateError', 'ArgumentError', 'FormatException']));
      final st = Diagnostics.store.all.firstWhere((r) => r.errorType == 'StateError');
      expect(st.screen, 'SettingsScreen');
      expect(st.message, isNot(contains('10.0.0.2')));
      expect(st.appVersion, isNotEmpty);
      expect((st.android, st.deviceModel, st.freeMb, st.totalMb), ('14', 'Test Phone', 512, 7600));
      // 'Ask each time' (default) without a navigator: nothing is sent.
      expect(server.calls, isEmpty);
      expect(st.state, DiagState.local);
      // The error also becomes a breadcrumb (type only).
      expect(Breadcrumbs.instance.all.where((c) => c.kind == 'error').map((c) => c.name), contains('StateError'));
    });

    test('uninstall puts the previous handlers back', () {
      final mine = FlutterError.onError;
      Diagnostics.install();
      expect(FlutterError.onError, isNot(same(mine)));
      Diagnostics.uninstall();
      expect(FlutterError.onError, same(mine));
    });

    test('a native crash of the last run becomes a crash report at start (file taken once)', () async {
      final fake = FakeNativeDiag(
        crash: NativeCrash(
          type: 'java.lang.IllegalStateException',
          message: 'boom in /data/user/0/com.gymbuddy.app/files/x',
          stack: 'java.lang.IllegalStateException\n\tat com.gymbuddy.gymbuddy.LabelChannel.recognize(LabelChannel.kt:88)',
          at: DateTime.utc(2026, 11, 6, 20),
        ),
      );
      NativeDiag.current = fake;
      await Diagnostics.start();
      await drain();
      final c = Diagnostics.store.all.single;
      expect((c.kind, c.errorType, c.screen), (kindCrash, 'IllegalStateException', 'native'));
      expect(c.message, isNot(contains('com.gymbuddy.app/files')));
      expect(c.occurredAt, DateTime.utc(2026, 11, 6, 20));
      await Diagnostics.start();
      expect(Diagnostics.store.length, 1);
      expect(fake.takes, 2);
    });

    test('NativeCrash parsing is lenient', () {
      expect(NativeCrash.fromChannel(null), isNull);
      expect(NativeCrash.fromChannel({'type': ''}), isNull);
      expect(NativeCrash.fromChannel({'type': 'X', 'at': 1762500000000})!.type, 'X');
    });

    test('Always: queued and sent at once; Off: kept local; switching Off takes back the queue', () async {
      await Diagnostics.setMode(SendMode.always);
      Diagnostics.recordError(StateError('one'), StackTrace.current);
      await drain();
      expect(server.reports.length, 1);
      expect(Diagnostics.store.all.single.state, DiagState.sent);

      await Diagnostics.setMode(SendMode.off);
      Diagnostics.clock = () => DateTime.utc(2026, 11, 7, 13);
      Diagnostics.recordError(ArgumentError('two'), StackTrace.current);
      await drain();
      expect(server.reports.length, 1);
      expect(Diagnostics.store.all.first.state, DiagState.local);

      server.script.add(0); // offline: stays queued
      await Diagnostics.setMode(SendMode.always);
      final r = Diagnostics.store.all.first;
      await Diagnostics.queue(r);
      expect(r.state, DiagState.queued);
      await Diagnostics.setMode(SendMode.off);
      expect(r.state, DiagState.local);
      expect((await SharedPreferences.getInstance()).getString(DiagPrefs.kMode), 'off');
    });

    test('a manual snapshot: no user content, recent error types, always sendable', () async {
      await Diagnostics.setMode(SendMode.off);
      Breadcrumbs.instance
        ..currentScreen = 'DiagnosticsScreen'
        ..add('route', 'push DiagnosticsScreen');
      Diagnostics.recordError(StateError('x'), StackTrace.current);
      final s = await Diagnostics.snapshot();
      expect((s.kind, s.errorType, s.screen), (kindManual, 'Manual', 'DiagnosticsScreen'));
      expect(s.stack, contains('StateError'));
      expect(s.breadcrumbs.map((c) => c.name), contains('push DiagnosticsScreen'));
      final o = await Diagnostics.queue(s, force: true);
      expect(o.sent, 1);
      expect(server.reports.keys, [s.clientId]);
    });

    test('prompt answers: Not now keeps it local, Send once sends, Always also changes the setting', () async {
      final a = Diagnostics.store.add(rep('A'));
      await Diagnostics.answerPrompt(PromptChoice.notNow, a);
      expect(a.state, DiagState.local);
      await Diagnostics.answerPrompt(PromptChoice.sendOnce, a);
      expect(a.state, DiagState.sent);
      expect(DiagPrefs.mode.value, SendMode.ask);
      final b = Diagnostics.store.add(rep('B', at: DateTime.utc(2026, 11, 8)));
      await Diagnostics.answerPrompt(PromptChoice.always, b);
      expect(b.state, DiagState.sent);
      expect(DiagPrefs.mode.value, SendMode.always);
    });

    test('the stored file holds only the wire fields + send state (no extra data)', () async {
      final dir = Directory.systemTemp.createTempSync('gb_diag_keys_');
      addTearDown(() => dir.deleteSync(recursive: true));
      Diagnostics.store = DiagStore(dir: () async => dir);
      Diagnostics.recordError(StateError('x'), StackTrace.current);
      await drain();
      await Diagnostics.store.flush();
      final j = jsonDecode(File('${dir.path}/reports.json').readAsStringSync()) as Map;
      final keys = ((j['reports'] as List).single as Map).keys.toSet();
      expect(keys, {
        'client_id', 'fingerprint', 'kind', 'app_version', 'build', 'android', 'device_model', 'screen', //
        'error_type', 'message', 'stack', 'breadcrumbs', 'memory', 'occurred_at', 'state', 'repeats',
      });
    });
  });
}

class _HomeScreen extends StatelessWidget {
  const _HomeScreen();
  @override
  Widget build(BuildContext context) => const SizedBox();
}

class _SecretValueEditor extends StatelessWidget {
  const _SecretValueEditor({required this.value});
  final String value;
  @override
  Widget build(BuildContext context) => Text(value, textDirection: TextDirection.ltr);
}
