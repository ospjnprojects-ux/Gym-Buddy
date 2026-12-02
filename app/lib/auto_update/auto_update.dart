/// Automatic updates (ADDENDUM G1-A item 3).
///
/// When it looks: at app start, when the app comes back to the screen, when
/// the server says a newer build exists (version endpoint / sync answer),
/// and every few hours in the background (WorkManager, UpdateChannel.kt,
/// which runs [AutoUpdate.run] in the app or in a short headless engine).
/// Polling only: no Google push, no Firebase.
///
/// What it does: downloads over Wi-Fi only (never mobile data, never during a
/// workout), verifies the SHA-256 with the existing [Updater], then hands the
/// APK to Android's PackageInstaller asking for no confirmation. Android
/// grants that only on Android 12+ and only once Gym Buddy is the installer
/// of record of itself, so the first self-install still shows Android's
/// confirmation (as a notification 'Update ready, tap to install' when the
/// app is not on screen). The release notes are kept and shown once after
/// the update. Every failure is caught and shown in plain words in Settings.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:shared_preferences/shared_preferences.dart';

import '../api.dart';
import '../db.dart' show NotesDb;
import '../distribution.dart';
import '../updater.dart';
import 'auto_update_native.dart';
import 'auto_update_policy.dart';

/// A verified APK waiting to be installed.
class ReadyUpdate {
  const ReadyUpdate(this.info, this.file);
  final UpdateInfo info;
  final File file;
}

/// The one line Settings shows under 'Update automatically'.
class AutoUpdateLine {
  const AutoUpdateLine(this.text, {this.problem = false, this.busy = false});
  final String text;
  final bool problem, busy;

  static const idle = AutoUpdateLine('');
}

/// Release notes kept until the new build runs (then shown once).
class PendingNotes {
  const PendingNotes({required this.fromBuild, required this.toBuild, required this.version, required this.releases});
  final int fromBuild, toBuild;
  final String version;
  final List<ReleaseNotes> releases;

  Map<String, Object?> toJson() => {
    'from': fromBuild,
    'to': toBuild,
    'version': version,
    'releases': [
      for (final r in releases) {'version': r.version, 'build': r.build, 'major': r.major, 'minor': r.minor},
    ],
  };

  static PendingNotes? fromJson(Object? j) {
    if (j is! Map) return null;
    final f = j['from'], t = j['to'];
    if (f is! int || t is! int) return null;
    final rs = j['releases'];
    return PendingNotes(
      fromBuild: f,
      toBuild: t,
      version: '${j['version'] ?? '?'}',
      releases: rs is List ? rs.map(ReleaseNotes.tryJson).nonNulls.toList() : const [],
    );
  }
}

typedef UpdateCheck = Future<UpdateInfo?> Function();
typedef UpdateDownload = Future<File> Function(UpdateInfo u, Directory dir, void Function(int got, int? total) progress);

/// Any session still marked running and started less than this ago counts
/// as a workout in progress (an old one left by a killed app does not block
/// updates forever).
const workoutWindow = Duration(hours: 6);

/// True when a workout of any profile on this phone is running.
Future<bool> anyWorkoutRunning({DateTime? now}) async {
  try {
    final db = await NotesDb.instance.db;
    final rows = await db.query('workouts', columns: ['start_at'], where: "deleted = 0 AND status = 'running'");
    final t = now ?? DateTime.now();
    for (final r in rows) {
      final s = DateTime.tryParse('${r['start_at']}');
      if (s == null || t.difference(s) < workoutWindow) return true;
    }
  } catch (_) {}
  return false;
}

class AutoUpdate {
  AutoUpdate({
    AutoUpdateNative? native,
    UpdateCheck? check,
    UpdateDownload? download,
    Future<int> Function()? installedBuild,
    Future<bool> Function()? workoutRunning,
    Future<bool> Function()? hasServer,
    DateTime Function()? clock,
  }) : _nativeOverride = native,
       _check = check ?? (() => Updater.check(timeout: const Duration(seconds: 8))),
       _download = download ?? ((u, dir, p) => Updater.download(u, p, dir: dir)),
       _installed = installedBuild ?? Updater.myBuild,
       _workout = workoutRunning ?? anyWorkoutRunning,
       _hasServer = hasServer ?? (() async => (await Api.serverUrl()).isNotEmpty),
       _clock = clock ?? DateTime.now;

