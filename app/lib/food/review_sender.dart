/// Sends the name-check answers to the server (ADDENDUM Q1). MANUAL by
/// default ('Send my corrections (N)'); an optional 'send automatically'
/// switch (off by default, saved per user). Only the answers in food_review
/// are sent (ingredient id, field, verdict, suggestion, note, time and the
/// random client id): nothing else about the user or the phone.
///
/// Retry is always safe: the server de-duplicates on (user, client_id), so an
/// answer whose "sent" mark was lost is simply reported as a duplicate next
/// time. A failure never throws and never loses an answer.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../api.dart' show Api;
import '../auth.dart' show Session;
import '../db.dart' show Scope;
import 'review_store.dart';

const reviewPath = '/api/food/review';
const reviewBatchSize = 50;

/// What the server answered to one batch.
class ReviewPostResult {
  const ReviewPostResult({this.status = 0, this.stored = 0, this.duplicates = 0, this.error});

  /// 200 = accepted. 0 = never reached the server.
  final int status;
  final int stored, duplicates;

  /// Plain words for the user (no secrets, no raw server text).
  final String? error;
  bool get ok => status == 200 && error == null;
}

/// One POST of a batch (a fake in tests).
abstract class ReviewTransport {
  Future<ReviewPostResult> post(List<Map<String, Object?>> answers);
}

/// The real transport: the app's saved server address and bearer token, the
/// same identification headers as every other call.
class HttpReviewTransport implements ReviewTransport {
  // ignore: prefer_initializing_formals
  HttpReviewTransport({http.Client? client, this.timeout = const Duration(seconds: 15)}) : _client = client;
  final http.Client? _client;
  final Duration timeout;

  @override
  Future<ReviewPostResult> post(List<Map<String, Object?>> answers) async {
    if (Session.token == null) {
      return const ReviewPostResult(status: 401, error: 'Sign in first, then send.');
    }
    final c = _client ?? http.Client();
    try {
      final r = await c
          .post(
            await Api.uri(reviewPath),
            headers: await Api.authHeaders({'Content-Type': 'application/json'}),
            body: jsonEncode({'answers': answers}),
          )
          .timeout(timeout);
      if (r.statusCode == 200) {
        try {
          final j = jsonDecode(r.body);
          if (j is Map) {
            return ReviewPostResult(
              status: 200,
              stored: (j['stored'] as num?)?.toInt() ?? 0,
              duplicates: (j['duplicates'] as num?)?.toInt() ?? 0,
            );
          }
        } catch (_) {}
        return const ReviewPostResult(status: 200);
      }
      return ReviewPostResult(status: r.statusCode, error: explainStatus(r.statusCode));
    } catch (_) {
      return const ReviewPostResult(error: 'Could not reach the server. Your answers are saved on this phone.');
    } finally {
      if (_client == null) c.close();
    }
  }

  /// Plain words for an HTTP failure (never the server's own text).
  static String explainStatus(int status) => switch (status) {
    401 => 'Please sign in again, then send.',
    404 || 405 => 'This server cannot take name checks yet. Your answers are kept.',
    413 || 422 || 400 => 'The server did not accept the answers. They are kept on this phone.',
    426 => 'Update the app first, then send.',
    429 => 'Too many tries, send again later.',
    _ => 'The server had a problem (HTTP $status). Try again later.',
  };
}

/// What a send attempt did.
class SendOutcome {
  const SendOutcome({this.sent = 0, this.stored = 0, this.duplicates = 0, this.remaining = 0, this.error, this.busy = false});

  /// Answers marked as sent on this phone.
  final int sent;

  /// New on the server / already known there.
  final int stored, duplicates;

  /// Still unsent after the attempt.
  final int remaining;
  final String? error;

  /// Another send was already running (nothing done).
  final bool busy;
  bool get ok => error == null && !busy;
  bool get nothingToSend => ok && sent == 0 && remaining == 0;
}

class ReviewSender {
  ReviewSender({required this.store, ReviewTransport? transport, DateTime Function()? clock, this.batchSize = reviewBatchSize})
    : transport = transport ?? HttpReviewTransport(),
      clock = clock ?? DateTime.now;

  final ReviewStore store;
  final ReviewTransport transport;
  final DateTime Function() clock;
  final int batchSize;
  bool _busy = false;

  static String kAuto(String uid) => 'food_review_auto_$uid';

  /// The 'send automatically' switch (off by default).
  Future<bool> autoSend() async {
    try {
      return (await SharedPreferences.getInstance()).getBool(kAuto(Scope.uid)) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> setAutoSend(bool on) async {
    try {
      await (await SharedPreferences.getInstance()).setBool(kAuto(Scope.uid), on);
    } catch (_) {}
  }

  Future<int> unsentCount() async {
    try {
      return (await store.unsent(limit: 100000)).length;
    } catch (_) {
      return 0;
    }
  }

  /// Sends everything unsent, [batchSize] at a time, stopping at the first
  /// failure. Never throws.
  Future<SendOutcome> send() async {
    if (_busy) return SendOutcome(busy: true, remaining: await unsentCount());
    _busy = true;
    var sent = 0, stored = 0, dups = 0;
    String? error;
    try {
      while (true) {
        final batch = await store.unsent(limit: batchSize);
        if (batch.isEmpty) break;
        final r = await transport.post([for (final a in batch) a.toWire()]);
        if (!r.ok) {
          error = r.error ?? 'Could not send. Try again later.';
          break;
        }
        // Mark sent only after the server confirmed this batch.
        await store.markSent([for (final a in batch) a.clientId], clock());
        sent += batch.length;
        stored += r.stored;
        dups += r.duplicates;
        if (batch.length < batchSize) break;
      }
    } catch (_) {
      error ??= 'Could not send. Your answers are kept on this phone.';
    } finally {
      _busy = false;
    }
    return SendOutcome(sent: sent, stored: stored, duplicates: dups, remaining: await unsentCount(), error: error);
  }

  /// Sends only when the switch is on and something is waiting (called after
  /// an answer and when the screen opens). Returns null when it did nothing.
  Future<SendOutcome?> sendIfAuto() async {
    if (!await autoSend() || await unsentCount() == 0) return null;
    return send();
  }
}
