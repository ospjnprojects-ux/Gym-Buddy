import 'dart:convert';

import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'auth.dart';
import 'auto_update/auto_update.dart' show AutoUpdate;
import 'day_marks.dart';
import 'db.dart';
import 'exercise_def.dart';
import 'machine.dart';
import 'feedback_model.dart';
import 'food_model.dart';
import 'media_store.dart';
import 'product_store.dart';
import 'server_addresses.dart';
import 'server_target.dart';
import 'sync_permissions.dart';
import 'vault_ui/vault_holder.dart' show vaultedOldCategoriesNow;
import 'vault_ui/vault_native.dart' show VaultNative;
import 'version_policy.dart';
import 'workout_db.dart';
import 'workout_model.dart';

const _kDeviceId = 'device_id';
const _timeout = Duration(seconds: 10);

/// Normalizes user input like "192.168.1.5:8000/" to "http://192.168.1.5:8000".
String normalizeUrl(String raw) {
  var u = raw.trim();
  if (u.isEmpty) return u;
  if (!u.startsWith('http://') && !u.startsWith('https://')) u = 'http://$u';
  while (u.endsWith('/')) {
    u = u.substring(0, u.length - 1);
  }
  return u;
}

/// The server answered with a non-200 status. Messages never contain secrets.
class ApiError implements Exception {
  ApiError(this.status, this.message, {this.code});
  final int status;
  final String message;

  /// Machine code from the server's {"error": "..."} JSON (invite_required...).
  final String? code;
  @override
  String toString() => message;
}

/// Fallback when the platform can't report the version (tests). Keep in
/// sync with pubspec.yaml.
const kAppVersion = '0.11.0';

/// Identification headers sent with EVERY request (ADDENDUM D; the build
/// number since ADDENDUM H). Nothing else about the device is sent.
Map<String, String> identHeaders(String version, String deviceId, [int? build]) => {
  'User-Agent': 'GymBuddy/${version.trim().isEmpty ? kAppVersion : version.trim()} Android',
  'X-GymBuddy-Device': deviceId,
  if (build != null) 'X-GymBuddy-Build': '$build',
};

/// Server error codes of ADDENDUM U.
const kInviteRequired = 'invite_required';

/// Error JSON -> machine code ({"error": "invite_required"} or
/// {"error": {"code": ...}}), null when absent.
String? errorCodeOf(String body) {
  try {
    final j = jsonDecode(body);
    if (j is Map) {
      final e = j['error'] ?? j['code'];
      if (e is String && e.isNotEmpty) return e.toLowerCase();
      if (e is Map && e['code'] is String) return (e['code'] as String).toLowerCase();
    }
  } catch (_) {}
  return null;
}

/// Human error for a failed login/register answer. Never echoes raw server text
/// except the short "detail" of an unknown error.
ApiError authFailure(int status, String body, {required bool register}) {
  final code = errorCodeOf(body);
  String? msg;
  switch (code) {
    case 'invite_required':
      msg = 'This server needs an invite code to create an account. Enter the code from the server owner.';
    case 'invite_invalid' || 'invalid_invite' || 'invite_used' || 'invite_expired' || 'bad_invite':
      msg = 'That invite code does not work (wrong, already used or expired). Ask the server owner for a new one.';
    case 'registration_closed':
      msg = 'Registration is closed on this server. Ask the server owner to create your account.';
    case 'rate_limited' || 'too_many_requests':
      msg = 'Too many attempts, try later.';
  }
  msg ??= switch (status) {
    401 => 'Wrong username or password',
    409 => 'Username already taken',
    429 => 'Too many attempts, try later.',
    _ => null,
  };
  if (msg == null) {
    var d = 'HTTP $status';
    try {
      final j = jsonDecode(body);
      if (j is Map && j['detail'] is String) d = j['detail'] as String;
    } catch (_) {}
    msg = d;
  }
  return ApiError(status, msg, code: code);
}

/// What the server answered to POST /api/me/delete-account (numbers only).
class AccountDeleteResult {
  const AccountDeleteResult({this.rows = 0, this.files = 0, this.backupsCleaned = 0, this.backupsFailed = 0});
  final int rows, files, backupsCleaned, backupsFailed;

