// ADDENDUM C2: the sign-in state machine of the control panel (pure logic; the screens are in panel_ui.dart).
//
//   choose ──THIS PC──> (server off: Start) ─> firstRun (no logins yet) ─> signIn ─> ready
//          └ANOTHER SERVER─> signIn (code + login) ─> pending (owner approves) ─> ready
//
// THIS PC fetches its own pairing code with the local admin key and is approved on the spot by the server
// (a loopback request). Another server never sees the admin key: the person types the code made by
// `gymbuddy devices pair` (or shown in that PC's Access tab), then waits for approval.
import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'control_api.dart';
import 'session_store.dart';

enum PanelStage { loading, choose, signIn, firstRun, pending, ready }

final _operatorRe = RegExp(r'^[a-z0-9_.-]{3,32}$');

/// Same rules as server control.py (OPERATOR_RE). null = fine.
String? operatorNameProblem(String name) {
  final n = name.trim().toLowerCase();
  if (n.isEmpty) return 'Type a login name.';
  if (!_operatorRe.hasMatch(n)) return 'The login name must be 3-32 characters: a-z, 0-9, dot, dash or underscore.';
  return null;
}

/// Same rules as server control.password_problem. null = fine.
String? operatorPasswordProblem(String pw) {
  if (pw.length < 10) return 'The password must be at least 10 characters.';
  if (pw.length > 256) return 'The password must be at most 256 characters.';
  if (pw.split('').toSet().length < 4) return 'The password is too repetitive. Use more different characters.';
  return null;
}

String _clock(DateTime t) {
  final l = t.toLocal();
  return '${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
}

class PanelSession extends ChangeNotifier {
  final ControlClient Function(String baseUrl) clientFor;

  /// The admin side of THIS PC (null when this app is not inside the GymBuddy folder).
  final LocalAccessApi? localAccess;
  final String localBaseUrl;

  /// Why THIS PC cannot be used (no GymBuddy folder, no Python environment); null = usable.
  final String? localUnavailableReason;

  /// Starts the server on this PC (the same detached start as `gymbuddy start`); returns a problem or null.
  final Future<String?> Function()? startLocalServer;
  final SessionStore store;
  final HistoryStore history;
  final String deviceName;

  /// How often a pending panel asks whether it was approved. The server allows 10 pair/claim attempts per
  /// 10 minutes from one address, so this must stay above a minute.
  final Duration claimEvery;
  final DateTime Function() now;

  PanelSession({
    required this.clientFor,
    required this.store,
    required this.history,
    this.localAccess,
    this.localBaseUrl = 'http://127.0.0.1:8000',
    this.localUnavailableReason,
    this.startLocalServer,
    this.deviceName = 'Windows panel',
    this.claimEvery = const Duration(seconds: 70),
    DateTime Function()? now,
  }) : now = now ?? DateTime.now;

  PanelStage stage = PanelStage.loading;
  ServerKind kind = ServerKind.thisPc;
  String baseUrl = '';
  List<String> addresses = [];
  bool busy = false;

  /// A plain sentence shown in red (what went wrong and what to do).
  String? error;

  /// A plain sentence shown neutral (progress, hints).
  String? notice;

  /// THIS PC: is the server answering? null = not checked yet.
  bool? localServerUp;
  StoredSession? session;
  ControlClient? client;

  /// Bumps on every sign-in and sign-out, so the home screen is rebuilt from scratch.
  int generation = 0;

  /// A pairing code that came with a pasted QR text; the sign-in form starts with it.
  String draftCode = '';

  String? _pendingId, _pendingSecret;
  DateTime? pendingSince, nextClaimAt;

  /// The waiting panel's id (not a secret: the owner approves it by this id).
  String get pendingDeviceId => _pendingId ?? '';
  String pendingOperator = '';
  Timer? _claimTimer;
  bool _disposed = false;

  bool get isThisPc => kind == ServerKind.thisPc;
  bool get thisPcAvailable => localUnavailableReason == null && localAccess != null;
  String get hostLabel => Uri.tryParse(baseUrl)?.authority ?? baseUrl;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<T?> _busy<T>(Future<T> Function() f) async {
    busy = true;
    _notify();
    try {
      return await f();
    } finally {
      busy = false;
      _notify();
    }
  }

  // ------------------------------------------------------------- start
  Future<void> init() async {
    addresses = await history.load();
    final s = await store.load();
    if (s != null) {
      kind = s.kind;
      baseUrl = s.baseUrl;
      client = clientFor(s.baseUrl)..token = s.token;
      session = s;
      stage = PanelStage.ready;
      generation++;
    } else {
      stage = PanelStage.choose;
    }
    _notify();
  }

  void back() {
    _stopClaim();
    error = null;
    notice = null;
    stage = PanelStage.choose;
    _notify();
  }

