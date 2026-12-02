// Phone (USB) tab logic (CONTRACT ADDENDUM L1): finds adb, watches the device, follows GymBuddy's own
// logcat and samples its stats every 3 s - only while the tab is visible. Every adb process this
// starts is tracked and killed by [PhoneController.stop] (tab hidden) and [PhoneController.dispose]
// (app exit), so none are left behind. Nothing here ever throws into the UI.
//
// PRIVACY LAW: logcat runs with --pid=<GymBuddy's pid> and every line is checked again against that
// pid before it is stored ([LogcatPrivacyFilter]); per-process stats only target GymBuddy's pid or
// package; whole-phone values are totals only. No screencap, no input injection, no `logcat -c`.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'logcat.dart';
import 'phone_stats.dart';

const defaultAdbPath = r'C:\Android\platform-tools\adb.exe';

/// Setting (if that file exists) > C:\Android\platform-tools\adb.exe > PATH. Null = not found.
String? findAdb({String? setting, Map<String, String> env = const {}, bool Function(String path)? exists}) {
  final ex = exists ?? (p) => File(p).existsSync();
  final s = setting?.trim() ?? '';
  if (s.isNotEmpty && ex(s)) return s;
  if (ex(defaultAdbPath)) return defaultAdbPath;
  final path = env['PATH'] ?? env['Path'] ?? '';
  for (final dir in path.split(';')) {
    final d = dir.trim().replaceAll(RegExp(r'[\\/]+$'), '');
    if (d.isEmpty) continue;
    if (ex('$d\\adb.exe')) return '$d\\adb.exe';
  }
  return null;
}

/// The chosen adb.exe is remembered in the user's app-data folder (never in the repo).
class AdbSetting {
  final String file;
  const AdbSetting(this.file);

  static AdbSetting forUser(Map<String, String> env) {
    final base = env['LOCALAPPDATA'] ?? env['APPDATA'] ?? Directory.systemTemp.path;
    return AdbSetting('$base\\GymBuddy\\server_gui_adb_path.txt');
  }

  String? read() {
    try {
      final f = File(file);
      return f.existsSync() ? f.readAsStringSync().trim() : null;
    } catch (_) {
      return null;
    }
  }

  void write(String path) {
    try {
      File(file)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(path);
    } catch (_) {
      // not saved: the user picks it again next time
    }
  }
}

// ------------------------------------------------------------- adb runner
class AdbResult {
  final int exitCode;
  final String stdout, stderr;
  const AdbResult(this.exitCode, this.stdout, [this.stderr = '']);
  bool get ok => exitCode == 0;
}

/// A long-running adb command (logcat) delivering lines until stopped.
class AdbStream {
  final Stream<String> lines;
  final Future<void> Function() stop;
  const AdbStream(this.lines, this.stop);
}

abstract class AdbRunner {
  Future<AdbResult> run(List<String> args, {Duration timeout = const Duration(seconds: 8)});
  Future<AdbStream> stream(List<String> args);

  /// Kills every adb process this runner started that is still alive.
  Future<void> killAll();
}

/// Real runner: one adb.exe process per call, all tracked until they exit.
class ProcessAdbRunner implements AdbRunner {
  final String exe;
  final Set<Process> _live = {};
  ProcessAdbRunner(this.exe);

  int get liveCount => _live.length;
  Set<int> get livePids => {for (final p in _live) p.pid};

  Future<Process> _start(List<String> args) async {
    final p = await Process.start(exe, args, runInShell: false);
    _live.add(p);
    unawaited(p.exitCode.then((_) => _live.remove(p)));
    return p;
  }