  static AutoUpdate instance = AutoUpdate();
  static void resetForTests() => instance = AutoUpdate();

  final AutoUpdateNative? _nativeOverride;
  AutoUpdateNative get native => _nativeOverride ?? AutoUpdateNative.current;
  final UpdateCheck _check;
  final UpdateDownload _download;
  final Future<int> Function() _installed;
  final Future<bool> Function() _workout;
  final Future<bool> Function() _hasServer;
  final DateTime Function() _clock;

  static const kEnabled = 'auto_update_enabled';
  static const kFailure = 'auto_update_failure';
  static const kCommitted = 'auto_update_committed';
  static const kNotes = 'auto_update_pending_notes';
  static const kLastCheck = 'auto_update_last_check';

  /// 'Update automatically' (default ON).
  final enabled = ValueNotifier<bool>(true);

  /// Settings line.
  final line = ValueNotifier<AutoUpdateLine>(AutoUpdateLine.idle);

  /// A verified APK waiting for the app to leave the screen (or a tap).
  final ready = ValueNotifier<ReadyUpdate?>(null);

  /// Download progress 0..1 while downloading (null otherwise / unknown).
  final progress = ValueNotifier<double?>(null);

  /// The app is on screen (set from the lifecycle; the headless background
  /// run is never on screen).
  bool foreground = true;

  bool _loaded = false;
  Future<UpdateSkip?>? _running;

  /// The newer build the last check found.
  UpdateInfo? _current;

  Future<SharedPreferences> get _prefs => SharedPreferences.getInstance();

  /// Reads the switch and (re)plans the background check. Never throws.
  Future<void> load() async {
    // Google Play build: no automatic updates (Play policy); never plans the check.
    if (!Distribution.selfUpdate) {
      enabled.value = false;
      _loaded = true;
      return;
    }
    try {
      enabled.value = (await _prefs).getBool(kEnabled) ?? true;
      _loaded = true;
      await native.schedule(enabled: enabled.value);
    } catch (_) {}
  }

  Future<void> setEnabled(bool on) async {
    if (!Distribution.selfUpdate) return;
    enabled.value = on;
    _loaded = true;
    try {
      await (await _prefs).setBool(kEnabled, on);
      await native.schedule(enabled: on);
    } catch (_) {}
    if (!on) {
      line.value = AutoUpdateLine(skipText(UpdateSkip.off));
    } else {
      unawaited(run(UpdateTrigger.resume));
    }
  }

  // ------------------------------------------------------------ notices

  DateTime? _lastNotice;

  /// A server answer (sync handshake or version endpoint) mentioned builds:
  /// a newer one starts a check at once (at most once a minute).
  Future<void> observeServer(Map<String, dynamic> json) async {
    if (!Distribution.selfUpdate) return;
    try {
      final n = readNotice(json);
      if (n.build == null && n.minBuild == null) return;
      final mine = await _installed();
      if (!noticeSaysLook(installed: mine, latestBuild: n.build, minBuild: n.minBuild)) return;
      final now = _clock();
      if (_lastNotice != null && now.difference(_lastNotice!) < const Duration(minutes: 1)) return;
      _lastNotice = now;
      unawaited(run(UpdateTrigger.notice));
    } catch (_) {}
  }

  // ------------------------------------------------------------ the run

  /// One look: check, maybe download, maybe install. Single-flight; never
  /// throws; returns why it stopped (null = installed or handed to Android).
  Future<UpdateSkip?> run(UpdateTrigger trigger) {
    if (!Distribution.selfUpdate) return Future.value(UpdateSkip.off);
    final r = _running;
    if (r != null) return r;
    final f = _run(trigger).whenComplete(() => _running = null);
    _running = f;
    return f;
  }

