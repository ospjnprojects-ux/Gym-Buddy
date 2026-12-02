// An in-memory stand-in for server\control.py (+ the few /admin routes the panel uses), served through
// package:http's MockClient. Behaviour copied from control.py: constant pairing_failed answer, lockout after
// 5 wrong passwords, single-use 5-minute codes, pending -> approve -> claim once, level checks, remote switch,
// https-only through a tunnel, audit rows without secrets.
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class FakeOperator {
  final String name, password;
  bool disabled;
  int failed = 0;
  DateTime? lockedUntil;
  FakeOperator(this.name, this.password, {this.disabled = false});
}

class FakeDevice {
  final String id, operator, name, requested;
  String status = 'pending';
  String? level, claimSecret, token;
  FakeDevice(this.id, this.operator, this.name, this.requested);
}

/// One product folder as server\labels.py sees it (`data/products/{barcode}`): which photos exist, label.json,
/// and whether cutout.webp / clean.webp were made.
class FakeLabelProduct {
  Map<String, bool> photos;
  Map<String, dynamic>? label;
  bool hasCutout, hasClean;
  FakeLabelProduct({
    this.photos = const {'nutrition': true, 'ingredients': true, 'product': true},
    this.label,
    this.hasCutout = false,
    this.hasClean = false,
  });
}

class FakeControlServer {
  /// How the server sees the caller: 'local' (loopback), 'lan', or 'tunnel' (with [https]).
  String clientKind;
  bool https;
  bool up = true;
  bool remoteEnabled = false, allowLanHttp = true;

  /// Older server without /control (answers 404 everywhere under /control and /admin/operators).
  bool noControl = false;
  final String adminToken;
  DateTime now = DateTime.utc(2026, 11, 3, 10, 0, 0);
  final Map<String, FakeOperator> operators = {};
  final Map<String, ({DateTime expires, bool used})> codes = {};
  final Map<String, FakeDevice> devices = {};
  final List<Map<String, dynamic>> audit = [];

  /// Every request: method + path (no bodies, no headers) for assertions.
  final List<String> requests = [];

  /// Raw request bodies and headers, kept ONLY so tests can check what was sent (never logged).
  final List<String> rawBodies = [];
  int _seq = 0, _codeSeq = 0, claimCalls = 0;
  int? rateLimitAfterS;
  List<Map<String, dynamic>> users = [
    {'id': 'u1', 'username': 'sri', 'created_at': '2026-10-01T10:00:00Z', 'notes': 3, 'sessions': 12},
    {'id': 'u2', 'username': 'guest', 'created_at': '2026-10-05T10:00:00Z', 'disabled': true},
  ];
  final List<String> calls = [];

  // ------------------------------------------- F1.2 label reading (server\labels.py, ADDENDUM F2 tests)
  /// Older server without the label routes (404 Not Found under /control/labels).
  bool labelsMissing = false;
  String labelRunner = 'running';
  bool labelEngineFound = true;
  int? labelFreeRamMb = 3172;

  /// Waiting / running jobs (oldest first) and finished ones (oldest first), as labels._job_view shows them.
  final List<Map<String, dynamic>> labelQueue = [];
  final List<Map<String, dynamic>> labelHistory = [];
  final Map<String, FakeLabelProduct> labelProducts = {};
  int _jobSeq = 0;

  /// The shared product database of THIS PC (/admin/products), table shape.
  List<Map<String, dynamic>> products = [];

  Map<String, dynamic> addLabelJob(String barcode, String kind, {String state = 'queued', String? note, String? reason}) {
    final job = <String, dynamic>{
      'id': 'job${++_jobSeq}',
      'barcode': barcode,
      'kind': kind,
      'state': state,
      'source': 'control',
      'created_at': _iso(now),
      'started_at': state == 'queued' ? null : _iso(now),
      'finished_at': state == 'done' || state == 'failed' ? _iso(now) : null,
      'attempts': state == 'queued' ? 0 : 1,
      'ram_waits': 0,
      'waiting_until': null,
      'note': note,
      'reason': reason,
    };
    (state == 'done' || state == 'failed' ? labelHistory : labelQueue).add(job);
    return job;
  }

