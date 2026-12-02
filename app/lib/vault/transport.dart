// The wire to the server, behind one small interface so the sync logic never
// knows about HTTP. The shapes follow ADDENDUM Z ("Server"); if the server
// agent adjusts a path or field, only [HttpVaultTransport] changes.
import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;
import 'dart:typed_data';

import 'package:http/http.dart' as http;

enum VaultErrorKind {
  /// No network / timeout: retry later, nothing is lost.
  offline,

  /// 401 device_revoked: this phone was signed out.
  revoked,

  /// 401 for any other reason (token expired): log in again.
  unauthorized,

  /// 413 / 507: the user's quota is used up.
  quota,

  /// 429: slow down (see [VaultTransportException.retryAfter]).
  rateLimited,

  /// 5xx or an unexpected answer: retry with backoff.
  server,

  /// 426 / other 4xx that retrying cannot fix.
  rejected,
}

class VaultTransportException implements Exception {
  const VaultTransportException(this.kind, this.message, {this.status, this.retryAfter});
  final VaultErrorKind kind;

  /// Short, safe text (never item ids, never blobs).
  final String message;
  final int? status;
  final Duration? retryAfter;

  bool get retryable =>
      kind == VaultErrorKind.offline || kind == VaultErrorKind.server || kind == VaultErrorKind.rateLimited;

  @override
  String toString() => 'VaultTransportException(${kind.name}: $message)';
}

/// ADDENDUM Z3: time allowed for ONE media piece of [bytes]: [base] (30 s by
/// default, for connect + server work) plus the time the piece needs at a
/// floor speed of 16 KiB/s. A 1 MiB piece gets 94 s, a 4 MiB piece 286 s.
/// (The old code gave the WHOLE file, up to 64 MiB, a fixed 30 s.)
Duration mediaPutTimeout(int bytes, {Duration base = const Duration(seconds: 30)}) =>
    base + Duration(milliseconds: (bytes < 0 ? 0 : bytes) * 1000 ~/ mediaFloorBytesPerSecond);

/// The slowest upstream a media piece is still expected to get through.
const mediaFloorBytesPerSecond = 16 * 1024;

class VaultBlob {
  const VaultBlob(this.id, this.blob);
  final String id;
  final Uint8List blob;
}

class VaultChange {
  const VaultChange(this.id, this.seq, this.blob);
  final String id;
  final int seq;
  final Uint8List blob;
}

class ChangesPage {
  const ChangesPage({required this.items, required this.nextSeq, required this.more});
  final List<VaultChange> items;
  final int nextSeq;
  final bool more;
}

class PutResult {
  const PutResult({required this.accepted, required this.seqMax});
  final int accepted, seqMax;
}

class VaultStats {
  const VaultStats({
    this.quota = 0,
    this.items = 0,
    this.bytes = 0,
    this.mediaBytes = 0,
    this.lastSeq = 0,
    this.lastUploadAt,
  });
  final int items, bytes, mediaBytes, lastSeq, quota;
  final String? lastUploadAt;
}

class VaultDevice {
  const VaultDevice({required this.id, required this.name, this.createdAt, this.lastSeenAt, this.current = false});
  final String id, name;
  final String? createdAt, lastSeenAt;
  final bool current;
}

abstract class VaultTransport {
  /// Host shown in the activity log and the "about to send" sheet (no secrets).
  String get host;

  /// PUT /api/vault/items. At most 100 items, 1 MiB each.
  Future<PutResult> putItems(List<VaultBlob> items);

  /// GET /api/vault/changes?since=&limit=
  Future<ChangesPage> changes({required int since, int limit = 200});

  /// HEAD /api/vault/media/{id}: bytes the server already holds (0 = none).
  Future<int> mediaLength(String id);

  /// PUT /api/vault/media/{id} with Content-Range bytes offset-(end-1)/total;
  /// [body] holds exactly the bytes [offset, end). The server accepts at most
  /// 65 MiB per request and 256 MiB per file, so callers send pieces.
  Future<void> putMedia(String id, {required int offset, required int end, required int total, required Stream<List<int>> body});

  /// DELETE /api/vault with {"confirm":"PURGE"}: removes the whole vault on the
  /// server (user-initiated only).
  Future<void> purge();

  /// GET /api/vault/media/{id} (Range from [offset]).
  Stream<List<int>> getMedia(String id, {int offset = 0});

