/// Pure rules of the automatic updater (ADDENDUM G1-A item 3). No I/O, no
/// clock of its own: everything is passed in, so every rule is tested.
library;

import 'auto_update_native.dart';

/// Why the updater looked.
enum UpdateTrigger { appStart, periodic, notice, resume, manual }

/// Why nothing was downloaded or installed (null = go on).
enum UpdateSkip {
  /// 'Update automatically' is off.
  off,

  /// No server saved.
  noServer,

  /// The server's build is not newer.
  upToDate,

  /// A workout is running: never download or install during one.
  workout,

  /// Mobile data (or a metered Wi-Fi such as a phone hotspot, or Tailscale
  /// riding on mobile data).
  mobileData,

  /// No network at all.
  offline,

  /// Not enough free space for the download plus the install copy.
  lowStorage,

  /// The server gave no SHA-256: never install unverified.
  noChecksum,

  /// Too many failures for this build; waits until the next try window.
  backoff,

  /// Android refused this build's signature: never retried automatically.
  signature,
}

/// Plain words for the Settings line.
String skipText(UpdateSkip s, {int? needBytes}) => switch (s) {
  UpdateSkip.off => 'Automatic updates are off',
  UpdateSkip.noServer => 'No server connected',
  UpdateSkip.upToDate => 'Up to date',
  UpdateSkip.workout => 'Waiting: a workout is running',
  UpdateSkip.mobileData => 'Waiting for Wi-Fi (never on mobile data)',
  UpdateSkip.offline => 'Waiting for a network',
  UpdateSkip.lowStorage =>
    'Not enough free space${needBytes == null ? '' : ': needs ${(needBytes / (1024 * 1024)).ceil()} MB'}',
  UpdateSkip.noChecksum => 'The server did not give a checksum, so nothing was installed',
  UpdateSkip.backoff => 'The last tries failed; trying again later',
  UpdateSkip.signature => 'Android refused this update: it is signed differently from the app on this phone',
};

/// Wi-Fi or a cable, not metered. A VPN (Tailscale) counts only when the
/// network under it is Wi-Fi: the native side reports the underlying kind
/// and Android's metered flag, which follows the underlying network.
bool networkAllowed(NetState n) => !n.metered && (n.kind == NetKind.wifi || n.kind == NetKind.ethernet);

UpdateSkip? networkSkip(NetState n) => switch (n.kind) {
  NetKind.none => UpdateSkip.offline,
  _ => networkAllowed(n) ? null : UpdateSkip.mobileData,
};

const _mb = 1024 * 1024;

/// Room for the APK (cache) and the copy Android makes while installing,
/// plus a margin. Unknown size: assume 150 MB.
int bytesNeeded(int? apkSize) => apkSize == null || apkSize <= 0 ? 150 * _mb : apkSize * 2 + 50 * _mb;

/// Failures of one build (stored), for the retry rule.
class FailureRecord {
  const FailureRecord({required this.build, required this.count, required this.last, this.reason = ''});
  final int build, count;
  final DateTime last;
  final String reason;

  Map<String, Object?> toJson() => {'build': build, 'count': count, 'last': last.toIso8601String(), 'reason': reason};

  static FailureRecord? fromJson(Object? j) {
    if (j is! Map) return null;
    final b = j['build'], c = j['count'], l = DateTime.tryParse('${j['last']}');
    if (b is! int || c is! int || l == null) return null;
    return FailureRecord(build: b, count: c, last: l, reason: '${j['reason'] ?? ''}');
  }
}

/// Automatic tries per build before waiting a whole day.
const maxTriesPerBuild = 3;
const retryGap = Duration(hours: 6);
const longRetryGap = Duration(hours: 24);

/// Retry rule after failures of [build]: a signature refusal is final (only
/// a manual Update now tries again); otherwise at most [maxTriesPerBuild]
/// tries [retryGap] apart, then one try a day.
UpdateSkip? retrySkip(FailureRecord? f, int build, DateTime now) {
  if (f == null || f.build != build) return null;
  if (f.reason == 'signature') return UpdateSkip.signature;
  final gap = f.count >= maxTriesPerBuild ? longRetryGap : retryGap;
  return now.difference(f.last) < gap ? UpdateSkip.backoff : null;
}

/// Everything the download decision needs.
class DownloadFacts {
  const DownloadFacts({
    required this.enabled,
    required this.manual,
    required this.net,
    required this.workoutRunning,
    required this.freeBytes,
    required this.apkSize,
    required this.hasChecksum,
    required this.build,
    required this.now,
    this.failure,
  });
  final bool enabled, manual, workoutRunning, hasChecksum;
  final NetState net;
  final int? freeBytes, apkSize;
  final int build;
  final DateTime now;
  final FailureRecord? failure;
}

/// Null = download now. A manual 'Update now' ignores the switch and the
/// retry rule, never the checksum, the workout or the mobile-data rules
/// (the manual dialog shows those as messages).
UpdateSkip? downloadSkip(DownloadFacts f) {
  if (!f.enabled && !f.manual) return UpdateSkip.off;
  if (!f.hasChecksum) return UpdateSkip.noChecksum;
  if (f.workoutRunning) return UpdateSkip.workout;
  final n = networkSkip(f.net);
  if (n != null) return n;
  if (f.freeBytes != null && f.freeBytes! < bytesNeeded(f.apkSize)) return UpdateSkip.lowStorage;
  if (!f.manual) return retrySkip(f.failure, f.build, f.now);
  return null;
}

/// What to do with a verified APK.
enum InstallPlan {
  /// Commit the session now, asking Android for no confirmation.
  silentNow,

  /// Keep it ready: the app is on screen (a silent install would close it
  /// under the user's thumb). It is installed when the app goes to the
  /// background, or now when the user taps Install.
  whenInBackground,

  /// A workout is running: wait.
  waitWorkout,
}

InstallPlan installPlan({required bool foreground, required bool workoutRunning, required bool userAsked}) {
  if (workoutRunning) return InstallPlan.waitWorkout;
  if (userAsked || !foreground) return InstallPlan.silentNow;
  return InstallPlan.whenInBackground;
}

/// A session committed for the same build less than this ago is not
/// committed again automatically (no pile of sessions / notifications).
const recommitGap = Duration(hours: 6);

bool shouldRecommit({required int build, required int? lastBuild, required DateTime? lastAt, required DateTime now}) =>
    lastBuild != build || lastAt == null || now.difference(lastAt) >= recommitGap;

/// Server notice (the version endpoint and the sync answer): newer build or
/// a min_build above this build means 'look now'.
bool noticeSaysLook({required int installed, int? latestBuild, int? minBuild}) =>
    (latestBuild != null && latestBuild > installed) || (minBuild != null && minBuild > installed);

/// Reads the notice from a server answer: top-level `app_build` /
/// `min_build`, or an `app` map {build, min_build} (sync handshake), or the
/// version endpoint's own `build` / `min_build`.
({int? build, int? minBuild}) readNotice(Map<String, dynamic> j) {
  int? n(Object? v) => v is num ? v.toInt() : (v is String ? int.tryParse(v) : null);
  final app = j['app'];
  if (app is Map) return (build: n(app['build']), minBuild: n(app['min_build']));
  return (build: n(j['app_build']), minBuild: n(j['min_build']));
}