  /// Moves a waiting/running job to the history (what the runner does when it ends).
  void finishLabelJob(String id, String state, {String? reason, String? note}) {
    final j = labelQueue.firstWhere((j) => j['id'] == id);
    labelQueue.remove(j);
    j
      ..['state'] = state
      ..['finished_at'] = _iso(now)
      ..['reason'] = reason
      ..['note'] = note;
    labelHistory.add(j);
  }

  FakeControlServer({this.clientKind = 'local', this.https = false, this.adminToken = 'admin-key-for-tests'});

  late final http.Client client = MockClient(_handle);

  // --------------------------------------------------------- helpers for tests
  FakeOperator addOperator(String name, String password) => operators[name] = FakeOperator(name, password);

  /// What `gymbuddy devices pair` prints (pretty form ABCDE-FGHJK).
  String newCode({Duration ttl = const Duration(minutes: 5)}) {
    _codeSeq++;
    final raw = 'ABCDEFGH${(_codeSeq % 90 + 10)}'.replaceAll('0', 'Q').replaceAll('1', 'R');
    codes[raw] = (expires: now.add(ttl), used: false);
    return '${raw.substring(0, 5)}-${raw.substring(5)}';
  }

  FakeDevice approve(String id, {String? level}) {
    final d = devices[id]!;
    d.status = 'approved';
    d.level = level ?? d.requested;
    return d;
  }

  void revoke(String id) => devices[id]!.status = 'revoked';

  String _iso(DateTime t) => t.toUtc().toIso8601String();

  http.Response _json(Object? body, [int status = 200, Map<String, String> headers = const {}]) =>
      http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json', ...headers});

  http.Response _err(int status, String code, String message, [Map<String, String> headers = const {}]) =>
      _json({'error': code, 'message': message, 'detail': message}, status, headers);

  static const _levels = {'watch': 1, 'control': 2, 'full': 3};

  /// Route -> level needed (control.py).
  static String? _need(String method, String path) {
    if (method == 'GET') {
      if (const ['/control/backups', '/control/tunnel', '/control/registration', '/control/invites'].contains(path)) {
        return 'control';
      }
      if (path.startsWith('/control/purge/preview')) return 'full';
      return 'watch';
    }
    if (path.startsWith('/control/errors') ||
        path == '/control/labels/read' ||
        path == '/control/labels/cutout' ||
        path == '/control/backup' ||
        path.startsWith('/control/tunnel') ||
        path == '/control/registration' ||
        path.startsWith('/control/invites')) {
      return 'control';
    }
    return 'full';
  }

  Future<http.Response> _handle(http.Request r) async {
    final path = r.url.path;
    requests.add('${r.method} $path');
    rawBodies.add('${r.headers} ${r.body}');
    if (!up) throw const SocketException('connection refused');
    if (path == '/api/health') return _json({'ok': true});
    if (path.startsWith('/admin/')) return _admin(r, path);
    if (!path.startsWith('/control/') || noControl) return _json({'detail': 'Not Found'}, 404);
    final kind = clientKind;
    String? devId;
    var status = 200;
    try {
      final resp = await _control(r, path, kind, (id) => devId = id);
      status = resp.statusCode;
      return resp;
    } finally {
      audit.insert(0, {
        'id': ++_seq,
        'ts': _iso(now),
        'method': r.method,
        'route': path,
        'status': status,
        'client_kind': kind,
        'device': devId == null ? null : devices[devId]?.name,
        'operator': devId == null ? null : devices[devId]?.operator,
      });
    }
  }

