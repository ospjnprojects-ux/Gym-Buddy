/// Problem reports on the phone (ADDENDUM D2-A, L1 phase 2): central error
/// capture, the local ring, consent ('Send problem reports' Off / Ask each
/// time / Always) and the sender to POST /api/diagnostics on the user's own
/// server. Nothing here may ever break the app: every entry point swallows
/// its own failures and nothing waits on the disk or the network.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../api.dart' show Api;
import '../native/native_diag.dart';
import 'breadcrumbs.dart';
import 'diag_prompt.dart';
import 'diag_report.dart';
import 'diag_store.dart';
import 'label_corrections.dart';
import 'outbox.dart';

export 'breadcrumbs.dart' show Breadcrumbs, DiagNavigatorObserver;
export 'diag_store.dart' show SendMode, DiagPrefs, sendModeLabels;

const diagnosticsPath = '/api/diagnostics';
const diagBatch = 20;

typedef AppFacts = ({String version, int build, String android, String model});

class Diagnostics {
  static DiagStore store = DiagStore(dir: defaultDiagDir);
  static DateTime Function() clock = DateTime.now;
  static JsonTransport? transportOverride;
  static RetryScheduler? scheduler = (after, run) => Timer(after, run);

  /// Where the 'Ask each time' prompt is shown (the app's navigator).
  static GlobalKey<NavigatorState>? navigatorKey;

  /// Tests switch the prompt off unless they test it.
  static bool promptsEnabled = true;

  static Outbox? _outbox;
  static Outbox get outbox => _outbox ??= Outbox(
    path: diagnosticsPath,
    listKey: 'reports',
    batchSize: diagBatch,
    transport: transportOverride,
    backoff: Backoff(clock: () => clock()),
    scheduler: scheduler,
    pending: (limit) async => [for (final r in store.queued(limit)) (id: r.clientId, wire: r.toWire())],
    markSent: (ids) async => store.setState(ids, DiagState.sent),
    markRejected: (ids) async => store.setState(ids, DiagState.rejected),
  );

  static Future<AppFacts>? _facts;
  static Future<AppFacts> facts() => _facts ??= _loadFacts();

  static Future<AppFacts> _loadFacts() async {
    var version = '', build = 0;
    try {
      version = await Api.appVersion();
      build = await Api.appBuild();
    } catch (_) {}
    final d = await NativeDiag.current.device();
    return (version: version, build: build, android: d.android, model: d.model);
  }

  static final _prompted = <String>{};
  static bool _promptOpen = false;
  static bool _installed = false;
  static FlutterExceptionHandler? _prevFlutter;
  static bool Function(Object, StackTrace)? _prevDispatcher;
  static AppLifecycleListener? _life;

  // ------------------------------------------------------------ capture

  /// Hooks FlutterError.onError and PlatformDispatcher.onError (the zone
  /// handler is [onZoneError], given to runZonedGuarded in main), reads the
  /// native crash file of the last run and sends what is queued. Call once,
  /// after WidgetsFlutterBinding.ensureInitialized().
  static void install({GlobalKey<NavigatorState>? navigator}) {
    if (_installed) return;
    _installed = true;
    navigatorKey = navigator;
    _prevFlutter = FlutterError.onError;
    FlutterError.onError = (details) {
      try {
        recordError(details.exception, details.stack, flutterText: details.exceptionAsString(), quiet: details.silent);
      } catch (_) {}
      (_prevFlutter ?? FlutterError.presentError)(details);
    };
    _prevDispatcher = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (e, st) {
      try {
        recordError(e, st);
      } catch (_) {}
      return _prevDispatcher?.call(e, st) ?? true;
    };
    try {
      _life = AppLifecycleListener(
        onResume: () {
          Breadcrumbs.instance.add('app', 'resumed');
          kick();
        },
        onPause: () {
          Breadcrumbs.instance.add('app', 'paused');
          unawaited(store.flush());
        },
      );
    } catch (_) {}
    unawaited(start());
  }

  /// Undoes [install] (tests).
  static void uninstall() {
    if (!_installed) return;
    FlutterError.onError = _prevFlutter;
    PlatformDispatcher.instance.onError = _prevDispatcher;
    _life?.dispose();
    _life = null;
    _installed = false;
  }

  /// The runZonedGuarded handler.
  static void onZoneError(Object e, StackTrace st) {
    try {
      recordError(e, st);
    } catch (_) {}
    debugPrint('Unhandled error: ${e.runtimeType}');
  }

  /// Loads the ring and the setting, turns a native crash of the last run
  /// into a report, then sends what waits. Never throws.
  static Future<void> start() async {
    try {
      await Future.wait([store.load(), DiagPrefs.load()]);
      final c = await NativeDiag.current.takeCrash();
      if (c != null) {
        final r = DiagReport.build(
          kind: kindCrash,
          errorType: c.type.split('.').last,
          message: c.message,
          stack: c.stack,
          screen: 'native',
          breadcrumbs: const [],
          occurredAt: c.at,
        );
        _added(store.add(r), prompt: true);
      }
    } catch (_) {}
    kick();
    LabelCorrections.instance.kick();
  }

