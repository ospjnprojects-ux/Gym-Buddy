// ADDENDUM D2-A screens: Settings > Diagnostics (list, detail with the exact
// text, Copy, Send, Clear, the 'Send problem reports' setting, manual Send
// report), the 'Ask each time' prompt after an error, and the Feedback
// screen's 'Attach a problem snapshot' for bugs.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/db.dart' show Scope;
import 'package:gymbuddy/diagnostics/breadcrumbs.dart';
import 'package:gymbuddy/diagnostics/diag_prompt.dart';
import 'package:gymbuddy/diagnostics/diag_report.dart';
import 'package:gymbuddy/diagnostics/diag_screen.dart';
import 'package:gymbuddy/diagnostics/diagnostics.dart';
import 'package:gymbuddy/feedback_model.dart';
import 'package:gymbuddy/feedback_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'diag_fakes.dart';
import 'test_support.dart';

DiagReport sample(String type, {String screen = 'SettingsScreen', int minute = 0}) => DiagReport.build(
  kind: kindError,
  errorType: type,
  message: 'Bad state: No element',
  stack: '#0 Foo.bar (package:gymbuddy/foo.dart:12:3)',
  screen: screen,
  breadcrumbs: [Crumb(DateTime.utc(2026, 11, 7, 9), 'route', 'push SettingsScreen')],
  occurredAt: DateTime.utc(2026, 11, 7, 9, minute),
  appVersion: '0.16.0',
  build: 42,
  android: '16',
  deviceModel: 'SM-X000',
  freeMb: 350,
  totalMb: 7600,
);

Widget host(Widget child, {GlobalKey<NavigatorState>? navigatorKey}) => MaterialApp(
  navigatorKey: navigatorKey,
  home: Builder(
    builder: (c) => Scaffold(
      body: Center(
        child: TextButton(
          onPressed: () => Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => child)),
          child: const Text('open'),
        ),
      ),
    ),
  ),
);

Future<void> open(WidgetTester t, Widget child) async {
  t.view.physicalSize = const Size(360, 800) * 2;
  t.view.devicePixelRatio = 2;
  addTearDown(t.view.reset);
  await t.pumpWidget(host(child));
  await t.tap(find.text('open'));
  await t.pumpAndSettle();
}

final _st = StackTrace.fromString('#0      DietScreen._load (package:gymbuddy/diet_screen.dart:212:31)');