  Future<http.Response> _control(http.Request r, String path, String kind, void Function(String) setDev) async {
    if (kind != 'local') {
      if (!remoteEnabled) return _err(403, 'forbidden', 'not available');
      if (kind == 'tunnel' && !https) return _err(403, 'https_required', 'remote control needs https');
      if (kind == 'lan' && !allowLanHttp) {
        return _err(403, 'https_required', 'plain http on the local network is switched off');
      }
    }
    if (rateLimitAfterS != null && (path == '/control/pair' || path == '/control/pair/claim')) {
      return _err(429, 'rate_limited', 'too many requests, try again later', {'retry-after': '$rateLimitAfterS'});
    }
    if (path == '/control/pair' && r.method == 'POST') return _pair(jsonDecode(r.body) as Map, kind);
    if (path == '/control/pair/claim' && r.method == 'POST') return _claim(jsonDecode(r.body) as Map);
    // an older server simply has no such route (FastAPI answers 404 before any check)
    if (labelsMissing && path.startsWith('/control/labels')) return _json({'detail': 'Not Found'}, 404);
    // ---- authenticated
    final auth = r.headers['authorization'] ?? r.headers['Authorization'] ?? '';
    final token = auth.toLowerCase().startsWith('bearer ') ? auth.substring(7).trim() : '';
    final dev = devices.values.where((d) => d.token != null && d.token == token).firstOrNull;
    if (token.isEmpty || dev == null || dev.status != 'approved' || operators[dev.operator]?.disabled == true) {
      return _err(401, 'unauthorized', 'missing or invalid device token', {'www-authenticate': 'Bearer'});
    }
    setDev(dev.id);
    final need = _need(r.method, path)!;
    if (_levels[dev.level]! < _levels[need]!) return _err(403, 'level_too_low', 'this device may not do that (needs $need)');
    calls.add('${r.method} $path');
    return _route(r, path, dev);
  }

  http.Response _pair(Map b, String kind) {
    final code = '${b['code']}'.replaceAll(RegExp(r'[\s-]'), '').toUpperCase();
    final name = '${b['operator']}'.trim().toLowerCase();
    final c = codes[code];
    final codeOk = c != null && !c.used && c.expires.isAfter(now);
    final op = operators[name];
    final fail = _err(403, 'pairing_failed', 'pairing failed');
    if (!codeOk || op == null || op.disabled) return fail;
    if (op.lockedUntil != null && op.lockedUntil!.isAfter(now)) return fail;
    if (b['password'] != op.password) {
      op.failed++;
      if (op.failed >= 5) op.lockedUntil = now.add(Duration(seconds: 60 << (op.failed - 5)));
      return fail;
    }
    op.failed = 0;
    op.lockedUntil = null;
    codes[code] = (expires: c.expires, used: true);
    final id = 'dev${devices.length + 1}abcd';
    final d = devices[id] = FakeDevice(id, name, '${b['device_name'] ?? 'panel'}', '${b['level'] ?? 'watch'}'.toLowerCase());
    if (kind == 'local') {
      d.status = 'approved';
      d.level = d.requested;
      d.token = 'gbc_LOCAL_SECRET_TOKEN_$id';
      return _json({'device_id': id, 'status': 'approved', 'level': d.level, 'token': d.token});
    }
    d.claimSecret = 'CLAIM_SECRET_$id';
    return _json({'device_id': id, 'claim_secret': d.claimSecret, 'status': 'pending', 'level': null});
  }

  http.Response _claim(Map b) {
    claimCalls++;
    final d = devices['${b['device_id']}'];
    if (d == null || d.claimSecret == null || d.claimSecret != b['claim_secret'] || d.status == 'revoked') {
      return _err(403, 'forbidden', 'not available');
    }
    if (d.status == 'pending') return _json({'status': 'pending'});
    if (d.token != null) return _err(403, 'forbidden', 'not available');
    d.token = 'gbc_REMOTE_SECRET_TOKEN_${d.id}';
    return _json({'status': 'approved', 'level': d.level, 'token': d.token, 'device_id': d.id});
  }

