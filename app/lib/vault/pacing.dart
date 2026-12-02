// ADDENDUM Z3: keep the backup from freezing the phone.
//
//  * [VaultPacer]: caps the work done between two yields to the event loop
//    (<= 4 MB or <= 250 ms per slice) so frames keep drawing.
//  * [VaultTiming]: one short, numbers-only log line per phase
//    ('vault.t phase=<seal|open|upload|kdf|batch|media-seal|media-put> n= bytes= ms=') and
//    'vault.t slice ms=' when the UI isolate was stuck > 100 ms during a run.
//    The format has no free-text field, so it cannot carry keys, ids, PIN
//    material, plaintext or server addresses.
//  * [VaultRunLock]: one backup run per database at a time.
//  * [MemoryPressure]: the OS "low memory" signal (Flutter's own hook, no
//    plugin) makes the run stop early and keep everything pending.
//  * [VaultPowerEnv]: optional battery-saver probe a native env may implement.
import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show AppLifecycleState;

import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/widgets.dart' show WidgetsBinding, WidgetsBindingObserver;

/// True when running under `flutter test` (the tool sets FLUTTER_TEST).
bool get _underFlutterTest {
  try {
    return Platform.environment.containsKey('FLUTTER_TEST');
  } catch (_) {
    return false;
  }
}

/// Phase names allowed in a timing line.
const timingPhases = {'seal', 'open', 'upload', 'kdf', 'batch', 'media-seal', 'media-put'};

/// The strict shape of every timing line (tests assert every line matches).
final timingLinePattern = RegExp(
  r'^vault\.t (phase=(seal|open|upload|kdf|batch|media-seal|media-put) n=\d+ bytes=\d+ ms=\d+|slice ms=\d+)$',
);

/// Timing evidence for adb. Numbers only.
///
/// lib/vault itself never writes to the console (an audit test scans this
/// folder for print/log calls). The app routes the lines to GymBuddy's log
/// with ONE line at start-up, outside lib/vault: set [globalSink] to
/// Flutter's debug-print function (foundation.dart). Until then the lines go nowhere (and tests capture them with [sink]).
class VaultTiming {
  VaultTiming({void Function(String line)? sink, bool? lagProbe, this.sliceLogMs = 100})
    : _sink = sink ?? _global,
      lagProbe = lagProbe ?? !_underFlutterTest;

  /// Where the lines of every [VaultTiming] without its own sink go.
  static void Function(String line)? globalSink;

  /// The shared instance used where no timing object is injected.
  static final VaultTiming shared = VaultTiming();

  static void _global(String line) => globalSink?.call(line);

  final void Function(String line) _sink;

  /// Whether [startLagProbe] runs a heartbeat timer (off under flutter test
  /// unless asked for, so widget tests never see a stray periodic timer).
  final bool lagProbe;

  /// A stuck UI isolate longer than this is logged as a slice line.
  final int sliceLogMs;

  void phase(String phase, {required int n, required int bytes, required int ms}) {
    if (!timingPhases.contains(phase)) throw ArgumentError.value(phase, 'phase');
    _sink('vault.t phase=$phase n=${n < 0 ? 0 : n} bytes=${bytes < 0 ? 0 : bytes} ms=${ms < 0 ? 0 : ms}');
  }

  void slice(int ms) => _sink('vault.t slice ms=${ms < 0 ? 0 : ms}');

  /// Watches the calling isolate's event loop while a run is going: a 20 ms
  /// heartbeat; when a beat arrives more than [sliceLogMs] late, the UI was
  /// blocked that long and one slice line is written. Returns the stop call.
  void Function() startLagProbe() {
    if (!lagProbe) return () {};
    const beat = Duration(milliseconds: 20);
    final sw = Stopwatch()..start();
    var last = 0;
    final t = Timer.periodic(beat, (_) {
      final now = sw.elapsedMilliseconds;
      final gap = now - last;
      last = now;
      if (gap - beat.inMilliseconds > sliceLogMs) slice(gap);
    });
    return t.cancel;
  }
}