void main() {
  late FakeDiagServer server;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    server = FakeDiagServer();
    Diagnostics.transportOverride = server;
  });

  testWidgets('Settings entry opens Diagnostics; empty state; default is Ask each time', (t) async {
    t.view.physicalSize = const Size(360, 800) * 2;
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: DiagnosticsSettingsEntry())));
    await t.tap(find.byKey(const ValueKey('settings-diagnostics')));
    await t.pumpAndSettle();
    expect(find.byType(DiagnosticsScreen), findsOneWidget);
    expect(find.text('No problems recorded.'), findsOneWidget);
    expect(find.text('Send problem reports: Ask each time'), findsOneWidget);
    expect(find.text(diagWhatText), findsOneWidget);
  });

  testWidgets('the setting is read-only here, follows changes, and links back to Settings', (t) async {
    var shown = 0;
    await open(t, DiagnosticsScreen(onShowSetting: () => shown++));
    // One place to change it (Settings > Privacy and backup): no switch here.
    expect(find.byType(SegmentedButton<SendMode>), findsNothing);
    expect(find.text('Change it in Settings > Privacy and backup'), findsOneWidget);
    await t.runAsync(() => Diagnostics.setMode(SendMode.always));
    await t.pump();
    expect(find.text('Send problem reports: Always'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('diag-mode')));
    await t.pumpAndSettle();
    expect(find.byType(DiagnosticsScreen), findsNothing);
    expect(find.text('open'), findsOneWidget);
    expect(shown, 1);
  });

  testWidgets('list -> detail shows exactly what is sent; Copy and Send work', (t) async {
    final r = Diagnostics.store.add(sample('StateError'));
    Diagnostics.store.add(sample('TypeError', screen: 'DietScreen', minute: 5));
    String? copied;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await open(t, const DiagnosticsScreen());
    expect(find.text('2 reports on this phone'), findsOneWidget);
    expect(find.text('On this phone'), findsNWidgets(2));
    await t.tap(find.byKey(ValueKey('diag-row-${r.clientId}')));
    await t.pumpAndSettle();
    final exact = t.widget<SelectableText>(find.byKey(const ValueKey('diag-exact')));
    expect(exact.data, exactWireText(r));
    expect(exact.data, contains('"error_type": "StateError"'));
    await t.tap(find.byKey(const ValueKey('diag-copy')));
    await t.pump();
    expect(copied, contains('Gym Buddy problem report'));
    expect(copied, contains('fingerprint: ${r.fingerprint}'));
    await t.tap(find.byKey(const ValueKey('diag-send')));
    await settleReal(t, done: () => server.reports.isNotEmpty);
    await t.pumpAndSettle();
    expect(server.reports.keys, [r.clientId]);
    expect(find.text('Sent to your server.'), findsOneWidget);
    expect(r.state, DiagState.sent);
  });

  testWidgets('Send fails offline: plain words, kept waiting', (t) async {
    final r = Diagnostics.store.add(sample('StateError'));
    server.script.add(0);
    await open(t, DiagReportScreen(report: r));
    await t.tap(find.byKey(const ValueKey('diag-send')));
    await settleReal(t, done: () => server.calls.isNotEmpty);
    await t.pumpAndSettle();
    expect(find.text('Could not reach your server. It is kept and sent later.'), findsOneWidget);
    expect(r.state, DiagState.queued);
  });

  testWidgets('manual Send report always works (even with the setting Off)', (t) async {
    await Diagnostics.setMode(SendMode.off);
    Breadcrumbs.instance.currentScreen = 'DiagnosticsScreen';
    await open(t, const DiagnosticsScreen());
    await t.tap(find.byKey(const ValueKey('diag-send-manual')));
    await settleReal(t, done: () => server.reports.isNotEmpty);
    await t.pumpAndSettle();
    expect(server.reports.values.single['kind'], kindManual);
    expect(find.text('Manual report'), findsOneWidget);
  });

  testWidgets('Clear asks first, then empties the list', (t) async {
    Diagnostics.store.add(sample('StateError'));
    await open(t, const DiagnosticsScreen());
    await t.tap(find.byKey(const ValueKey('diag-clear')));
    await t.pumpAndSettle();
    expect(find.text('Clear problem reports?'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('diag-clear-confirm')));
    await t.pumpAndSettle();
    expect(Diagnostics.store.length, 0);
    expect(find.text('No problems recorded.'), findsOneWidget);
  });

  group('prompt after an error (Ask each time)', () {
    late GlobalKey<NavigatorState> nav;
    Future<void> raise(WidgetTester t) async {
      t.view.physicalSize = const Size(360, 800) * 2;
      t.view.devicePixelRatio = 2;
      addTearDown(t.view.reset);
      nav = GlobalKey<NavigatorState>();
      Diagnostics.navigatorKey = nav;
      Diagnostics.promptsEnabled = true;
      await t.pumpWidget(MaterialApp(navigatorKey: nav, home: const Scaffold(body: Text('home'))));
      Diagnostics.recordError(StateError('No element'), _st);
      await settleReal(t, done: () => find.byKey(const ValueKey('diag-prompt')).evaluate().isNotEmpty);
      await t.pumpAndSettle();
    }

    testWidgets('shows the exact text; Send once sends it', (t) async {
      await raise(t);
      expect(find.text(promptTitle), findsOneWidget);
      final r = Diagnostics.store.all.single;
      expect(t.widget<SelectableText>(find.byKey(const ValueKey('diag-prompt-text'))).data, exactWireText(r));
      expect(find.text('Send once'), findsOneWidget);
      expect(find.text('Always send'), findsOneWidget);
      expect(find.text('Not now'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('diag-prompt-send')));
      await settleReal(t, done: () => server.reports.isNotEmpty);
      expect(server.reports.keys, [r.clientId]);
      expect(DiagPrefs.mode.value, SendMode.ask);
    });

    testWidgets('Not now keeps it on the phone; the same problem does not ask again', (t) async {
      await raise(t);
      await t.tap(find.byKey(const ValueKey('diag-prompt-not-now')));
      await t.pumpAndSettle();
      expect(Diagnostics.store.all.single.state, DiagState.local);
      Diagnostics.clock = () => DateTime.now().add(const Duration(minutes: 1));
      Diagnostics.recordError(StateError('No element'), _st);
      await settleReal(t, minimum: const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('diag-prompt')), findsNothing);
      expect(server.calls, isEmpty);
    });

    testWidgets('Always send sends and switches the setting to Always', (t) async {
      await raise(t);
      await t.tap(find.byKey(const ValueKey('diag-prompt-always')));
      await settleReal(t, done: () => server.reports.isNotEmpty);
      expect(DiagPrefs.mode.value, SendMode.always);
    });

    testWidgets('Off: no prompt at all', (t) async {
      await Diagnostics.setMode(SendMode.off);
      nav = GlobalKey<NavigatorState>();
      Diagnostics.navigatorKey = nav;
      Diagnostics.promptsEnabled = true;
      await t.pumpWidget(MaterialApp(navigatorKey: nav, home: const Scaffold(body: Text('home'))));
      Diagnostics.recordError(StateError('No element'), _st);
      await settleReal(t, minimum: const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('diag-prompt')), findsNothing);
    });
  });

  group('Feedback: attach a problem snapshot', () {
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

    testWidgets('only for bugs, off by default; on = a manual report queued and linked', (t) async {
      await t.runAsync(() async => databaseFactory.deleteDatabase('${await getDatabasesPath()}/gymbuddy.db'));
      Scope.uid = 'diag-user';
      await open(t, const FeedbackCompose());
      expect(find.byKey(const ValueKey('feedback-snapshot')), findsNothing);
      await t.tap(find.text('Bug'));
      await t.pumpAndSettle();
      final sw = find.byKey(const ValueKey('feedback-snapshot'));
      expect(sw, findsOneWidget);
      expect(t.widget<SwitchListTile>(sw).value, isFalse);
      await t.tap(sw);
      await t.pump();
      await t.enterText(find.byKey(const ValueKey('feedback-text')), 'The scan screen froze');
      await t.tap(find.byKey(const ValueKey('feedback-send')));
      await settleReal(t, done: () => find.text('open').evaluate().isNotEmpty);
      final saved = (await t.runAsync(FeedbackDb.instance.all))!.single;
      final id = saved.extra['diagnostic_id'];
      expect(id, isA<String>());
      final snap = Diagnostics.store.byId(id as String)!;
      expect(snap.kind, kindManual);
      expect(snap.message, 'Attached to feedback');
      expect(snap.message, isNot(contains('froze'))); // the feedback text is not in the report
      await settleReal(t, done: () => server.reports.containsKey(id));
    });
  });
}