  Future<UpdateSkip?> _run(UpdateTrigger trigger) async {
    final manual = trigger == UpdateTrigger.manual;
    try {
      if (!_loaded) await load();
      // Switch off: the background check does nothing; the app still looks
      // (the 'Update available' banner), it just never downloads by itself.
      if (!enabled.value && trigger == UpdateTrigger.periodic) return await _stop(UpdateSkip.off);
      if (!await _hasServer()) return await _stop(UpdateSkip.noServer);
      await _readInstallStatus();
      final UpdateInfo? info;
      try {
        info = await _check();
      } catch (_) {
        line.value = const AutoUpdateLine('Could not reach the server to look for updates');
        return UpdateSkip.offline;
      }
      final p = await _prefs;
      await p.setString(kLastCheck, _clock().toIso8601String());
      if (info == null) {
        ready.value = null;
        return await _stop(UpdateSkip.upToDate);
      }
      _current = info;
      // Already verified and waiting? Install (or keep waiting).
      final waiting = ready.value;
      if (waiting != null && waiting.info.build == info.build && await waiting.file.exists()) {
        return await _install(waiting, userAsked: manual);
      }
      final failure = FailureRecord.fromJson(_json(p.getString(kFailure)));
      final working = await _workout();
      final net = await native.network();
      final free = await native.freeBytes();
      final skip = downloadSkip(
        DownloadFacts(
          enabled: enabled.value,
          manual: manual,
          net: net,
          workoutRunning: working,
          freeBytes: free,
          apkSize: info.size,
          hasChecksum: info.sha256 != null && info.sha256!.trim().isNotEmpty,
          build: info.build,
          now: _clock(),
          failure: failure,
        ),
      );
      if (skip != null) return await _stop(skip, needBytes: bytesNeeded(info.size));
      final dirPath = await native.cacheDir();
      if (dirPath == null || dirPath.isEmpty) throw const _Fail('other', 'No place to store the download');
      line.value = AutoUpdateLine('Downloading v${info.version} over Wi-Fi...', busy: true);
      final file = await _downloadWatched(info, Directory(dirPath));
      final r = ReadyUpdate(info, file);
      ready.value = r;
      await _keepNotes(info);
      return await _install(r, userAsked: manual);
    } on UpdateCancelled {
      // The watcher stopped it: a workout started or the phone left Wi-Fi.
      return await _stop(await _workout() ? UpdateSkip.workout : (networkSkip(await native.network()) ?? UpdateSkip.mobileData));
    } on _Fail catch (e) {
      await _recordFailure(e.reason, e.message);
      return UpdateSkip.backoff;
    } catch (e) {
      final msg = '$e'.replaceFirst('Exception: ', '');
      final reason = msg.contains('Checksum') ? 'checksum' : (_isNetwork(e) ? 'network' : 'other');
      await _recordFailure(reason, _plain(reason, msg));
      return UpdateSkip.backoff;
    } finally {
      progress.value = null;
    }
  }

  bool _isNetwork(Object e) =>
      e is SocketException || e is TimeoutException || e is HttpException || '$e'.contains('timed out');

  String _plain(String reason, String msg) => switch (reason) {
    'checksum' => 'The download did not match its checksum and was thrown away; it is tried again later',
    'network' => 'The download stopped (network lost); it is tried again later',
    _ => 'Update failed: $msg',
  };

  /// Downloads, and stops when the phone leaves Wi-Fi or a workout starts.
  Future<File> _downloadWatched(UpdateInfo info, Directory dir) async {
    var stop = false;
    final watch = Timer.periodic(const Duration(seconds: 5), (_) async {
      if (stop) return;
      try {
        final n = await native.network();
        if (!networkAllowed(n) || await _workout()) {
          stop = true;
          Updater.cancel();
        }
      } catch (_) {}
    });
    try {
      return await _download(info, dir, (got, total) {
        progress.value = total == null || total <= 0 ? null : got / total;
      });
    } finally {
      watch.cancel();
    }
  }

