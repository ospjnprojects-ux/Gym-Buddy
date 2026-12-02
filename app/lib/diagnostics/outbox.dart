/// The sending side shared by problem reports and label corrections
/// (ADDENDUM D2): one JSON POST transport on the user's own server with the
/// same device token as sync, an exponential back-off, and an outbox loop that
/// sends in batches, marks items only after the server confirmed them and
/// never throws. Retrying is always safe: the server de-duplicates on
/// client_id.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import '../api.dart' show Api;
import '../auth.dart' show Session;

/// What one POST gave. [status] 0 = never reached the server.
class PostResult {
  const PostResult(this.status, [this.body = const {}, this.retryAfter]);
  final int status;

  /// The JSON answer (also of an error: {"error": "no_consent"}).
  final Map<String, Object?> body;

  /// From a 429's Retry-After header (seconds).
  final Duration? retryAfter;
  bool get ok => status == 200;

  /// Machine code of an error answer ({"error": "no_consent"}), lower case.
  String? get code {
    final e = body['error'];
    if (e is String) return e.toLowerCase();
    if (e is Map && e['code'] is String) return (e['code'] as String).toLowerCase();
    return null;
  }

  /// The server refused the content itself (bad_request, too_many, too
  /// large): never send THAT content again.
  bool get rejected => status == 400 || status == 413 || status == 415 || status == 422;
}

/// Retry-After as seconds (an HTTP date is not used by our server): null when absent.
Duration? parseRetryAfter(String? v) {
  final n = int.tryParse(v?.trim() ?? '');
  return n == null || n < 0 ? null : Duration(seconds: n);
}

/// One JSON POST (a fake server in tests).
abstract class JsonTransport {
  Future<PostResult> post(String path, Map<String, Object?> body, {Map<String, String> headers = const {}});
}

/// The real transport: the app's chosen server address, the Bearer device
/// session token and the identification headers every sync call carries.
class HttpJsonTransport implements JsonTransport {
  // ignore: prefer_initializing_formals
  HttpJsonTransport({http.Client? client, this.timeout = const Duration(seconds: 20)}) : _client = client;
  final http.Client? _client;
  final Duration timeout;

  @override
  Future<PostResult> post(String path, Map<String, Object?> body, {Map<String, String> headers = const {}}) async {
    if (Session.token == null) return const PostResult(401);
    final c = _client ?? http.Client();
    try {
      final r = await c
          .post(
            await Api.uri(path),
            headers: await Api.authHeaders({'Content-Type': 'application/json', ...headers}),
            body: jsonEncode(body),
          )
          .timeout(timeout);
      Map<String, Object?> j = const {};
      if (r.body.length < 64 * 1024) {
        try {
          final d = jsonDecode(r.body);
          if (d is Map) j = {for (final e in d.entries) '${e.key}': e.value};
        } catch (_) {}
      }
      return PostResult(r.statusCode, j, parseRetryAfter(r.headers['retry-after']));
    } catch (_) {
      return const PostResult(0);
    } finally {
      if (_client == null) c.close();
    }
  }
}

/// 30 s, 1, 2, 5, 15, 30 min, then 30 min again; reset by a success.
class Backoff {
  Backoff({DateTime Function()? clock, this.steps = defaultSteps}) : clock = clock ?? DateTime.now;

  static const defaultSteps = [
    Duration(seconds: 30),
    Duration(minutes: 1),
    Duration(minutes: 2),
    Duration(minutes: 5),
    Duration(minutes: 15),
    Duration(minutes: 30),
  ];

  DateTime Function() clock;
  final List<Duration> steps;
  int failures = 0;
  DateTime? notBefore;

  bool get ready => notBefore == null || !clock().isBefore(notBefore!);

  /// Time left before the next try (zero when ready).
  Duration get wait => ready ? Duration.zero : notBefore!.difference(clock());

  /// Next wait: the ladder step, or [atLeast] (a server's Retry-After) when longer.
  Duration fail([Duration? atLeast]) {
    var d = steps[math.min(failures, steps.length - 1)];
    if (atLeast != null && atLeast > d) d = atLeast;
    failures++;
    notBefore = clock().add(d);
    return d;
  }

