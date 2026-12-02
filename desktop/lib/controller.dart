// Server process management + 2s polling. All errors become plain-language text in [error];
// nothing here ever throws into the UI.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'control_api.dart';
import 'session.dart' show operatorNameProblem, operatorPasswordProblem;

enum ServerPhase { unknown, stopped, starting, running, stopping }

/// Runs a short-lived command and returns when it exits. The server itself is never started through this
/// as a child: `gymbuddy_cli.py start` launches it detached (own process group, no window), so closing this
/// window can never stop it (ADDENDUM S1).
typedef CliRunner = Future<ProcessResult> Function(
  String exe,
  List<String> args,
  String workingDirectory,
  Map<String, String> env,
);

/// Tiny key/value store for window preferences (default: a JSON file inside the data folder).
abstract class PrefsStore {
  Future<Map<String, dynamic>> read();
  Future<void> write(Map<String, dynamic> values);
}

class FilePrefsStore implements PrefsStore {
  final String path;
  FilePrefsStore(this.path);
  @override
  Future<Map<String, dynamic>> read() async {
    try {
      final j = jsonDecode(await File(path).readAsString());
      return j is Map<String, dynamic> ? j : {};
    } catch (_) {
      return {};
    }
  }

  @override
  Future<void> write(Map<String, dynamic> values) async {
    try {
      await File(path).writeAsString(jsonEncode(values));
    } catch (_) {
      // a preference that cannot be saved only means the notice may show once more
    }
  }
}

/// What turning on "Start the server when I sign in to Windows" does (shown before it is turned on).
String autostartExplanation() =>
    "This adds a Task Scheduler task named 'GymBuddy Server' for your Windows user only. "
    'When you sign in, it starts the GymBuddy server in the background (hidden, no window) if it is not already running. '
    'It needs no administrator rights, stores no password and changes no system-wide setting. '
    'Turn it off here any time, or with "gymbuddy autostart off".';

const exitNoticeText = 'The server keeps running in the background. Stop it with the Stop button or "gymbuddy stop".';

Future<List<String>> _readLogTail(String path) async {
  try {
    final lines = await File(path).readAsLines();
    return lines.length > 60 ? lines.sublist(lines.length - 60) : lines;
  } catch (_) {
    return [];
  }
}

/// ADDENDUM C2: who this panel is signed in as. Null = the old admin-key window (tests, legacy).
class ControlLogin {
  /// true = another server (no Start/Stop, no Phone tab, no admin key).
  final bool remote;
  final String server, deviceId;
  String operator, device;
  ControlLevel level;

  /// How the sign-in is kept on this PC (shown in the Access tab).
  final String storage;
  ControlLogin({
    required this.remote,
    required this.server,
    this.deviceId = '',
    this.operator = '',
    this.device = '',
    this.level = ControlLevel.watch,
    this.storage = '',
  });

  String get serverLabel => Uri.tryParse(server)?.authority ?? server;
}

class ServerController extends ChangeNotifier {
  final AdminApi api;
  final RepoPaths paths;
  final int port;

  /// ADDENDUM C2: the signed-in control login (null = old admin-key window).
  final ControlLogin? login;

  /// THIS PC's admin side for the Access tab (operators, pairing, approval, switches). Null for another server.
  final LocalAccessApi? access;
  final DateTime Function() now;
  final Duration pollEvery, startTimeout, stopGrace;
  final CliRunner _run;
  final bool Function(String path) _exists;
  final PrefsStore _prefs;
  final Future<List<String>> Function() _logTail;

  ServerController({
    required this.api,
    required this.paths,
    this.port = 8000,
    this.pollEvery = const Duration(seconds: 2),
    this.startTimeout = const Duration(seconds: 30),
    this.stopGrace = const Duration(seconds: 5),
    CliRunner? cliRunner,
    bool Function(String path)? fileExists,
    PrefsStore? prefs,
    Future<List<String>> Function()? logTail,
    this.login,
    this.access,
    DateTime Function()? now,
  }) : now = now ?? DateTime.now,
       _run =
           cliRunner ?? ((exe, args, cwd, env) => Process.run(exe, args, workingDirectory: cwd, environment: env)),
       _exists = fileExists ?? ((p) => File(p).existsSync()),
       _prefs = prefs ?? FilePrefsStore('${paths.dataPath}\\gui_prefs.json'),
       _logTail = logTail ?? (() => _readLogTail('${paths.dataPath}\\server.out.log'));