  @override
  Future<AdbResult> run(List<String> args, {Duration timeout = const Duration(seconds: 8)}) async {
    final Process p;
    try {
      p = await _start(args);
    } catch (e) {
      return AdbResult(-1, '', 'adb could not be started: $e');
    }
    final out = p.stdout.transform(const Utf8Decoder(allowMalformed: true)).join();
    final err = p.stderr.transform(const Utf8Decoder(allowMalformed: true)).join();
    try {
      final code = await p.exitCode.timeout(timeout);
      return AdbResult(code, await out, await err);
    } on TimeoutException {
      p.kill();
      return const AdbResult(-1, '', 'adb did not answer in time.');
    }
  }

  @override
  Future<AdbStream> stream(List<String> args) async {
    final p = await _start(args);
    unawaited(p.stderr.drain<void>().catchError((_) {}));
    final lines = p.stdout.transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter());
    return AdbStream(lines, () async {
      p.kill();
      await p.exitCode.timeout(const Duration(seconds: 2), onTimeout: () => -1);
    });
  }

  @override
  Future<void> killAll() async {
    for (final p in _live.toList()) {
      p.kill();
    }
    _live.clear();
  }
}

// ------------------------------------------------------------- controller
/// Whole-phone and GymBuddy numbers shown on the stats card.
class PhoneStats {
  final double? appCpuPct, appCpuCorePct, phoneIdlePct, batteryTempC;
  final int? appPssKb, appRssKb, appThreads, memAvailableKb, memTotalKb, swapUsedKb, swapTotalKb, batteryLevel;
  const PhoneStats({
    this.appCpuPct,
    this.appCpuCorePct,
    this.phoneIdlePct,
    this.batteryTempC,
    this.appPssKb,
    this.appRssKb,
    this.appThreads,
    this.memAvailableKb,
    this.memTotalKb,
    this.swapUsedKb,
    this.swapTotalKb,
    this.batteryLevel,
  });
}

class PhoneController extends ChangeNotifier {
  /// Builds the runner for a found adb.exe (tests pass a fake).
  final AdbRunner Function(String exe) runnerFor;
  final String? Function() locateAdb;
  final AdbSetting? setting;
  final Duration sampleEvery;
  static const maxLines = 5000;

  PhoneController({
    required this.runnerFor,
    required this.locateAdb,
    this.setting,
    this.sampleEvery = const Duration(seconds: 3),
  });

  /// The real one: adb from the setting / default path / PATH.
  factory PhoneController.system() {
    final env = Platform.environment, s = AdbSetting.forUser(env);
    return PhoneController(
      runnerFor: ProcessAdbRunner.new,
      locateAdb: () => findAdb(setting: s.read(), env: env),
      setting: s,
    );
  }

  String? adbPath;
  AdbRunner? _runner;
  bool checked = false;
  PhoneState state = PhoneState.none;
  String serial = '', model = '', android = '';
  AppVersion? version;
  bool versionChecked = false;
  int? pid;
  PhoneStats stats = const PhoneStats();
  final List<LogcatLine> lines = [];
  final LogcatPrivacyFilter _filter = LogcatPrivacyFilter();
  String? message; // last plain-language problem (adb error), shown under the device card

  bool get visible => _timer != null;
  bool get running => pid != null;

  Timer? _timer;
  AdbStream? _logcat;
  StreamSubscription<String>? _logSub;
  int? _logcatPid;
  bool _ticking = false, _disposed = false;
  Timer? _notifyTimer;
  CpuTimes? _lastCpu;
  int _tickCount = 0;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// Many logcat lines arrive at once: repaint at most every 200 ms.
  void _notifySoon() {
    if (_notifyTimer != null) return;
    _notifyTimer = Timer(const Duration(milliseconds: 200), () {
      _notifyTimer = null;
      _notify();
    });
  }

  /// Tab became visible: check now, then every [sampleEvery].
  Future<void> start() async {
    if (_disposed || _timer != null) return;
    _timer = Timer.periodic(sampleEvery, (_) => tick());
    await tick();
  }

