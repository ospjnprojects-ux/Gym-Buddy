/// Native side of the automatic updater (ADDENDUM G1-A), channel
/// 'gymbuddy/autoupdate'. Kotlin: android/app/src/main/kotlin/com/gymbuddy/
/// gymbuddy/UpdateChannel.kt (PackageInstaller session, result receiver,
/// WorkManager background check, the 'Update ready, tap to install'
/// notification). Faked in tests with [FakeAutoUpdateNative].
library;

import 'package:flutter/services.dart';

import '../native/native_common.dart';

/// What kind of network the phone uses right now.
enum NetKind { wifi, ethernet, cellular, none, other }

/// The active network. [vpn] is true for Tailscale and other VPNs; the
/// transports below it decide (Tailscale over mobile data is mobile data).
class NetState {
  const NetState(this.kind, {this.vpn = false, this.metered = false});
  final NetKind kind;
  final bool vpn, metered;

  static const none = NetState(NetKind.none);
  static const wifi = NetState(NetKind.wifi);

  static NetState fromChannel(Object? raw) {
    if (raw is! Map) return none;
    final k = switch (raw['kind']) {
      'wifi' => NetKind.wifi,
      'ethernet' => NetKind.ethernet,
      'cellular' => NetKind.cellular,
      'other' => NetKind.other,
      _ => NetKind.none,
    };
    return NetState(k, vpn: raw['vpn'] == true, metered: raw['metered'] == true);
  }

  @override
  String toString() => '${kind.name}${vpn ? '+vpn' : ''}${metered ? ' metered' : ''}';
}

/// Who installed this app and whether Android may update it without a tap.
class InstallerInfo {
  const InstallerInfo({required this.sdk, this.installer, this.selfInstalled = false, this.canInstall = false});
  final int sdk;

  /// Installer of record ('com.gymbuddy.app' after our first own install).
  final String? installer;
  final bool selfInstalled;

  /// "Install unknown apps" is allowed for Gym Buddy.
  final bool canInstall;

  /// Android 12+ with "Install unknown apps" allowed: Android may then apply
  /// an update of this app without a tap (its own rules: installer of record
  /// or self-update; the first self-install can still ask once).
  bool get silentPossible => sdk >= 31 && canInstall;

  static InstallerInfo fromChannel(Object? raw) {
    if (raw is! Map) return const InstallerInfo(sdk: 0);
    return InstallerInfo(
      sdk: asInt(raw['sdk']) ?? 0,
      installer: raw['installer'] is String ? raw['installer'] as String : null,
      selfInstalled: raw['self'] == true,
      canInstall: raw['can_install'] == true,
    );
  }
}

/// Result of an install session as the receiver stored it.
enum InstallOutcome { none, committed, installing, needsTap, success, failed }

class InstallStatus {
  const InstallStatus(this.outcome, {this.reason = '', this.message = '', this.build = 0, this.at});
  final InstallOutcome outcome;

  /// signature | storage | blocked | aborted | invalid | other (failed only).
  final String reason;
  final String message;
  final int build;
  final DateTime? at;

  static const empty = InstallStatus(InstallOutcome.none);

  static InstallStatus fromChannel(Object? raw) {
    if (raw is! Map) return empty;
    final o = switch (raw['status']) {
      'committed' => InstallOutcome.committed,
      'installing' => InstallOutcome.installing,
      'needs_tap' => InstallOutcome.needsTap,
      'success' => InstallOutcome.success,
      'failed' => InstallOutcome.failed,
      _ => InstallOutcome.none,
    };
    return InstallStatus(
      o,
      reason: '${raw['reason'] ?? ''}',
      message: '${raw['message'] ?? ''}',
      build: asInt(raw['build']) ?? 0,
      at: epochMs(raw['at']),
    );
  }
}

abstract class AutoUpdateNative {
  static AutoUpdateNative? _current;
  static AutoUpdateNative get current => _current ??= PlatformAutoUpdateNative();
  static set current(AutoUpdateNative v) => _current = v;
  static void resetForTests() => _current = null;

  /// Private folder for downloaded APKs (shared with the FileProvider).
  Future<String?> cacheDir();