  /// GET /api/vault/stats
  Future<VaultStats> stats();

  /// GET /api/devices
  Future<List<VaultDevice>> devices();

  /// DELETE /api/devices/{id}  ("sign out this phone")
  Future<void> revokeDevice(String id);
}

/// Real HTTP. Thin on purpose: every path and field name is in this file.
class HttpVaultTransport implements VaultTransport {
  HttpVaultTransport({
    required this.baseUrl,
    required this.headers,
    http.Client? client,
    this.timeout = const Duration(seconds: 30),
  }) : _client = client ?? http.Client();

  /// e.g. https://gym.example.net (no trailing slash).
  final String baseUrl;

  /// Bearer + identification headers, read for every request.
  final Future<Map<String, String>> Function() headers;
  final http.Client _client;
  final Duration timeout;

  @override
  String get host => Uri.tryParse(baseUrl)?.authority ?? '';

  Uri _u(String path, [Map<String, String>? q]) => Uri.parse('$baseUrl$path').replace(queryParameters: q);

  VaultTransportException _fail(int status, String body, Map<String, String> h) {
    String? code;
    try {
      final j = jsonDecode(body);
      if (j is Map) {
        final e = j['error'] ?? j['code'];
        if (e is String) code = e.toLowerCase();
        if (e is Map && e['code'] is String) code = (e['code'] as String).toLowerCase();
      }
    } catch (_) {}
    final retry = int.tryParse(h['retry-after'] ?? '');
    final after = retry == null ? null : Duration(seconds: retry);
    if (status == 401) {
      return code == 'device_revoked'
          ? VaultTransportException(VaultErrorKind.revoked, 'This phone was signed out', status: status)
          : VaultTransportException(VaultErrorKind.unauthorized, 'Log in again', status: status);
    }
    if (status == 409 && code == 'offset_mismatch') {
      // The server holds a different amount than we thought: retry re-asks HEAD.
      return VaultTransportException(VaultErrorKind.server, 'Upload position changed', status: status);
    }
    if (status == 409 && code == 'busy') {
      // The server is still finishing an earlier (timed-out) upload of this
      // file: wait a little, then HEAD again.
      return VaultTransportException(
        VaultErrorKind.server,
        'Server is still receiving this file',
        status: status,
        retryAfter: after ?? const Duration(seconds: 3),
      );
    }
    if (status == 507 || code == 'quota_exceeded') {
      return VaultTransportException(VaultErrorKind.quota, 'Server storage for this account is full', status: status);
    }
    if (status == 429) {
      return VaultTransportException(VaultErrorKind.rateLimited, 'Server asked to slow down', status: status, retryAfter: after);
    }
    if (status >= 500) {
      return VaultTransportException(VaultErrorKind.server, 'Server error $status', status: status, retryAfter: after);
    }
    return VaultTransportException(VaultErrorKind.rejected, 'Server refused the request ($status)', status: status);
  }

  Future<T> _guard<T>(Future<T> Function() f) async {
    try {
      return await f().timeout(timeout);
    } on VaultTransportException {
      rethrow;
    } on TimeoutException {
      throw const VaultTransportException(VaultErrorKind.offline, 'Timed out');
    } on SocketException {
      throw const VaultTransportException(VaultErrorKind.offline, 'No connection');
    } on http.ClientException {
      throw const VaultTransportException(VaultErrorKind.offline, 'No connection');
    } on FormatException {
      throw const VaultTransportException(VaultErrorKind.server, 'Unreadable answer');
    }
  }

  Future<Map<String, dynamic>> _json(http.Response r) async {
    if (r.statusCode < 200 || r.statusCode > 299) throw _fail(r.statusCode, r.body, r.headers);
    final j = jsonDecode(r.body);
    if (j is! Map<String, dynamic>) throw const FormatException();
    return j;
  }

  @override
  Future<PutResult> putItems(List<VaultBlob> items) => _guard(() async {
    final h = {...await headers(), 'Content-Type': 'application/json'};
    final r = await _client.put(
      _u('/api/vault/items'),
      headers: h,
      body: jsonEncode({
        'items': [
          for (final i in items) {'id': i.id, 'blob': base64Encode(i.blob)},
        ],
      }),
    );
    final j = await _json(r);
    return PutResult(accepted: (j['accepted'] as num).toInt(), seqMax: (j['seq_max'] as num?)?.toInt() ?? 0);
  });