  factory AccountDeleteResult.fromJson(Map<String, dynamic> j) {
    int sum(Object? m) => m is Map ? m.values.whereType<num>().fold(0, (a, b) => a + b.toInt()) : 0;
    final b = j['backups'];
    int n(String k) => b is Map && b[k] is num ? (b[k] as num).toInt() : 0;
    return AccountDeleteResult(
      rows: sum(j['deleted']),
      files: sum(j['files']),
      backupsCleaned: n('cleaned'),
      backupsFailed: n('failed'),
    );
  }
}

/// Plain-language error for a refused POST /api/me/delete-account. Codes:
/// wrong_password, rate_limited, gone (401: account already deleted or this
/// phone is signed out), old_server (404), update_required never happens
/// (the route is not behind the update gate).
ApiError deleteAccountFailure(int status, String body) {
  final code = errorCodeOf(body);
  if (code == 'wrong_password' || status == 403) {
    return ApiError(status, 'That password is not correct. Nothing was deleted.', code: 'wrong_password');
  }
  if (code == 'rate_limited' || status == 429) {
    return ApiError(status, 'Too many tries. Wait 15 minutes and try again. Nothing was deleted.',
        code: 'rate_limited');
  }
  if (status == 401) {
    return ApiError(
      status,
      'The server no longer accepts this sign-in: the account is already deleted, or this phone was signed out. '
      'If you can still sign in, sign in again and repeat this.',
      code: 'gone',
    );
  }
  if (status == 404) {
    return ApiError(status,
        'Your server is too old to delete accounts from the app. Ask the server owner to update it, '
        'or use the web page. Nothing was deleted.',
        code: 'old_server');
  }
  return ApiError(status, 'The server could not delete the account (HTTP $status). Nothing was changed on this phone.',
      code: code);
}

class Api {
  static Future<SharedPreferences> get _prefs => SharedPreferences.getInstance();

  static String? _version;
  static Future<String> appVersion() async {
    if (_version != null) return _version!;
    try {
      _version = (await PackageInfo.fromPlatform()).version;
    } catch (_) {
      _version = kAppVersion;
    }
    return _version!;
  }

  static int? _build;

  /// This app's build number (pubspec "+N").
  static Future<int> appBuild() async {
    if (_build != null) return _build!;
    try {
      _build = int.tryParse((await PackageInfo.fromPlatform()).buildNumber) ?? kAppBuild;
    } catch (_) {
      _build = kAppBuild;
    }
    if (_build! <= 0) _build = kAppBuild;
    return _build!;
  }

  /// User-Agent + X-GymBuddy-Device + X-GymBuddy-Build, plus any [extra].
  static Future<Map<String, String>> headers([Map<String, String>? extra]) async => {
    ...identHeaders(await appVersion(), await deviceId(), await appBuild()),
    ...?extra,
  };

  /// The preferred saved server address ('' when none). The address a call
  /// really uses is chosen by [ServerAddresses.active] (ADDENDUM S).
  static Future<String> serverUrl() => ServerAddresses.preferred();

  /// Saves [url] as the preferred address (connect / sign-in). An empty
  /// value changes nothing.
  static Future<void> setServerUrl(String url) async {
    await ServerAddresses.add(url, preferred: true);
  }

  /// Saves [url] as one more address without changing the preferred one.
  static Future<void> addServerUrl(String url) async {
    await ServerAddresses.add(url);
  }

  /// Per profile, so a second account on the phone does a full pull.
  static String get _kLastSync => 'last_sync_${Scope.uid}';
  static Future<String?> lastSync() async => (await _prefs).getString(_kLastSync);

  /// Random UUID created once per install (also the sync device_id).
  static Future<String> deviceId() async {
    final prefs = await _prefs;
    var id = prefs.getString(_kDeviceId);
    if (id == null) {
      id = const Uuid().v4();
      await prefs.setString(_kDeviceId, id);
    }
    return id;
  }

