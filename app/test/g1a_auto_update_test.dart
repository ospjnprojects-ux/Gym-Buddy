// G1-A (0.17.0) automatic updates: the pure rules (Wi-Fi only, never during a
// workout, storage, checksum, retry, signature) and the service with a fake
// Android side (PackageInstaller session, receiver status, WorkManager).
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/auto_update/auto_update.dart';
import 'package:gymbuddy/auto_update/auto_update_native.dart';
import 'package:gymbuddy/auto_update/auto_update_policy.dart';
import 'package:gymbuddy/updater.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _mb = 1024 * 1024;
final _now = DateTime(2026, 11, 7, 10);

UpdateInfo _info({int build = 43, String? sha = 'abc123', int? size = 40 * _mb}) => UpdateInfo(
  '0.17.0',
  build,
  '/download/gymbuddy.apk',
  sha,
  size,
  '',
  const ['Settings in six groups'],
  const ['Rubies in the progress strip'],
  16,
  const [
    ReleaseNotes('0.17.0', 43, ['Settings in six groups'], ['Rubies in the progress strip']),
    ReleaseNotes('0.16.0', 42, ['Problem reports'], []),
  ],
);

DownloadFacts _facts({
  bool enabled = true,
  bool manual = false,
  NetState net = NetState.wifi,
  bool working = false,
  int? free = 4000 * _mb,
  int? size = 40 * _mb,
  bool sha = true,
  FailureRecord? failure,
  DateTime? now,
}) => DownloadFacts(
  enabled: enabled,
  manual: manual,
  net: net,
  workoutRunning: working,
  freeBytes: free,
  apkSize: size,
  hasChecksum: sha,
  build: 43,
  now: now ?? _now,
  failure: failure,
);

/// A service with fakes: [check] answers [info]; the download writes a file.
class _Rig {
  _Rig({this.installed = 42, UpdateInfo? info, this.working = false}) : info = info ?? _info() {
    dir = Directory.systemTemp.createTempSync('g1a_upd');
    native = FakeAutoUpdateNative(dir: dir.path);
    auto = AutoUpdate(
      native: native,
      check: () async {
        checks++;
        if (checkError != null) throw checkError!;
        final i = this.info;
        return i != null && i.build > installed ? i : null;
      },
      download: (u, d, progress) async {
        downloads++;
        if (downloadError != null) throw downloadError!;
        progress(10, 10);
        final f = File('${d.path}/gymbuddy-${u.build}.apk')..writeAsBytesSync([1, 2, 3]);
        return f;
      },
      installedBuild: () async => installed,
      workoutRunning: () async => working,
      hasServer: () async => true,
      clock: () => now,
    );
  }
  int installed;
  UpdateInfo? info;
  bool working;
  DateTime now = _now;
  late final Directory dir;
  late final FakeAutoUpdateNative native;
  late final AutoUpdate auto;
  int checks = 0, downloads = 0;
  Object? checkError, downloadError;