  /// Tab hidden (or app closing): stop sampling and kill every adb process we started.
  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    await _stopLogcat();
    await _runner?.killAll();
  }

  /// The user picked adb.exe by hand.
  Future<void> useAdb(String path) async {
    setting?.write(path);
    await _runner?.killAll();
    _runner = null;
    adbPath = null;
    checked = false;
    await tick();
  }

  Future<void> tick() async {
    if (_ticking || _disposed) return;
    _ticking = true;
    try {
      await _tick();
    } catch (e) {
      message = 'Something unexpected happened while reading the phone: $e';
    } finally {
      _ticking = false;
      checked = true;
      _notify();
    }
  }

  Future<void> _tick() async {
    if (_runner == null) {
      adbPath = locateAdb();
      if (adbPath == null) {
        state = PhoneState.noAdb;
        return;
      }
      _runner = runnerFor(adbPath!);
    }
    final r = _runner!;
    final dev = await r.run(['devices', '-l']);
    if (!dev.ok) {
      state = PhoneState.none;
      message = dev.stderr.trim().isEmpty ? 'adb did not work (code ${dev.exitCode}).' : dev.stderr.trim();
      await _lostDevice();
      return;
    }
    message = null;
    final d = pickDevice(parseAdbDevices(dev.stdout));
    final newState = d?.phoneState ?? PhoneState.none;
    if (newState != PhoneState.connected || d!.serial != serial) await _lostDevice();
    state = newState;
    if (d == null || newState != PhoneState.connected) return;
    if (serial != d.serial) {
      serial = d.serial;
      model = d.model;
    }
    if (android.isEmpty) await _readDevice();
    if (!versionChecked || _tickCount % 10 == 0) await _readVersion();
    _tickCount++;
    await _sample();
  }

  Future<void> _lostDevice() async {
    await _stopLogcat();
    serial = '';
    model = '';
    android = '';
    version = null;
    versionChecked = false;
    pid = null;
    stats = const PhoneStats();
    _lastCpu = null;
  }

  List<String> _shell(String cmd) => ['-s', serial, 'shell', cmd];

  Future<void> _readDevice() async {
    final r = await _runner!.run(_shell('getprop ro.product.model; getprop ro.build.version.release'));
    if (!r.ok) return;
    final l = r.stdout.replaceAll('\r', '').split('\n').map((s) => s.trim()).toList();
    if (l.isNotEmpty && l[0].isNotEmpty) model = l[0];
    if (l.length > 1) android = l[1];
  }

  Future<void> _readVersion() async {
    // grep runs on the phone, so only GymBuddy's version lines ever reach this computer.
    final r = await _runner!.run(
      _shell("dumpsys package $gymBuddyPackage | grep -E 'versionName=|versionCode=|lastUpdateTime='"),
    );
    version = parsePackageVersion(r.stdout);
    versionChecked = true;
  }

  Future<void> _sample() async {
    final r = await _runner!.run(_shell(sampleScript));
    if (r.stdout.isEmpty && !r.ok) return;
    final s = parseSample(r.stdout);
    pid = s.pid;
    if (s.pid != null) _filter.allow(s.pid!);
    final idleTop = s.top?.idlePct;
    double? idle = idleTop;
    if (idle == null && s.cpu != null && _lastCpu != null) idle = CpuTimes.idleBetween(_lastCpu!, s.cpu!);
    _lastCpu = s.cpu ?? _lastCpu;
    stats = PhoneStats(
      appCpuPct: s.top?.appPctOfPhone,
      appCpuCorePct: s.top?.appCpu,
      appThreads: s.top?.threads,
      appPssKb: s.appMemory?.pssKb,
      appRssKb: s.appMemory?.rssKb ?? (s.top?.appResMb == null ? null : (s.top!.appResMb! * 1024).round()),
      phoneIdlePct: idle,
      memAvailableKb: s.memory.totalKb == 0 ? null : s.memory.availableKb,
      memTotalKb: s.memory.totalKb == 0 ? null : s.memory.totalKb,
      swapUsedKb: s.memory.swapTotalKb == 0 ? null : s.memory.swapUsedKb,
      swapTotalKb: s.memory.swapTotalKb == 0 ? null : s.memory.swapTotalKb,
      batteryTempC: s.battery.temperatureC,
      batteryLevel: s.battery.level,
    );
    if (pid != _logcatPid) await _restartLogcat();
  }

  Future<void> _restartLogcat() async {
    await _stopLogcat();
    final p = pid;
    if (p == null || _timer == null) return;
    _logcatPid = p;
    try {
      _logcat = await _runner!.stream([
        '-s', serial, 'logcat', '-v', 'threadtime', '-b', 'main', '-b', 'system', '-b', 'crash', //
        '--pid=$p', '-T', '300',
      ]);
      _logSub = _logcat!.lines.listen(
        _onLine,
        onError: (_) {},
        onDone: () {
          if (_logcatPid == p) _logcatPid = null; // ended (app died / cable out): the next sample restarts it
        },
      );
    } catch (e) {
      _logcatPid = null;
      message = "Couldn't read the phone's log: $e";
    }
  }

  void _onLine(String raw) {
    final l = _filter.accept(raw);
    if (l == null) return; // not GymBuddy's: never stored, never shown
    lines.add(l);
    if (lines.length > maxLines) lines.removeRange(0, lines.length - maxLines);
    _notifySoon();
  }

  Future<void> _stopLogcat() async {
    final s = _logcat, sub = _logSub;
    _logcat = null;
    _logSub = null;
    _logcatPid = null;
    if (s != null) await s.stop(); // kill the process first, then drop the listener
    unawaited(sub?.cancel());
  }

  /// Clears this window's copy only (never `logcat -c`, which would wipe the phone's own buffer).
  void clearLines() {
    lines.clear();
    _notify();
  }

  Future<String> launchApp() async {
    final r = _runner;
    if (r == null || state != PhoneState.connected) return 'Connect the phone first.';
    final res = await r.run(_shell('am start -n $gymBuddyActivity'));
    if (!res.ok || res.stdout.contains('Error')) {
      return version == null ? 'GymBuddy is not installed on this phone.' : "Couldn't open GymBuddy on the phone.";
    }
    unawaited(tick());
    return 'Opening GymBuddy on the phone.';
  }

  /// Plain text for a chat: version, device, stats and the last 100 error lines (GymBuddy's only).
  String report() {
    final s = stats;
    String kb(int? v) => v == null ? '-' : '${(v / 1024).toStringAsFixed(0)} MB';
    String pct(double? v) => v == null ? '-' : '${v.toStringAsFixed(1)} %';
    final errors = lines.where((l) => l.isError).toList();
    final last = errors.length > 100 ? errors.sublist(errors.length - 100) : errors;
    return [
      'GymBuddy phone report',
      'App: ${version?.toString() ?? 'not installed'}${running ? ', running (pid $pid)' : ', not running'}',
      'Phone: ${model.isEmpty ? 'unknown model' : model}${android.isEmpty ? '' : ', Android $android'}',
      'GymBuddy: CPU ${pct(s.appCpuPct)} of the phone, memory PSS ${kb(s.appPssKb)}, RSS ${kb(s.appRssKb)}, '
          'threads ${s.appThreads ?? '-'}',
      'Phone totals: CPU idle ${pct(s.phoneIdlePct)}, free memory ${kb(s.memAvailableKb)} of ${kb(s.memTotalKb)}, '
          'swap used ${kb(s.swapUsedKb)}, battery ${s.batteryTempC == null ? '-' : '${s.batteryTempC!.toStringAsFixed(1)} C'}',
      '',
      'Last ${last.length} error lines:',
      if (last.isEmpty) '(none)',
      for (final l in last) l.toLine(),
    ].join('\n');
  }

  @override
  void dispose() {
    _disposed = true;
    _notifyTimer?.cancel();
    unawaited(stop());
    super.dispose();
  }
}
