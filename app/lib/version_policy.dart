import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Version policy (ADDENDUM H), client side: the server answers sync with
/// HTTP 426 {"error":"update_required","min_build":N} when this build is
/// too old. The app then blocks with an "Update required" screen and stops
/// syncing; local data is never touched.

/// Fallback build number when the platform can't report it (tests). Keep in
/// sync with pubspec.yaml (0.5.0+8).
const kAppBuild = 11;

/// min_build from a 426 response; null for any other status. A 426 without
/// a usable min_build still blocks (min_build unknown -> 0).
int? updateRequiredMinBuild(int status, String body) {
  if (status != 426) return null;
  try {
    final j = jsonDecode(body);
    final m = j is Map ? j['min_build'] : null;
    if (m is num) return m.toInt();
    if (m is String) return int.tryParse(m) ?? 0;
  } catch (_) {}
  return 0;
}

/// Thrown by authenticated requests answered with 426.
class UpdateRequired implements Exception {
  const UpdateRequired(this.minBuild);
  final int minBuild;
  @override
  String toString() => 'Update required - please update Gym Buddy to sync';
}

class VersionGate {
  static const _key = 'required_min_build';

  /// Non-null = this build must update before syncing (value = min_build).
  static final required = ValueNotifier<int?>(null);

  static bool get blocked => required.value != null;

  /// Server said build [myBuild] is too old: remember it (also across
  /// restarts). Without a usable min_build, any newer build is enough.
  static Future<void> block(int minBuild, int myBuild) async {
    if (minBuild <= myBuild) minBuild = myBuild + 1;
    required.value = minBuild;
    try {
      await (await SharedPreferences.getInstance()).setInt(_key, minBuild);
    } catch (_) {}
  }

  /// On start: stays blocked only while the installed build is still older
  /// than the stored min_build (an update clears it).
  static Future<void> restore(int myBuild) async {
    try {
      final p = await SharedPreferences.getInstance();
      final m = p.getInt(_key);
      if (m == null) return;
      if (shouldBlock(myBuild, m)) {
        required.value = m;
      } else {
        await p.remove(_key);
        required.value = null;
      }
    } catch (_) {}
  }

  static bool shouldBlock(int myBuild, int minBuild) => myBuild < minBuild;
}
