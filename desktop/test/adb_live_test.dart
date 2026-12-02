// Opt-in live check of the REAL adb runner. Reads nothing from a phone: only `adb devices -l` and
// `adb wait-for-device` (blocks with no phone; used to prove stop/killAll leave no adb process).
// Run:  $env:GYMBUDDY_ADB_LIVE='1'; flutter test test/adb_live_test.dart
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/phone.dart';
import 'package:gymbuddy_server_gui/phone_stats.dart';

void main() {
  final adb = findAdb(env: Platform.environment);
  final skip = Platform.environment['GYMBUDDY_ADB_LIVE'] != '1'
      ? 'opt-in (GYMBUDDY_ADB_LIVE=1)'
      : (adb == null ? 'adb not installed' : null);

  test('devices answers and parses', () async {
    final r = ProcessAdbRunner(adb!);
    final res = await r.run(['devices', '-l']);
    expect(res.ok, isTrue, reason: res.stderr);
    // ignore: avoid_print
    print('adb devices: ${parseAdbDevices(res.stdout).map((d) => '${d.serial}=${d.state}').toList()}');
    expect(r.liveCount, 0);
  }, skip: skip);

  test('stream stop and killAll leave no adb client process', () async {
    final r = ProcessAdbRunner(adb!);
    final s = await r.stream(['wait-for-usb-device']);
    expect(r.liveCount, 1);
    await s.stop();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(r.liveCount, 0);
    await r.stream(['wait-for-usb-device']);
    await r.stream(['wait-for-usb-device']);
    expect(r.liveCount, 2);
    final pids = r.livePids;
    await r.killAll();
    expect(r.liveCount, 0);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    for (final pid in pids) {
      final t = await Process.run('tasklist', ['/FI', 'PID eq $pid', '/NH']);
      expect('${t.stdout}', isNot(contains('adb.exe')), reason: 'pid $pid still running');
    }
  }, skip: skip);
}