  void dispose() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('rules', () {
    test('only Wi-Fi or a cable; Tailscale counts only on Wi-Fi; never mobile data', () {
      expect(networkAllowed(NetState.wifi), isTrue);
      expect(networkAllowed(const NetState(NetKind.ethernet)), isTrue);
      expect(networkAllowed(const NetState(NetKind.wifi, vpn: true)), isTrue); // Tailscale on Wi-Fi
      expect(networkAllowed(const NetState(NetKind.cellular)), isFalse);
      expect(networkAllowed(const NetState(NetKind.cellular, vpn: true)), isFalse); // Tailscale on mobile data
      expect(networkAllowed(const NetState(NetKind.wifi, metered: true)), isFalse); // phone hotspot
      expect(networkAllowed(const NetState(NetKind.other)), isFalse);
      expect(networkSkip(NetState.none), UpdateSkip.offline);
      expect(networkSkip(const NetState(NetKind.cellular)), UpdateSkip.mobileData);
      expect(networkSkip(NetState.wifi), isNull);
    });

    test('the channel answer is read defensively', () {
      final n = NetState.fromChannel({'kind': 'cellular', 'vpn': true, 'metered': true});
      expect(n.kind, NetKind.cellular);
      expect(n.vpn, isTrue);
      expect(NetState.fromChannel(null).kind, NetKind.none);
      expect(NetState.fromChannel({'kind': 'satellite'}).kind, NetKind.none);
      final i = InstallerInfo.fromChannel({'sdk': 34, 'installer': 'com.gymbuddy.app', 'self': true, 'can_install': true});
      expect(i.silentPossible, isTrue);
      expect(InstallerInfo.fromChannel({'sdk': 30, 'can_install': true}).silentPossible, isFalse); // Android 11
      expect(InstallerInfo.fromChannel({'sdk': 34, 'can_install': false}).silentPossible, isFalse);
      final s = InstallStatus.fromChannel({'status': 'failed', 'reason': 'signature', 'build': 43, 'at': 1});
      expect(s.outcome, InstallOutcome.failed);
      expect(s.reason, 'signature');
      expect(InstallStatus.fromChannel('junk').outcome, InstallOutcome.none);
    });

    test('download decision: switch, checksum, workout, network, storage, retry', () {
      expect(downloadSkip(_facts()), isNull);
      expect(downloadSkip(_facts(enabled: false)), UpdateSkip.off);
      expect(downloadSkip(_facts(enabled: false, manual: true)), isNull); // Update now still works
      expect(downloadSkip(_facts(sha: false, manual: true)), UpdateSkip.noChecksum); // never unverified
      expect(downloadSkip(_facts(working: true)), UpdateSkip.workout);
      expect(downloadSkip(_facts(working: true, manual: true)), UpdateSkip.workout);
      expect(downloadSkip(_facts(net: const NetState(NetKind.cellular))), UpdateSkip.mobileData);
      expect(downloadSkip(_facts(net: const NetState(NetKind.cellular), manual: true)), UpdateSkip.mobileData);
      expect(downloadSkip(_facts(free: 100 * _mb)), UpdateSkip.lowStorage); // needs 2 x 40 + 50
      expect(downloadSkip(_facts(free: 131 * _mb)), isNull);
      expect(downloadSkip(_facts(free: null)), isNull); // unknown space: try (Android reports storage errors)
      expect(bytesNeeded(null), 150 * _mb);
      final f = FailureRecord(build: 43, count: 1, last: _now.subtract(const Duration(hours: 1)));
      expect(downloadSkip(_facts(failure: f)), UpdateSkip.backoff);
      expect(downloadSkip(_facts(failure: f, manual: true)), isNull);
      expect(downloadSkip(_facts(failure: f, now: _now.add(const Duration(hours: 6)))), isNull);
      // another build: the old failures do not count
      expect(downloadSkip(_facts(failure: FailureRecord(build: 41, count: 9, last: _now))), isNull);
    });

    test('retry: 3 tries 6 h apart, then once a day; a signature refusal is final', () {
      final three = FailureRecord(build: 43, count: 3, last: _now);
      expect(retrySkip(three, 43, _now.add(const Duration(hours: 7))), UpdateSkip.backoff);
      expect(retrySkip(three, 43, _now.add(const Duration(hours: 25))), isNull);
      final sig = FailureRecord(build: 43, count: 1, last: _now, reason: 'signature');
      expect(retrySkip(sig, 43, _now.add(const Duration(days: 30))), UpdateSkip.signature);
      final round = FailureRecord.fromJson(jsonDecode(jsonEncode(sig.toJson())));
      expect(round!.reason, 'signature');
      expect(FailureRecord.fromJson({'build': 'x'}), isNull);
    });

    test('install plan: never during a workout; on screen it waits for the background', () {
      expect(installPlan(foreground: false, workoutRunning: false, userAsked: false), InstallPlan.silentNow);
      expect(installPlan(foreground: true, workoutRunning: false, userAsked: false), InstallPlan.whenInBackground);
      expect(installPlan(foreground: true, workoutRunning: false, userAsked: true), InstallPlan.silentNow);
      expect(installPlan(foreground: false, workoutRunning: true, userAsked: true), InstallPlan.waitWorkout);
      expect(shouldRecommit(build: 43, lastBuild: 43, lastAt: _now, now: _now.add(const Duration(hours: 1))), isFalse);
      expect(shouldRecommit(build: 43, lastBuild: 43, lastAt: _now, now: _now.add(const Duration(hours: 6))), isTrue);
      expect(shouldRecommit(build: 44, lastBuild: 43, lastAt: _now, now: _now), isTrue);
    });

    test('server notice: sync answer (app map / app_build) and the version endpoint', () {
      expect(readNotice({'app': {'build': 50, 'min_build': 16}}), (build: 50, minBuild: 16));
      expect(readNotice({'app_build': '51'}), (build: 51, minBuild: null));
      expect(readNotice({'accepted': 3}), (build: null, minBuild: null));
      expect(noticeSaysLook(installed: 42, latestBuild: 43), isTrue);
      expect(noticeSaysLook(installed: 42, latestBuild: 42, minBuild: 16), isFalse);
      expect(noticeSaysLook(installed: 42, minBuild: 43), isTrue);
    });

    test('plain words for every skip', () {
      for (final s in UpdateSkip.values) {
        expect(skipText(s), isNotEmpty);
      }
      expect(skipText(UpdateSkip.lowStorage, needBytes: 130 * _mb), contains('130 MB'));
      expect(skipText(UpdateSkip.mobileData), contains('never on mobile data'));
      expect(installFailureText(const InstallStatus(InstallOutcome.failed, reason: 'signature')), contains('signed differently'));
      expect(installFailureText(const InstallStatus(InstallOutcome.failed, reason: 'zzz', message: 'x')), contains('(x)'));
    });
  });