  @override
  Future<ChangesPage> changes({required int since, int limit = 200}) => _guard(() async {
    final r = await _client.get(
      _u('/api/vault/changes', {'since': '$since', 'limit': '$limit'}),
      headers: await headers(),
    );
    final j = await _json(r);
    return ChangesPage(
      items: [
        for (final e in (j['items'] as List? ?? const []))
          VaultChange(
            (e as Map)['id'] as String,
            (e['seq'] as num).toInt(),
            base64Decode(e['blob'] as String),
          ),
      ],
      nextSeq: (j['next_seq'] as num?)?.toInt() ?? since,
      more: j['more'] == true,
    );
  });

  @override
  Future<int> mediaLength(String id) => _guard(() async {
    final req = http.Request('HEAD', _u('/api/vault/media/${Uri.encodeComponent(id)}'))
      ..headers.addAll(await headers());
    final r = await http.Response.fromStream(await _client.send(req));
    if (r.statusCode == 404) return 0;
    if (r.statusCode < 200 || r.statusCode > 299) throw _fail(r.statusCode, '', r.headers);
    return int.tryParse(r.headers['x-vault-received'] ?? r.headers['content-length'] ?? '') ?? 0;
  });

  /// ADDENDUM Z3: one media piece gets [mediaPutTimeout] of its size (not
  /// the fixed [timeout]), and a piece that runs out of time is ABORTED (the
  /// old code only stopped waiting while the bytes kept flowing, so the next
  /// attempt collided with it on the server).
  @override
  Future<void> putMedia(String id, {required int offset, required int end, required int total, required Stream<List<int>> body}) async {
    final abort = Completer<void>();
    final limit = mediaPutTimeout(end - offset, base: timeout);
    final timer = Timer(limit, () {
      if (!abort.isCompleted) abort.complete();
    });
    StreamSubscription<List<int>>? sent;
    try {
      final req = http.AbortableStreamedRequest(
        'PUT',
        _u('/api/vault/media/${Uri.encodeComponent(id)}'),
        abortTrigger: abort.future,
      )
        ..headers.addAll(await headers())
        ..headers['Content-Type'] = 'application/octet-stream'
        ..headers['Content-Range'] = 'bytes $offset-${end - 1}/$total'
        ..contentLength = end - offset;
      sent = body.listen(req.sink.add, onError: req.sink.addError, onDone: req.sink.close, cancelOnError: true);
      final r = await Future.any([
        _client.send(req).then(http.Response.fromStream),
        abort.future.then<http.Response>((_) => throw TimeoutException('media piece')),
      ]);
      if (r.statusCode < 200 || r.statusCode > 299) throw _fail(r.statusCode, r.body, r.headers);
    } on VaultTransportException {
      rethrow;
    } on TimeoutException {
      throw const VaultTransportException(VaultErrorKind.offline, 'Timed out');
    } on SocketException {
      throw VaultTransportException(VaultErrorKind.offline, abort.isCompleted ? 'Timed out' : 'No connection');
    } on http.ClientException {
      // RequestAbortedException is a ClientException.
      throw VaultTransportException(VaultErrorKind.offline, abort.isCompleted ? 'Timed out' : 'No connection');
    } on FormatException {
      throw const VaultTransportException(VaultErrorKind.server, 'Unreadable answer');
    } finally {
      timer.cancel();
      await sent?.cancel();
    }
  }

  @override
  Stream<List<int>> getMedia(String id, {int offset = 0}) async* {
    final req = http.Request('GET', _u('/api/vault/media/${Uri.encodeComponent(id)}'))
      ..headers.addAll(await headers());
    if (offset > 0) req.headers['Range'] = 'bytes=$offset-';
    final http.StreamedResponse res;
    try {
      res = await _client.send(req).timeout(timeout);
    } on TimeoutException {
      throw const VaultTransportException(VaultErrorKind.offline, 'Timed out');
    } on SocketException {
      throw const VaultTransportException(VaultErrorKind.offline, 'No connection');
    } on http.ClientException {
      throw const VaultTransportException(VaultErrorKind.offline, 'No connection');
    }
    if (res.statusCode < 200 || res.statusCode > 299) {
      throw _fail(res.statusCode, await res.stream.bytesToString(), res.headers);
    }
    yield* res.stream;
  }

