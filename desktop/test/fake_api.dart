import 'dart:io';

import 'package:gymbuddy_server_gui/api.dart';

/// In-memory stand-in for the /admin/* API (the real one is built in parallel).
class FakeAdminApi implements AdminApi {
  bool up;
  bool tokenOk;
  int shutdownCalls = 0;
  bool stopsOnShutdown;
  List<ClientInfo> clientList;
  List<UserInfo> userList;
  /// running | needs_login | stopped | not_installed
  String tailscaleState = 'running';
  /// ADDENDUM U: Funnel on/off (public https address) and registration control.
  bool funnelActive = false;
  String registrationMode = 'open';
  bool registrationExplicit = true;
  bool registrationMissing = false;
  List<InviteInfo> inviteList = [];

  /// Cloudflare tunnel fake: stopped | starting | running | error.
  String tunnelState = 'stopped';
  bool tunnelInstalled = true;

  /// When true, start answers 'starting' and stays there until the test changes [tunnelState].
  bool tunnelSlow = false;
  String tunnelError = '';
  final List<String> tunnelCalls = [];
  final List<String> inviteCalls = [];
  int _inviteSeq = 0;
  McpConfig mcp = const McpConfig(enabled: true, tools: {'list_users': true, 'add_note': false});

  FakeAdminApi({
    this.up = true,
    this.tokenOk = true,
    this.stopsOnShutdown = true,
    this.clientList = const [],
    this.userList = const [],
  });

  void _check() {
    if (!up) throw const ApiException("Can't reach the server on this computer.");
    if (!tokenOk) throw const ApiException('bad key', 403);
  }

  @override
  String get baseUrl => 'http://127.0.0.1:8000';
  @override
  Future<bool> health() async => up;
  @override
  Future<ServerStatus> status() async {
    _check();
    final ts = switch (tailscaleState) {
      'running' => const TailscaleInfo(
        installed: true,
        state: 'running',
        ip: '100.101.102.103',
        dnsName: 'laptop.tail1234.ts.net',
        url: 'http://100.101.102.103:8000',
        nameUrl: 'http://laptop.tail1234.ts.net:8000',
      ),
      'not_installed' => const TailscaleInfo(state: 'not_installed'),
      final s => TailscaleInfo(installed: true, state: s),
    };
    final tsF = funnelActive
        ? TailscaleInfo(
            installed: ts.installed,
            state: ts.state,
            ip: ts.ip,
            dnsName: ts.dnsName,
            url: ts.url,
            nameUrl: ts.nameUrl,
            funnelActive: true,
            funnelUrl: 'https://laptop.tail1234.ts.net',
          )
        : ts;
    return ServerStatus(
      tailscale: tsF,
      addresses: [
        const AddressInfo('lan', 'http://192.168.1.5:8000'),
        if (ts.running) AddressInfo('tailscale', ts.url),
        if (funnelActive) const AddressInfo('public', 'https://laptop.tail1234.ts.net'),
        if (tunnelState == 'running') const AddressInfo('tunnel', 'https://fake-words.trycloudflare.com'),
      ],
      version: '0.3.0',
      lanUrl: 'http://192.168.1.5:8000',
      devicesConnected: clientList.length,
      mcp: mcp,
      feedbackNew: feedbackList.where((f) => f.status == 'new').length,
      mediaBytes: 3 * 1024 * 1024,
    );
  }

  TunnelInfo _tun() => TunnelInfo(
    installed: tunnelInstalled,
    state: tunnelState,
    url: tunnelState == 'running' ? 'https://fake-words.trycloudflare.com' : '',
    error: tunnelState == 'error' ? tunnelError : '',
  );

  @override
  Future<TunnelInfo> tunnel() async {
    _check();
    return _tun();
  }

  @override
  Future<TunnelInfo> startTunnel() async {
    _check();
    tunnelCalls.add('start');
    if (!tunnelInstalled) {
      tunnelState = 'error';
      tunnelError = 'cloudflared.exe is not installed.';
    } else {
      tunnelState = tunnelSlow ? 'starting' : 'running';
    }
    return _tun();
  }