  /// Records an error from any of the hooks. Synchronous in memory; facts,
  /// memory, the disk write, the prompt and sending follow asynchronously.
  static DiagReport? recordError(Object error, StackTrace? stack, {String? flutterText, bool quiet = false}) {
    try {
      final type = error.runtimeType.toString();
      final crumbs = Breadcrumbs.instance;
      final r = DiagReport.build(
        kind: kindError,
        errorType: type,
        message: flutterText ?? error.toString(),
        stack: stack?.toString() ?? '',
        screen: crumbs.currentScreen,
        breadcrumbs: crumbs.all,
        occurredAt: clock(),
      );
      crumbs.add('error', type);
      debugPrint('diag error type=${r.errorType} fp=${r.fingerprint}');
      final stored = store.add(r);
      if (identical(stored, r)) _added(r, prompt: !quiet);
      return stored;
    } catch (_) {
      return null;
    }
  }

  static void _added(DiagReport r, {required bool prompt}) {
    unawaited(_after(r, prompt));
  }

  static Future<void> _after(DiagReport r, bool prompt) async {
    try {
      await _fill(r);
      final mode = await DiagPrefs.load();
      if (mode == SendMode.always) {
        await queue(r);
      } else if (mode == SendMode.ask && prompt) {
        _maybePrompt(r);
      }
    } catch (_) {}
  }

  /// App version, build, Android, model and the memory state at the time.
  static Future<void> _fill(DiagReport r) async {
    final f = await facts();
    final m = await NativeDiag.current.memory().timeout(const Duration(seconds: 2), onTimeout: () => (freeMb: null, totalMb: null));
    if (r.appVersion.isEmpty) r.appVersion = f.version;
    if (r.build == 0) r.build = f.build;
    if (r.android.isEmpty) r.android = f.android;
    if (r.deviceModel.isEmpty) r.deviceModel = f.model;
    r.freeMb ??= m.freeMb;
    r.totalMb ??= m.totalMb;
    store.touch();
  }

  // ------------------------------------------------------------ consent

  static void _maybePrompt(DiagReport r) {
    if (!promptsEnabled || _promptOpen || _prompted.contains(r.fingerprint)) return;
    _prompted.add(r.fingerprint);
    // Never inside a build / layout: after the current frame.
    void show() {
      final ctx = navigatorKey?.currentState?.overlay?.context;
      if (ctx == null || _promptOpen) return;
      _promptOpen = true;
      showReportPrompt(ctx, r)
          .then((c) => answerPrompt(c, r), onError: (_) {})
          .whenComplete(() => _promptOpen = false);
    }

    try {
      WidgetsBinding.instance.addPostFrameCallback((_) => show());
      WidgetsBinding.instance.scheduleFrame();
    } catch (_) {}
  }

  /// Applies the answer of the prompt for [r] (exposed for tests).
  static Future<void> answerPrompt(PromptChoice c, DiagReport r) async {
    switch (c) {
      case PromptChoice.notNow:
        return;
      case PromptChoice.always:
        await setMode(SendMode.always);
        await queue(r);
      case PromptChoice.sendOnce:
        await queue(r, force: true);
    }
  }

  /// Changes the setting. Off takes back everything still waiting.
  static Future<void> setMode(SendMode m) async {
    await DiagPrefs.set(m);
    if (m == SendMode.off) {
      store.setState([for (final r in store.queued(1 << 20)) r.clientId], DiagState.local);
    }
  }

  /// The user agreed to send [r]: queue it and try now. Never throws.
  static Future<OutboxOutcome> queue(DiagReport r, {bool force = false}) async {
    if (r.state == DiagState.local || r.state == DiagState.rejected) {
      store.setState([r.clientId], DiagState.queued);
    }
    return outbox.run(force: force);
  }

  /// Sends what is queued when the back-off allows. Fire and forget.
  static void kick() {
    try {
      if (store.queued(1).isEmpty) return;
      unawaited(outbox.run());
    } catch (_) {}
  }

  /// A manual report of how the app is right now (Diagnostics > Send report,
  /// Feedback > attach a snapshot): screen, breadcrumbs, memory and the last
  /// errors' types. No user content.
  static Future<DiagReport> snapshot({String note = 'Manual report'}) async {
    final crumbs = Breadcrumbs.instance;
    final recent = store.all.where((r) => r.kind != kindManual).take(5);
    final r = DiagReport.build(
      kind: kindManual,
      errorType: 'Manual',
      message: note,
      stack: [
        for (final x in recent)
          '${x.occurredAt.toUtc().toIso8601String()} ${x.kind} ${x.errorType} @ ${x.screen} fp=${x.fingerprint}',
      ].join('\n'),
      screen: crumbs.currentScreen,
      breadcrumbs: crumbs.all,
      occurredAt: clock(),
    );
    store.add(r);
    try {
      await _fill(r);
    } catch (_) {}
    return r;
  }

  // ------------------------------------------------------------ tests

  static void resetForTests() {
    uninstall();
    store = DiagStore();
    clock = DateTime.now;
    transportOverride = null;
    scheduler = null; // a pending real Timer fails widget tests
    navigatorKey = null;
    promptsEnabled = false;
    _outbox = null;
    _facts = null;
    _prompted.clear();
    _promptOpen = false;
    DiagPrefs.resetForTests();
    Breadcrumbs.resetForTests();
    LabelCorrections.resetForTests();
  }
}