  // ------------------------------------------------------------ THIS PC
  Future<void> chooseThisPc() async {
    error = null;
    notice = null;
    kind = ServerKind.thisPc;
    baseUrl = localBaseUrl;
    client = clientFor(baseUrl);
    if (!thisPcAvailable) {
      error = localUnavailableReason ?? "This PC can't run the server.";
      _notify();
      return;
    }
    await _busy(refreshThisPc);
  }

  /// Is the server up, and does it have any login yet? Picks firstRun or signIn.
  Future<void> refreshThisPc() async {
    final c = client ??= clientFor(baseUrl);
    final up = await c.health();
    localServerUp = up;
    if (!up) {
      stage = PanelStage.signIn;
      return;
    }
    try {
      final ops = await localAccess!.operators();
      stage = ops.isEmpty ? PanelStage.firstRun : PanelStage.signIn;
    } on ApiException catch (e) {
      stage = PanelStage.signIn;
      error = e.message;
    }
  }

  Future<void> startThisPcServer() => _busy(() async {
    error = null;
    notice = 'Starting the server...';
    _notify();
    final problem = await (startLocalServer?.call() ?? Future.value("This window can't start the server."));
    notice = null;
    if (problem != null) error = problem;
    await refreshThisPc();
  });

  /// First run on THIS PC: create the first server login (local admin route), then sign in with it.
  Future<void> createFirstLogin(String name, String password, String confirm) async {
    error = null;
    final problem = operatorNameProblem(name) ??
        operatorPasswordProblem(password) ??
        (password == confirm ? null : 'The two passwords are not the same.');
    if (problem != null) {
      error = problem;
      _notify();
      return;
    }
    await _busy(() async {
      try {
        await localAccess!.addOperator(name, password);
      } on ApiException catch (e) {
        error = e.message;
        return;
      }
      await _signInThisPc(name, password);
    });
  }

  // ---------------------------------------------------------- ANOTHER
  /// Returns false (and says why) when the address is not usable.
  Future<bool> chooseRemote(String address) async {
    error = null;
    notice = null;
    // The pairing QR's text pasted whole: take its first address and keep its code for the sign-in form.
    final payload = parsePairingPayload(address);
    if (payload != null) {
      address = payload.addresses.first;
      draftCode = payload.code;
    }
    final url = normalizeServerAddress(address);
    if (url == null) {
      error = 'That is not a server address. Type it like 192.168.1.20:8000 or https://gym.example.com';
      _notify();
      return false;
    }
    kind = isLoopbackAddress(url) && thisPcAvailable ? ServerKind.thisPc : ServerKind.remote;
    if (kind == ServerKind.thisPc) {
      await chooseThisPc();
      return true;
    }
    baseUrl = url;
    client = clientFor(url);
    stage = PanelStage.signIn;
    _notify();
    return true;
  }

  Future<void> forgetAddress(String a) async {
    addresses = addresses.where((x) => x != a).toList();
    await history.save(addresses);
    _notify();
  }

  // ------------------------------------------------------------ sign in
  /// THIS PC: [code] is ignored (fetched automatically). ANOTHER SERVER: [code] is the pairing code.
  Future<void> signIn({required String operator, required String password, String code = '', ControlLevel level = ControlLevel.control}) async {
    error = null;
    notice = null;
    final problem = operatorNameProblem(operator) ?? (password.isEmpty ? 'Type the password.' : null);
    if (problem != null) {
      error = problem;
      _notify();
      return;
    }
    if (isThisPc) {
      await _busy(() => _signInThisPc(operator, password));
      return;
    }
    if (normalizePairingCode(code).length < 6) {
      error = 'Type the pairing code. Make one on the server\'s PC with "gymbuddy devices pair" or in its Access tab.';
      _notify();
      return;
    }
    await _busy(() async {
      try {
        final r = await client!.pair(code: code, operator: operator, password: password, deviceName: deviceName, level: level);
        await _afterPair(r, operator);
      } on ControlException catch (e) {
        error = e.message;
      }
    });
  }

  Future<void> _signInThisPc(String operator, String password) async {
    final PairingCode code;
    try {
      code = await localAccess!.createPairing();
    } on ApiException catch (e) {
      error = e.message;
      return;
    }
    try {
      final r = await client!.pair(
        code: code.code,
        operator: operator,
        password: password,
        deviceName: deviceName,
        level: ControlLevel.full,
      );
      await _afterPair(r, operator);
    } on ControlException catch (e) {
      error = e.kind == ControlFailure.pairingFailed ? await _localLoginProblem(operator) : e.message;
    }
  }

  /// THIS PC can see why a login failed (the code was fresh, so it was the login).
  Future<String> _localLoginProblem(String operator) async {
    const wrong = 'Wrong login name or password. After 5 wrong passwords in a row the login is locked for a while.';
    try {
      final name = operator.trim().toLowerCase();
      final ops = await localAccess!.operators();
      final op = ops.where((o) => o.name == name).firstOrNull;
      if (op == null) return wrong;
      if (op.disabled) return 'The login "$name" is switched off. Switch it on again in the Access tab of a signed-in panel.';
      if (op.lockedAt(now())) {
        final until = DateTime.tryParse(op.lockedUntil);
        return 'The login "$name" is locked after too many wrong passwords. Try again after ${until == null ? 'a while' : _clock(until)}.';
      }
    } on ApiException {
      // fall back to the general sentence
    }
    return wrong;
  }