  @override
  Future<VaultStats> stats() => _guard(() async {
    final j = await _json(await _client.get(_u('/api/vault/stats'), headers: await headers()));
    int n(String k) => (j[k] as num?)?.toInt() ?? 0;
    return VaultStats(
      items: n('items'),
      bytes: n('bytes'),
      mediaBytes: n('media_bytes'),
      lastSeq: n('last_seq'),
      quota: n('quota'),
      lastUploadAt: j['last_upload_at'] as String?,
    );
  });

  @override
  Future<List<VaultDevice>> devices() => _guard(() async {
    final r = await _client.get(_u('/api/devices'), headers: await headers());
    if (r.statusCode < 200 || r.statusCode > 299) throw _fail(r.statusCode, r.body, r.headers);
    final j = jsonDecode(r.body);
    final list = j is Map ? (j['devices'] as List? ?? const []) : (j as List);
    return [
      for (final e in list)
        VaultDevice(
          id: '${(e as Map)['id']}',
          name: '${e['name'] ?? ''}',
          createdAt: e['created_at'] as String?,
          lastSeenAt: e['last_seen_at'] as String?,
          current: e['current'] == true,
        ),
    ];
  });

  @override
  Future<void> purge() => _guard(() async {
    final r = await _client.send(
      http.Request('DELETE', _u('/api/vault'))
        ..headers.addAll({...await headers(), 'Content-Type': 'application/json'})
        ..body = jsonEncode({'confirm': 'PURGE'}),
    );
    final res = await http.Response.fromStream(r);
    if (res.statusCode < 200 || res.statusCode > 299) throw _fail(res.statusCode, res.body, res.headers);
  });

  @override
  Future<void> revokeDevice(String id) => _guard(() async {
    final r = await _client.delete(_u('/api/devices/${Uri.encodeComponent(id)}'), headers: await headers());
    if (r.statusCode < 200 || r.statusCode > 299) throw _fail(r.statusCode, r.body, r.headers);
  });
}

/// One request the fake saw: what a network observer would see.
class RecordedRequest {
  RecordedRequest(this.op, this.bytes, {this.detail = ''});
  final String op; // putItems | changes | putMedia | getMedia | ...
  /// The bytes that would be on the wire (JSON for items, raw for media).
  final Uint8List bytes;
  final String detail;
}

/// In-memory server that records every request body. Behaves like the real
/// one for seq numbering, upsert (latest blob per id), paging and media.
class FakeVaultTransport implements VaultTransport {
  FakeVaultTransport({this.host = 'vault.test'});

  @override
  final String host;

  final List<RecordedRequest> requests = [];
  final Map<String, ({int seq, Uint8List blob})> items = {};
  final Map<String, BytesBuilder> media = {};
  int _seq = 0;

  /// Failures to throw on the next calls (consumed in order; a null entry
  /// lets one call pass and is consumed).
  final List<VaultTransportException?> failures = [];

  /// When set, [failures] and [alwaysFail] only apply to these operations
  /// (putItems, changes, mediaLength, putMedia, getMedia, stats, devices).
  Set<String>? failOnly;

  /// When set, EVERY call throws this (e.g. revoked).
  VaultTransportException? alwaysFail;

  /// When > 0, [putMedia] stops (as if the connection dropped) after this many
  /// bytes of the body and throws offline. Reset to 0 after it fires.
  int dropMediaAfter = 0;

  /// Page-size cap for [changes] (tests use small pages).
  int? maxPage;

  int get seqMax => _seq;

  /// All plaintext-visible bytes ever uploaded (items JSON + media), joined.
  Uint8List get everythingSent {
    final b = BytesBuilder();
    for (final r in requests) {
      b.add(r.bytes);
    }
    return b.toBytes();
  }

  List<RecordedRequest> of(String op) => [for (final r in requests) if (r.op == op) r];

  void _maybeFail(String op) {
    if (failOnly != null && !failOnly!.contains(op)) return;
    if (alwaysFail != null) throw alwaysFail!;
    if (failures.isNotEmpty) {
      final f = failures.removeAt(0);
      if (f != null) throw f;
    }
  }