  /// Full URL on the address that works right now. An absolute [path] (a
  /// stale host in version.json, e.g. the APK link) keeps only its path and
  /// query, so it is always rebuilt on the chosen address.
  static Future<Uri> uri(String path) async {
    final base = await ServerAddresses.active();
    if (path.startsWith('http')) {
      final u = Uri.parse(path);
      path = '${u.path}${u.hasQuery ? '?${u.query}' : ''}';
    }
    return Uri.parse('$base$path');
  }

  static bool _isNetworkError(Object e) =>
      e is SocketException || e is TimeoutException || e is http.ClientException;

  /// Runs [op]; on a network failure forgets the chosen address and, when
  /// several are saved, tries once more (which probes them again). A final
  /// network failure becomes a [NoServerReachable] with a clear message.
  static Future<T> _failover<T>(Future<T> Function() op, {bool retry = true}) async {
    try {
      return await op();
    } catch (e) {
      if (e is NoServerReachable || !_isNetworkError(e)) rethrow;
      ServerAddresses.invalidate();
      if (retry && (await ServerAddresses.list()).length > 1) {
        try {
          return await op();
        } catch (e2) {
          if (e2 is NoServerReachable || !_isNetworkError(e2)) rethrow;
          ServerAddresses.invalidate();
        }
      }
      throw NoServerReachable(await ServerAddresses.unreachableMessage());
    }
  }

  static String _detail(http.Response r) {
    try {
      final d = (jsonDecode(r.body) as Map)['detail'];
      if (d is String) return d;
    } catch (_) {}
    return 'HTTP ${r.statusCode}';
  }

  static Map<String, dynamic> _decode(http.Response r) {
    if (r.statusCode != 200) throw ApiError(r.statusCode, _detail(r));
    return jsonDecode(r.body) as Map<String, dynamic>;
  }

  /// Public GET (health, version).
  static Future<Map<String, dynamic>> getPublic(String path, {Duration? timeout}) =>
      _failover(
        () async => _decode(
          await http.get(await uri(path), headers: await headers()).timeout(timeout ?? _timeout),
        ),
      );

  /// Authenticated request. A 401 ends the session (local data is kept)
  /// and sends the user back to the login page.
  static Future<Map<String, dynamic>> _authed(
    String method,
    String path, [
    Map<String, dynamic>? body,
  ]) => _failover(() => _authedOnce(method, path, body));

  static Future<Map<String, dynamic>> _authedOnce(
    String method,
    String path,
    Map<String, dynamic>? body,
  ) async {
    final token = Session.token;
    // A phone-only profile (Google Play build) has no server: say so, stay signed in.
    if (token == null && Session.localOnly) {
      throw ApiError(0, 'This profile is on this phone only (no server connected)');
    }
    if (token == null) {
      await Session.expire();
      throw ApiError(401, 'Please log in online to sync');
    }
    final req = http.Request(method, await uri(path))
      ..headers.addAll(await headers({'Authorization': 'Bearer $token'}));
    if (body != null) {
      req.headers['Content-Type'] = 'application/json';
      req.body = jsonEncode(body);
    }
    final r = await http.Response.fromStream(await req.send().timeout(_timeout));
    if (r.statusCode == 401) {
      // 0.13.0: "Sign out this phone" from another device -> the revoked screen.
      if (errorCodeOf(r.body) == 'device_revoked') {
        await Session.revoked();
        throw ApiError(401, 'This phone was signed out', code: 'device_revoked');
      }
      await Session.expire();
      throw ApiError(401, 'Session expired - please log in again');
    }
    final minBuild = updateRequiredMinBuild(r.statusCode, r.body);
    if (minBuild != null) {
      await VersionGate.block(minBuild, await appBuild());
      throw UpdateRequired(minBuild);
    }
    return _decode(r);
  }

  /// Headers for an authenticated request outside the JSON helpers (media).
  static Future<Map<String, String>> authHeaders([Map<String, String>? extra]) async {
    final token = Session.token;
    if (token == null) throw ApiError(401, 'Please log in online to sync');
    return headers({'Authorization': 'Bearer $token', ...?extra});
  }

  /// Product DB requests (ADDENDUM J) carry only what auth and the version
  /// policy need: no device id, so nothing links a product to this phone.
  static Future<Map<String, String>> productHeaders([Map<String, String>? extra]) async =>
      (await authHeaders(extra))..remove('X-GymBuddy-Device');