  void succeed() {
    failures = 0;
    notBefore = null;
  }
}

/// Schedules a retry; tests replace it (a pending real Timer fails widget tests).
typedef RetryScheduler = void Function(Duration after, void Function() run);

void _timerScheduler(Duration after, void Function() run) => Timer(after, run);

/// What one send pass did.
class OutboxOutcome {
  const OutboxOutcome({this.sent = 0, this.rejected = 0, this.remaining = 0, this.status = 0, this.busy = false, this.waiting = false});
  final int sent, rejected, remaining, status;

  /// Another pass was running.
  final bool busy;

  /// Backing off after a failure (nothing tried).
  final bool waiting;
  bool get failed => !busy && !waiting && remaining > 0;
}

/// One pending item: its client id and the exact wire map.
typedef OutboxItem = ({String id, Map<String, Object?> wire});

/// Sends pending items in batches of [batchSize] under [listKey] to [path].
class Outbox {
  Outbox({
    required this.path,
    required this.listKey,
    required this.batchSize,
    required this.pending,
    required this.markSent,
    required this.markRejected,
    JsonTransport? transport,
    Backoff? backoff,
    this.scheduler = _timerScheduler,
    this.headers,
    this.halt,
  }) : transport = transport ?? HttpJsonTransport(),
       backoff = backoff ?? Backoff();

  final String path, listKey;
  final int batchSize;
  final Future<List<OutboxItem>> Function(int limit) pending;
  final Future<void> Function(List<String> ids) markSent, markRejected;
  JsonTransport transport;
  final Backoff backoff;
  RetryScheduler? scheduler;

  /// Extra request headers, asked before each pass (label corrections:
  /// X-GymBuddy-Product-Sharing).
  final Future<Map<String, String>> Function()? headers;

  /// True = this answer means "stop and do not plan a retry" (label
  /// corrections: 403 no_consent until the consent changes).
  final bool Function(PostResult r)? halt;
  bool _busy = false, _retryPlanned = false;

  Future<int> _count() async {
    try {
      return (await pending(1 << 20)).length;
    } catch (_) {
      return 0;
    }
  }

  /// Sends everything pending. [force] (a tap on Send) ignores the back-off.
  /// Never throws.
  Future<OutboxOutcome> run({bool force = false}) async {
    if (_busy) return OutboxOutcome(busy: true, remaining: await _count());
    if (!force && !backoff.ready) return OutboxOutcome(waiting: true, remaining: await _count());
    _busy = true;
    var sent = 0, rejected = 0, status = 0;
    try {
      final h = await headers?.call() ?? const <String, String>{};
      // A refused batch is retried one item at a time, so only the bad item
      // is dropped (400 bad_request / 413 too large).
      var size = batchSize;
      while (true) {
        final batch = await pending(size);
        if (batch.isEmpty) break;
        final r = await transport.post(path, {listKey: [for (final b in batch) b.wire]}, headers: h);
        status = r.status;
        final ids = [for (final b in batch) b.id];
        if (r.ok) {
          await markSent(ids);
          sent += ids.length;
          backoff.succeed();
        } else if (r.rejected && batch.length > 1) {
          size = 1;
          continue;
        } else if (r.rejected) {
          await markRejected(ids);
          rejected += ids.length;
        } else if (halt?.call(r) ?? false) {
          break;
        } else {
          // offline, 5xx, 401, 404, 429 (Retry-After honoured): later.
          _planRetry(backoff.fail(r.status == 429 ? r.retryAfter : null));
          break;
        }
        if (size == 1) {
          if ((await pending(1)).isEmpty) break;
          continue;
        }
        if (batch.length < size) break;
      }
    } catch (_) {
      _planRetry(backoff.fail());
    } finally {
      _busy = false;
    }
    return OutboxOutcome(sent: sent, rejected: rejected, status: status, remaining: await _count());
  }

  void _planRetry(Duration after) {
    final s = scheduler;
    if (s == null || _retryPlanned) return;
    _retryPlanned = true;
    try {
      s(after, () {
        _retryPlanned = false;
        unawaited(run());
      });
    } catch (_) {
      _retryPlanned = false;
    }
  }
}
