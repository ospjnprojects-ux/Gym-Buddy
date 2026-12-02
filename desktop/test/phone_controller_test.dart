// PhoneController against a fake adb: states, privacy filtering, logcat restarts and no orphans.
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/phone.dart';
import 'package:gymbuddy_server_gui/phone_stats.dart';

import 'fake_adb.dart';

PhoneController phoneFor(FakeAdbRunner adb, {bool adbFound = true}) => PhoneController(
  runnerFor: (_) => adb,
  locateAdb: () => adbFound ? defaultAdbPath : null,
  sampleEvery: const Duration(hours: 1), // ticks are driven by hand here
);

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 250));

void main() {
  test('connected and running: device, version, stats and a logcat for our pid only', () async {
    final adb = FakeAdbRunner();
    final p = phoneFor(adb);
    addTearDown(p.dispose);
    await p.start();
    expect(p.state, PhoneState.connected);
    expect(p.model, 'SM-A525F');
    expect(p.android, '14');
    expect('${p.version}', '0.14.0 (build 34)');
    expect(p.pid, 31993);
    expect(p.stats.appPssKb, 136606);
    expect(p.stats.appRssKb, 239728);
    expect(p.stats.appThreads, 6);
    expect(p.stats.phoneIdlePct, closeTo(91, 0.01));
    expect(p.stats.batteryTempC, closeTo(31.2, 0.01));
    expect(p.stats.memAvailableKb, 2534212);
    expect(adb.streams, hasLength(1));
    final args = adb.streams.single.args;
    expect(args, containsAllInOrder(['-s', 'ZY22H8XQ', 'logcat', '-v', 'threadtime']));
    expect(args, containsAll(['-b', 'crash', '--pid=31993']));

    adb.streams.single.emit(sample('logcat_threadtime.txt').split('\n'));
    await settle();
    expect(p.lines, hasLength(17));
    expect(p.lines.every((l) => l.pid == 31993), isTrue);
    expect(p.lines.any((l) => l.tag == 'OtherTag' || l.tag == 'ActivityManager'), isFalse);
  });

  test('PRIVACY: a line with another pid on our stream is still dropped', () async {
    final adb = FakeAdbRunner();
    final p = phoneFor(adb);
    addTearDown(p.dispose);
    await p.start();
    adb.streams.single.emit([
      '11-01 21:27:18.402  2210  2210 D OtherTag: secret from another app',
      '11-01 21:27:18.403 31993 32005 I flutter : ours',
    ]);
    await settle();
    expect(p.lines.map((l) => l.message), ['ours']);
  });

  test('a new pid (app restarted) restarts logcat and keeps earlier lines', () async {
    final adb = FakeAdbRunner();
    final p = phoneFor(adb);
    addTearDown(p.dispose);
    await p.start();
    adb.streams.first.emit(['11-01 21:27:21.300 31993 31993 E AndroidRuntime: FATAL EXCEPTION: main']);
    await settle();
    adb.pid = '40000';
    await p.tick();
    expect(adb.streams, hasLength(2));
    expect(adb.streams.first.stopped, isTrue);
    expect(adb.streams.last.args, contains('--pid=40000'));
    adb.streams.last.emit(['11-01 21:28:00.000 40000 40000 I flutter : back again']);
    await settle();
    expect(p.lines.map((l) => l.message), ['FATAL EXCEPTION: main', 'back again']);
    expect(p.pid, 40000);
  });

  test('not running: no logcat, phone totals only, plain empty app numbers', () async {
    final adb = FakeAdbRunner()..pid = '';
    final p = phoneFor(adb);
    addTearDown(p.dispose);
    await p.start();
    expect(p.running, isFalse);
    expect(adb.streams, isEmpty);
    expect(p.stats.appPssKb, isNull);
    expect(p.stats.appCpuPct, isNull);
    expect(p.stats.memTotalKb, 7612088);
    expect(p.stats.phoneIdlePct, isNull, reason: 'idle needs two /proc/stat samples when top is not used');
  });

  test('stop() kills every adb process and stops sampling', () async {
    final adb = FakeAdbRunner();
    final p = phoneFor(adb); // disposed below
    await p.start();
    expect(adb.liveStreams, 1);
    await p.stop();
    expect(adb.liveStreams, 0);
    expect(adb.killAllCalls, 1);
    expect(p.visible, isFalse);
    // a restart after stop works again
    await p.start();
    expect(adb.liveStreams, 1);
    p.dispose();
    await settle();
    expect(adb.liveStreams, 0);
  });

  for (final (devices, state) in [
    ('List of devices attached\n\n', PhoneState.none),
    ('List of devices attached\nR58N  unauthorized usb:1-1\n', PhoneState.unauthorized),
    ('List of devices attached\nR58N  offline\n', PhoneState.offline),
  ]) {
    test('device state ${state.name}', () async {
      final adb = FakeAdbRunner()..devices = devices;
      final p = phoneFor(adb);
      addTearDown(p.dispose);
      await p.start();
      expect(p.state, state);
      expect(adb.streams, isEmpty);
      expect(adb.calls.where((c) => c.contains('shell')), isEmpty, reason: 'nothing is read from an unready phone');
    });
  }

  test('no adb found', () async {
    final p = phoneFor(FakeAdbRunner(), adbFound: false);
    addTearDown(p.dispose);
    await p.start();
    expect(p.state, PhoneState.noAdb);
  });

  test('unplugging clears the device info and stops logcat', () async {
    final adb = FakeAdbRunner();
    final p = phoneFor(adb);
    addTearDown(p.dispose);
    await p.start();
    adb.devices = 'List of devices attached\n\n';
    await p.tick();
    expect(p.state, PhoneState.none);
    expect(p.pid, isNull);
    expect(p.version, isNull);
    expect(adb.liveStreams, 0);
  });

  test('report: version, device, stats and only error lines', () async {
    final adb = FakeAdbRunner();
    final p = phoneFor(adb);
    addTearDown(p.dispose);
    await p.start();
    adb.streams.single.emit(sample('logcat_threadtime.txt').split('\n'));
    await settle();
    final r = p.report();
    expect(r, contains('App: 0.14.0 (build 34), running (pid 31993)'));
    expect(r, contains('Phone: SM-A525F, Android 14'));
    expect(r, contains('memory PSS 133 MB'));
    expect(r, contains('battery 31.2 C'));
    expect(r, contains('Last 8 error lines:'));
    expect(r, contains('FATAL EXCEPTION: main'));
    expect(r, isNot(contains('GymBuddy 0.14.0 starting')), reason: 'info lines are not in the report');
    expect(r, isNot(contains('OtherTag')));
  });

  test('launch uses am start for GymBuddy only; never screencap, input or logcat -c', () async {
    final adb = FakeAdbRunner();
    final p = phoneFor(adb);
    addTearDown(p.dispose);
    await p.start();
    expect(await p.launchApp(), 'Opening GymBuddy on the phone.');
    expect(adb.calls.map((c) => c.last), contains('am start -n com.gymbuddy.app/com.gymbuddy.gymbuddy.MainActivity'));
    await p.tick();
    final all = [...adb.calls, ...adb.streams.map((s) => s.args)].map((c) => c.join(' ')).join('\n');
    expect(all, isNot(contains('screencap')));
    expect(all, isNot(contains('input ')));
    expect(all, isNot(contains('logcat -c')));
    expect(all, isNot(contains('pm list')));
    for (final s in adb.streams) {
      expect(s.args.any((a) => a.startsWith('--pid=')), isTrue);
    }
    p.clearLines();
    expect(p.lines, isEmpty);
  });

  test('version check runs on the phone through grep (only GymBuddy lines come back)', () async {
    final adb = FakeAdbRunner();
    final p = phoneFor(adb);
    addTearDown(p.dispose);
    await p.start();
    final cmd = adb.calls.firstWhere((c) => c.last.startsWith('dumpsys package')).last;
    expect(cmd, startsWith('dumpsys package com.gymbuddy.app | grep'));
  });
}