  group('service', () {
    test('switch is ON by default; turning it off stops the background check and is kept', () async {
      final r = _Rig();
      addTearDown(r.dispose);
      await r.auto.load();
      expect(r.auto.enabled.value, isTrue);
      expect(r.native.schedules.last, (enabled: true, hours: 6));
      await r.auto.setEnabled(false);
      expect(r.native.schedules.last.enabled, isFalse);
      expect((await SharedPreferences.getInstance()).getBool(AutoUpdate.kEnabled), isFalse);
      expect(r.auto.line.value.text, 'Automatic updates are off');
      // off: the background tick does nothing at all
      final before = r.checks;
      expect(await r.auto.run(UpdateTrigger.periodic), UpdateSkip.off);
      expect(r.checks, before);
    });

    test('off: the app still looks (banner) but never downloads by itself', () async {
      SharedPreferences.setMockInitialValues({AutoUpdate.kEnabled: false});
      final r = _Rig();
      addTearDown(r.dispose);
      expect(await r.auto.run(UpdateTrigger.appStart), UpdateSkip.off);
      expect(r.checks, 1);
      expect(r.downloads, 0);
    });

    test('background: downloads on Wi-Fi, verifies, installs silently, keeps the notes', () async {
      final r = _Rig();
      addTearDown(r.dispose);
      r.auto.foreground = false;
      expect(await r.auto.run(UpdateTrigger.periodic), isNull);
      expect(r.downloads, 1);
      expect(r.native.commits.single.build, 43);
      expect(r.native.commits.single.silent, isTrue);
      expect(r.auto.line.value.text, 'Installing...');
      // the new build is not running yet: the notes wait
      expect(await r.auto.takeNotesAfterUpdate(), isNull);
      // after the update: shown once, newest first, only releases newer than 42
      r.installed = 43;
      final n = await r.auto.takeNotesAfterUpdate();
      expect(n!.version, '0.17.0');
      expect(n.releases.map((e) => e.build), [43]);
      expect(n.releases.single.major, ['Settings in six groups']);
      expect(await r.auto.takeNotesAfterUpdate(), isNull);
    });

    test('on screen: downloads but installs only when the app leaves the screen', () async {
      final r = _Rig();
      addTearDown(r.dispose);
      r.auto.foreground = true;
      expect(await r.auto.run(UpdateTrigger.appStart), isNull);
      expect(r.native.commits, isEmpty);
      expect(r.auto.ready.value!.info.build, 43);
      expect(r.auto.line.value.text, contains('installs when you leave the app'));
      await r.auto.onLifecycle(AppLifecycleState.paused);
      expect(r.native.commits.single.silent, isTrue);
      // a second pause within 6 h does not hand it to Android again
      r.auto.foreground = true;
      await r.auto.onLifecycle(AppLifecycleState.paused);
      expect(r.native.commits, hasLength(1));
      // the Install now button always does
      await r.auto.installNow();
      expect(r.native.commits, hasLength(2));
    });

    test('Android wants a tap (first self-install, Android 11, not allowed yet): plain line', () async {
      final r = _Rig();
      addTearDown(r.dispose);
      r.native.info = const InstallerInfo(sdk: 30, canInstall: true);
      r.auto.foreground = false;
      await r.auto.run(UpdateTrigger.periodic);
      expect(r.native.status.outcome, InstallOutcome.needsTap);
      expect(r.auto.line.value.text, 'Update ready, tap the notification to install');
    });

    test('never during a workout: no download, then no install', () async {
      final r = _Rig(working: true);
      addTearDown(r.dispose);
      expect(await r.auto.run(UpdateTrigger.periodic), UpdateSkip.workout);
      expect(r.downloads, 0);
      expect(r.auto.line.value.text, 'Waiting: a workout is running');
      // downloaded earlier, workout starts before the install
      r.working = false;
      r.auto.foreground = true;
      await r.auto.run(UpdateTrigger.appStart);
      r.working = true;
      await r.auto.onLifecycle(AppLifecycleState.paused);
      expect(r.native.commits, isEmpty);
    });

    test('never on mobile data (also Tailscale over mobile data); offline', () async {
      final r = _Rig();
      addTearDown(r.dispose);
      r.native.net = const NetState(NetKind.cellular, vpn: true);
      expect(await r.auto.run(UpdateTrigger.notice), UpdateSkip.mobileData);
      expect(r.downloads, 0);
      expect(r.auto.line.value.text, contains('Waiting for Wi-Fi'));
      r.native.net = NetState.none;
      expect(await r.auto.run(UpdateTrigger.notice), UpdateSkip.offline);
    });

    test('low storage: nothing downloaded, the need in MB shown as a problem', () async {
      final r = _Rig();
      addTearDown(r.dispose);
      r.native.free = 60 * _mb;
      expect(await r.auto.run(UpdateTrigger.periodic), UpdateSkip.lowStorage);
      expect(r.downloads, 0);
      expect(r.auto.line.value.problem, isTrue);
      expect(r.auto.line.value.text, contains('130 MB'));
    });

    test('no checksum from the server: never installed', () async {
      final r = _Rig(info: _info(sha: null));
      addTearDown(r.dispose);
      expect(await r.auto.run(UpdateTrigger.periodic), UpdateSkip.noChecksum);
      expect(r.downloads, 0);
    });

    test('a corrupted download is thrown away and retried later, not at once', () async {
      final r = _Rig();
      addTearDown(r.dispose);
      r.downloadError = Exception('Checksum mismatch - the download was corrupted. Try again.');
      expect(await r.auto.run(UpdateTrigger.periodic), UpdateSkip.backoff);
      expect(r.auto.line.value.problem, isTrue);
      expect(r.auto.line.value.text, contains('checksum'));
      r.downloadError = null;
      expect(await r.auto.run(UpdateTrigger.periodic), UpdateSkip.backoff); // within 6 h
      expect(r.downloads, 1);
      r.now = _now.add(const Duration(hours: 7));
      r.auto.foreground = false;
      expect(await r.auto.run(UpdateTrigger.periodic), isNull);
      expect(r.native.commits, hasLength(1));
    });

    test('the network drops during the download: plain message, tried later', () async {
      final r = _Rig();
      addTearDown(r.dispose);
      r.downloadError = const SocketException('Connection reset');
      expect(await r.auto.run(UpdateTrigger.periodic), UpdateSkip.backoff);
      expect(r.auto.line.value.text, contains('network lost'));
    });

    test('signature mismatch reported by Android: never retried automatically', () async {
      final r = _Rig();
      addTearDown(r.dispose);
      r.native.status = const InstallStatus(InstallOutcome.failed, reason: 'signature', build: 43);
      expect(await r.auto.run(UpdateTrigger.periodic), UpdateSkip.signature);
      expect(r.downloads, 0);
      expect(r.auto.line.value.text, contains('signed differently'));
      r.now = _now.add(const Duration(days: 10));
      expect(await r.auto.run(UpdateTrigger.periodic), UpdateSkip.signature);
      expect(r.downloads, 0);
    });

    test('Android cannot open an install session: failure kept, no crash', () async {
      final r = _Rig();
      addTearDown(r.dispose);
      r.native.commitError = Exception('session refused');
      r.auto.foreground = false;
      expect(await r.auto.run(UpdateTrigger.periodic), UpdateSkip.backoff);
      expect(r.auto.line.value.text, contains('could not start the install'));
    });

    test('the server cannot be reached: a quiet line, no throw', () async {
      final r = _Rig();
      addTearDown(r.dispose);
      r.checkError = const SocketException('no route');
      expect(await r.auto.run(UpdateTrigger.appStart), UpdateSkip.offline);
      expect(r.auto.line.value.text, contains('Could not reach the server'));
    });

    test('up to date: nothing happens', () async {
      final r = _Rig(installed: 43);
      addTearDown(r.dispose);
      expect(await r.auto.run(UpdateTrigger.appStart), UpdateSkip.upToDate);
      expect(r.auto.line.value.text, 'Up to date');
    });

    test('server notice in the sync answer starts a check at once (once a minute)', () async {
      final r = _Rig();
      addTearDown(r.dispose);
      await r.auto.observeServer({'accepted': 0});
      expect(r.checks, 0);
      await r.auto.observeServer({
        'accepted': 0,
        'app': {'build': 42, 'min_build': 16},
      });
      expect(r.checks, 0); // nothing newer
      await r.auto.observeServer({
        'accepted': 0,
        'app': {'build': 43, 'min_build': 16},
      });
      await r.auto.run(UpdateTrigger.notice); // joins / follows the started run
      expect(r.checks, greaterThanOrEqualTo(1));
      final c = r.checks;
      await r.auto.observeServer({'app_build': 43});
      expect(r.checks, c); // within a minute: ignored
    });

    test('one run at a time', () async {
      final r = _Rig(installed: 43);
      addTearDown(r.dispose);
      final a = r.auto.run(UpdateTrigger.appStart);
      final b = r.auto.run(UpdateTrigger.notice);
      expect(identical(a, b), isTrue);
      await a;
      expect(r.checks, 1);
    });

    test('the manual dialog installs through the same session and keeps the notes', () async {
      final r = _Rig();
      addTearDown(r.dispose);
      final f = File('${r.dir.path}/gymbuddy-43.apk')..writeAsBytesSync([1]);
      await r.auto.installManual(_info(), f);
      expect(r.native.commits.single.silent, isTrue);
      r.installed = 43;
      expect((await r.auto.takeNotesAfterUpdate())!.version, '0.17.0');
      r.working = true;
      await expectLater(r.auto.installManual(_info(), f), throwsA(predicate((e) => '$e'.contains('workout'))));
    });
  });
}