  Future<UpdateSkip?> _install(ReadyUpdate r, {required bool userAsked}) async {
    final working = await _workout();
    final plan = installPlan(foreground: foreground, workoutRunning: working, userAsked: userAsked);
    switch (plan) {
      case InstallPlan.waitWorkout:
        return await _stop(UpdateSkip.workout);
      case InstallPlan.whenInBackground:
        line.value = AutoUpdateLine('v${r.info.version} is downloaded and checked; it installs when you leave the app');
        return null;
      case InstallPlan.silentNow:
        final p = await _prefs;
        final last = _json(p.getString(kCommitted));
        final lastBuild = last is Map ? last['build'] as int? : null;
        final lastAt = last is Map ? DateTime.tryParse('${last['at']}') : null;
        if (!userAsked && !shouldRecommit(build: r.info.build, lastBuild: lastBuild, lastAt: lastAt, now: _clock())) {
          return null; // already handed to Android recently (notification is up)
        }
        try {
          await native.commit(r.file.path, build: r.info.build, silent: true);
        } catch (e) {
          throw _Fail('other', 'Android could not start the install: ${'$e'.replaceFirst('Exception: ', '')}');
        }
        await p.setString(kCommitted, jsonEncode({'build': r.info.build, 'at': _clock().toIso8601String()}));
        await _readInstallStatus();
        return null;
    }
  }

  /// The manual 'Update now' dialog: keeps the notes and installs through
  /// the same PackageInstaller session (so Gym Buddy becomes its own
  /// installer of record); falls back to Android's plain installer screen
  /// when a session cannot be opened. Throws a plain message on failure.
  Future<void> installManual(UpdateInfo u, File f) async {
    if (!Distribution.selfUpdate) throw Exception('Updates come from Google Play');
    final r = ReadyUpdate(u, f);
    ready.value = r;
    await _keepNotes(u);
    UpdateSkip? skip;
    try {
      skip = await _install(r, userAsked: true);
    } on _Fail catch (e) {
      try {
        await Updater.install(f);
      } catch (_) {
        throw Exception(e.message);
      }
    }
    if (skip == UpdateSkip.workout) {
      throw Exception('A workout is running: the update installs after it ends.');
    }
  }

  /// Installs the waiting update now (the 'Install now' button).
  Future<void> installNow() async {
    if (!Distribution.selfUpdate) return;
    final r = ready.value;
    if (r == null) {
      await run(UpdateTrigger.manual);
      return;
    }
    try {
      await _install(r, userAsked: true);
    } on _Fail catch (e) {
      await _recordFailure(e.reason, e.message);
    }
  }

  /// App lifecycle: leaving the screen installs a waiting update; coming
  /// back looks again (at most every 30 minutes).
  Future<void> onLifecycle(AppLifecycleState s) async {
    if (!Distribution.selfUpdate) return;
    switch (s) {
      case AppLifecycleState.resumed:
        foreground = true;
        await _readInstallStatus();
        final p = await _prefs;
        final last = DateTime.tryParse(p.getString(kLastCheck) ?? '');
        if (last == null || _clock().difference(last) >= const Duration(minutes: 30)) {
          unawaited(run(UpdateTrigger.resume));
        }
      case AppLifecycleState.paused || AppLifecycleState.hidden:
        if (!foreground) return;
        foreground = false;
        final r = ready.value;
        if (r != null && enabled.value) {
          try {
            await _install(r, userAsked: false);
          } on _Fail catch (e) {
            await _recordFailure(e.reason, e.message);
          }
        }
      case AppLifecycleState.inactive || AppLifecycleState.detached:
        break;
    }
  }

  /// The Kotlin receiver stored a new install result.
  Future<void> refreshStatus() async {
    try {
      await _readInstallStatus();
    } catch (_) {}
  }