  ServerPhase phase = ServerPhase.unknown;
  bool controllable = true;
  ServerStatus? status;
  List<ClientInfo> clients = [];
  List<UserInfo> users = [];
  McpConfig? mcp;
  List<McpCall> mcpCalls = [];
  List<String> logs = [];
  String? error;
  // 0 Devices, 1 MCP, 2 Users, 3 Logs, 4 Products, 5 Public access, 6 Console, 7 Phone (USB; polls itself),
  // 8 Access, 9 Audit (ADDENDUM C2)
  // - only the visible tab is polled
  int activeTab = 0;
  int _pollCount = 0;

  Timer? _timer;
  bool _polling = false, _disposed = false;

  bool get busy => phase == ServerPhase.starting || phase == ServerPhase.stopping;

  /// Connected to another server: no Start/Stop, no Phone tab, no local-only features.
  bool get remote => login?.remote ?? false;

  /// null = this panel may do [a]; otherwise one plain sentence why not (shown as a tooltip).
  String? whyNot(PanelAction a) => levelBlockReason(a, login?.level);
  bool get isRunning => phase == ServerPhase.running;
  int get devicesConnected => status?.devicesConnected ?? clients.length;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void startPolling() {
    _timer?.cancel();
    unawaited(poll());
    if (!remote) unawaited(refreshAutostart());
    _timer = Timer.periodic(pollEvery, (_) => poll());
  }

  void setActiveTab(int i) {
    if (activeTab == i) return;
    activeTab = i;
    unawaited(poll());
  }

  void clearError() {
    error = null;
    _notify();
  }

  Future<void> poll() async {
    if (_polling || _disposed || busy) return;
    _polling = true;
    try {
      await _refresh();
    } catch (e) {
      error = 'Something unexpected happened while checking the server: $e';
    } finally {
      _polling = false;
      _notify();
    }
  }

  Future<void> _refresh() async {
    try {
      status = await api.status();
      phase = ServerPhase.running;
      controllable = true;
    } on ApiException catch (e) {
      status = null;
      if (await api.health()) {
        phase = ServerPhase.running;
        controllable = false;
        error ??= "The server is running, but this window can't control it. ${e.message}";
      } else {
        phase = ServerPhase.stopped;
        controllable = true;
        clients = [];
        if (error != null && error!.startsWith('The server is running')) error = null;
      }
      return;
    }
    try {
      if (!_meChecked) await _refreshMe();
      clients = await api.clients();
      switch (activeTab) {
        case 1 when !remote:
          mcp = await api.getMcp();
          mcpCalls = await api.mcpLog();
        case 2:
          users = await api.users();
          if (!remote) await _refreshFeedbackBadges(); // feedback is only on the server's own PC
        case 3:
          logs = await api.logs();
        case 4 when !remote:
          await _refreshProducts();
        case 5:
          await _refreshPublic();
        case 6:
          await _refreshConsole();
        case 8:
          await _refreshAccess();
        case 9:
          await _refreshAudit();
        default:
          // The Console badge stays roughly current on other tabs (one small call every ~10 s).
          if (_pollCount++ % 5 == 0) await _refreshErrors();
      }
      if (error != null && error!.startsWith('The server is running')) error = null;
    } on ApiException catch (e) {
      error = e.message;
    }
  }

  // ------------------------------------------------------------- start
  Future<void> start() async {
    if (busy || remote) return;
    error = null;
    phase = ServerPhase.starting;
    _notify();
    try {
      await _doStart();
    } catch (e) {
      phase = ServerPhase.stopped;
      error = "Couldn't start the server: $e";
    }
    _notify();
    await poll();
  }