/// Caps the work between two yields to the event loop.
///
/// Call [step] after each unit of work with its size; when the current slice
/// reached [maxSliceBytes] or [maxSliceMs] of wall time, the pacer yields
/// (lets frames and input run) and starts a new slice. [breathe] always
/// yields (between batches/pages/files).
class VaultPacer {
  VaultPacer({
    this.maxSliceBytes = 4 * 1024 * 1024,
    this.maxSliceMs = 250,
    Future<void> Function()? yieldNow,
    Stopwatch? stopwatch,
  }) : _yield = yieldNow ?? _eventLoopYield,
       _sw = (stopwatch ?? Stopwatch())..start();

  final int maxSliceBytes, maxSliceMs;
  final Future<void> Function() _yield;
  final Stopwatch _sw;
  int _bytes = 0;
  int _sliceStart = 0;

  /// Number of yields so far (tests).
  int yields = 0;

  static Future<void> _eventLoopYield() => Future<void>.delayed(Duration.zero);

  /// One unit of work of [bytes] is done; yields when the slice is full.
  Future<void> step(int bytes) async {
    _bytes += bytes;
    if (_bytes >= maxSliceBytes || _sw.elapsedMilliseconds - _sliceStart >= maxSliceMs) {
      await breathe();
    }
  }

  /// Always yields and starts a new slice.
  Future<void> breathe() async {
    yields++;
    await _yield();
    _bytes = 0;
    _sliceStart = _sw.elapsedMilliseconds;
  }
}

/// One backup run (push/pull/media/restore pull) per database at a time,
/// across every [VaultSync] that shares the database (a user switch builds a
/// new one while the old run may still be going).
class VaultRunLock {
  VaultRunLock._();
  static final Expando<VaultRunLock> _locks = Expando<VaultRunLock>('vault run lock');

  /// The lock of [owner] (normally the Database object).
  static VaultRunLock of(Object owner) => _locks[owner] ??= VaultRunLock._();

  Future<void> _tail = Future<void>.value();

  /// True while a run holds the lock.
  bool busy = false;

  /// Runs [f] after every earlier run finished (success or failure).
  Future<T> run<T>(Future<T> Function() f) {
    final prev = _tail;
    final done = Completer<void>();
    _tail = done.future;
    return prev.then((_) async {
      busy = true;
      try {
        return await f();
      } finally {
        busy = false;
        done.complete();
      }
    });
  }
}

/// The OS told the app it is low on memory. Flutter forwards that to
/// [WidgetsBindingObserver.didHaveMemoryPressure]; this records the time so a
/// run can stop early (everything stays pending, the next run continues).
class MemoryPressure with WidgetsBindingObserver {
  MemoryPressure({DateTime Function()? clock, this.window = const Duration(seconds: 60)})
    : _now = clock ?? DateTime.now;

  final DateTime Function() _now;
  final Duration window;
  DateTime? _at;
  bool _attached = false;

  /// Listens to the app's binding when one exists (never in pure-Dart tests).
  MemoryPressure attach() {
    if (_attached) return this;
    try {
      WidgetsBinding.instance.addObserver(this);
      _attached = true;
    } catch (_) {
      // No binding (pure logic tests): only [signal] sets pressure.
    }
    return this;
  }

  void detach() {
    if (!_attached) return;
    try {
      WidgetsBinding.instance.removeObserver(this);
    } catch (_) {}
    _attached = false;
  }

  /// Marks "low on memory now" (the OS hook, or a test).
  void signal() => _at = _now();

  @override
  void didHaveMemoryPressure() => signal();

  /// True within [window] after the last signal.
  bool get active {
    final a = _at;
    return a != null && _now().difference(a) < window;
  }
}

/// Optional extra a native env may implement (AndroidVaultEnv does not yet):
/// true while the phone's battery saver is on. Checked with `env is VaultPowerEnv`
/// so existing envs keep compiling.
abstract class VaultPowerEnv {
  Future<bool> powerSave();
}

/// Whether the app is on screen. Unknown (no binding, pure tests) = false.
bool appInForeground() {
  try {
    return SchedulerBinding.instance.lifecycleState == AppLifecycleState.resumed;
  } catch (_) {
    return false;
  }
}

/// Milliseconds of a stopwatch, never negative.
int msOf(Stopwatch sw) => sw.elapsedMilliseconds;