  @override
  Future<TunnelInfo> stopTunnel() async {
    _check();
    tunnelCalls.add('stop');
    tunnelState = 'stopped';
    return _tun();
  }

  void _checkReg() {
    _check();
    if (registrationMissing) throw _missing;
  }

  RegistrationInfo _reg() => RegistrationInfo(
    mode: registrationMode,
    explicit: registrationExplicit,
    publicSeen: funnelActive,
    activeInvites: inviteList.where((i) => i.active).length,
  );

  @override
  Future<RegistrationInfo> getRegistration() async {
    _checkReg();
    return _reg();
  }

  @override
  Future<RegistrationInfo> setRegistration(String mode) async {
    _checkReg();
    inviteCalls.add('mode=$mode');
    registrationMode = mode;
    registrationExplicit = true;
    return _reg();
  }

  @override
  Future<List<InviteInfo>> invites() async {
    _checkReg();
    return [for (final i in inviteList) InviteInfo(id: i.id, hint: i.hint, label: i.label, status: i.status, createdAt: i.createdAt, usedBy: i.usedBy)];
  }

  /// Last create request, to check what the GUI sends.
  ({String label, int? hours})? lastCreate;

  @override
  Future<InviteInfo> createInvite({String label = '', int? expiresHours}) async {
    _checkReg();
    final code = 'K7M2QX${++_inviteSeq}A';
    lastCreate = (label: label, hours: expiresHours);
    final inv = InviteInfo(
      id: 'inv$_inviteSeq',
      hint: '${code.substring(0, 2)}******',
      label: label,
      createdAt: DateTime.now().toUtc().toIso8601String(),
      code: code,
    );
    inviteCalls.add('create');
    inviteList = [...inviteList, inv];
    return inv;
  }

  @override
  Future<void> revokeInvite(String id) async {
    _checkReg();
    inviteCalls.add('revoke $id');
    inviteList = [
      for (final i in inviteList)
        i.id == id ? InviteInfo(id: i.id, hint: i.hint, label: i.label, status: 'revoked', createdAt: i.createdAt) : i,
    ];
  }

  @override
  Future<List<ClientInfo>> clients() async {
    _check();
    return clientList;
  }

  @override
  Future<void> shutdown() async {
    _check();
    shutdownCalls++;
    if (stopsOnShutdown) up = false;
  }

  @override
  Future<McpConfig> getMcp() async {
    _check();
    return mcp;
  }

  @override
  Future<McpConfig> setMcp(McpConfig c) async {
    _check();
    return mcp = c;
  }

  @override
  Future<List<McpCall>> mcpLog({int n = 100}) async {
    _check();
    return const [];
  }

  @override
  Future<List<UserInfo>> users() async {
    _check();
    return userList;
  }

  @override
  Future<void> resetPassword(String userId, String password) async => _check();
  @override
  Future<void> setDisabled(String userId, bool disabled) async => _check();
  @override
  Future<String> backup() async {
    _check();
    return 'server/data/backups/gymbuddy-20261005-120000.db';
  }

  @override
  Future<List<String>> logs({int n = 200}) async {
    _check();
    return ['INFO: started'];
  }

  // ---------------------------------------------------------- ADDENDUM I
  /// Simulates an older server without the 0.6.0 endpoints (404 in plain language).
  bool feedbackMissing = false;
  bool failStatusChange = false;
  List<FeedbackItem> feedbackList = [];
  /// Fake purge layer (ADDENDUM M): per-user counts; never touches real data.
  Map<String, Map<String, int>> purgeData = {};
  int purgeMediaFiles = 0;
  bool purgeFails = false;
  final List<String> purgeCalls = [];
  final List<String> statusCalls = [];
  final List<String> downloads = [];

  static const _missing = ApiException(
    "This server version doesn't support that feature yet. Update the server and restart it.",
    404,
  );