  Future<void> _doStart() async {
    if (await api.health()) {
      phase = ServerPhase.running; // already running somewhere: adopt it
      return;
    }
    if (!_exists(paths.venvPython)) {
      phase = ServerPhase.stopped;
      error = "The server's Python environment is missing. Run scripts\\setup.ps1 once, then try again.";
      return;
    }
    // The same detached start as `gymbuddy start`: hidden, own process group, not a child of this window.
    ProcessResult? res;
    try {
      res = await _run(paths.venvPython, [paths.cliScript, 'start'], paths.serverDir, _cliEnv()).timeout(
        startTimeout + const Duration(seconds: 15),
      );
    } on TimeoutException {
      res = null;
    }
    final deadline = DateTime.now().add(res == null ? Duration.zero : startTimeout);
    while (true) {
      if (await api.health()) {
        phase = ServerPhase.running;
        return;
      }
      if (!DateTime.now().isBefore(deadline) || (res != null && res.exitCode != 0)) break;
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
    phase = ServerPhase.stopped;
    final out = <String>[
      ...?res?.stderr.toString().split('\n'),
      ...?res?.stdout.toString().split('\n'),
      ...await _logTail(),
    ];
    error = res != null && res.exitCode != 0
        ? "The server didn't start. ${explainStartFailure(out, port)}"
        : "The server didn't finish starting within ${startTimeout.inSeconds} seconds. ${explainStartFailure(out, port)}";
  }

  Map<String, String> _cliEnv() => {
    'GYMBUDDY_PORT': '$port',
    if ((paths.dataDir ?? '').trim().isNotEmpty) 'GYMBUDDY_DATA': paths.dataDir!.trim(),
  };

  // -------------------------------------------------------------- stop
  Future<void> stop() async {
    if (busy || remote) return;
    error = null;
    phase = ServerPhase.stopping;
    _notify();
    try {
      await _doStop();
    } catch (e) {
      error = 'Something went wrong while stopping the server: $e';
    }
    phase = (await api.health()) ? ServerPhase.running : ServerPhase.stopped;
    if (phase == ServerPhase.stopped) {
      status = null;
      clients = [];
    }
    _notify();
    await poll();
  }

  Future<void> _doStop() async {
    String? askError;
    try {
      await api.shutdown();
    } on ApiException catch (e) {
      askError = e.message;
    }
    if (askError == null) {
      final deadline = DateTime.now().add(stopGrace);
      while (DateTime.now().isBefore(deadline)) {
        if (!(await api.health())) break;
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
    }
    if (await api.health()) {
      error = askError == null
          ? 'The server was asked to stop but is still running. Please try again.'
          : "Couldn't stop the server: $askError Try running \"gymbuddy stop\" in a terminal.";
    }
  }

  // ------------------------------------------------- leaving + start with Windows (ADDENDUM S1)
  /// The one-line "server keeps running" notice, only the first time the window is closed while the server
  /// runs; null when there is nothing to say (server stopped, or already told).
  Future<String?> takeExitNotice() async {
    if (!isRunning || remote) return null;
    final p = await _prefs.read();
    if (p['exit_notice_seen'] == true) return null;
    await _prefs.write({...p, 'exit_notice_seen': true});
    return exitNoticeText;
  }

  /// null = unknown (not asked yet, or the check failed).
  bool? autostartOn;
  bool autostartBusy = false;

  Future<ProcessResult?> _autostartCli(String sub) async {
    if (!_exists(paths.venvPython)) return null;
    try {
      return await _run(
        paths.venvPython,
        [paths.cliScript, 'autostart', sub],
        paths.serverDir,
        _cliEnv(),
      ).timeout(const Duration(seconds: 40));
    } catch (_) {
      return null;
    }
  }

  Future<void> refreshAutostart() async {
    final r = await _autostartCli('status');
    final text = r?.stdout.toString() ?? '';
    autostartOn = r == null || r.exitCode != 0
        ? null
        : text.contains(': ON')
        ? true
        : text.contains(': OFF')
        ? false
        : null;
    _notify();
  }

  /// Turns "start when I sign in" on or off through `gymbuddy autostart`; returns a plain sentence.
  Future<String> setAutostart(bool on) async {
    if (autostartBusy) return 'Please wait a moment.';
    autostartBusy = true;
    _notify();
    try {
      final r = await _autostartCli(on ? 'on' : 'off');
      if (r == null) return "Couldn't change it: the server's Python environment is missing or did not answer.";
      if (r.exitCode != 0) {
        final err = '${r.stderr}'.trim();
        final why = err.isNotEmpty ? err : '${r.stdout}'.trim().split('\n').last;
        return "Couldn't change it. $why";
      }
      await refreshAutostart();
      return on
          ? 'The server will start by itself when you sign in to Windows.'
          : 'The server will no longer start when you sign in.';
    } finally {
      autostartBusy = false;
      _notify();
    }
  }

  // ------------------------------------------------------ tab actions
  /// Each action returns a plain-language result message or throws [ApiException].
  Future<void> updateMcp(McpConfig c) async {
    final old = mcp;
    mcp = c;
    _notify();
    try {
      mcp = await api.setMcp(c);
    } on ApiException {
      mcp = old;
      rethrow;
    } finally {
      _notify();
    }
  }

  Future<String> resetPassword(UserInfo u, String password) async {
    await api.resetPassword(u.id, password);
    return 'Password for ${u.username} was changed.';
  }

  Future<String> setDisabled(UserInfo u, bool disabled) async {
    await api.setDisabled(u.id, disabled);
    users = await api.users();
    _notify();
    return disabled ? '${u.username} is now disabled and signed out.' : '${u.username} can sign in again.';
  }

  // ------------------------------------------- Users tab detail (ADDENDUM I)
  /// NEW feedback count per user id (red badges); filled while the Users tab is visible.
  Map<String, int> newFeedback = {};
  String? selectedUserId;
  List<FeedbackItem> userFeedback = [];
  bool feedbackLoading = false;
  String? feedbackError;

  /// Total NEW feedback for the tab label (server counter when known).
  int get feedbackNewTotal =>
      (status?.feedbackNew ?? 0) > 0 ? status!.feedbackNew : newFeedback.values.fold(0, (a, b) => a + b);

  UserInfo? get selectedUser {
    for (final u in users) {
      if (u.id == selectedUserId) return u;
    }
    return null;
  }

  Future<void> _refreshFeedbackBadges() async {
    final before = newFeedback[selectedUserId] ?? 0;
    try {
      final items = await api.feedback(status: 'new');
      final m = <String, int>{};
      for (final f in items) {
        if (f.status == 'new') m[f.userId] = (m[f.userId] ?? 0) + 1;
      }
      newFeedback = m;
    } on ApiException {
      newFeedback = {}; // older server without feedback: no badges, the detail pane explains
    }
    if (selectedUserId != null && (newFeedback[selectedUserId] ?? 0) != before && !feedbackLoading) {
      unawaited(loadFeedback());
    }
  }

  Future<void> selectUser(String? id) async {
    if (id == selectedUserId) return;
    selectedUserId = id;
    userFeedback = [];
    feedbackError = null;
    _notify();
    if (id == null) return;
    await loadFeedback();
  }

  Future<void> refreshDetail() => loadFeedback();

  /// After a purge: counts on the user list change.
  Future<void> refreshAfterPurge() async {
    try {
      users = await api.users();
    } on ApiException {
      // the list refreshes on the next poll
    }
    await loadFeedback();
    _notify();
  }

  Future<void> loadFeedback() async {
    final id = selectedUserId;
    if (id == null) return;
    feedbackLoading = true;
    _notify();
    try {
      final items = await api.feedback(userId: id);
      if (id != selectedUserId) return;
      items.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      userFeedback = items.where((f) => f.userId.isEmpty || f.userId == id).toList();
      feedbackError = null;
    } on ApiException catch (e) {
      if (id == selectedUserId) feedbackError = e.message;
    } finally {
      feedbackLoading = false;
      _notify();
    }
  }

  /// Optimistic status change; reverts and rethrows [ApiException] on failure.
  Future<String> setFeedbackStatus(FeedbackItem f, String newStatus) async {
    if (f.status == newStatus) return 'Nothing changed.';
    final uid = f.userId.isEmpty ? (selectedUserId ?? '') : f.userId;
    void apply(String from, String to) {
      userFeedback = [for (final x in userFeedback) x.id == f.id ? x.withStatus(to) : x];
      final delta = (to == 'new' ? 1 : 0) - (from == 'new' ? 1 : 0);
      if (delta != 0) {
        newFeedback = {...newFeedback, uid: ((newFeedback[uid] ?? 0) + delta).clamp(0, 1 << 30)};
        final s = status;
        if (s != null && s.feedbackNew + delta >= 0) status = _withFeedbackNew(s, s.feedbackNew + delta);
      }
      _notify();
    }

    apply(f.status, newStatus);
    try {
      await api.setFeedbackStatus(uid, f.id, newStatus);
    } on ApiException {
      apply(newStatus, f.status);
      rethrow;
    }
    return 'Marked as ${statusLabel(newStatus)}.';
  }

  static ServerStatus _withFeedbackNew(ServerStatus s, int n) => ServerStatus(
    tailscale: s.tailscale,
    addresses: s.addresses,
    running: s.running,
    version: s.version,
    uptimeS: s.uptimeS,
    port: s.port,
    lanUrl: s.lanUrl,
    devicesConnected: s.devicesConnected,
    mcp: s.mcp,
    apkPublished: s.apkPublished,
    apkVersion: s.apkVersion,
    apkBuild: s.apkBuild,
    feedbackNew: n,
    mediaBytes: s.mediaBytes,
  );

  // ------------------------------------------------- Products tab (ADDENDUM J)
  static const productPageSize = 50;
  ProductStats? productStats;
  List<ProductInfo> productList = [];
  int? productTotal;
  String productQuery = '';
  int productOffset = 0;
  bool productsLoading = false, productsLoaded = false;
  String? productsError;
  String? selectedBarcode;
  ProductInfo? selectedProduct;
  bool productLoading = false;
  String? productError;

  /// Bumped whenever a photo changes so thumbnails reload (image cache key).
  int photoRev = 0;

  bool get hasNextProductPage =>
      productTotal != null ? productOffset + productList.length < productTotal! : productList.length >= productPageSize;

  Future<void> _refreshProducts() async {
    final q = productQuery, off = productOffset;
    try {
      final results = await Future.wait([
        api.productStats(),
        api.products(query: q, limit: productPageSize, offset: off),
      ]);
      if (q != productQuery || off != productOffset) return; // a newer search started
      productStats = results[0] as ProductStats;
      final page = results[1] as ProductPage;
      productList = page.items;
      productTotal = page.total;
      productsError = null;
    } on ApiException catch (e) {
      if (q == productQuery && off == productOffset) productsError = e.message;
    } finally {
      productsLoaded = true;
    }
  }

  Future<void> loadProducts() async {
    productsLoading = true;
    _notify();
    try {
      await _refreshProducts();
    } finally {
      productsLoading = false;
      _notify();
    }
  }

  Future<void> searchProducts(String query) {
    productQuery = query.trim();
    productOffset = 0;
    return loadProducts();
  }

  Future<void> productPage(int delta) {
    productOffset = (productOffset + delta * productPageSize).clamp(0, 1 << 30);
    return loadProducts();
  }

  Future<void> selectProduct(String? barcode) async {
    selectedBarcode = barcode;
    ProductInfo? fromList;
    for (final p in productList) {
      if (p.barcode == barcode) fromList = p;
    }
    selectedProduct = fromList;
    productError = null;
    _notify();
    if (barcode != null) await loadSelectedProduct();
  }

  Future<void> loadSelectedProduct() async {
    final bc = selectedBarcode;
    if (bc == null) return;
    productLoading = true;
    _notify();
    try {
      final p = await api.product(bc);
      if (bc != selectedBarcode) return;
      selectedProduct = p;
      productError = null;
      _replaceInList(p);
    } on ApiException catch (e) {
      if (bc == selectedBarcode) productError = e.message;
    } finally {
      productLoading = false;
      _notify();
    }
  }

  void _replaceInList(ProductInfo p) {
    productList = [for (final x in productList) x.barcode == p.barcode ? p : x];
  }

  /// Saves edits (PUT). Returns a plain message; throws [ApiException] with a plain message.
  Future<String> saveProduct(ProductInfo edited) async {
    final problem = validateProduct(edited);
    if (problem != null) throw ApiException(problem);
    final saved = await api.updateProduct(edited) ?? edited;
    if (saved.barcode == selectedBarcode) selectedProduct = saved;
    _replaceInList(saved);
    _notify();
    unawaited(_refreshStatsQuietly());
    return 'Saved ${saved.name.isEmpty ? saved.barcode : saved.name}.';
  }

  Future<String> deleteProduct(ProductInfo p) async {
    await api.deleteProduct(p.barcode);
    productList = productList.where((x) => x.barcode != p.barcode).toList();
    if (productTotal != null && productTotal! > 0) productTotal = productTotal! - 1;
    if (selectedBarcode == p.barcode) {
      selectedBarcode = null;
      selectedProduct = null;
    }
    _notify();
    unawaited(loadProducts());
    return 'Deleted ${p.name.isEmpty ? p.barcode : p.name} and its photos.';
  }

  Future<String> deleteProductPhoto(ProductInfo p, String role) async {
    await api.deleteProductPhoto(p.barcode, role);
    _afterPhotoChange(p, role, false);
    return '${photoRoleLabel(role)} photo deleted.';
  }

  /// Checks type (by content) and size before uploading, like the server does.
  Future<String> replaceProductPhoto(ProductInfo p, String role, List<int> bytes) async {
    if (bytes.isEmpty) throw const ApiException('That file is empty.');
    if (bytes.length > maxProductPhotoBytes) {
      throw const ApiException('That photo is too big. Use a photo under 8 MB.');
    }
    final mime = sniffImageMime(bytes);
    if (mime == null) {
      throw const ApiException('That file is not a JPEG, PNG or WebP photo.');
    }
    await api.replaceProductPhoto(p.barcode, role, bytes, mime);
    _afterPhotoChange(p, role, true);
    return '${photoRoleLabel(role)} photo replaced.';
  }

  void _afterPhotoChange(ProductInfo p, String role, bool has) {
    photoRev++;
    final updated = p.copyWith(photos: {...p.photos, role: has});
    if (selectedBarcode == p.barcode) selectedProduct = updated;
    _replaceInList(updated);
    _notify();
    unawaited(_refreshStatsQuietly());
  }

  Future<void> _refreshStatsQuietly() async {
    try {
      productStats = await api.productStats();
      _notify();
    } on ApiException {
      // the next poll shows any problem
    }
  }

  // ------------------------------------------- Public access (ADDENDUM U)
  RegistrationInfo registration = const RegistrationInfo();
  String get registrationMode => registration.mode;
  List<InviteInfo> inviteList = [];
  String? publicError;
  bool publicLoaded = false;

  TunnelInfo tunnel = const TunnelInfo();
  bool tunnelBusy = false;

  Future<void> _refreshTunnel() async {
    try {
      tunnel = await api.tunnel();
    } on ApiException {
      // keep the last known state; the next poll tries again
    }
  }

  /// Starts the tunnel; returns a plain sentence for the snackbar.
  Future<String> startTunnel() => _tunnelAction(() => api.startTunnel(), (t) => switch (t.state) {
    'error' => t.error,
    'running' => 'The tunnel is on. Its address is shown below.',
    _ => 'Starting the tunnel. The address appears in a few seconds.',
  });

  Future<String> stopTunnel() => _tunnelAction(() => api.stopTunnel(), (_) => 'The tunnel is off.');

  Future<String> _tunnelAction(Future<TunnelInfo> Function() call, String Function(TunnelInfo) say) async {
    tunnelBusy = true;
    _notify();
    try {
      tunnel = await call();
      return say(tunnel);
    } finally {
      tunnelBusy = false;
      _notify();
    }
  }

  Future<void> _refreshPublic() async {
    await _refreshTunnel();
    try {
      registration = await api.getRegistration();
      inviteList = await api.invites();
      publicError = null;
    } on ApiException catch (e) {
      publicError = e.message;
    } finally {
      publicLoaded = true;
    }
  }

  Future<String> setRegistration(String mode) async {
    final old = registration;
    registration = RegistrationInfo(mode: mode, publicSeen: old.publicSeen, activeInvites: old.activeInvites);
    _notify();
    try {
      registration = await api.setRegistration(mode);
    } on ApiException {
      registration = old;
      rethrow;
    } finally {
      _notify();
    }
    return switch (registrationMode) {
      'invite' => 'New accounts now need an invite code.',
      'closed' => 'Registration is closed. Nobody can create an account.',
      _ => 'Anyone who can reach the server can create an account.',
    };
  }

  /// Returns the new invite (its code is shown once by the UI).
  Future<InviteInfo> createInvite({String label = '', int? expiresHours}) async {
    final inv = await api.createInvite(label: label, expiresHours: expiresHours);
    try {
      inviteList = await api.invites();
      registration = await api.getRegistration();
    } on ApiException {
      inviteList = [inv, ...inviteList];
    }
    _notify();
    return inv;
  }

  Future<String> revokeInvite(InviteInfo i) async {
    await api.revokeInvite(i.id);
    try {
      inviteList = await api.invites();
      registration = await api.getRegistration();
    } on ApiException {
      // the next poll refreshes the list
    }
    _notify();
    return 'Invite revoked. That code no longer works.';
  }

  Future<String> backup() async {
    final path = await api.backup();
    if (path.isEmpty) return 'Backup saved.';
    // over /control the server gives the file name only (never a path on its disk)
    return path.contains('/') || path.contains(r'\') ? 'Backup saved to $path' : 'Backup saved on the server as $path';
  }

  // -------------------------------------------------- Console tab (ADDENDUM L1)
  /// Events kept on screen (the server keeps 5000 too).
  static const consoleMaxEvents = 5000;
  List<LogEvent> consoleEvents = [];
  int _consoleNextSeq = 0;
  ErrorList consoleErrors = const ErrorList();

  /// Tracebacks fetched on demand (error id -> full error).
  final Map<String, ServerErrorInfo> errorDetails = {};
  ActivityInfo? activity;
  ServerStats? serverStats;

  /// True when the server is older than ADDENDUM L1 (404 / no `events`): the tab says so plainly.
  bool consoleMissing = false;
  bool consoleLoaded = false;
  String? consoleError;

  int get unackedErrors => consoleMissing ? 0 : consoleErrors.unacked;

  static bool _isMissing(ApiException e) => e.status == 404;

  Future<void> _refreshErrors() async {
    try {
      consoleErrors = await api.errors();
    } on ApiException catch (e) {
      if (_isMissing(e)) consoleMissing = true;
    }
  }

  Future<void> _refreshConsole() async {
    try {
      final since = _consoleNextSeq;
      final page = await api.events(n: since == 0 ? 1000 : 2000, since: since);
      if (!page.hasEvents) {
        consoleMissing = true;
        return;
      }
      consoleMissing = false;
      if (page.nextSeq < since) {
        // The server restarted (its numbering began again): keep what is on screen, read the new run from 0.
        _consoleNextSeq = 0;
        return;
      }
      final fresh = page.events.where((e) => e.seq > since).toList();
      if (fresh.isNotEmpty) {
        final all = [...consoleEvents, ...fresh];
        consoleEvents = all.length > consoleMaxEvents ? all.sublist(all.length - consoleMaxEvents) : all;
      }
      _consoleNextSeq = page.nextSeq;
      final results = await Future.wait([api.errors(), api.activity(), api.stats()]);
      consoleErrors = results[0] as ErrorList;
      activity = results[1] as ActivityInfo;
      serverStats = results[2] as ServerStats;
      consoleError = null;
    } on ApiException catch (e) {
      if (_isMissing(e)) {
        consoleMissing = true;
      } else {
        consoleError = e.message;
      }
    } finally {
      consoleLoaded = true;
    }
  }

  /// Loads (once) the traceback of an error; returns null and sets nothing on failure.
  Future<ServerErrorInfo?> loadErrorDetail(String id) async {
    final have = errorDetails[id];
    if (have != null) return have;
    try {
      final d = await api.errorDetail(id);
      errorDetails[id] = d;
      _notify();
      return d;
    } on ApiException {
      return null;
    }
  }

  Future<String> ackError(ServerErrorInfo e) async {
    await api.ackError(e.id);
    _markAcked({e.id});
    return 'Marked as seen.';
  }

  Future<String> ackAllErrors() async {
    await api.ackAllErrors();
    _markAcked({for (final e in consoleErrors.errors) e.id});
    return 'All errors marked as seen.';
  }

  void _markAcked(Set<String> ids) {
    final list = [for (final x in consoleErrors.errors) ids.contains(x.id) ? x.withAcked() : x];
    consoleErrors = ErrorList(errors: list, unacked: list.where((x) => !x.acked).length);
    for (final id in ids) {
      final d = errorDetails[id];
      if (d != null) errorDetails[id] = d.withAcked();
    }
    _notify();
  }

  // ------------------------------------------------ Access + Audit (ADDENDUM C2)
  bool _meChecked = false;

  /// Reads /control/me once per session (and on the Access tab), so the level shown is the server's.
  Future<void> _refreshMe() async {
    final a = api, l = login;
    _meChecked = true;
    if (a is! ControlAdminApi || l == null) return;
    try {
      final me = await a.me();
      l
        ..level = me.level
        ..operator = me.operator
        ..device = me.device;
      a.level = me.level;
    } on ApiException {
      _meChecked = false; // try again next poll
    }
  }

  List<OperatorInfo> operators = [];
  List<PanelDevice> panels = [];
  ControlSettings? controlSettings;
  String? accessError;
  bool accessLoaded = false;

  /// The pairing code on screen (THIS PC only); it expires 5 minutes after it was made.
  PairingCode? pairing;

  Future<void> _refreshAccess() async {
    await _refreshMe();
    final acc = access;
    if (acc == null) {
      accessLoaded = true;
      return;
    }
    try {
      final r = await Future.wait([acc.operators(), acc.panels(), acc.settings()]);
      operators = r[0] as List<OperatorInfo>;
      panels = r[1] as List<PanelDevice>;
      controlSettings = r[2] as ControlSettings;
      accessError = null;
    } on ApiException catch (e) {
      accessError = e.message;
    } finally {
      accessLoaded = true;
    }
  }

  Future<void> refreshAccess() async {
    await _refreshAccess();
    _notify();
  }

  LocalAccessApi _acc() {
    final a = access;
    if (a == null) throw const ApiException(localOnlyMessage);
    return a;
  }

  /// Makes a new one-time pairing code (5 minutes, single use) for another panel.
  Future<String> createPairing() async {
    pairing = await _acc().createPairing();
    _notify();
    return 'Pairing code ready. It works once, for 5 minutes.';
  }

  void clearPairing() {
    pairing = null;
    _notify();
  }

  Future<String> addOperator(String name, String password, String confirm) async {
    final problem =
        operatorNameProblem(name) ??
        operatorPasswordProblem(password) ??
        (password == confirm ? null : 'The two passwords are not the same.');
    if (problem != null) throw ApiException(problem);
    final o = await _acc().addOperator(name, password);
    await refreshAccess();
    return 'Login "${o.name}" created.';
  }

  Future<String> setOperatorDisabled(OperatorInfo o, bool disabled) async {
    await _acc().setOperatorDisabled(o.name, disabled);
    await refreshAccess();
    return disabled
        ? 'Login "${o.name}" is switched off. Its panels stop working at once.'
        : 'Login "${o.name}" can sign in again.';
  }

  Future<String> approvePanel(PanelDevice d, ControlLevel level) async {
    await _acc().approvePanel(d.id, level: level);
    await refreshAccess();
    return '"${d.name}" approved as ${levelLabel(level)}. It picks up its sign-in by itself within about a minute.';
  }

  Future<String> revokePanel(PanelDevice d) async {
    await _acc().revokePanel(d.id);
    await refreshAccess();
    return d.pending ? 'Request from "${d.name}" refused.' : '"${d.name}" can no longer control the server.';
  }

  Future<String> setRemoteControl(bool on) async {
    controlSettings = await _acc().setSettings(remoteEnabled: on);
    _notify();
    return on
        ? 'Remote control is on. Paired panels on other devices can now reach this server.'
        : 'Remote control is off. Only panels on this PC work.';
  }

  Future<String> setAllowLanHttp(bool on) async {
    controlSettings = await _acc().setSettings(allowLanHttp: on);
    _notify();
    return on
        ? 'Panels on your home network may use plain http.'
        : 'Plain http on the home network is off. Remote panels need the https address.';
  }

  List<AuditEntry> auditEntries = [];
  String? auditError;
  bool auditLoaded = false;

  Future<void> _refreshAudit() async {
    final a = api;
    if (a is! ControlAdminApi) {
      auditError = 'The audit list needs a server login. Sign in to see it.';
      auditLoaded = true;
      return;
    }
    try {
      auditEntries = await a.audit(n: 500);
      auditError = null;
    } on ApiException catch (e) {
      auditError = e.message;
    } finally {
      auditLoaded = true;
    }
  }

  Future<void> refreshAudit() async {
    await _refreshAudit();
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}

String statusLabel(String s) => switch (s) {
  'seen' => 'Seen',
  'done' => 'Done',
  _ => 'New',
};

/// Turns uvicorn output into a human hint.
String explainStartFailure(List<String> output, int port) {
  final all = output.join('\n').toLowerCase();
  if (all.contains('10048') || all.contains('address already in use')) {
    return 'Another program is already using port $port. Close it and try again.';
  }
  if (all.contains('modulenotfounderror') || all.contains('no module named')) {
    return 'Some server packages are missing. Run scripts\\setup.ps1 once, then try again.';
  }
  final last = output.where((l) => l.trim().isNotEmpty).toList();
  return last.isEmpty ? '' : 'Last message from the server: ${last.last.trim()}';
}
