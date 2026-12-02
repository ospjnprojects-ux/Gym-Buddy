// Pure-Dart parsers for adb output on the Phone (USB) tab (CONTRACT ADDENDUM L1): `adb devices -l`,
// `top -H -b -n 1 -p <pid>`, /proc/meminfo, /proc/stat, `dumpsys battery`, `dumpsys meminfo <pkg>`
// and the package version lines. No I/O here.
//
// PRIVACY LAW: per-process numbers are read for GymBuddy's pid/package only (rows of anything else
// are skipped by the parser); whole-phone values are plain totals.
import 'logcat.dart' show gymBuddyPackage;

// ------------------------------------------------------------------ devices
enum PhoneState { noAdb, none, unauthorized, offline, connected }

class AdbDevice {
  final String serial, state, model;
  const AdbDevice(this.serial, this.state, {this.model = ''});

  PhoneState get phoneState => switch (state) {
    'device' => PhoneState.connected,
    'unauthorized' => PhoneState.unauthorized,
    _ => PhoneState.offline, // offline, connecting, authorizing, recovery, ...
  };
}

/// Lines after "List of devices attached": "R58N12ABC  device product:x model:SM_A525F device:a52q".
List<AdbDevice> parseAdbDevices(String out) {
  final devices = <AdbDevice>[];
  for (final raw in out.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('List of devices') || line.startsWith('*') || line.startsWith('adb')) continue;
    final parts = line.split(RegExp(r'\s+'));
    if (parts.length < 2) continue;
    var model = '';
    for (final p in parts.skip(2)) {
      if (p.startsWith('model:')) model = p.substring(6).replaceAll('_', ' ');
    }
    devices.add(AdbDevice(parts[0], parts[1], model: model));
  }
  return devices;
}

/// The device to use: the first ready one, else the first one at all (so its problem is shown).
AdbDevice? pickDevice(List<AdbDevice> ds) {
  for (final d in ds) {
    if (d.phoneState == PhoneState.connected) return d;
  }
  return ds.isEmpty ? null : ds.first;
}

// ---------------------------------------------------------------------- top
/// Whole-phone CPU from the top header ("800%cpu  19%user ... 728%idle") plus GymBuddy's threads.
class TopSample {
  /// Capacity in percent: 100 per core (800 = 8 cores).
  final int totalCpu, idleCpu;
  final double appCpu; // sum of GymBuddy's threads, in top's own scale (100 = one core)
  final int threads;
  final double? appResMb;
  const TopSample({this.totalCpu = 0, this.idleCpu = 0, this.appCpu = 0, this.threads = 0, this.appResMb});

  /// Phone CPU idle in percent of all cores, null when the header was missing.
  double? get idlePct => totalCpu <= 0 ? null : 100 * idleCpu / totalCpu;

  /// GymBuddy's share of the whole phone (0..100).
  double? get appPctOfPhone => totalCpu <= 0 ? null : 100 * appCpu / totalCpu;
}

/// "189M" / "15G" / "98304" (KB) / "1.2g" -> megabytes.
double? parseTopSize(String s) {
  final m = RegExp(r'^([\d.]+)([KkMmGgTt]?)$').firstMatch(s.trim());
  if (m == null) return null;
  final v = double.tryParse(m.group(1)!);
  if (v == null) return null;
  return switch (m.group(2)!.toUpperCase()) {
    'G' => v * 1024,
    'T' => v * 1024 * 1024,
    'M' => v,
    _ => v / 1024, // K or no suffix = KB
  };
}