  http.Response _route(http.Request r, String path, FakeDevice dev) {
    switch ('${r.method} $path') {
      case 'GET /control/me':
        return _json({'device': dev.name, 'operator': dev.operator, 'level': dev.level});
      case 'GET /control/status':
        return _json({
          'running': true,
          'version': '0.14.0',
          'uptime_s': 3725,
          'port': 8000,
          'lan_url': 'http://192.168.1.20:8000',
          'addresses': [
            {'kind': 'lan', 'url': 'http://192.168.1.20:8000'},
          ],
          'tailscale': {'installed': true, 'state': 'running', 'ip': '100.1.2.3', 'url': 'http://100.1.2.3:8000'},
          'devices_connected': 2,
        });
      case 'GET /control/users':
        return _json(users);
      case 'GET /control/logs':
        return _json({'lines': ['server started'], 'events': [], 'next_seq': 0});
      case 'GET /control/errors':
        return _json({'errors': [], 'unacked': 0});
      case 'GET /control/activity':
        return _json({'in_flight': [], 'recent': [], 'per_minute': [], 'totals': {}});
      case 'GET /control/stats':
        return _json({'uptime_s': 3725, 'pid': 4242});
      case 'GET /control/audit':
        final n = int.tryParse(r.url.queryParameters['n'] ?? '') ?? 100;
        return _json({'audit': audit.take(n).toList()});
      case 'GET /control/tunnel':
        return _json({'installed': true, 'state': 'stopped'});
      case 'GET /control/registration':
        return _json({'mode': 'invite', 'explicit': true, 'active_invites': 1});
      case 'GET /control/invites':
        return _json([]);
      case 'POST /control/backup':
        return _json({'ok': true, 'name': 'gymbuddy-20261103-1000.db'});
      case 'POST /control/errors/ack_all':
        return _json({'ok': true});
      case 'POST /control/shutdown':
        return _json({'ok': true});
      case 'GET /control/purge/preview':
        return _json({'counts': {'notes': 3}, 'media_files': 0});
    }
    if (path.startsWith('/control/users/') && path.endsWith('/disabled')) return _json({'ok': true});
    if (path.startsWith('/control/users/') && path.endsWith('/reset-password')) return _json({'ok': true});
    if (path == '/control/labels' || path.startsWith('/control/labels/')) return _labels(r, path);
    return _json({'detail': 'Not Found'}, 404);
  }

  // ------------------------------------------------------- /control/labels (labels.py)
  static final _barcodeRe = RegExp(r'^[0-9]{8,14}$');

  Map<String, dynamic> labelStatusView() {
    final recent = labelHistory.reversed.take(20).toList();
    final mismatch = <String>[];
    var withLabel = 0, withProduct = 0, ready = 0, failed = 0, cut = 0;
    for (final e in (labelProducts.entries.toList()..sort((a, b) => a.key.compareTo(b.key)))) {
      final p = e.value, l = p.label;
      if (p.photos['nutrition'] == true || p.photos['ingredients'] == true) withLabel++;
      if (p.photos['product'] == true) withProduct++;
      if (l != null) {
        if (l['state'] == 'ready') ready++;
        if (l['state'] == 'failed') failed++;
        if ((l['cutout'] as Map?)?['state'] == 'ready') cut++;
        if ((l['barcode_check'] as Map?)?['mismatch'] == true) mismatch.add(e.key);
      }
    }
    return {
      'runner': labelRunner,
      'engine': {'found': labelEngineFound, 'ocr': 'rapidocr PP-OCRv6 small (raw photo)', 'cutout': 'rembg u2net'},
      'free_ram_mb': labelFreeRamMb,
      'settings': {
        'min_free_mb_read': 1500,
        'min_free_mb_cutout': 1200,
        'timeout_s': 600,
        'threads': 2,
        'priority': 'below_normal',
        'auto_queue': false,
      },
      'counts': {
        'queued': labelQueue.where((j) => j['state'] == 'queued').length,
        'running': labelQueue.where((j) => j['state'] == 'running').length,
        'done_recent': recent.where((j) => j['state'] == 'done').length,
        'failed_recent': recent.where((j) => j['state'] == 'failed').length,
      },
      'queue': labelQueue,
      'recent': recent,
      'products': {
        'with_label_photos': withLabel,
        'with_product_photo': withProduct,
        'read_ready': ready,
        'read_failed': failed,
        'cutout_ready': cut,
        'barcode_mismatch': mismatch,
      },
    };
  }