  @override
  Future<List<FeedbackItem>> feedback({String? userId, String? status}) async {
    _check();
    if (feedbackMissing) throw _missing;
    return feedbackList
        .where((f) => (userId == null || f.userId == userId) && (status == null || f.status == status))
        .toList();
  }

  @override
  Future<void> setFeedbackStatus(String userId, String id, String status) async {
    _check();
    if (failStatusChange) throw const ApiException('The server reported a problem (code 500).', 500);
    statusCalls.add('$userId/$id=$status');
    feedbackList = [for (final f in feedbackList) f.userId == userId && f.id == id ? f.withStatus(status) : f];
  }

  Map<String, int> _sum(String? userId) {
    final out = <String, int>{};
    for (final e in purgeData.entries) {
      if (userId != null && e.key != userId) continue;
      e.value.forEach((k, v) => out[k] = (out[k] ?? 0) + v);
    }
    return out;
  }

  @override
  Future<PurgePreview> purgePreview({String? userId}) async {
    _check();
    if (feedbackMissing) throw _missing;
    return PurgePreview(counts: _sum(userId), mediaFiles: purgeMediaFiles);
  }

  @override
  Future<PurgePreview> purge({String? userId}) async {
    _check();
    if (purgeFails) throw const ApiException('The server reported a problem (code 500).', 500);
    purgeCalls.add(userId ?? 'all');
    final r = PurgePreview(counts: _sum(userId), mediaFiles: purgeMediaFiles);
    if (userId == null) {
      purgeData = {};
    } else {
      purgeData.remove(userId);
    }
    purgeMediaFiles = 0;
    return r;
  }

  @override
  String mediaUrl(String userId, String id) => '$baseUrl/admin/media/$userId/$id';

  @override
  Map<String, String> get authHeaders => const {'X-Admin-Token': 'test-token'};

  @override
  Future<File> downloadMedia(String userId, String id, String destPath) async {
    _check();
    downloads.add('$userId/$id');
    final f = File(destPath);
    await f.parent.create(recursive: true);
    return f.writeAsBytes(const [0, 1, 2, 3]);
  }

  // ---------------------------------------------------------- ADDENDUM J
  /// Simulates a server without the product endpoints.
  bool productsMissing = false;
  bool failProductSave = false;
  List<ProductInfo> productList = [];
  final List<String> productCalls = [];
  final List<({String barcode, String role, int bytes, String mime})> photoUploads = [];
  final List<({String query, int limit, int offset})> productQueries = [];

  void _checkProducts() {
    _check();
    if (productsMissing) throw _missing;
  }

  ProductInfo _find(String barcode) => productList.firstWhere(
    (p) => p.barcode == barcode,
    orElse: () => throw const ApiException('This product is no longer in the database.', 404),
  );

  void _put(ProductInfo p) => productList = [for (final x in productList) x.barcode == p.barcode ? p : x];

  @override
  Future<ProductStats> productStats() async {
    _checkProducts();
    return ProductStats(
      products: productList.length,
      withNutrition: productList.where((p) => p.hasNutrition).length,
      withIngredients: productList.where((p) => p.ingredientsText.isNotEmpty).length,
      photos: productList.fold(0, (a, p) => a + p.photoCount),
    );
  }

  @override
  Future<ProductPage> products({String query = '', int limit = 50, int offset = 0}) async {
    _checkProducts();
    productQueries.add((query: query, limit: limit, offset: offset));
    final q = query.toLowerCase();
    final hits = productList
        .where(
          (p) =>
              q.isEmpty ||
              p.barcode.contains(q) ||
              p.name.toLowerCase().contains(q) ||
              p.brand.toLowerCase().contains(q),
        )
        .toList();
    return ProductPage(hits.skip(offset).take(limit).toList(), hits.length);
  }

  @override
  Future<ProductInfo> product(String barcode) async {
    _checkProducts();
    return _find(barcode);
  }