/// Parses toybox `top -H -b -n 1 -p <pid>`. Rows that are not GymBuddy's (other PID, other process
/// name) are skipped, so nothing else can leak even if the -p filter was ignored by the phone.
TopSample parseTop(String out, {required int pid, String package = gymBuddyPackage}) {
  var total = 0, idle = 0;
  List<String>? cols;
  var cpu = 0.0, threads = 0;
  double? res;
  for (final raw in out.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (cols == null && RegExp(r'^\d+%cpu\b').hasMatch(line)) {
      for (final m in RegExp(r'(\d+)%(\w+)').allMatches(line)) {
        final v = int.parse(m.group(1)!);
        if (m.group(2) == 'cpu') total = v;
        if (m.group(2) == 'idle') idle = v;
      }
      continue;
    }
    if (cols == null) {
      if (line.contains('%CPU') && (line.startsWith('TID') || line.startsWith('PID'))) {
        cols = line.replaceAll('[', ' ').replaceAll(']', ' ').split(RegExp(r'\s+'));
      }
      continue;
    }
    final f = line.split(RegExp(r'\s+'));
    final pidCol = cols.indexOf('PID'), procCol = cols.indexOf('PROCESS');
    final cpuCol = cols.indexOf('%CPU'), resCol = cols.indexOf('RES');
    if (cpuCol < 0 || f.length < cols.length) continue;
    if (pidCol >= 0 && int.tryParse(f[pidCol]) != pid) continue;
    // PROCESS is the last column; THREAD before it may contain spaces ("Signal Catcher").
    if (procCol >= 0) {
      final name = f.last;
      if (name != package && !(name.length >= 12 && package.startsWith(name))) continue;
    } else if (pidCol < 0) {
      continue; // no way to tell whose row this is
    }
    final c = double.tryParse(f[cpuCol]);
    if (c == null) continue;
    cpu += c;
    threads++;
    if (resCol >= 0) res ??= parseTopSize(f[resCol]);
  }
  return TopSample(totalCpu: total, idleCpu: idle, appCpu: cpu, threads: threads, appResMb: res);
}

// ------------------------------------------------------------------ meminfo
class PhoneMemory {
  final int totalKb, availableKb, swapTotalKb, swapFreeKb;
  const PhoneMemory({this.totalKb = 0, this.availableKb = 0, this.swapTotalKb = 0, this.swapFreeKb = 0});
  int get swapUsedKb => swapTotalKb - swapFreeKb;
}

/// /proc/meminfo ("MemAvailable:    1534212 kB"). Free memory = MemAvailable (MemFree on old kernels).
PhoneMemory parseMeminfo(String out) {
  final v = <String, int>{};
  for (final m in RegExp(r'^(\w+):\s+(\d+)', multiLine: true).allMatches(out)) {
    v[m.group(1)!] = int.parse(m.group(2)!);
  }
  return PhoneMemory(
    totalKb: v['MemTotal'] ?? 0,
    availableKb: v['MemAvailable'] ?? v['MemFree'] ?? 0,
    swapTotalKb: v['SwapTotal'] ?? 0,
    swapFreeKb: v['SwapFree'] ?? 0,
  );
}

// ---------------------------------------------------------------- /proc/stat
/// First line of /proc/stat ("cpu  2255 34 2290 22625563 6290 127 456 0 0 0"); idle includes iowait.
class CpuTimes {
  final int busy, idle;
  const CpuTimes(this.busy, this.idle);

  /// Idle percent between two samples (null when no time passed).
  static double? idleBetween(CpuTimes a, CpuTimes b) {
    final di = b.idle - a.idle, dt = di + (b.busy - a.busy);
    return dt <= 0 ? null : 100 * di / dt;
  }
}

CpuTimes? parseProcStat(String out) {
  for (final line in out.split('\n')) {
    final f = line.trim().split(RegExp(r'\s+'));
    if (f.isEmpty || f.first != 'cpu') continue;
    final n = f.skip(1).map((s) => int.tryParse(s) ?? 0).toList();
    if (n.length < 4) return null;
    final idle = n[3] + (n.length > 4 ? n[4] : 0);
    final all = n.take(8).fold(0, (a, b) => a + b); // guest time is already inside user
    return CpuTimes(all - idle, idle);
  }
  return null;
}

// ------------------------------------------------------------------ battery
class BatteryInfo {
  final int? level;
  final double? temperatureC;
  final String status; // charging | discharging | full | not charging | unknown
  final bool plugged;
  const BatteryInfo({this.level, this.temperatureC, this.status = 'unknown', this.plugged = false});
}

/// `dumpsys battery` ("  temperature: 312" = 31.2 C, "  status: 2", "  USB powered: true").
BatteryInfo parseBattery(String out) {
  final v = <String, String>{};
  for (final m in RegExp(r'^\s*([A-Za-z][\w ]*?):\s*(.*?)\s*$', multiLine: true).allMatches(out)) {
    v.putIfAbsent(m.group(1)!.toLowerCase(), () => m.group(2)!);
  }
  final t = int.tryParse(v['temperature'] ?? '');
  final plugged = ['ac powered', 'usb powered', 'wireless powered', 'dock powered'].any((k) => v[k] == 'true');
  return BatteryInfo(
    level: int.tryParse(v['level'] ?? ''),
    temperatureC: t == null ? null : t / 10,
    status: switch (v['status']) {
      '2' => 'charging',
      '3' => 'discharging',
      '4' => 'not charging',
      '5' => 'full',
      _ => 'unknown',
    },
    plugged: plugged,
  );
}