  @override
  Future<PutResult> putItems(List<VaultBlob> list) async {
    final wire = utf8.encode(
      jsonEncode({
        'items': [
          for (final i in list) {'id': i.id, 'blob': base64Encode(i.blob)},
        ],
      }),
    );
    requests.add(RecordedRequest('putItems', Uint8List.fromList(wire), detail: '${list.length}'));
    _maybeFail('putItems');
    if (list.length > 100) throw const VaultTransportException(VaultErrorKind.rejected, 'too many items', status: 400);
    for (final i in list) {
      if (i.blob.length > 1024 * 1024) {
        throw const VaultTransportException(VaultErrorKind.rejected, 'item too large', status: 413);
      }
    }
    for (final i in list) {
      items[i.id] = (seq: ++_seq, blob: Uint8List.fromList(i.blob));
    }
    return PutResult(accepted: list.length, seqMax: _seq);
  }

  @override
  Future<ChangesPage> changes({required int since, int limit = 200}) async {
    requests.add(RecordedRequest('changes', Uint8List(0), detail: 'since=$since'));
    _maybeFail('changes');
    final cap = maxPage == null ? limit : (maxPage! < limit ? maxPage! : limit);
    final all = items.entries.where((e) => e.value.seq > since).toList()
      ..sort((a, b) => a.value.seq.compareTo(b.value.seq));
    final page = all.take(cap).toList();
    return ChangesPage(
      items: [for (final e in page) VaultChange(e.key, e.value.seq, e.value.blob)],
      nextSeq: page.isEmpty ? since : page.last.value.seq,
      more: all.length > page.length,
    );
  }

  @override
  Future<int> mediaLength(String id) async {
    requests.add(RecordedRequest('mediaLength', Uint8List(0)));
    _maybeFail('mediaLength');
    return media[id]?.length ?? 0;
  }

  @override
  Future<void> putMedia(String id, {required int offset, required int end, required int total, required Stream<List<int>> body}) async {
    final got = BytesBuilder();
    var dropped = false;
    await for (final part in body) {
      if (dropMediaAfter > 0 && got.length + part.length > dropMediaAfter) {
        got.add(part.sublist(0, dropMediaAfter - got.length));
        dropped = true;
        break;
      }
      got.add(part);
    }
    requests.add(RecordedRequest('putMedia', got.toBytes(), detail: 'offset=$offset end=$end total=$total'));
    if (dropped) {
      dropMediaAfter = 0;
      final have = media.putIfAbsent(id, BytesBuilder.new);
      if (have.length == offset) have.add(got.toBytes());
      throw const VaultTransportException(VaultErrorKind.offline, 'connection dropped');
    }
    _maybeFail('putMedia');
    final have = media.putIfAbsent(id, BytesBuilder.new);
    if (have.length != offset) {
      throw const VaultTransportException(VaultErrorKind.rejected, 'bad offset', status: 416);
    }
    have.add(got.toBytes());
  }

  @override
  Stream<List<int>> getMedia(String id, {int offset = 0}) async* {
    requests.add(RecordedRequest('getMedia', Uint8List(0)));
    _maybeFail('putMedia');
    final b = media[id];
    if (b == null) throw const VaultTransportException(VaultErrorKind.rejected, 'not found', status: 404);
    final all = b.toBytes();
    for (var i = offset; i < all.length; i += 50000) {
      yield all.sublist(i, i + 50000 > all.length ? all.length : i + 50000);
    }
  }

  @override
  Future<VaultStats> stats() async {
    requests.add(RecordedRequest('stats', Uint8List(0)));
    _maybeFail('stats');
    return VaultStats(
      items: items.length,
      bytes: items.values.fold(0, (a, e) => a + e.blob.length),
      mediaBytes: media.values.fold(0, (a, e) => a + e.length),
      lastSeq: _seq,
    );
  }

  @override
  Future<void> purge() async {
    requests.add(RecordedRequest('purge', Uint8List(0)));
    _maybeFail('purge');
    items.clear();
    media.clear();
  }

  final List<VaultDevice> deviceList = [];

  @override
  Future<List<VaultDevice>> devices() async {
    requests.add(RecordedRequest('devices', Uint8List(0)));
    _maybeFail('stats');
    return List.of(deviceList);
  }

  @override
  Future<void> revokeDevice(String id) async {
    requests.add(RecordedRequest('revokeDevice', Uint8List(0), detail: id));
    _maybeFail('revokeDevice');
    deviceList.removeWhere((d) => d.id == id);
  }
}