  Future<NetState> network();

  /// Free bytes where the APK is stored (null = unknown).
  Future<int?> freeBytes();

  Future<InstallerInfo> installer();

  /// Streams [path] into a PackageInstaller session and commits it.
  /// [silent] asks for USER_ACTION_NOT_REQUIRED (Android decides). The
  /// outcome arrives later through [lastStatus]. Throws on failure to start.
  Future<void> commit(String path, {required int build, required bool silent});

  Future<InstallStatus> lastStatus();

  Future<void> clearStatus();

  /// Turns the periodic background check on or off.
  Future<void> schedule({required bool enabled, int hours = 6});
}

class PlatformAutoUpdateNative implements AutoUpdateNative {
  PlatformAutoUpdateNative({MethodChannel? channel}) : _ch = channel ?? const MethodChannel('gymbuddy/autoupdate');
  final MethodChannel _ch;

  @override
  Future<String?> cacheDir() => invokeOr<String?>(_ch, 'cacheDir', null);

  @override
  Future<NetState> network() async {
    try {
      return NetState.fromChannel(await invokeOr<Object?>(_ch, 'network', null));
    } catch (_) {
      return NetState.none;
    }
  }

  @override
  Future<int?> freeBytes() async {
    try {
      return asInt(await invokeOr<Object?>(_ch, 'freeBytes', null));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<InstallerInfo> installer() async {
    try {
      return InstallerInfo.fromChannel(await invokeOr<Object?>(_ch, 'installer', null));
    } catch (_) {
      return const InstallerInfo(sdk: 0);
    }
  }

  @override
  Future<void> commit(String path, {required int build, required bool silent}) =>
      _ch.invokeMethod<void>('commit', {'path': path, 'build': build, 'silent': silent});

  @override
  Future<InstallStatus> lastStatus() async {
    try {
      return InstallStatus.fromChannel(await invokeOr<Object?>(_ch, 'lastStatus', null));
    } catch (_) {
      return InstallStatus.empty;
    }
  }

  @override
  Future<void> clearStatus() => invokeOr<Object?>(_ch, 'clearStatus', null);

  @override
  Future<void> schedule({required bool enabled, int hours = 6}) =>
      invokeOr<Object?>(_ch, 'schedule', null, {'enabled': enabled, 'hours': hours});
}

/// Test double: records commits and schedules, answers what the test sets.
class FakeAutoUpdateNative implements AutoUpdateNative {
  FakeAutoUpdateNative({
    this.dir,
    this.net = NetState.wifi,
    this.free = 4 * 1024 * 1024 * 1024,
    this.info = const InstallerInfo(sdk: 34, installer: 'com.gymbuddy.app', selfInstalled: true, canInstall: true),
  });
  String? dir;
  NetState net;
  int? free;
  InstallerInfo info;
  InstallStatus status = InstallStatus.empty;

  /// Thrown by [commit] when set (e.g. the session could not be opened).
  Object? commitError;

  /// What [commit] turns into (what the Kotlin receiver would store).
  InstallStatus Function(int build, bool silent)? onCommit;

  final commits = <({String path, int build, bool silent})>[];
  final schedules = <({bool enabled, int hours})>[];

  @override
  Future<String?> cacheDir() async => dir;

  @override
  Future<NetState> network() async => net;

  @override
  Future<int?> freeBytes() async => free;

  @override
  Future<InstallerInfo> installer() async => info;

  @override
  Future<void> commit(String path, {required int build, required bool silent}) async {
    if (commitError != null) throw commitError!;
    commits.add((path: path, build: build, silent: silent));
    status = onCommit?.call(build, silent) ??
        InstallStatus(
          silent && info.silentPossible ? InstallOutcome.installing : InstallOutcome.needsTap,
          build: build,
        );
  }

  @override
  Future<InstallStatus> lastStatus() async => status;

  @override
  Future<void> clearStatus() async => status = InstallStatus.empty;

  @override
  Future<void> schedule({required bool enabled, int hours = 6}) async => schedules.add((enabled: enabled, hours: hours));
}