// ------------------------------------------------------------ app meminfo
class AppMemory {
  final int pid, pssKb;
  final int? rssKb;
  const AppMemory({required this.pid, required this.pssKb, this.rssKb});
}

/// `dumpsys meminfo com.gymbuddy.app`. Null when the app is not running or the header is someone else's.
AppMemory? parseAppMeminfo(String out, {String package = gymBuddyPackage}) {
  final head = RegExp(r'\*\* MEMINFO in pid (\d+) \[([^\]]+)\] \*\*').firstMatch(out);
  if (head == null || head.group(2) != package) return null;
  final pid = int.parse(head.group(1)!);
  int? pss = _kb(RegExp(r'TOTAL PSS:\s+(\d+)').firstMatch(out));
  final rss = _kb(RegExp(r'TOTAL RSS:\s+(\d+)').firstMatch(out));
  pss ??= _kb(RegExp(r'^\s*TOTAL\s+(\d+)', multiLine: true).firstMatch(out)); // older table-only layout
  if (pss == null) return null;
  return AppMemory(pid: pid, pssKb: pss, rssKb: rss);
}

int? _kb(RegExpMatch? m) => m == null ? null : int.tryParse(m.group(1)!);

// ------------------------------------------------------------------ version
class AppVersion {
  final String name;
  final int? code;
  final String lastUpdate;
  const AppVersion(this.name, {this.code, this.lastUpdate = ''});
  @override
  String toString() => code == null ? name : '$name (build $code)';
}

/// The first "versionCode=34 minSdk=24 targetSdk=35" / "versionName=0.14.0" pair. Null = not installed.
AppVersion? parsePackageVersion(String out) {
  final name = RegExp(r'versionName=(\S+)').firstMatch(out)?.group(1);
  if (name == null) return null;
  final code = int.tryParse(RegExp(r'versionCode=(\d+)').firstMatch(out)?.group(1) ?? '');
  final upd = RegExp(r'lastUpdateTime=(.+)').firstMatch(out)?.group(1)?.trim() ?? '';
  return AppVersion(name, code: code, lastUpdate: upd);
}

/// `pidof -s com.gymbuddy.app` -> first pid, null when not running.
int? parsePidof(String out) {
  final m = RegExp(r'\d+').firstMatch(out.trim());
  return m == null ? null : int.tryParse(m.group(0)!);
}

// ------------------------------------------------------------ sample bundle
/// Section marker printed between commands of one `adb shell` call (one process per sample).
const sampleMarker = '@@GB@@';

/// The shell script run every 3 s. Per-process commands only target GymBuddy's own pid / package.
const sampleScript =
    'P=\$(pidof -s $gymBuddyPackage); echo "\$P"; echo $sampleMarker; '
    '[ -n "\$P" ] && top -H -b -n 1 -p \$P; echo $sampleMarker; '
    '[ -n "\$P" ] && dumpsys meminfo $gymBuddyPackage; echo $sampleMarker; '
    'cat /proc/meminfo; echo $sampleMarker; '
    'dumpsys battery; echo $sampleMarker; '
    'head -n 1 /proc/stat';

/// Everything one sample tells us. App fields are null when GymBuddy is not running.
class PhoneSample {
  final int? pid;
  final TopSample? top;
  final AppMemory? appMemory;
  final PhoneMemory memory;
  final BatteryInfo battery;
  final CpuTimes? cpu;
  const PhoneSample({
    this.pid,
    this.top,
    this.appMemory,
    this.memory = const PhoneMemory(),
    this.battery = const BatteryInfo(),
    this.cpu,
  });
}

PhoneSample parseSample(String out) {
  final s = out.replaceAll('\r', '').split(sampleMarker);
  String part(int i) => i < s.length ? s[i] : '';
  final pid = parsePidof(part(0));
  final app = pid == null ? null : parseAppMeminfo(part(2));
  return PhoneSample(
    pid: pid,
    top: pid == null ? null : parseTop(part(1), pid: pid),
    appMemory: app != null && app.pid == pid ? app : null,
    memory: parseMeminfo(part(3)),
    battery: parseBattery(part(4)),
    cpu: parseProcStat(part(5)),
  );
}
