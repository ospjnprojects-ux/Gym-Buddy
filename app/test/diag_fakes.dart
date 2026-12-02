// Fake server for ADDENDUM D2 (problem reports + label corrections), built
// from the wire shapes only: it checks the limits the real server enforces
// (20 reports / 32 KB each; 10 records / 64 KB each), de-duplicates on
// client_id and can be scripted to fail (offline, 5xx, 401, 400...).
import 'dart:convert';

import 'package:gymbuddy/diagnostics/outbox.dart';

class FakeDiagServer implements JsonTransport {
  /// Status codes to answer next (then 200). 0 = offline.
  final script = <int>[];
  final calls = <(String path, Map<String, Object?> body)>[];
  final reports = <String, Map<String, Object?>>{};
  final records = <String, Map<String, Object?>>{};
  final problems = <String>[];
  final sentHeaders = <Map<String, String>>[];

  /// The account has had a product contribution accepted (else label
  /// corrections need the product-sharing header).
  bool contributor = false;

  /// Retry-After the scripted 429 carries.
  Duration retryAfter = const Duration(seconds: 120);

  /// Scripted answers may be a status or a full [PostResult].
  final results = <PostResult>[];

  @override
  Future<PostResult> post(String path, Map<String, Object?> body, {Map<String, String> headers = const {}}) async {
    // Exactly what would go over the wire.
    final wire = jsonDecode(jsonEncode(body)) as Map<String, Object?>;
    calls.add((path, wire));
    sentHeaders.add(headers);
    if (results.isNotEmpty) return results.removeAt(0);
    if (script.isNotEmpty) {
      final s = script.removeAt(0);
      if (s == 429) return PostResult(429, const {'error': 'rate_limited'}, retryAfter);
      if (s != 200) return PostResult(s);
    }
    if (utf8.encode(jsonEncode(wire)).length > 656 * 1024) return const PostResult(413, {'error': 'too_large'});
    switch (path) {
      case '/api/diagnostics':
        final list = (wire['reports'] as List).cast<Map<String, Object?>>();
        if (wire.keys.toList().join() != 'reports') problems.add('extra keys ${wire.keys}');
        if (list.length > 20) return const PostResult(400, {'error': 'too_many'});
        var accepted = 0, dups = 0, rejected = 0;
        for (final r in list) {
          if (utf8.encode(jsonEncode(r)).length > 32 * 1024) {
            rejected++;
            continue;
          }
          final id = r['client_id'] as String;
          if (reports.containsKey(id)) {
            dups++;
          } else {
            reports[id] = r;
            accepted++;
          }
        }
        return PostResult(200, {'accepted': accepted, 'duplicates': dups, 'rejected': rejected});
      case '/api/label-corrections':
        if (!contributor && headers['X-GymBuddy-Product-Sharing'] != 'on') {
          return const PostResult(403, {'error': 'no_consent'});
        }
        final list = (wire['records'] as List).cast<Map<String, Object?>>();
        if (list.length > 10) return const PostResult(400, {'error': 'too_many'});
        var accepted = 0, dups = 0;
        for (final r in list) {
          if (utf8.encode(jsonEncode(r)).length > 64 * 1024) return const PostResult(400, {'error': 'bad_request'});
          final id = r['client_id'] as String;
          if (records.containsKey(id)) {
            dups++;
          } else {
            records[id] = r;
            accepted++;
          }
        }
        return PostResult(200, {'accepted': accepted, 'duplicates': dups, 'rejected': 0});
    }
    return const PostResult(404);
  }
}

/// A retry scheduler that only records (tests run the retry by hand).
class ManualScheduler {
  final planned = <Duration>[];
  final _runs = <void Function()>[];
  void call(Duration after, void Function() run) {
    planned.add(after);
    _runs.add(run);
  }

  void runAll() {
    final r = List.of(_runs);
    _runs.clear();
    for (final f in r) {
      f();
    }
  }
}
