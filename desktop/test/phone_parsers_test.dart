// Pure parsers of the Phone (USB) tab, fed with recorded adb output from test/samples.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/logcat.dart';
import 'package:gymbuddy_server_gui/phone.dart';
import 'package:gymbuddy_server_gui/phone_stats.dart';

String sample(String name) => File('test/samples/$name').readAsStringSync();

void main() {
  group('logcat threadtime', () {
    test('parses the real line shape from this phone', () {
      final l = parseLogcatLine('11-01 21:27:18.176 31993 32020 E gralloc4: ERROR: Format allocation info not found')!;
      expect(l.date, '11-01');
      expect(l.time, '21:27:18.176');
      expect(l.pid, 31993);
      expect(l.tid, 32020);
      expect(l.level, 'E');
      expect(l.tag, 'gralloc4');
      expect(l.message, 'ERROR: Format allocation info not found'); // colons inside the message survive
      expect(l.isError, isTrue);
    });

    test('padded tags, empty messages, CRLF and separators', () {
      expect(parseLogcatLine('11-01 21:27:18.390 31993 32005 I flutter : GymBuddy 0.14.0 starting')!.tag, 'flutter');
      final empty = parseLogcatLine('11-01 21:27:21.302 31993 31993 V empty-tag:\r')!;
      expect(empty.tag, 'empty-tag');
      expect(empty.message, '');
      expect(parseLogcatLine('--------- beginning of crash'), isNull);
      expect(parseLogcatLine(''), isNull);
      expect(parseLogcatLine('garbage line'), isNull);
    });

    test('toLine keeps the logcat layout', () {
      const raw = '11-01 21:27:19.010 31993 32005 W flutter: [vault] upload slow: 4.2 s';
      expect(parseLogcatLine(raw)!.toLine(), raw);
    });

    test('PRIVACY: only confirmed GymBuddy pids pass, other processes never do', () {
      final f = LogcatPrivacyFilter();
      final raw = sample('logcat_threadtime.txt').split('\n');
      expect(raw.map(f.accept).whereType<LogcatLine>(), isEmpty, reason: 'nothing before pidof confirms a pid');
      f.allow(31993);
      final kept = raw.map(f.accept).whereType<LogcatLine>().toList();
      expect(kept, hasLength(17));
      expect(kept.every((l) => l.pid == 31993), isTrue);
      expect(kept.any((l) => l.tag == 'ActivityManager' || l.tag == 'OtherTag'), isFalse);
      expect(kept.map((l) => l.message).join(), isNot(contains('some other process')));
      f.allow(0); // never a real pid
      expect(f.pids, {31993});
    });

    test('known noise and the view filters', () {
      final f = LogcatPrivacyFilter()..allow(31993);
      final all = sample('logcat_threadtime.txt').split('\n').map(f.accept).whereType<LogcatLine>().toList();
      final noise = all.where(isKnownNoise).map((l) => l.tag).toList();
      expect(noise, ['vendor.perf', 'gralloc4', 'gralloc4', 'AHardwareBuffer']);
      expect(const LogcatView().apply(all), hasLength(all.length - 4));
      expect(const LogcatView(hideNoise: false).apply(all), hasLength(all.length));
      final errs = const LogcatView(errorsOnly: true).apply(all);
      expect(errs.map((l) => l.level).toSet(), {'E', 'F'});
      expect(errs, hasLength(6));
      expect(const LogcatView(minLevel: 'W').apply(all).every((l) => logcatLevelRank(l.level) >= 3), isTrue);
      expect(const LogcatView(search: 'SOCKETEXCEPTION').apply(all), hasLength(1));
      expect(const LogcatView(search: 'androidruntime').apply(all), hasLength(3)); // tag search
    });
  });

  group('top -H -b -n 1 -p <pid>', () {
    test('header totals and only GymBuddy threads', () {
      final t = parseTop(sample('top_threads.txt'), pid: 31993);
      expect(t.totalCpu, 800);
      expect(t.idleCpu, 728);
      expect(t.idlePct, closeTo(91.0, 0.01));
      expect(t.threads, 6, reason: 'the com.example.other row is skipped');
      expect(t.appCpu, closeTo(11.2, 0.001));
      expect(t.appPctOfPhone, closeTo(1.4, 0.001));
      expect(t.appResMb, 189);
    });

    test('the bare header line from this phone', () {
      final t = parseTop('800%cpu  19%user   0%nice  44%sys 728%idle   0%iow   6%irq   3%sirq   0%host\n', pid: 1);
      expect(t.idlePct, closeTo(91.0, 0.01));
      expect(t.threads, 0);
    });

    test('a PID column is checked too', () {
      const out =
          '400%cpu 300%idle\n  PID USER  PR NI VIRT RES SHR S %CPU %MEM TIME+ ARGS\n'
          '  77 u0_a1 10 0 1G 10M 5M S 50.0 1.0 0:01 x\n  88 u0_a2 10 0 1G 10M 5M S 20.0 1.0 0:01 y\n';
      final t = parseTop(out, pid: 88);
      expect(t.threads, 1);
      expect(t.appCpu, 20);
    });

    test('sizes', () {
      expect(parseTopSize('189M'), 189);
      expect(parseTopSize('15G'), 15 * 1024);
      expect(parseTopSize('2048'), 2);
      expect(parseTopSize('1.5g'), 1536);
      expect(parseTopSize('?'), isNull);
    });

    test('empty output', () {
      final t = parseTop('', pid: 5);
      expect(t.idlePct, isNull);
      expect(t.appPctOfPhone, isNull);
    });
  });

  test('/proc/meminfo', () {
    final m = parseMeminfo(sample('proc_meminfo.txt'));
    expect(m.totalKb, 7612088);
    expect(m.availableKb, 2534212);
    expect(m.swapTotalKb, 4194300);
    expect(m.swapUsedKb, 4194300 - 2637016);
    expect(parseMeminfo('MemTotal: 100 kB\nMemFree: 40 kB\n').availableKb, 40, reason: 'old kernels: MemFree');
  });

  test('/proc/stat idle between two samples', () {
    final a = parseProcStat(sample('proc_stat.txt'))!;
    expect(a.idle, 22625563 + 6290);
    final b = parseProcStat('cpu  2255442 34012 2290218 22626363 6290 127456 45678 0 0 0')!;
    expect(CpuTimes.idleBetween(a, b), closeTo(80.0, 0.01));
    expect(CpuTimes.idleBetween(a, a), isNull);
    expect(parseProcStat('intr 1 2 3'), isNull);
  });

  test('dumpsys battery', () {
    final b = parseBattery(sample('dumpsys_battery.txt'));
    expect(b.temperatureC, closeTo(31.2, 0.001));
    expect(b.level, 78);
    expect(b.status, 'charging');
    expect(b.plugged, isTrue);
    expect(parseBattery('').temperatureC, isNull);
  });

  group('dumpsys meminfo com.gymbuddy.app', () {
    test('summary PSS / RSS', () {
      final m = parseAppMeminfo(sample('dumpsys_meminfo_app.txt'))!;
      expect(m.pid, 31993);
      expect(m.pssKb, 136606);
      expect(m.rssKb, 239728);
    });

    test('older table-only layout falls back to the TOTAL row', () {
      const old =
          '** MEMINFO in pid 500 [com.gymbuddy.app] **\n   Native Heap  100 90\n        TOTAL    54321    40000\n';
      final m = parseAppMeminfo(old)!;
      expect(m.pssKb, 54321);
      expect(m.rssKb, isNull);
    });

    test('not running, or another package, gives nothing', () {
      expect(parseAppMeminfo('No process found for: com.gymbuddy.app'), isNull);
      expect(parseAppMeminfo('** MEMINFO in pid 9 [com.example.other] **\n TOTAL PSS: 5'), isNull);
    });
  });

  test('adb devices -l states', () {
    final ds = parseAdbDevices(
      '* daemon not running; starting now at tcp:5037\n* daemon started successfully\n'
      'List of devices attached\r\n'
      'R58N12ABCD             unauthorized usb:1-1 transport_id:3\r\n'
      'emulator-5554          offline transport_id:1\r\n'
      'ZY22H8XQ  device usb:1-2 product:a52qnsxx model:SM_A525F device:a52q transport_id:4\r\n\r\n',
    );
    expect(ds.map((d) => d.phoneState), [PhoneState.unauthorized, PhoneState.offline, PhoneState.connected]);
    expect(pickDevice(ds)!.serial, 'ZY22H8XQ');
    expect(pickDevice(ds)!.model, 'SM A525F');
    expect(pickDevice(ds.take(1).toList())!.phoneState, PhoneState.unauthorized);
    expect(pickDevice(parseAdbDevices('List of devices attached\n\n')), isNull);
  });

  test('package version and pidof', () {
    final v = parsePackageVersion(
      '    versionCode=34 minSdk=24 targetSdk=35\n    versionName=0.14.0\n    lastUpdateTime=2026-11-01 20:11:02\n',
    )!;
    expect(v.name, '0.14.0');
    expect(v.code, 34);
    expect(v.lastUpdate, '2026-11-01 20:11:02');
    expect('$v', '0.14.0 (build 34)');
    expect(parsePackageVersion(''), isNull);
    expect(parsePidof('31993\r\n'), 31993);
    expect(parsePidof('31993 4410'), 31993);
    expect(parsePidof('\n'), isNull);
  });

  test('one sample bundle (running and not running)', () {
    String bundle(String pid, String top, String mem) => [
      '$pid\n',
      top,
      mem,
      sample('proc_meminfo.txt'),
      sample('dumpsys_battery.txt'),
      sample('proc_stat.txt'),
    ].join('$sampleMarker\n');
    final s = parseSample(bundle('31993', sample('top_threads.txt'), sample('dumpsys_meminfo_app.txt')));
    expect(s.pid, 31993);
    expect(s.top!.threads, 6);
    expect(s.appMemory!.pssKb, 136606);
    expect(s.memory.availableKb, 2534212);
    expect(s.battery.temperatureC, closeTo(31.2, 0.001));
    expect(s.cpu, isNotNull);

    final off = parseSample(bundle('', '', ''));
    expect(off.pid, isNull);
    expect(off.top, isNull);
    expect(off.appMemory, isNull);
    expect(off.memory.totalKb, 7612088);

    // meminfo of a different pid than pidof said (app restarted between commands): not used
    final mixed = parseSample(bundle('40000', sample('top_threads.txt'), sample('dumpsys_meminfo_app.txt')));
    expect(mixed.appMemory, isNull);
  });

  test('the sample script only names GymBuddy', () {
    expect(sampleScript, contains('pidof -s com.gymbuddy.app'));
    expect(sampleScript, contains(r'-p $P'));
    expect(sampleScript, isNot(contains('screencap')));
    expect(sampleScript, isNot(contains('input ')));
  });

  test('findAdb order: setting, default path, PATH', () {
    bool Function(String) has(Set<String> s) => s.contains;
    expect(
      findAdb(setting: r'D:\tools\adb.exe', exists: has({r'D:\tools\adb.exe', defaultAdbPath})),
      r'D:\tools\adb.exe',
    );
    expect(findAdb(setting: r'D:\gone\adb.exe', exists: has({defaultAdbPath})), defaultAdbPath);
    expect(
      findAdb(env: {'PATH': r'C:\Windows;C:\sdk\platform-tools\;'}, exists: has({r'C:\sdk\platform-tools\adb.exe'})),
      r'C:\sdk\platform-tools\adb.exe',
    );
    expect(findAdb(env: {'PATH': r'C:\Windows'}, exists: has({})), isNull);
  });
}
