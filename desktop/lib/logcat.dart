// Pure-Dart logcat parsing for the Phone (USB) tab (CONTRACT ADDENDUM L1). No I/O here.
//
// PRIVACY LAW: only GymBuddy's own lines may ever be shown. [LogcatPrivacyFilter] keeps a line
// only when its pid is one we confirmed as GymBuddy's (pidof com.gymbuddy.app); a line we cannot
// parse has no provable owner and is dropped.

/// The phone app's package (applicationId) and its launcher activity.
const gymBuddyPackage = 'com.gymbuddy.app';
const gymBuddyActivity = '$gymBuddyPackage/com.gymbuddy.gymbuddy.MainActivity';

/// Logcat priorities, lowest first. 'A' (assert) counts as fatal.
const logcatLevels = ['V', 'D', 'I', 'W', 'E', 'F'];

int logcatLevelRank(String l) {
  final i = logcatLevels.indexOf(l == 'A' ? 'F' : l);
  return i < 0 ? 0 : i;
}

String logcatLevelName(String l) => switch (l) {
  'V' => 'Verbose',
  'D' => 'Debug',
  'I' => 'Info',
  'W' => 'Warning',
  'E' => 'Error',
  'F' || 'A' => 'Fatal',
  _ => l,
};

/// One `logcat -v threadtime` line: "11-01 21:27:18.176 31993 32020 E gralloc4: ERROR: ...".
class LogcatLine {
  final String date, time, level, tag, message;
  final int pid, tid;
  const LogcatLine({
    required this.date,
    required this.time,
    required this.pid,
    required this.tid,
    required this.level,
    required this.tag,
    required this.message,
  });

  bool get isError => logcatLevelRank(level) >= logcatLevelRank('E');

  /// Same layout as logcat itself (used for Copy / Export / the phone report).
  String toLine() => '$date $time ${'$pid'.padLeft(5)} ${'$tid'.padLeft(5)} $level $tag: $message';
}

final _threadtime = RegExp(
  r'^(\d\d-\d\d)\s+(\d\d:\d\d:\d\d\.\d+)\s+(\d+)\s+(\d+)\s+([VDIWEFA])\s+(.*?)\s*:(?: (.*)|)$',
);

/// Parses one threadtime line; null for "--------- beginning of main" and anything else.
LogcatLine? parseLogcatLine(String raw) {
  final line = raw.endsWith('\r') ? raw.substring(0, raw.length - 1) : raw;
  final m = _threadtime.firstMatch(line);
  if (m == null) return null;
  return LogcatLine(
    date: m.group(1)!,
    time: m.group(2)!,
    pid: int.parse(m.group(3)!),
    tid: int.parse(m.group(4)!),
    level: m.group(5)!,
    tag: m.group(6)!.trim(),
    message: m.group(7) ?? '',
  );
}

/// Keeps only lines written by a GymBuddy process. Pids are added as pidof confirms them, and old
/// ones stay allowed so a crash's last lines remain visible after the process died.
class LogcatPrivacyFilter {
  final Set<int> _pids = {};
  Set<int> get pids => Set.unmodifiable(_pids);
  void allow(int pid) {
    if (pid > 0) _pids.add(pid);
  }

  /// The parsed line if it belongs to GymBuddy, else null (never shown, never stored).
  LogcatLine? accept(String raw) {
    final l = parseLogcatLine(raw);
    return l != null && _pids.contains(l.pid) ? l : null;
  }
}

/// Repeating system lines written inside our process by the graphics/vendor stack (hidden by default).
bool isKnownNoise(LogcatLine l) {
  final t = l.tag.toLowerCase();
  return t.contains('gralloc') ||
      t.startsWith('ahardwarebuffer') ||
      t.startsWith('vendor.perf') ||
      l.message.startsWith('AHardwareBuffer');
}

/// What the Phone (USB) log shows; pure so the tab and tests agree.
class LogcatView {
  final String minLevel; // one of [logcatLevels]
  final bool errorsOnly, hideNoise;
  final String search;
  const LogcatView({this.minLevel = 'V', this.errorsOnly = false, this.hideNoise = true, this.search = ''});

  bool shows(LogcatLine l) {
    if (errorsOnly && !l.isError) return false;
    if (logcatLevelRank(l.level) < logcatLevelRank(minLevel)) return false;
    if (hideNoise && isKnownNoise(l)) return false;
    final q = search.trim().toLowerCase();
    return q.isEmpty || l.message.toLowerCase().contains(q) || l.tag.toLowerCase().contains(q);
  }

  List<LogcatLine> apply(List<LogcatLine> all) => all.where(shows).toList();
}