  http.Response _labels(http.Request r, String path) {
    if (r.method == 'GET' && path == '/control/labels') return _json(labelStatusView());
    if (r.method == 'POST' && (path == '/control/labels/read' || path == '/control/labels/cutout')) {
      final kind = path.endsWith('/read') ? 'read' : 'cutout';
      final b = r.body.isEmpty ? <String, dynamic>{} : (jsonDecode(r.body) as Map).cast<String, dynamic>();
      final bc = b['barcode'] as String?, all = b['all'] == true;
      if (bc != null && bc.length > 14) return _json({'detail': [{'loc': ['body', 'barcode'], 'msg': 'too long'}]}, 422);
      if (all == (bc != null && bc.isNotEmpty)) return _json({'detail': 'give either a barcode or all'}, 400);
      bool canRun(String x) {
        final p = labelProducts[x];
        if (p == null) return false;
        return kind == 'read' ? (p.photos['nutrition'] == true || p.photos['ingredients'] == true) : p.photos['product'] == true;
      }

      if (bc != null && !_barcodeRe.hasMatch(bc)) return _json({'detail': 'barcode must be 8-14 digits'}, 400);
      if (bc != null && !canRun(bc)) {
        return _json({'detail': '${kind == 'read' ? 'no label photo' : 'no product photo'} for that product'}, 404);
      }
      final targets = bc != null ? [bc] : (labelProducts.keys.where(canRun).toList()..sort());
      final out = <String, dynamic>{'queued': <String>[], 'already_queued': <String>[], 'skipped': <Map>[]};
      for (final x in targets) {
        if (labelQueue.any((j) => j['barcode'] == x && j['kind'] == kind)) {
          (out['already_queued'] as List).add(x);
        } else {
          addLabelJob(x, kind);
          (out['queued'] as List).add(x);
        }
      }
      return _json(out);
    }
    final m = RegExp(r'^/control/labels/([^/]+)$').firstMatch(path);
    if (r.method == 'GET' && m != null) {
      final bc = Uri.decodeComponent(m.group(1)!);
      if (!_barcodeRe.hasMatch(bc)) return _json({'detail': 'barcode must be 8-14 digits'}, 400);
      final p = labelProducts[bc];
      if (p == null) return _json({'detail': 'no such product'}, 404);
      final jobs = [...labelQueue, ...labelHistory.reversed.take(50).toList().reversed].where((j) => j['barcode'] == bc).toList();
      return _json({
        'barcode': bc,
        'label': p.label,
        'has_cutout': p.hasCutout,
        'has_clean': p.hasClean,
        'photos': p.photos,
        'jobs': jobs.length > 10 ? jobs.sublist(jobs.length - 10) : jobs,
      });
    }
    return _json({'detail': 'Not Found'}, 404);
  }

  // ------------------------------------------------------------------- /admin
  Map<String, dynamic> _opView(FakeOperator o) => {
    'id': 'op-${o.name}',
    'name': o.name,
    'created_at': '2026-11-03T09:00:00Z',
    'disabled': o.disabled,
    'failed_count': o.failed,
    'locked_until': o.lockedUntil == null ? null : _iso(o.lockedUntil!),
  };

  Map<String, dynamic> _devView(FakeDevice d) => {
    'id': d.id,
    'name': d.name,
    'operator': d.operator,
    'status': d.status,
    'level': d.level,
    'requested_level': d.requested,
    'created_at': '2026-11-03T09:30:00Z',
    'approved_at': d.status == 'approved' ? '2026-11-03T09:31:00Z' : null,
    'claimed': d.token != null,
    'last_seen_at': d.token != null ? _iso(now) : null,
    'revoked_at': d.status == 'revoked' ? _iso(now) : null,
  };

