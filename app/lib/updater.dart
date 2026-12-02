import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'api.dart';
import 'distribution.dart';
import 'version_policy.dart';

/// Lower-case hex SHA-256 of a file, streamed (APKs can be large).
Future<String> sha256OfFile(File f) async => (await sha256.bind(f.openRead()).first).toString();

/// True when [actual] equals the server's [expected] hex digest.
bool checksumMatches(String actual, String? expected) =>
    expected != null &&
    expected.trim().isNotEmpty &&
    actual.toLowerCase() == expected.trim().toLowerCase();

String formatBytes(int? n) {
  if (n == null || n <= 0) return '';
  if (n < 1024 * 1024) return '${(n / 1024).toStringAsFixed(0)} KB';
  return '${(n / (1024 * 1024)).toStringAsFixed(1)} MB';
}

/// Non-empty trimmed strings from a JSON value that should be a list.
List<String> _strings(Object? v) => v is List
    ? v.whereType<Object>().map((e) => '$e'.trim()).where((e) => e.isNotEmpty).toList()
    : const [];

String? _str(Object? v) => v is String && v.trim().isNotEmpty ? v.trim() : null;

int _int(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;

/// One release's notes (version.json "history", newest first).
class ReleaseNotes {
  const ReleaseNotes(this.version, this.build, this.major, this.minor);
  final String version;
  final int build;
  final List<String> major, minor;

  static ReleaseNotes? tryJson(Object? j) {
    if (j is! Map) return null;
    final b = _int(j['build']);
    if (b <= 0) return null;
    return ReleaseNotes(_str(j['version']) ?? '?', b, _strings(j['major']), _strings(j['minor']));
  }
}

class UpdateInfo {
  const UpdateInfo(
    this.version,
    this.build,
    this.apkUrl,
    this.sha256,
    this.size,
    this.notes, [
    this.major = const [],
    this.minor = const [],
    this.minBuild = 1,
    this.history = const [],
  ]);
  final String version, apkUrl, notes;
  final int build;
  final String? sha256;
  final int? size;
  final List<String> major, minor; // release notes (ADDENDUM B)
  final int minBuild; // oldest build allowed to sync (ADDENDUM H)
  final List<ReleaseNotes> history; // newest first, last 20 releases

  /// Defensive: any field may be missing or of the wrong type.
  factory UpdateInfo.fromJson(Map<String, dynamic> j) {
    final size = j['size'];
    final mb = _int(j['min_build']);
    final h = j['history'];
    return UpdateInfo(
      _str(j['version']) ?? '?',
      _int(j['build']),
      _str(j['apk_url']) ?? '/download/gymbuddy.apk',
      _str(j['sha256']),
      size is num && size > 0 ? size.toInt() : null,
      _str(j['notes']) ?? '',
      _strings(j['major']),
      _strings(j['minor']),
      mb > 0 ? mb : 1,
      h is List ? h.map(ReleaseNotes.tryJson).nonNulls.toList() : const [],
    );
  }

  /// Notes of EVERY release newer than [installed], newest first (from
  /// "history"); without history just this release's major/minor.
  List<ReleaseNotes> releasesSince(int installed) {
    final l = history.where((r) => r.build > installed && r.build <= build).toList()
      ..sort((a, b) => b.build.compareTo(a.build));
    final seen = <int>{};
    l.retainWhere((r) => seen.add(r.build));
    if (l.isEmpty || l.first.build != build) {
      l.insert(0, ReleaseNotes(version, build, major, minor));
    }
    return l;
  }

  /// Notes string is only the fallback when both lists are empty.
  String get fallbackNotes => major.isEmpty && minor.isEmpty ? notes : '';

  String get label => 'v$version+$build${size == null ? '' : ' (${formatBytes(size)})'}';
}

class UpdateCancelled implements Exception {
  @override
  String toString() => 'Download cancelled';
}

/// In-app updater: check /api/version, download with progress, verify
/// SHA-256, then hand the APK to the Android package installer.
class Updater {
  static const _ch = MethodChannel('gymbuddy/installer');

  /// Newer build known to exist on the server (drives banner + Settings).
  static final available = ValueNotifier<UpdateInfo?>(null);

  /// Installed build, known after the first [myBuild] call.
  static int? installed;

  static Future<int> myBuild() async => installed = await Api.appBuild();

  /// Returns the update if the server build is newer than this app's. A
  /// min_build above this build blocks syncing until updated.
  static Future<UpdateInfo?> check({Duration timeout = const Duration(seconds: 10)}) async {
    final info = UpdateInfo.fromJson(await Api.getPublic('/api/version', timeout: timeout));
    final mine = await myBuild();
    if (VersionGate.shouldBlock(mine, info.minBuild)) await VersionGate.block(info.minBuild, mine);
    // Google Play build: the min_build gate still applies (the server refuses old builds),
    // but an APK on the server is never offered: updates come from Google Play.
    if (!Distribution.selfUpdate) return available.value = null;
    final newer = info.build > mine ? info : null;
    available.value = newer;
    return newer;
  }

  /// Silent check on app open: never throws, never blocks.
  static Future<UpdateInfo?> checkQuietly() async {
    try {
      if ((await Api.serverUrl()).isEmpty) return null;
      return await check(timeout: const Duration(seconds: 3));
    } catch (_) {
      return null;
    }
  }

  static bool _cancel = false;
  static void cancel() => _cancel = true;

  /// Downloads into the app cache dir (or [dir]: the background updater has
  /// no activity channel) and verifies the checksum. Reuses an already
  /// verified file. Throws with a user-facing message on failure.
  static Future<File> download(
    UpdateInfo u,
    void Function(int got, int? total) onProgress, {
    Directory? dir,
  }) async {
    if (!Distribution.selfUpdate) throw Exception('Updates come from Google Play');
    if (u.sha256 == null || u.sha256!.trim().isEmpty) {
      throw Exception('Server did not provide a checksum - update aborted');
    }
    _cancel = false;
    dir ??= Directory(await _ch.invokeMethod<String>('cacheDir') ?? '');
    if (!await dir.exists()) await dir.create(recursive: true);
    final file = File('${dir.path}/gymbuddy-${u.build}.apk');
    if (await file.exists() && checksumMatches(await sha256OfFile(file), u.sha256)) return file;
    await for (final old in dir.list()) {
      if (old is File) await old.delete(); // stale or partial downloads
    }
    final client = http.Client();
    final sink = file.openWrite();
    try {
      final res = await client
          .send(http.Request('GET', await Api.uri(u.apkUrl))..headers.addAll(await Api.headers()))
          .timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) throw Exception('Download failed (HTTP ${res.statusCode})');
      final total = res.contentLength ?? u.size;
      var got = 0;
      await for (final chunk in res.stream.timeout(const Duration(seconds: 30))) {
        if (_cancel) throw UpdateCancelled();
        sink.add(chunk);
        got += chunk.length;
        onProgress(got, total);
      }
      await sink.close();
    } catch (e) {
      await sink.close().catchError((_) {});
      if (await file.exists()) await file.delete();
      if (e is TimeoutException) throw Exception('Download timed out - check the Wi-Fi');
      rethrow;
    } finally {
      client.close();
    }
    if (!checksumMatches(await sha256OfFile(file), u.sha256)) {
      await file.delete();
      throw Exception('Checksum mismatch - the download was corrupted. Try again.');
    }
    return file;
  }

  /// Whether Android lets Gym Buddy install apps ("unknown sources").
  static Future<bool> canInstall() async => await _ch.invokeMethod<bool>('canInstall') ?? false;

  /// Opens Settings > Install unknown apps > Gym Buddy.
  static Future<void> openInstallSettings() => _ch.invokeMethod('openInstallSettings');

  static Future<void> install(File apk) async {
    if (!Distribution.selfUpdate) throw Exception('Updates come from Google Play');
    await _ch.invokeMethod('install', {'path': apk.path});
  }
}