  /// Turns what the Kotlin receiver stored into the Settings line and the
  /// failure record (signature refusals are never retried automatically).
  Future<InstallStatus> _readInstallStatus() async {
    final st = await native.lastStatus();
    switch (st.outcome) {
      case InstallOutcome.failed:
        await native.clearStatus();
        await _recordFailure(st.reason.isEmpty ? 'other' : st.reason, installFailureText(st), build: st.build);
      case InstallOutcome.needsTap:
        line.value = const AutoUpdateLine('Update ready, tap the notification to install');
      case InstallOutcome.installing || InstallOutcome.committed:
        // Android never answered within an hour (the phone restarted, the
        // session was dropped): forget it, the next look tries again.
        if (st.at != null && _clock().difference(st.at!) > const Duration(hours: 1)) {
          await native.clearStatus();
          return InstallStatus.empty;
        }
        line.value = const AutoUpdateLine('Installing...', busy: true);
      case InstallOutcome.success || InstallOutcome.none:
        break;
    }
    return st;
  }

  Future<UpdateSkip> _stop(UpdateSkip s, {int? needBytes}) async {
    line.value = AutoUpdateLine(
      skipText(s, needBytes: needBytes),
      problem: s == UpdateSkip.lowStorage || s == UpdateSkip.signature || s == UpdateSkip.noChecksum,
    );
    return s;
  }

  Future<void> _recordFailure(String reason, String message, {int? build}) async {
    line.value = AutoUpdateLine(message, problem: true);
    try {
      final p = await _prefs;
      final b = build ?? ready.value?.info.build ?? _current?.build ?? Updater.available.value?.build ?? 0;
      final old = FailureRecord.fromJson(_json(p.getString(kFailure)));
      final rec = FailureRecord(
        build: b,
        count: old != null && old.build == b ? old.count + 1 : 1,
        last: _clock(),
        reason: reason,
      );
      await p.setString(kFailure, jsonEncode(rec.toJson()));
      if (reason == 'signature' || reason == 'checksum') {
        ready.value = null;
      }
    } catch (_) {}
  }

  // ------------------------------------------------------------ notes

  Future<void> _keepNotes(UpdateInfo info) async {
    try {
      final mine = await _installed();
      final n = PendingNotes(
        fromBuild: mine,
        toBuild: info.build,
        version: info.version,
        releases: info.releasesSince(mine),
      );
      await (await _prefs).setString(kNotes, jsonEncode(n.toJson()));
    } catch (_) {}
  }

  /// The notes to show now that the new build runs (once); null otherwise.
  /// A build that did not arrive keeps its notes for later.
  Future<PendingNotes?> takeNotesAfterUpdate() async {
    if (!Distribution.selfUpdate) return null;
    try {
      final p = await _prefs;
      final n = PendingNotes.fromJson(_json(p.getString(kNotes)));
      if (n == null) return null;
      final mine = await _installed();
      if (mine < n.toBuild) return null;
      await p.remove(kNotes);
      await p.remove(kFailure);
      await p.remove(kCommitted);
      await native.clearStatus();
      return n.releases.isEmpty ? null : n;
    } catch (_) {
      return null;
    }
  }

  static Object? _json(String? s) {
    if (s == null || s.isEmpty) return null;
    try {
      return jsonDecode(s);
    } catch (_) {
      return null;
    }
  }
}

class _Fail implements Exception {
  const _Fail(this.reason, this.message);
  final String reason, message;
}

/// Plain words for an install the Android receiver reported as failed.
String installFailureText(InstallStatus s) => switch (s.reason) {
  'signature' => skipText(UpdateSkip.signature),
  'incompatible' => 'Android says this version does not fit this phone',
  'storage' => 'Android ran out of space while installing; free some space',
  'blocked' => 'Android blocked the install (a device policy or Play Protect)',
  'aborted' => 'The install was cancelled; it is offered again later',
  'invalid' => 'Android says the downloaded file is not a valid app; it is downloaded again later',
  _ => 'The install did not finish${s.message.isEmpty ? '' : ' (${s.message})'}; it is tried again later',
};