  @override
  Future<ProductInfo?> updateProduct(ProductInfo p) async {
    _checkProducts();
    if (failProductSave) throw const ApiException('The server did not accept these values.', 422);
    _find(p.barcode);
    productCalls.add('PUT ${p.barcode}');
    _put(p);
    return p;
  }

  @override
  Future<void> deleteProduct(String barcode) async {
    _checkProducts();
    _find(barcode);
    productCalls.add('DELETE $barcode');
    productList = productList.where((p) => p.barcode != barcode).toList();
  }

  @override
  Future<void> deleteProductPhoto(String barcode, String role) async {
    _checkProducts();
    final p = _find(barcode);
    productCalls.add('DELETE $barcode/$role');
    _put(p.copyWith(photos: {...p.photos, role: false}));
  }

  @override
  Future<void> replaceProductPhoto(String barcode, String role, List<int> bytes, String mime) async {
    _checkProducts();
    final p = _find(barcode);
    photoUploads.add((barcode: barcode, role: role, bytes: bytes.length, mime: mime));
    _put(p.copyWith(photos: {...p.photos, role: true}));
  }

  @override
  String productPhotoUrl(String barcode, String role) => '$baseUrl/admin/products/$barcode/photo/$role';

  // --------------------------------------------------------- ADDENDUM L1
  /// Simulates a server from before the console (404 on the new endpoints, no `events`).
  bool consoleMissing = false;
  List<LogEvent> eventList = [];
  List<ServerErrorInfo> errorList = [];
  Map<String, String> traces = {};
  ActivityInfo activityInfo = const ActivityInfo();
  ServerStats statsInfo = const ServerStats();
  final List<String> consoleCalls = [];

  /// Overrides next_seq (to simulate a server restart).
  int? nextSeqOverride;

  void _checkConsole() {
    _check();
    if (consoleMissing) throw _missing;
  }

  @override
  Future<LogPage> events({int n = 1000, int since = 0}) async {
    _check();
    consoleCalls.add('logs since=$since');
    if (consoleMissing) return const LogPage(lines: ['INFO: started'], hasEvents: false);
    final hits = eventList.where((e) => e.seq > since).toList();
    final next = eventList.isEmpty ? since : eventList.map((e) => e.seq).reduce((a, b) => a > b ? a : b);
    return LogPage(
      lines: const ['INFO: started'],
      events: hits.length > n ? hits.sublist(hits.length - n) : hits,
      nextSeq: nextSeqOverride ?? next,
    );
  }

  @override
  Future<ErrorList> errors() async {
    _checkConsole();
    consoleCalls.add('errors');
    return ErrorList(errors: errorList, unacked: errorList.where((e) => !e.acked).length);
  }

  @override
  Future<ServerErrorInfo> errorDetail(String id) async {
    _checkConsole();
    consoleCalls.add('error $id');
    final e = errorList.firstWhere((e) => e.id == id, orElse: () => throw const ApiException('gone', 404));
    return ServerErrorInfo.fromJson({
      'id': e.id,
      'message': e.message,
      'route': e.route,
      'count': e.count,
      'first_seen': e.firstSeen,
      'last_seen': e.lastSeen,
      'acked': e.acked,
      'level': e.level,
      'cat': e.cat,
      'status': e.status,
      'fingerprint': e.fingerprint,
      'trace': traces[id] ?? '',
    });
  }

  @override
  Future<void> ackError(String id) async {
    _checkConsole();
    consoleCalls.add('ack $id');
    errorList = [for (final e in errorList) e.id == id ? e.withAcked() : e];
  }

  @override
  Future<void> ackAllErrors() async {
    _checkConsole();
    consoleCalls.add('ack_all');
    errorList = [for (final e in errorList) e.withAcked()];
  }

  @override
  Future<ActivityInfo> activity() async {
    _checkConsole();
    return activityInfo;
  }

  @override
  Future<ServerStats> stats() async {
    _checkConsole();
    return statsInfo;
  }
}
