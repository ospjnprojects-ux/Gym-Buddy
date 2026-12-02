// ADDENDUM C2: the control panel signs in with a SERVER LOGIN and talks to /control/* (server\control.py).
// This file holds the pure parts: models, the power-level matrix, error mapping, the small /control client
// (injectable http.Client for tests), the /admin side used only on THIS PC (LocalAccessApi), and
// ControlAdminApi, which lets every existing tab run on /control unchanged.
//
// SECRETS: the device token, passwords, pairing codes and claim secrets never reach a log line, an exception
// message or a toString(). The optional [ControlClient.log] only ever sees "METHOD /path -> status (ms)".
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'api.dart';

// ---------------------------------------------------------------- helpers
String _s(Object? v) => v == null ? '' : '$v';
int _i(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;
bool _b(Object? v) => v == true || v == 1 || v == 'true';
Map<String, dynamic> _m(Object? v) => v is Map ? v.cast<String, dynamic>() : {};
List<Map<String, dynamic>> _l(Object? v) =>
    v is List ? v.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList() : [];

// ----------------------------------------------------------- power levels
/// WATCH (look only) < CONTROL (+ acknowledge, backup, tunnel, registration, invites) < FULL (+ users, shutdown, purge).
enum ControlLevel { watch, control, full }

ControlLevel? parseLevel(Object? v) => switch ('${v ?? ''}'.trim().toLowerCase()) {
  'watch' => ControlLevel.watch,
  'control' => ControlLevel.control,
  'full' => ControlLevel.full,
  _ => null,
};

String levelLabel(ControlLevel l) => l.name.toUpperCase();

String levelMeaning(ControlLevel l) => switch (l) {
  ControlLevel.watch => 'can look at everything but change nothing',
  ControlLevel.control => 'can also acknowledge errors, back up, run the tunnel, and manage registration and invites',
  ControlLevel.full => 'can do everything, including disabling users, resetting passwords, stopping the server and deleting data',
};

/// Everything a panel can try to do, for the gating matrix.
enum PanelAction {
  view,
  ackErrors,
  backup,
  tunnel,
  registration,
  invites,
  disableUser,
  resetPassword,
  purge,
  shutdown,
}

ControlLevel requiredLevel(PanelAction a) => switch (a) {
  PanelAction.view => ControlLevel.watch,
  PanelAction.ackErrors ||
  PanelAction.backup ||
  PanelAction.tunnel ||
  PanelAction.registration ||
  PanelAction.invites => ControlLevel.control,
  PanelAction.disableUser || PanelAction.resetPassword || PanelAction.purge || PanelAction.shutdown => ControlLevel.full,
};

/// null = allowed. [level] null means "no control login" (the old admin-key window): everything is allowed.
String? levelBlockReason(PanelAction a, ControlLevel? level) => levelNeedReason(requiredLevel(a), level);

/// The same sentence for a level that is not in [PanelAction] (e.g. the label jobs, ADDENDUM F2). null = allowed.
String? levelNeedReason(ControlLevel need, ControlLevel? level) {
  if (level == null || level.index >= need.index) return null;
  return 'Your login on this panel is ${levelLabel(level)}; this needs ${levelLabel(need)}.';
}

// ------------------------------------------------------------------ errors
enum ControlFailure {
  unreachable,
  timeout,
  pairingFailed,
  remoteOff,
  httpsRequired,
  lanHttpOff,
  rateLimited,
  unauthorized,
  levelTooLow,
  refused,
  invalid,
  tooOld,
  localOnly,
  server,
  unknown,
}

/// A plain-language failure from the control layer. It IS an [ApiException], so every existing tab shows it.
class ControlException extends ApiException {
  final ControlFailure kind;
  final int? retryAfterS;
  const ControlException(this.kind, String message, {int? status, this.retryAfterS}) : super(message, status);
}

/// "in 40 seconds", "in 3 minutes".
String _waitText(int? s) {
  if (s == null || s <= 0) return 'in a few minutes';
  if (s < 90) return 'in $s seconds';
  return 'in ${(s / 60).ceil()} minutes';
}

/// Which call failed: the pairing call, the claim poll, or an ordinary signed-in call.
enum ControlCallKind { pair, claim, call }

/// Turns a /control answer into a plain sentence. Pure, so the whole table is unit-tested.
ControlException mapControlError(int status, Object? body, {ControlCallKind kind = ControlCallKind.call, int? retryAfterS}) {
  final m = _m(body);
  final code = _s(m['error']);
  final msg = _s(m['message']);
  final detail = m['detail'] is String ? m['detail'] as String : '';
  ControlException e(ControlFailure k, String text) => ControlException(k, text, status: status, retryAfterS: retryAfterS);
  if (status == 401) {
    return e(
      ControlFailure.unauthorized,
      "This panel's sign-in is no longer valid (it was revoked, or the login was disabled). Sign in again.",
    );
  }
  if (status == 429) return e(ControlFailure.rateLimited, 'Too many attempts. Try again ${_waitText(retryAfterS)}.');
  if (status == 403) {
    switch (code) {
      case 'level_too_low':
        final need = RegExp(r'needs (\w+)').firstMatch(msg)?.group(1);
        return e(
          ControlFailure.levelTooLow,
          need == null
              ? 'Your login on this panel may not do that.'
              : 'Your login on this panel may not do that (it needs ${need.toUpperCase()}).',
        );
      case 'https_required':
        if (msg.contains('plain http')) {
          return e(
            ControlFailure.lanHttpOff,
            'That server does not accept plain http on the home network. Use its https address, or switch '
            '"Allow plain http on the home network" on in the Access tab on the server\'s PC.',
          );
        }
        return e(
          ControlFailure.httpsRequired,
          'That server only accepts remote control over https. Use its https (tunnel) address.',
        );
      case 'pairing_failed':
        return e(
          ControlFailure.pairingFailed,
          'Sign-in failed. Check the pairing code (it works once, for 5 minutes), the login name and the password. '
          'After 5 wrong passwords the login is locked for a while.',
        );
      case 'forbidden':
        if (kind == ControlCallKind.claim) {
          return e(
            ControlFailure.refused,
            'The server refused this panel, or the request expired or was already used. Get a new pairing code and sign in again.',
          );
        }
        return e(
          ControlFailure.remoteOff,
          'Remote control is switched off on that server. On the server\'s PC open the Access tab and switch it on '
          '(or run "gymbuddy remote on").',
        );
    }
    return e(ControlFailure.unknown, msg.isNotEmpty ? msg : 'The server refused that (code 403).');
  }
  if (status == 404) {
    if (detail.isNotEmpty && detail != 'Not Found') return e(ControlFailure.invalid, _sentence(detail));
    return e(ControlFailure.tooOld, 'That server has no control panel support yet. Update the server and restart it.');
  }
  if (status == 422) {
    return e(
      ControlFailure.invalid,
      kind == ControlCallKind.call
          ? 'The server did not accept those values.'
          : 'The server did not accept what was typed. Check the pairing code and the login name.',
    );
  }
  if (status >= 500) return e(ControlFailure.server, 'The server had a problem (code $status). Look at its Console tab.');
  final text = msg.isNotEmpty ? msg : detail;
  return e(ControlFailure.unknown, text.isNotEmpty ? _sentence(text) : 'The server reported a problem (code $status).');
}

String _sentence(String s) {
  final t = s.trim();
  if (t.isEmpty) return t;
  final up = t[0].toUpperCase() + t.substring(1);
  return up.endsWith('.') ? up : '$up.';
}

// ------------------------------------------------------------- addresses
/// "192.168.1.5" -> "http://192.168.1.5:8000"; "https://gym.example.com/" -> "https://gym.example.com".
/// null = not a usable address. Plain http without a port gets the server's default port 8000.
String? normalizeServerAddress(String input) {
  var t = input.trim();
  if (t.isEmpty || t.contains(' ')) return null;
  if (!t.contains('://')) t = 'http://$t';
  final u = Uri.tryParse(t);
  if (u == null || u.host.isEmpty || (u.scheme != 'http' && u.scheme != 'https')) return null;
  if (u.userInfo.isNotEmpty) return null;
  final port = u.hasPort ? u.port : (u.scheme == 'http' ? 8000 : null);
  final host = u.host.contains(':') ? '[${u.host}]' : u.host;
  return '${u.scheme}://$host${port == null ? '' : ':$port'}';
}

bool isLoopbackAddress(String baseUrl) {
  final h = Uri.tryParse(baseUrl)?.host ?? '';
  return h == '127.0.0.1' || h == 'localhost' || h == '::1';
}

/// The pairing QR payload ({"v":1,"addresses":[...],"code":"..."}) pasted as text: its addresses and code.
({List<String> addresses, String code})? parsePairingPayload(String text) {
  try {
    final j = jsonDecode(text.trim());
    if (j is! Map) return null;
    final code = _s(j['code']);
    final addrs = j['addresses'] is List ? (j['addresses'] as List).map(_s).where((a) => a.isNotEmpty).toList() : <String>[];
    if (code.isEmpty || addrs.isEmpty) return null;
    return (addresses: addrs, code: code);
  } catch (_) {
    return null;
  }
}

/// "ABCDE-FGHJK" (what people type) -> "ABCDEFGHJK" (what the server compares). Mirrors control.norm_code.
String normalizePairingCode(String s) => s.replaceAll(RegExp(r'[\s-]'), '').toUpperCase();

// ------------------------------------------------------------------ models
class PairResult {
  final String deviceId, status;
  final ControlLevel? level;

  /// Only when approved on the spot (a request from this PC). Never printed.
  final String? token;

  /// Only while pending; used to collect the token after approval. Never printed.
  final String? claimSecret;
  const PairResult({required this.deviceId, required this.status, this.level, this.token, this.claimSecret});
  bool get approved => status == 'approved' && (token ?? '').isNotEmpty;
  factory PairResult.fromJson(Object? j) {
    final m = _m(j);
    return PairResult(
      deviceId: _s(m['device_id']),
      status: _s(m['status']).isEmpty ? 'pending' : _s(m['status']),
      level: parseLevel(m['level']),
      token: m['token'] == null ? null : _s(m['token']),
      claimSecret: m['claim_secret'] == null ? null : _s(m['claim_secret']),
    );
  }
  @override
  String toString() => 'PairResult($status)';
}

class ControlMe {
  final String device, operator;
  final ControlLevel level;
  const ControlMe({this.device = '', this.operator = '', this.level = ControlLevel.watch});
  factory ControlMe.fromJson(Object? j) {
    final m = _m(j);
    return ControlMe(device: _s(m['device']), operator: _s(m['operator']), level: parseLevel(m['level']) ?? ControlLevel.watch);
  }
}

class AuditEntry {
  final int id, status;
  final String ts, device, operator, method, route, clientKind;
  const AuditEntry({
    this.id = 0,
    this.ts = '',
    this.device = '',
    this.operator = '',
    this.method = '',
    this.route = '',
    this.status = 0,
    this.clientKind = '',
  });
  bool get refused => status >= 400;
  bool get isRead => method.toUpperCase() == 'GET';
  factory AuditEntry.fromJson(Map<String, dynamic> m) => AuditEntry(
    id: _i(m['id']),
    ts: _s(m['ts']),
    device: _s(m['device']),
    operator: _s(m['operator']),
    method: _s(m['method']),
    route: _s(m['route']),
    status: _i(m['status']),
    clientKind: _s(m['client_kind']),
  );
  static List<AuditEntry> listFrom(Object? j) =>
      _l(j is Map ? j['audit'] : j).map(AuditEntry.fromJson).toList();

  /// One plain line for Copy / Export.
  String toLine() =>
      '$ts  ${method.padRight(5)} ${route.padRight(34)} ${'$status'.padLeft(3)}  ${clientKind.padRight(6)}  '
      '${operator.isEmpty ? '-' : operator} / ${device.isEmpty ? '(no device)' : device}';

  bool matches(String q) {
    final t = q.trim().toLowerCase();
    if (t.isEmpty) return true;
    return '$method $route $status $clientKind $operator $device'.toLowerCase().contains(t);
  }
}

class OperatorInfo {
  final String id, name, createdAt, lockedUntil;
  final bool disabled;
  final int failedCount;
  const OperatorInfo({
    this.id = '',
    required this.name,
    this.createdAt = '',
    this.disabled = false,
    this.failedCount = 0,
    this.lockedUntil = '',
  });
  bool lockedAt(DateTime now) {
    final t = DateTime.tryParse(lockedUntil);
    return t != null && t.isAfter(now.toUtc());
  }

  factory OperatorInfo.fromJson(Map<String, dynamic> m) => OperatorInfo(
    id: _s(m['id']),
    name: _s(m['name']),
    createdAt: _s(m['created_at']),
    disabled: _b(m['disabled']),
    failedCount: _i(m['failed_count']),
    lockedUntil: _s(m['locked_until']),
  );
}

/// A paired control panel (this Windows app, later Android / web) as the server's admin side lists it.
class PanelDevice {
  final String id, name, operator, status, requestedLevel, createdAt, approvedAt, lastSeenAt, revokedAt;
  final ControlLevel? level;
  final bool claimed;
  const PanelDevice({
    required this.id,
    this.name = '',
    this.operator = '',
    this.status = 'pending',
    this.level,
    this.requestedLevel = 'watch',
    this.createdAt = '',
    this.approvedAt = '',
    this.claimed = false,
    this.lastSeenAt = '',
    this.revokedAt = '',
  });
  bool get pending => status == 'pending';
  bool get approved => status == 'approved';
  bool get revoked => status == 'revoked';
  factory PanelDevice.fromJson(Map<String, dynamic> m) => PanelDevice(
    id: _s(m['id']),
    name: _s(m['name']),
    operator: _s(m['operator']),
    status: _s(m['status']).isEmpty ? 'pending' : _s(m['status']),
    level: parseLevel(m['level']),
    requestedLevel: _s(m['requested_level']).isEmpty ? 'watch' : _s(m['requested_level']),
    createdAt: _s(m['created_at']),
    approvedAt: _s(m['approved_at']),
    claimed: _b(m['claimed']),
    lastSeenAt: _s(m['last_seen_at']),
    revokedAt: _s(m['revoked_at']),
  );
}

/// A one-time pairing code from POST /admin/control/pairing. [code] is shown to the owner only; never logged.
class PairingCode {
  final String code, qrPayload;
  final List<String> addresses;

  /// When it stops working, on THIS computer's clock (made from expires_in_s so a skewed clock cannot lie).
  final DateTime expiresAt;
  const PairingCode({required this.code, required this.expiresAt, this.addresses = const [], this.qrPayload = ''});
  factory PairingCode.fromJson(Object? j, DateTime now) {
    final m = _m(j);
    final secs = m['expires_in_s'] == null ? 300 : _i(m['expires_in_s']);
    return PairingCode(
      code: _s(m['code']),
      expiresAt: now.add(Duration(seconds: secs)),
      addresses: m['addresses'] is List ? (m['addresses'] as List).map(_s).toList() : const [],
      qrPayload: _s(m['qr_payload']),
    );
  }
  Duration remaining(DateTime now) {
    final d = expiresAt.difference(now);
    return d.isNegative ? Duration.zero : d;
  }

  bool expired(DateTime now) => remaining(now) == Duration.zero;
  @override
  String toString() => 'PairingCode(expires $expiresAt)';
}

/// "4:59" (minutes:seconds), "0:00" when expired.
String formatCountdown(Duration d) {
  final s = d.isNegative ? 0 : d.inSeconds;
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

class ControlSettings {
  final bool remoteEnabled, allowLanHttp;
  const ControlSettings({this.remoteEnabled = false, this.allowLanHttp = true});
  factory ControlSettings.fromJson(Object? j) {
    final m = _m(j);
    return ControlSettings(
      remoteEnabled: _b(m['remote_control_enabled']),
      allowLanHttp: m['allow_lan_http'] == null ? true : _b(m['allow_lan_http']),
    );
  }
}

// ------------------------------------------------------------- the client
/// The small /control client. One instance per server address; [token] is set after sign-in.
class ControlClient {
  final String baseUrl;
  final http.Client _http;
  final Duration timeout;

  /// Diagnostic lines ("POST /control/pair -> 403 (12 ms)"). Never bodies, headers, tokens or codes.
  final void Function(String line)? log;
  String? _token;

  ControlClient({required this.baseUrl, http.Client? client, this.timeout = const Duration(seconds: 6), this.log, String? token})
    : _http = client ?? http.Client(),
      // ignore: prefer_initializing_formals (a named parameter cannot be private)
      _token = token;

  bool get signedIn => (_token ?? '').isNotEmpty;
  set token(String? t) => _token = t;

  /// Forgets the token held in memory (sign out).
  void clearToken() => _token = null;

  String get _hostLabel => Uri.tryParse(baseUrl)?.authority ?? baseUrl;

  Future<Object?> _send(String method, String path, {Object? body, ControlCallKind kind = ControlCallKind.call, bool auth = true}) async {
    final uri = Uri.parse('$baseUrl$path');
    final headers = <String, String>{
      'Accept': 'application/json',
      if (body != null) 'Content-Type': 'application/json',
      if (auth && signedIn) 'Authorization': 'Bearer $_token',
    };
    final started = DateTime.now();
    final logPath = path.split('?').first;
    http.Response r;
    try {
      final f = method == 'GET'
          ? _http.get(uri, headers: headers)
          : _http.post(uri, headers: headers, body: body == null ? null : jsonEncode(body));
      r = await f.timeout(timeout);
    } on TimeoutException {
      log?.call('$method $logPath -> timeout');
      throw ControlException(ControlFailure.timeout, 'The server at $_hostLabel did not answer in time.');
    } catch (_) {
      log?.call('$method $logPath -> unreachable');
      throw ControlException(
        ControlFailure.unreachable,
        "Can't reach the server at $_hostLabel. Check the address and that the server is running.",
      );
    }
    log?.call('$method $logPath -> ${r.statusCode} (${DateTime.now().difference(started).inMilliseconds} ms)');
    Object? data;
    try {
      data = r.body.isEmpty ? null : jsonDecode(r.body);
    } catch (_) {
      data = null;
    }
    if (r.statusCode >= 400) {
      throw mapControlError(r.statusCode, data, kind: kind, retryAfterS: int.tryParse(r.headers['retry-after'] ?? ''));
    }
    return data;
  }

  Future<Object?> get(String path) => _send('GET', path);
  Future<Object?> post(String path, [Object? body]) => _send('POST', path, body: body ?? const {});

  Future<bool> health() async {
    try {
      final r = await _http.get(Uri.parse('$baseUrl/api/health')).timeout(timeout);
      return r.statusCode == 200 && _m(jsonDecode(r.body))['ok'] == true;
    } catch (_) {
      return false;
    }
  }

  /// Operator login + pairing in one step (POST /control/pair).
  Future<PairResult> pair({
    required String code,
    required String operator,
    required String password,
    required String deviceName,
    ControlLevel level = ControlLevel.watch,
  }) async => PairResult.fromJson(
    await _send(
      'POST',
      '/control/pair',
      kind: ControlCallKind.pair,
      auth: false,
      body: {
        'code': normalizePairingCode(code),
        'operator': operator.trim().toLowerCase(),
        'password': password,
        'device_name': deviceName,
        'level': level.name,
      },
    ),
  );

  /// Polls a pending pairing. pending -> status 'pending'; approved -> the token (once).
  Future<PairResult> claim(String deviceId, String claimSecret) async {
    final r = _m(
      await _send(
        'POST',
        '/control/pair/claim',
        kind: ControlCallKind.claim,
        auth: false,
        body: {'device_id': deviceId, 'claim_secret': claimSecret},
      ),
    );
    return PairResult.fromJson({'device_id': deviceId, ...r});
  }

  Future<ControlMe> me() async => ControlMe.fromJson(await get('/control/me'));

  Future<List<AuditEntry>> audit({int n = 300}) async => AuditEntry.listFrom(await get('/control/audit?n=$n'));
}

// --------------------------------------------- /admin side (THIS PC only)
/// Operators, pairing codes, panel approval and the remote switches. The server offers these ONLY on its own
/// PC (loopback + admin key), so this is never used for another server.
abstract class LocalAccessApi {
  Future<List<OperatorInfo>> operators();
  Future<OperatorInfo> addOperator(String name, String password);
  Future<OperatorInfo> setOperatorDisabled(String name, bool disabled);
  Future<PairingCode> createPairing();
  Future<List<PanelDevice>> panels();
  Future<PanelDevice> approvePanel(String id, {ControlLevel? level});
  Future<PanelDevice> revokePanel(String id);
  Future<ControlSettings> settings();
  Future<ControlSettings> setSettings({bool? remoteEnabled, bool? allowLanHttp});
}

class HttpLocalAccessApi implements LocalAccessApi {
  final HttpAdminApi admin;
  final DateTime Function() now;
  HttpLocalAccessApi(this.admin, {DateTime Function()? now}) : now = now ?? DateTime.now;

  Future<Object?> _c(String method, String path, [Object? body]) async {
    try {
      return await admin.adminCall(method, path, body);
    } on ApiException catch (e) {
      // HTTPException(400, "...") from control.py arrives as {"detail": "..."}: already a plain sentence.
      throw e.status == 400 ? ApiException(_sentence(e.message), 400) : e;
    }
  }

  static String _e(String s) => Uri.encodeComponent(s);

  @override
  Future<List<OperatorInfo>> operators() async => _l(await _c('GET', '/admin/operators')).map(OperatorInfo.fromJson).toList();
  @override
  Future<OperatorInfo> addOperator(String name, String password) async =>
      OperatorInfo.fromJson(_m(await _c('POST', '/admin/operators', {'name': name.trim().toLowerCase(), 'password': password})));
  @override
  Future<OperatorInfo> setOperatorDisabled(String name, bool disabled) async =>
      OperatorInfo.fromJson(_m(await _c('POST', '/admin/operators/${_e(name)}/disabled', {'disabled': disabled})));
  @override
  Future<PairingCode> createPairing() async => PairingCode.fromJson(await _c('POST', '/admin/control/pairing'), now());
  @override
  Future<List<PanelDevice>> panels() async => _l(await _c('GET', '/admin/control/panels')).map(PanelDevice.fromJson).toList();
  @override
  Future<PanelDevice> approvePanel(String id, {ControlLevel? level}) async => PanelDevice.fromJson(
    _m(await _c('POST', '/admin/control/panels/${_e(id)}/approve', {if (level != null) 'level': level.name})),
  );
  @override
  Future<PanelDevice> revokePanel(String id) async =>
      PanelDevice.fromJson(_m(await _c('POST', '/admin/control/panels/${_e(id)}/revoke')));
  @override
  Future<ControlSettings> settings() async => ControlSettings.fromJson(await _c('GET', '/admin/control/settings'));
  @override
  Future<ControlSettings> setSettings({bool? remoteEnabled, bool? allowLanHttp}) async => ControlSettings.fromJson(
    await _c('POST', '/admin/control/settings', {
      'remote_control_enabled': ?remoteEnabled,
      'allow_lan_http': ?allowLanHttp,
    }),
  );
}

// ------------------------------------- every existing tab, now on /control
const localOnlyMessage = "This works only in the panel on the server's own PC.";

/// [AdminApi] on top of /control/*. [local] is the admin-key API of THIS PC (null for another server); it is
/// used ONLY for the features the control API does not offer (connected phones, MCP, feedback, media,
/// products) and for Stop. Level rules are checked here before the call, so a WATCH panel never even sends a
/// CONTROL request; the server checks again.
class ControlAdminApi implements AdminApi {
  final ControlClient client;
  final AdminApi? local;
  ControlLevel level;

  /// Called once per 401 (revoked device, disabled login): the app returns to the sign-in screen.
  void Function(String message)? onUnauthorized;

  ControlAdminApi({required this.client, this.local, this.level = ControlLevel.watch, this.onUnauthorized});

  bool get isRemote => local == null;

  Future<T> _guard<T>(Future<T> Function() f) async {
    try {
      return await f();
    } on ControlException catch (e) {
      if (e.kind == ControlFailure.unauthorized) onUnauthorized?.call(e.message);
      rethrow;
    }
  }

  Future<Object?> _get(String path) => _guard(() => client.get(path));
  Future<Object?> _post(String path, [Object? body]) => _guard(() => client.post(path, body));

  void _need(PanelAction a) {
    final why = levelBlockReason(a, level);
    if (why != null) throw ControlException(ControlFailure.levelTooLow, why, status: 403);
  }

  AdminApi _localOnly() {
    final l = local;
    if (l == null) throw const ControlException(ControlFailure.localOnly, localOnlyMessage);
    return l;
  }

  static String _e(String s) => Uri.encodeComponent(s);

  @override
  String get baseUrl => client.baseUrl;
  @override
  Future<bool> health() => client.health();
  @override
  Future<ServerStatus> status() async => ServerStatus.fromJson(await _get('/control/status'));

  /// Phones connected right now: only the server's own PC can list them.
  @override
  Future<List<ClientInfo>> clients() async => local == null ? const [] : local!.clients();

  @override
  Future<void> shutdown() async {
    if (local != null) return local!.shutdown();
    _need(PanelAction.shutdown);
    await _post('/control/shutdown');
  }

  @override
  Future<McpConfig> getMcp() async => _localOnly().getMcp();
  @override
  Future<McpConfig> setMcp(McpConfig config) async => _localOnly().setMcp(config);
  @override
  Future<List<McpCall>> mcpLog({int n = 100}) async => local == null ? const [] : local!.mcpLog(n: n);

  @override
  Future<List<UserInfo>> users() async => _l(await _get('/control/users')).map(UserInfo.fromJson).toList();
  @override
  Future<void> resetPassword(String userId, String password) async {
    _need(PanelAction.resetPassword);
    await _post('/control/users/${_e(userId)}/reset-password', {'password': password});
  }

  @override
  Future<void> setDisabled(String userId, bool disabled) async {
    _need(PanelAction.disableUser);
    await _post('/control/users/${_e(userId)}/disabled', {'disabled': disabled});
  }

  /// The server answers with the backup's file name only (never a path on the host).
  @override
  Future<String> backup() async {
    _need(PanelAction.backup);
    return _s(_m(await _post('/control/backup'))['name']);
  }

  @override
  Future<List<String>> logs({int n = 200}) async {
    final l = _m(await _get('/control/logs?n=$n'))['lines'];
    return l is List ? l.map(_s).toList() : [];
  }

  @override
  Future<TunnelInfo> tunnel() async {
    _need(PanelAction.tunnel);
    return TunnelInfo.fromJson(await _get('/control/tunnel'));
  }

  @override
  Future<TunnelInfo> startTunnel() async {
    _need(PanelAction.tunnel);
    return TunnelInfo.fromJson(await _post('/control/tunnel/start'));
  }

  @override
  Future<TunnelInfo> stopTunnel() async {
    _need(PanelAction.tunnel);
    return TunnelInfo.fromJson(await _post('/control/tunnel/stop'));
  }

  @override
  Future<RegistrationInfo> getRegistration() async {
    _need(PanelAction.registration);
    return RegistrationInfo.fromJson(await _get('/control/registration'));
  }

  @override
  Future<RegistrationInfo> setRegistration(String mode) async {
    _need(PanelAction.registration);
    return RegistrationInfo.fromJson(await _post('/control/registration', {'mode': mode}));
  }

  @override
  Future<List<InviteInfo>> invites() async {
    _need(PanelAction.invites);
    return _l(await _get('/control/invites')).map(InviteInfo.fromJson).toList();
  }

  @override
  Future<InviteInfo> createInvite({String label = '', int? expiresHours}) async {
    _need(PanelAction.invites);
    return InviteInfo.fromJson(
      _m(await _post('/control/invites', {if (label.isNotEmpty) 'label': label, 'expires_in_hours': ?expiresHours})),
    );
  }

  @override
  Future<void> revokeInvite(String id) async {
    _need(PanelAction.invites);
    await _post('/control/invites/${_e(id)}/revoke');
  }

  @override
  Future<List<FeedbackItem>> feedback({String? userId, String? status}) async =>
      _localOnly().feedback(userId: userId, status: status);
  @override
  Future<void> setFeedbackStatus(String userId, String id, String status) async =>
      _localOnly().setFeedbackStatus(userId, id, status);

  @override
  Future<PurgePreview> purgePreview({String? userId}) async {
    _need(PanelAction.purge);
    final q = userId == null ? '' : '?user_id=${Uri.encodeQueryComponent(userId)}';
    return PurgePreview.fromJson(_m(await _get('/control/purge/preview$q')));
  }

  @override
  Future<PurgePreview> purge({String? userId}) async {
    _need(PanelAction.purge);
    return PurgePreview.fromJson(
      _m(
        await _post('/control/purge', {
          'scope': userId == null ? 'all' : 'user',
          'user_id': ?userId,
          'confirm': true,
        }),
      ),
    );
  }

  @override
  String mediaUrl(String userId, String id) => local?.mediaUrl(userId, id) ?? '';
  @override
  Map<String, String> get authHeaders => local?.authHeaders ?? const {};
  @override
  Future<File> downloadMedia(String userId, String id, String destPath) async =>
      _localOnly().downloadMedia(userId, id, destPath);

  @override
  Future<ProductStats> productStats() async => _localOnly().productStats();
  @override
  Future<ProductPage> products({String query = '', int limit = 50, int offset = 0}) async =>
      _localOnly().products(query: query, limit: limit, offset: offset);
  @override
  Future<ProductInfo> product(String barcode) async => _localOnly().product(barcode);
  @override
  Future<ProductInfo?> updateProduct(ProductInfo p) async => _localOnly().updateProduct(p);
  @override
  Future<void> deleteProduct(String barcode) async => _localOnly().deleteProduct(barcode);
  @override
  Future<void> deleteProductPhoto(String barcode, String role) async => _localOnly().deleteProductPhoto(barcode, role);
  @override
  Future<void> replaceProductPhoto(String barcode, String role, List<int> bytes, String mime) async =>
      _localOnly().replaceProductPhoto(barcode, role, bytes, mime);
  @override
  String productPhotoUrl(String barcode, String role) => local?.productPhotoUrl(barcode, role) ?? '';

  @override
  Future<LogPage> events({int n = 1000, int since = 0}) async =>
      LogPage.fromJson(await _get('/control/logs?n=$n&level=DEBUG${since > 0 ? '&since=$since' : ''}'));
  @override
  Future<ErrorList> errors() async => ErrorList.fromJson(await _get('/control/errors'));
  @override
  Future<ServerErrorInfo> errorDetail(String id) async {
    try {
      return ServerErrorInfo.fromJson(_m(await _get('/control/errors/${_e(id)}')));
    } on ControlException catch (e) {
      throw e.status == 404 ? const ApiException('This error is no longer on the server.', 404) : e;
    }
  }

  @override
  Future<void> ackError(String id) async {
    _need(PanelAction.ackErrors);
    await _post('/control/errors/${_e(id)}/ack');
  }

  @override
  Future<void> ackAllErrors() async {
    _need(PanelAction.ackErrors);
    await _post('/control/errors/ack_all');
  }

  @override
  Future<ActivityInfo> activity() async => ActivityInfo.fromJson(await _get('/control/activity'));
  @override
  Future<ServerStats> stats() async => ServerStats.fromJson(await _get('/control/stats'));

  // ---- control-only extras
  Future<ControlMe> me() => _guard(client.me);
  Future<List<AuditEntry>> audit({int n = 300}) => _guard(() => client.audit(n: n));

  // ---- F1.2 label reading (ADDENDUM F2 Products tab): WATCH reads, CONTROL queues a job. Raw JSON; the
  // models and plain-language errors live in labels_model.dart.
  /// GET /control/labels: queue, recent jobs, product counts, engine (never host paths).
  Future<Object?> labelsStatus() => _get('/control/labels');

  /// GET /control/labels/{barcode}: label.json, which photos exist, this product's jobs.
  Future<Object?> labelResult(String barcode) => _get('/control/labels/${_e(barcode)}');

  /// POST /control/labels/read|cutout {barcode}. Checked here first, so a WATCH panel never sends it.
  Future<Object?> queueLabelJob(String kind, String barcode) async {
    if (kind != 'read' && kind != 'cutout') throw ArgumentError.value(kind, 'kind');
    final why = levelNeedReason(ControlLevel.control, level);
    if (why != null) throw ControlException(ControlFailure.levelTooLow, why, status: 403);
    return _post('/control/labels/$kind', {'barcode': barcode});
  }
}