  /// POST /api/auth/login|register -> {"token","user":{"id","username"}}.
  static Future<Map<String, dynamic>> authenticate(
    String action,
    String username,
    String password, {
    String? inviteCode,
  }) async {
    final device = await deviceName();
    final r = await _failover(
      () async => http
          .post(
            await uri('/api/auth/$action'),
            headers: await headers({'Content-Type': 'application/json'}),
            body: jsonEncode({
              'username': username,
              'password': password,
              // 0.13.0: the phone's model for Settings > Devices (no other device data).
              if (device.isNotEmpty) 'device_name': device,
              if (inviteCode != null && inviteCode.trim().isNotEmpty)
                'invite_code': inviteCode.trim(),
            }),
          )
          .timeout(_timeout),
      retry: action == 'login',
    );
    if (r.statusCode == 200) return _decode(r);
    throw authFailure(r.statusCode, r.body, register: action == 'register');
  }

  /// The phone's model ("Pixel 8"), '' when unknown. Never throws.
  static Future<String> deviceName() async {
    try {
      return (await VaultNative.instance.deviceName()).trim();
    } catch (_) {
      return '';
    }
  }

  /// Best effort; the local session ends regardless.
  static Future<void> logout(String token) async {
    await http
        .post(
          await uri('/api/auth/logout'),
          headers: await headers({'Authorization': 'Bearer $token'}),
        )
        .timeout(const Duration(seconds: 3));
  }

  /// GET /api/health. Returns a short human-readable status.
  static Future<String> health() async {
    final j = await getPublic('/api/health');
    if (j['ok'] != true) throw Exception('Server not ok');
    return 'Connected to ${j['server']} (${j['time']})';
  }