  Future<http.Response> _admin(http.Request r, String path) async {
    if (r.headers['x-admin-token'] != adminToken) return _json({'detail': 'forbidden'}, 403);
    final body = r.body.isEmpty ? <String, dynamic>{} : (jsonDecode(r.body) as Map).cast<String, dynamic>();
    final key = '${r.method} $path';
    if (noControl && (path.startsWith('/admin/operators') || path.startsWith('/admin/control'))) {
      return _json({'detail': 'Not Found'}, 404);
    }
    switch (key) {
      case 'GET /admin/operators':
        return _json([for (final o in operators.values) _opView(o)]);
      case 'POST /admin/operators':
        final name = '${body['name']}'.trim().toLowerCase();
        if (!RegExp(r'^[a-z0-9_.-]{3,32}$').hasMatch(name)) {
          return _json({'detail': 'operator name must be 3-32 characters: a-z 0-9 . _ -'}, 400);
        }
        if ('${body['password']}'.length < 10) return _json({'detail': 'password must be at least 10 characters'}, 400);
        if (operators.containsKey(name)) return _json({'detail': 'an operator with that name already exists'}, 400);
        return _json(_opView(addOperator(name, '${body['password']}')));
      case 'POST /admin/control/pairing':
        final pretty = newCode();
        return _json({
          'code': pretty,
          'expires_in_s': 300,
          'expires_at': _iso(now.add(const Duration(minutes: 5))),
          'addresses': ['http://192.168.1.20:8000'],
          'qr_payload': jsonEncode({'v': 1, 'addresses': ['http://192.168.1.20:8000'], 'code': pretty.replaceAll('-', '')}),
        });
      case 'GET /admin/control/panels':
        return _json([for (final d in devices.values.toList().reversed) _devView(d)]);
      case 'GET /admin/control/settings':
        return _json({'remote_control_enabled': remoteEnabled, 'allow_lan_http': allowLanHttp});
      case 'POST /admin/control/settings':
        if (body['remote_control_enabled'] is bool) remoteEnabled = body['remote_control_enabled'] as bool;
        if (body['allow_lan_http'] is bool) allowLanHttp = body['allow_lan_http'] as bool;
        return _json({'remote_control_enabled': remoteEnabled, 'allow_lan_http': allowLanHttp});
      case 'GET /admin/clients':
        return _json([]);
      case 'GET /admin/mcp':
        return _json({'enabled': false, 'writes_enabled': false, 'tools': {}});
      case 'GET /admin/mcp/log':
        return _json({'calls': []});
      case 'GET /admin/feedback':
        return _json([]);
      case 'POST /admin/shutdown':
        return _json({'ok': true});
      case 'GET /admin/products/stats':
        return _json({
          'products': products.length,
          'with_nutrition': products.where((p) => p['kcal_100g'] != null).length,
          'with_ingredients': products.where((p) => '${p['ingredients_text'] ?? ''}'.isNotEmpty).length,
          'photos': labelProducts.values.fold<int>(0, (n, p) => n + p.photos.values.where((v) => v).length),
        });
      case 'GET /admin/products':
        final q = (r.url.queryParameters['query'] ?? '').toLowerCase();
        final hits = products
            .where((p) => q.isEmpty || '${p['barcode']} ${p['name']} ${p['brand']}'.toLowerCase().contains(q))
            .toList();
        return _json(hits, 200, {'x-total-count': '${hits.length}'});
    }
    final prodM = RegExp(r'^/admin/products/([0-9]+)$').firstMatch(path);
    if (prodM != null && r.method == 'GET') {
      final p = products.where((p) => p['barcode'] == prodM.group(1)).firstOrNull;
      return p == null ? _json({'detail': 'no such product'}, 404) : _json(p);
    }
    final opM = RegExp(r'^/admin/operators/([^/]+)/disabled$').firstMatch(path);
    if (opM != null && r.method == 'POST') {
      final o = operators[Uri.decodeComponent(opM.group(1)!)];
      if (o == null) return _json({'detail': 'no such operator'}, 404);
      o.disabled = body['disabled'] == true;
      return _json(_opView(o));
    }
    final devM = RegExp(r'^/admin/control/panels/([^/]+)/(approve|revoke)$').firstMatch(path);
    if (devM != null && r.method == 'POST') {
      final d = devices[devM.group(1)];
      if (d == null) return _json({'detail': 'no such device'}, 404);
      if (devM.group(2) == 'approve') {
        if (d.status != 'pending') return _json({'detail': 'that device is ${d.status}, not pending'}, 400);
        approve(d.id, level: body['level'] as String?);
      } else {
        revoke(d.id);
      }
      return _json(_devView(d));
    }
    return _json({'detail': 'Not Found'}, 404);
  }
}

/// A temp admin-key file for HttpAdminApi (never the real server\data).
String writeTempAdminToken(FakeControlServer s) {
  final dir = Directory.systemTemp.createTempSync('gb_c2_');
  final f = File('${dir.path}\\admin_token')..writeAsStringSync(s.adminToken);
  return f.path;
}