  Future<void> _afterPair(PairResult r, String operator) async {
    if (r.approved) {
      await _finish(r.token!, r.level, r.deviceId);
      return;
    }
    if ((r.claimSecret ?? '').isEmpty) {
      error = 'The server answered in a way this panel does not understand. Update the panel or the server.';
      return;
    }
    _pendingId = r.deviceId;
    _pendingSecret = r.claimSecret;
    pendingOperator = operator.trim().toLowerCase();
    pendingSince = now();
    stage = PanelStage.pending;
    _scheduleClaim(claimEvery);
  }

  void _scheduleClaim(Duration d) {
    _claimTimer?.cancel();
    nextClaimAt = now().add(d);
    _claimTimer = Timer(d, () => unawaited(pollClaim()));
  }

  void _stopClaim() {
    _claimTimer?.cancel();
    _claimTimer = null;
    _pendingId = null;
    _pendingSecret = null;
    nextClaimAt = null;
  }

  /// Asks once whether the owner approved this panel. Called by the timer and by "Check now".
  Future<void> pollClaim() async {
    final id = _pendingId, secret = _pendingSecret;
    if (id == null || secret == null || stage != PanelStage.pending) return;
    try {
      final r = await client!.claim(id, secret);
      if (stage != PanelStage.pending || _pendingId != id) return;
      if (r.approved) {
        _stopClaim();
        await _finish(r.token!, r.level, id);
        return;
      }
      notice = null;
      _scheduleClaim(claimEvery);
    } on ControlException catch (e) {
      if (stage != PanelStage.pending || _pendingId != id) return;
      switch (e.kind) {
        case ControlFailure.unreachable || ControlFailure.timeout:
          notice = "Can't reach the server right now. Still waiting; this panel asks again by itself.";
          _scheduleClaim(claimEvery);
        case ControlFailure.rateLimited:
          notice = 'The server asked this panel to slow down. It asks again by itself.';
          _scheduleClaim(Duration(seconds: (e.retryAfterS ?? claimEvery.inSeconds).clamp(5, 3600)));
        default:
          _stopClaim();
          stage = PanelStage.signIn;
          error = e.message;
      }
    } finally {
      _notify();
    }
  }

  void cancelPending() {
    _stopClaim();
    stage = PanelStage.signIn;
    notice = 'Stopped waiting. The request stays on the server until the owner refuses it or it expires after a day.';
    _notify();
  }

  Future<void> _finish(String token, ControlLevel? level, String deviceId) async {
    final c = client!..token = token;
    var lv = level ?? ControlLevel.watch;
    var op = pendingOperator, dev = deviceName;
    try {
      final me = await c.me();
      lv = me.level;
      op = me.operator;
      dev = me.device;
    } on ControlException {
      // the level from the pairing answer is good enough; the home screen reads /control/me again
    }
    final s = StoredSession(kind: kind, baseUrl: baseUrl, token: token, deviceId: deviceId, operator: op, device: dev, level: lv);
    session = s;
    final kept = await store.save(s);
    notice = kept
        ? null
        : 'Signed in. This PC could not keep the sign-in protected, so you will be asked to sign in again next time.';
    if (kind == ServerKind.remote) {
      addresses = pushHistory(addresses, baseUrl);
      await history.save(addresses);
    }
    error = null;
    stage = PanelStage.ready;
    generation++;
  }

  // ----------------------------------------------------------- sign out
  /// Deletes the stored sign-in. On THIS PC the panel is also revoked on the server (it can do that locally);
  /// another server keeps listing it until its owner revokes it there.
  Future<void> signOut() async {
    final s = session;
    _stopClaim();
    await store.clear();
    client?.clearToken();
    session = null;
    if (s != null && s.kind == ServerKind.thisPc && s.deviceId.isNotEmpty && localAccess != null) {
      try {
        await localAccess!.revokePanel(s.deviceId);
      } on ApiException {
        // the server is off: the token is gone from this PC anyway
      }
    }
    error = null;
    notice = s != null && s.kind == ServerKind.remote
        ? 'Signed out. The server still lists this panel until its owner revokes it on the server\'s PC.'
        : 'Signed out.';
    stage = PanelStage.choose;
    generation++;
    _notify();
  }

  /// The server said the token is no longer valid (revoked, login disabled): back to sign-in, said plainly.
  Future<void> sessionEnded(String message) async {
    if (stage != PanelStage.ready) return;
    await store.clear();
    client?.clearToken();
    session = null;
    generation++;
    if (isThisPc && thisPcAvailable) {
      stage = PanelStage.signIn;
      _notify();
      await _busy(refreshThisPc);
    } else {
      stage = PanelStage.signIn;
    }
    error = message;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    _claimTimer?.cancel();
    super.dispose();
  }
}