  /// GET `<target>/api/health` on an address that is NOT saved yet (QR
  /// connect). No redirects, short timeout, small body; requires
  /// {"ok":true,"server":"gymbuddy"}.
  static Future<ProbeResult> probeServer(
    ServerTarget target, {
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final client = http.Client();
    try {
      final req = http.Request('GET', Uri.parse('${target.baseUrl}/api/health'))
        ..followRedirects = false
        ..headers.addAll(await headers());
      final r = await http.Response.fromStream(await client.send(req).timeout(timeout))
          .timeout(timeout);
      if (r.statusCode != 200 || r.bodyBytes.length > 16 * 1024) return ProbeResult.notGymBuddy;
      try {
        return isGymBuddyHealth(jsonDecode(r.body)) ? ProbeResult.ok : ProbeResult.notGymBuddy;
      } on FormatException {
        return ProbeResult.notGymBuddy;
      }
    } catch (_) {
      return ProbeResult.unreachable;
    } finally {
      client.close();
    }
  }

  /// Health of the SAVED server (login screen status line).
  static Future<ProbeResult> probeSaved() => ServerAddresses.check();

  /// Which media live check-ins/feedback use, which only deleted ones hold,
  /// and which belong to live feedback (the only media that may upload).
  /// Null when it cannot be read (then nothing is swept or uploaded).
  static Future<({Set<String> referenced, List<MediaRef> fromDeleted, Set<String> feedback})?>
  _mediaUsage() async {
    try {
      final fb = await FeedbackDb.instance.withVoice();
      final u = mediaUsage([
        for (final w in await WorkoutDb.instance.withCheckins())
          (deleted: w.deleted, media: w.checkin?.allMedia ?? const <MediaRef>[]),
        for (final f in fb) (deleted: f.deleted, media: f.voice),
      ]);
      return (
        referenced: u.referenced,
        fromDeleted: u.fromDeleted,
        feedback: {
          for (final f in fb)
            if (!f.deleted) ...f.voice.map((m) => m.id),
        },
      );
    } catch (_) {
      return null;
    }
  }

  /// Forgets the pull cursor of this user: the next sync pulls everything
  /// (used when a category is turned on again).
  static Future<void> resetLastSync() async => (await _prefs).remove(_kLastSync);

  /// POST /api/me/purge: deletes this user's synced data on the server
  /// (feedback stays). Returns the per-table counts; local data is kept.
  /// Throws [ApiError] (404 = server too old) or a network error.
  static Future<Map<String, int>> purgeMyData() async {
    final j = await _authed('POST', '/api/me/purge', {'confirm': true});
    final counts = <String, int>{};
    void take(Object? m) {
      if (m is Map) {
        for (final e in m.entries) {
          if (e.value is num) counts['${e.key}'] = (e.value as num).toInt();
        }
      }
    }

    take(j['deleted']);
    take(j['counts']);
    if (counts.isEmpty) {
      take({for (final e in j.entries) if (e.key != 'ok') e.key: e.value});
    }
    if (j['media_files'] is num) counts['media_files'] = (j['media_files'] as num).toInt();
    return counts;
  }

  /// POST /api/me/delete-account (Google Play 'Delete my account'): the
  /// server deletes this account and everything tied to it at once, after
  /// checking [password]. Not routed through the 401 handling of other calls:
  /// a 401 here is reported (code 'gone') instead of ending the session, so
  /// the screen can explain it. Sent once (never retried: a lost answer must
  /// not be followed by a second request). Throws [ApiError] or
  /// [NoServerReachable].
  static Future<AccountDeleteResult> deleteAccount(String password) async {
    final token = Session.token;
    if (token == null) {
      throw ApiError(0, 'Sign in to your server online first, then try again.', code: 'no_token');
    }
    final r = await _failover(() async {
      final req = http.Request('POST', await uri('/api/me/delete-account'))
        ..headers.addAll(await headers({'Authorization': 'Bearer $token', 'Content-Type': 'application/json'}))
        ..body = jsonEncode({'password': password, 'confirm': 'DELETE'});
      return http.Response.fromStream(await req.send().timeout(const Duration(seconds: 60)));
    }, retry: false);
    if (r.statusCode == 200) {
      return AccountDeleteResult.fromJson(jsonDecode(r.body) as Map<String, dynamic>);
    }
    throw deleteAccountFailure(r.statusCode, r.body);
  }

  /// POST /api/sync: push dirty rows and pull changes since last sync, only
  /// for the categories the user enabled in Settings -> Privacy (feedback is
  /// always on). An OFF category is neither sent nor applied and its local
  /// rows stay untouched. Last-write-wins on updated_at.
  /// Disabled while this build must update (426).
  static Future<String> sync({SyncPermissions? permissions}) async {
    if (VersionGate.blocked) throw const UpdateRequired(0);
    // 0.13.0: a category the ENCRYPTED backup carries never goes readable to
    // the server again (feedback is not a category and still syncs).
    final vaulted = await vaultedOldCategoriesNow();
    final perm = SyncPermissions({...(permissions ?? await SyncPermissions.load()).enabled}..removeAll(vaulted));
    final notes = NotesDb.instance, workouts = WorkoutDb.instance, routines = RoutineDb.instance;
    final gyms = GymDb.instance, feedback = FeedbackDb.instance, food = FoodDb.instance;
    final marks = DayMarkDb.instance;
    final machinesDb = MachineDb.instance, defsDb = ExerciseDefDb.instance;
    final dN = perm.allows(syncNotes) ? await notes.dirtyNotes() : <Note>[];
    final dW = perm.allows(syncWorkouts) ? await workouts.dirty() : <Workout>[];
    final dR = perm.allows(syncSessions) ? await routines.dirty() : <Routine>[];
    final dG = perm.allows(syncGyms) ? await gyms.dirty() : <Gym>[];
    final dD = perm.allows(syncFood) ? await food.dirty() : <FoodEntry>[];
    final dM = perm.allows(syncDayMarks) ? await marks.dirty() : <DayMark>[];
    final dMa = perm.allows(syncMachines) ? await machinesDb.dirty() : <Machine>[];
    final dDe = perm.allows(syncExerciseDefs) ? await defsDb.dirty() : <ExerciseDef>[];
    final dF = await feedback.dirty();
    final j = await _authed('POST', '/api/sync', {
      'device_id': await deviceId(),
      'since': await lastSync(),
      if (perm.allows(syncNotes)) 'notes': dN.map((n) => n.toJson()).toList(),
      if (perm.allows(syncWorkouts)) 'workouts': dW.map((w) => w.toJson()).toList(),
      if (perm.allows(syncSessions)) 'routines': dR.map((r) => r.toJson()).toList(),
      if (perm.allows(syncGyms)) 'gyms': dG.map((g) => g.toJson()).toList(),
      'feedback': dF.map((f) => f.toJson()).toList(),
      if (perm.allows(syncFood)) 'food': dD.map((e) => e.toJson()).toList(),
      if (perm.allows(syncDayMarks)) 'day_marks': dM.map((m) => m.toJson()).toList(),
      if (perm.allows(syncMachines)) 'machines': dMa.map((m) => m.toJson()).toList(),
      if (perm.allows(syncExerciseDefs)) 'exercise_defs': dDe.map((d) => d.toJson()).toList(),
    });
    // 0.17.0 (G1-A): the sync answer may announce a newer app build.
    unawaited(AutoUpdate.instance.observeServer(j));
    await notes.markClean(dN);
    await workouts.markClean(dW);
    await routines.markClean(dR);
    await gyms.markClean(dG);
    await feedback.markClean(dF);
    await food.markClean(dD);
    await marks.markClean(dM);
    await machinesDb.markClean(dMa);
    await defsDb.markClean(dDe);
    List<Map<String, dynamic>> list(String k) =>
        ((j[k] as List?) ?? const []).map((e) => e as Map<String, dynamic>).toList();
    final applied =
        (perm.allows(syncNotes) ? await notes.applyRemote(list('notes').map(Note.fromJson).toList()) : 0) +
        (perm.allows(syncWorkouts)
            ? await workouts.applyRemote(list('workouts').map(Workout.fromJson).toList())
            : 0) +
        (perm.allows(syncSessions)
            ? await routines.applyRemote(list('routines').map(Routine.fromJson).toList())
            : 0) +
        (perm.allows(syncGyms) ? await gyms.applyRemote(list('gyms').map(Gym.fromJson).toList()) : 0) +
        await feedback.applyRemote(list('feedback').map(FeedbackItem.fromJson).toList()) +
        (perm.allows(syncFood)
            ? await food.applyRemote(list('food').map(FoodEntry.fromJson).toList())
            : 0) +
        (perm.allows(syncDayMarks)
            ? await marks.applyRemote(list('day_marks').map(DayMark.fromJson).toList())
            : 0) +
        (perm.allows(syncMachines)
            ? await machinesDb.applyRemote(list('machines').map(Machine.fromJson).toList())
            : 0) +
        (perm.allows(syncExerciseDefs)
            ? await defsDb.applyRemote(list('exercise_defs').map(ExerciseDef.fromJson).toList())
            : 0);
    // The cursor moves on for every category; turning one on later calls
    // resetLastSync so its rows are pulled in full.
    await (await _prefs).setString(_kLastSync, j['server_time'] as String);
    // Feedback voice notes only; check-in media never uploads.
    final usage = await _mediaUsage();
    final media = await MediaStore.instance.run(
      referenced: usage?.referenced,
      fromDeleted: usage?.fromDeleted ?? const [],
      feedbackIds: usage?.feedback ?? const {},
    );
    // Then anonymous products, only with consent; never fails the sync.
    final shared = await ProductStore.syncStep();
    final sent = [
      if (perm.allows(syncNotes)) '${dN.length} notes',
      if (perm.allows(syncWorkouts)) '${dW.length} workouts',
      if (perm.allows(syncSessions)) '${dR.length} sessions',
      if (perm.allows(syncGyms)) '${dG.length} gyms',
      '${dF.length} feedback',
      if (perm.allows(syncFood)) '${dD.length} food',
      if (perm.allows(syncDayMarks) && dM.isNotEmpty) '${dM.length} day marks',
      if (perm.allows(syncMachines) && dMa.isNotEmpty) '${dMa.length} machines',
      if (perm.allows(syncExerciseDefs) && dDe.isNotEmpty) '${dDe.length} exercises',
    ];
    return 'Sent ${sent.join(', ')}; '
        'server accepted ${j['accepted']}, received $applied'
        '${media.isEmpty ? '' : '; $media'}${shared.isEmpty ? '' : '; $shared'}';
  }
}
