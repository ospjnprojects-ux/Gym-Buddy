import 'dart:async';
import 'dart:io';

import 'package:gymbuddy_server_gui/phone.dart';
import 'package:gymbuddy_server_gui/phone_stats.dart';

String sample(String name) => File('test/samples/$name').readAsStringSync();

/// One recorded `adb shell <sampleScript>` answer for pid [pid] (empty = GymBuddy not running).
String sampleBundle(String pid) => [
  '$pid\n',
  pid.isEmpty ? '' : sample('top_threads.txt'),
  pid.isEmpty ? '' : sample('dumpsys_meminfo_app.txt').replaceAll('31993', pid),
  sample('proc_meminfo.txt'),
  sample('dumpsys_battery.txt'),
  sample('proc_stat.txt'),
].join('$sampleMarker\n');

/// Stand-in for adb.exe: answers from fields, records every call and every logcat stream.
class FakeAdbRunner implements AdbRunner {
  String devices = 'List of devices attached\nZY22H8XQ  device usb:1-2 product:a52q model:SM_A525F device:a52q\n';
  String pid = '31993';
  bool installed = true;
  final List<List<String>> calls = [];
  final List<FakeLogcat> streams = [];
  int killAllCalls = 0;

  int get liveStreams => streams.where((s) => !s.stopped).length;

  @override
  Future<AdbResult> run(List<String> args, {Duration timeout = const Duration(seconds: 8)}) async {
    calls.add(args);
    if (args.first == 'devices') return AdbResult(0, devices);
    final cmd = args.last;
    if (cmd.startsWith('getprop')) return const AdbResult(0, 'SM-A525F\r\n14\r\n');
    if (cmd.startsWith('dumpsys package')) {
      return AdbResult(installed ? 0 : 1, installed ? '    versionCode=34 minSdk=24\n    versionName=0.14.0\n' : '');
    }
    if (cmd == sampleScript) return AdbResult(0, sampleBundle(pid));
    if (cmd.startsWith('am start')) return const AdbResult(0, 'Starting: Intent { cmp=com.gymbuddy.app/... }');
    return const AdbResult(1, '', 'unexpected');
  }

  @override
  Future<AdbStream> stream(List<String> args) async {
    final s = FakeLogcat(args);
    streams.add(s);
    return AdbStream(s.controller.stream, s.stop);
  }

  @override
  Future<void> killAll() async {
    killAllCalls++;
    for (final s in streams) {
      await s.stop();
    }
  }
}

class FakeLogcat {
  final List<String> args;
  final controller = StreamController<String>();
  bool stopped = false;
  FakeLogcat(this.args);

  void emit(Iterable<String> lines) {
    for (final l in lines) {
      if (!stopped) controller.add(l);
    }
  }

  Future<void> stop() async {
    if (stopped) return;
    stopped = true;
    await controller.close();
  }
}

PhoneController fakePhone(FakeAdbRunner adb, {bool adbFound = true}) => PhoneController(
  runnerFor: (_) => adb,
  locateAdb: () => adbFound ? defaultAdbPath : null,
  sampleEvery: const Duration(seconds: 3),
);
