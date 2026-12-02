import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'db.dart';
import 'server_addresses.dart';

const _kCurrent = 'current_user'; // {"id","username"} of the open session
const _kVerifiers = 'offline_verifiers'; // username -> {id, salt, hash, iter}
const _kLocal = 'local_profile'; // {"id","username"} of the phone-only profile (play build)

/// Ids of phone-only profiles start with this (never a server id).
const localProfilePrefix = 'local-';
const pbkdf2Iterations = 100000;

/// PBKDF2-HMAC-SHA256 producing one 32-byte block (enough for a verifier).
Uint8List pbkdf2Sha256(List<int> password, List<int> salt, int iterations) {
  final mac = Hmac(sha256, password);
  var u = mac.convert([...salt, 0, 0, 0, 1]).bytes;
  final out = Uint8List.fromList(u);
  for (var i = 1; i < iterations; i++) {
    u = mac.convert(u).bytes;
    for (var k = 0; k < out.length; k++) {
      out[k] ^= u[k];
    }
  }
  return out;
}

Future<String> _derive(String password, String saltB64, int iter) => Isolate.run(
  () => base64Encode(pbkdf2Sha256(utf8.encode(password), base64Decode(saltB64), iter)),
);

bool _sameString(String a, String b) {
  if (a.length != b.length) return false;
  var d = 0;
  for (var i = 0; i < a.length; i++) {
    d |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return d == 0;
}

final _usernameRe = RegExp(r'^[a-z0-9_.]{3,32}$');

/// Returns an error message, or null when the input is acceptable.
String? validateCredentials(String username, String password, {required bool register}) {
  if (username.isEmpty || password.isEmpty) return 'Enter username and password';
  if (register && !_usernameRe.hasMatch(username)) {
    return 'Username: 3-32 characters, a-z 0-9 _ .';
  }
  if (register && password.length < 6) return 'Password must be at least 6 characters';
  return null;
}

class AppUser {
  const AppUser(this.id, this.username);
  final String id, username;
  factory AppUser.fromJson(Map<String, dynamic> j) =>
      AppUser('${j['id']}', j['username'] as String);
  Map<String, dynamic> toJson() => {'id': id, 'username': username};
}

/// The signed-in profile. Tokens live in secure storage (falling back to
/// shared_preferences where the plugin is unavailable) and are never logged.
class Session {
  static AppUser? user;
  static String? token;
  static bool offline = false;

  /// Called after a 401 / logout so the app can show the login page.
  static void Function(String? reason)? onSignedOut;

  /// Called when the server says this phone was signed out (0.13.0,
  /// 401 device_revoked): the app shows the revoked screen.
  static void Function()? onRevoked;

  static const _secure = FlutterSecureStorage();
  static Future<SharedPreferences> get _prefs => SharedPreferences.getInstance();
  static String _tokenKey(String uid) => 'token_$uid';

  static Future<String?> _readToken(String uid) async {
    try {
      return await _secure.read(key: _tokenKey(uid)).timeout(const Duration(seconds: 5));
    } catch (_) {
      return (await _prefs).getString(_tokenKey(uid));
    }
  }

  static Future<void> _writeToken(String uid, String? value) async {
    try {
      value == null
          ? await _secure.delete(key: _tokenKey(uid))
          : await _secure.write(key: _tokenKey(uid), value: value);
    } catch (_) {
      final p = await _prefs;
      value == null ? await p.remove(_tokenKey(uid)) : await p.setString(_tokenKey(uid), value);
    }
  }

  /// The open profile lives on this phone only (no server account).
  static bool get localOnly => user?.id.startsWith(localProfilePrefix) ?? false;

  static void _open(AppUser u, String? t, {bool offline = false}) {
    user = u;
    token = t;
    Session.offline = offline || u.id.startsWith(localProfilePrefix);
    Scope.uid = u.id;
  }

  /// Restores the stored session on startup. False -> show the login page.
  static Future<bool> restore() async {
    final raw = (await _prefs).getString(_kCurrent);
    if (raw == null) return false;
    final u = AppUser.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    _open(u, await _readToken(u.id));
    return true;
  }

  /// The background reminder tick (0.11.0): the signed-in user only, no
  /// token and no secure storage (a headless isolate must start fast).
  static Future<bool> restoreUserOnly() async {
    final raw = (await _prefs).getString(_kCurrent);
    if (raw == null) return false;
    final u = AppUser.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    user = u;
    Scope.uid = u.id;
    return true;
  }

  static Future<Map<String, dynamic>> _verifiers() async =>
      jsonDecode((await _prefs).getString(_kVerifiers) ?? '{}') as Map<String, dynamic>;

  static Future<void> _storeVerifier(AppUser u, String password) async {
    final r = Random.secure();
    final salt = base64Encode(List.generate(16, (_) => r.nextInt(256)));
    final all = await _verifiers();
    all[u.username] = {
      'id': u.id,
      'salt': salt,
      'hash': await _derive(password, salt, pbkdf2Iterations),
      'iter': pbkdf2Iterations,
    };
    await (await _prefs).setString(_kVerifiers, jsonEncode(all));
  }

  /// Offline unlock against the verifier stored at the last online login.
  static Future<AppUser?> _offlineCheck(String username, String password) async {
    final v = (await _verifiers())[username] as Map<String, dynamic>?;
    if (v == null) return null;
    final hash = await _derive(password, v['salt'] as String, (v['iter'] as num).toInt());
    return _sameString(hash, v['hash'] as String) ? AppUser(v['id'] as String, username) : null;
  }

  /// Logs in (or registers) online; when the server is unreachable, falls
  /// back to the offline verifier. Returns a status line for the UI.
  static Future<String> signIn(
    String serverUrl,
    String username,
    String password, {
    bool register = false,
    String? inviteCode,
  }) async {
    final name = username.trim().toLowerCase();
    final err = validateCredentials(name, password, register: register);
    if (err != null) throw ApiError(400, err);
    await Api.setServerUrl(serverUrl);
    String status;
    try {
      final j = await Api.authenticate(
        register ? 'register' : 'login',
        name,
        password,
        inviteCode: register ? inviteCode : null,
      );
      final u = AppUser.fromJson(j['user'] as Map<String, dynamic>);
      final t = j['token'] as String;
      await _writeToken(u.id, t);
      await _storeVerifier(u, password);
      _open(u, t);
      _learnAddresses();
      status = 'Signed in as ${u.username}';
    } on ApiError {
      rethrow; // the server answered: wrong password, taken, rate limited...
    } catch (_) {
      final u = register ? null : await _offlineCheck(name, password);
      if (u == null) {
        throw ApiError(
          0,
          register
              ? 'Cannot reach the server to create the account'
              : 'Cannot reach the server (offline login needs one online login first)',
        );
      }
      _open(u, await _readToken(u.id), offline: true);
      status = 'Offline - signed in locally as ${u.username}';
    }
    await (await _prefs).setString(_kCurrent, jsonEncode(user!.toJson()));
    final claimed = await claimUnowned(await NotesDb.instance.db, user!.id);
    return claimed > 0 ? '$status ($claimed earlier items added to this profile)' : status;
  }

  /// 'Use without a server' (Google Play build): a profile that lives on this
  /// phone only. No account, no password, nothing sent anywhere; the same
  /// profile (and its data) comes back every time it is chosen on this phone.
  static Future<String> startLocal() async {
    final p = await _prefs;
    AppUser? u;
    try {
      final raw = p.getString(_kLocal);
      if (raw != null) u = AppUser.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {}
    if (u == null || !u.id.startsWith(localProfilePrefix)) {
      final r = Random.secure();
      final hex = List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
      u = AppUser('$localProfilePrefix$hex', 'me');
      await p.setString(_kLocal, jsonEncode(u.toJson()));
    }
    _open(u, null, offline: true);
    await p.setString(_kCurrent, jsonEncode(u.toJson()));
    await claimUnowned(await NotesDb.instance.db, u.id);
    return 'Using Gym Buddy on this phone only';
  }

  /// After an online login: learn the server's other address (best effort).
  static void _learnAddresses() {
    () async {
      try {
        final cur = await ServerAddresses.inUse();
        if (cur != null) await ServerAddresses.learn(cur);
      } catch (_) {}
    }();
  }

  static Future<void> _close({required bool dropToken, String? reason, bool revoked = false}) async {
    final u = user;
    if (u != null && dropToken) await _writeToken(u.id, null);
    await (await _prefs).remove(_kCurrent);
    user = null;
    token = null;
    Scope.uid = '';
    final r = onRevoked;
    if (revoked && r != null) {
      r();
    } else {
      onSignedOut?.call(reason);
    }
  }

  /// This phone was signed out from Settings > Devices (here or on another
  /// phone) or by the server owner: the token is dead. Local data and the
  /// backup key stay; logging in again resumes the backup.
  static Future<void> revoked() async {
    if (user == null) return;
    await _close(
      dropToken: true,
      revoked: true,
      reason: 'This phone was signed out. Your data is still on this phone - log in again.',
    );
  }

  /// Logout from the drawer. Local data stays on the phone.
  static Future<void> logout() async {
    final t = token;
    if (t != null) {
      try {
        await Api.logout(t);
      } catch (_) {}
    }
    await _close(dropToken: true);
  }

  /// After 'Delete my account' or 'Delete all data on this phone' erased
  /// this phone without closing the app: the session, the phone-only profile
  /// and the offline sign-in check are forgotten and the login page shows
  /// [reason].
  static Future<void> endAfterErase(String reason) async {
    final p = await _prefs;
    final name = user?.username;
    await p.remove(_kLocal);
    if (name != null) {
      try {
        final all = await _verifiers();
        if (all.remove(name) != null) await p.setString(_kVerifiers, jsonEncode(all));
      } catch (_) {}
    }
    await _close(dropToken: true, reason: reason);
  }

  /// Server rejected the token: back to login, local data untouched.
  static Future<void> expire() => _close(
    dropToken: true,
    reason: 'Session expired - log in again. Your data is still on this phone.',
  );
}
