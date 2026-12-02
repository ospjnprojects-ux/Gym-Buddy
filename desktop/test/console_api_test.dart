// HttpAdminApi console calls (ADDENDUM L1) against the exact JSON shapes of the contract.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/api.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  late Directory tmp;
  late String tokenFile;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('gb_console_api_');
    tokenFile = '${tmp.path}\\admin_token';
    File(tokenFile).writeAsStringSync('t0k3n');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  HttpAdminApi apiWith(Map<String, Object?> Function(http.Request r) answer, {List<http.Request>? seen}) => HttpAdminApi(
    baseUrl: 'http://127.0.0.1:8026',
    tokenFile: tokenFile,
    client: MockClient((r) async {
      seen?.add(r);
      final body = answer(r);
      final code = body['__status'] as int? ?? 200;
      return http.Response(jsonEncode(body..remove('__status')), code, headers: {'content-type': 'application/json'});
    }),
  );

  test('logs: events + next_seq, all levels, since', () async {
    final seen = <http.Request>[];
    final api = apiWith(
      (r) => {
        'lines': ['INFO: started'],
        'events': [
          {
            'seq': 41,
            'ts': '2026-11-02T15:40:00.000Z',
            'level': 'WARN',
            'cat': 'http',
            'msg': 'POST /api/auth/login 401 12ms',
            'route': '/api/auth/login',
            'status': 401,
            'ms': 12,
            'client_kind': 'tunnel',
            'bytes_in': 96,
            'bytes_out': 40,
          },
          {'seq': 42, 'ts': '2026-11-02T15:40:01Z', 'level': 'INFO', 'cat': 'system', 'msg': 'tick'},
        ],
        'next_seq': 42,
      },
      seen: seen,
    );
    final p = await api.events(since: 40);
    expect(seen.single.url.queryParameters, {'n': '1000', 'level': 'DEBUG', 'since': '40'});
    expect(seen.single.headers['X-Admin-Token'], 't0k3n');
    expect(p.hasEvents, isTrue);
    expect(p.nextSeq, 42);
    final e = p.events.first;
    expect([e.seq, e.level, e.cat, e.route, e.status, e.ms, e.clientKind, e.bytesIn, e.bytesOut], [
      41,
      'WARN',
      'http',
      '/api/auth/login',
      401,
      12,
      'tunnel',
      96,
      40,
    ]);
    expect(p.events.last.route, isNull);
    expect(e.toLine(), '2026-11-02T15:40:00.000Z  WARN   http    POST /api/auth/login 401 12ms');
  });

  test('old server: /admin/logs without events, and 404 on the new endpoints', () async {
    final api = apiWith(
      (r) => r.url.path == '/admin/logs'
          ? {
              'lines': ['INFO: started'],
            }
          : {'__status': 404, 'detail': 'Not Found'},
    );
    expect((await api.events()).hasEvents, isFalse);
    for (final call in [api.errors, api.activity, api.stats]) {
      await expectLater(call(), throwsA(isA<ApiException>().having((e) => e.status, 'status', 404)));
    }
  });

  test('errors list, detail with trace, ack, ack_all', () async {
    final seen = <http.Request>[];
    final err = {
      'id': 'a1b2',
      'fingerprint': 'KeyError|/api/vault/media/{id}|vault.py:402',
      'first_seen': '2026-11-02T10:00:00Z',
      'last_seen': '2026-11-02T15:00:00Z',
      'count': 14,
      'level': 'ERROR',
      'cat': 'vault',
      'message': "KeyError: 'content-length'",
      'route': '/api/vault/media/{id}',
      'status': 500,
      'acked': false,
    };
    final api = apiWith((r) {
      if (r.url.path == '/admin/errors') return {'errors': [err], 'unacked': 1};
      if (r.url.path == '/admin/errors/a1b2') return {...err, 'trace': 'Traceback ...\nKeyError'};
      if (r.url.path == '/admin/errors/gone') return {'__status': 404, 'detail': 'no such error'};
      return {'ok': true};
    }, seen: seen);
    final list = await api.errors();
    expect(list.unacked, 1);
    expect(list.errors.single.count, 14);
    expect(list.errors.single.trace, '');
    final d = await api.errorDetail('a1b2');
    expect(d.trace, contains('KeyError'));
    expect(d.report(serverVersion: '0.14.0'), contains('Traceback:\nTraceback ...'));
    await expectLater(
      api.errorDetail('gone'),
      throwsA(isA<ApiException>().having((e) => e.message, 'message', 'This error is no longer on the server.')),
    );
    await api.ackError('a1b2');
    await api.ackAllErrors();
    expect(seen.where((r) => r.method == 'POST').map((r) => r.url.path), [
      '/admin/errors/a1b2/ack',
      '/admin/errors/ack_all',
    ]);
  });

  test('activity and stats (nulls allowed)', () async {
    final api = apiWith(
      (r) => r.url.path == '/admin/activity'
          ? {
              'in_flight': [
                {
                  'id': 'r1',
                  'method': 'PUT',
                  'route': '/api/vault/items/{id}',
                  'started': '2026-11-02T15:40:00Z',
                  'elapsed_ms': 2400,
                  'client_kind': 'lan',
                  'bytes_in': 3250000,
                },
              ],
              'recent': [
                {
                  'ts': '2026-11-02T15:39:00Z',
                  'method': 'GET',
                  'route': '/api/health',
                  'status': 200,
                  'ms': 1,
                  'bytes_in': 0,
                  'bytes_out': 11,
                  'client_kind': 'local',
                },
              ],
              'per_minute': List.filled(30, 2),
              'totals': {'requests': 1824, 'errors': 14, 'bytes_in': 10, 'bytes_out': 20},
              'uploads': {'vault_bytes_last_hour': 7340032, 'vault_items_last_hour': 23},
              'jobs': {
                'tunnel': {'state': 'running'},
                'apk_downloads_last_hour': 1,
              },
            }
          : {
              'uptime_s': 11520,
              'pid': 18820,
              'cpu_pct': 2.4,
              'rss_mb': 84.2,
              'threads': 9,
              'db_mb': 12.4,
              'vault_mb': 812.5,
              'media_mb': 120.3,
              'disk_free_gb': null,
              'host': {'cpu_pct': null, 'ram_used_gb': 9.8, 'ram_total_gb': 15.7},
              'devices_connected': 2,
            },
    );
    final a = await api.activity();
    expect(a.inFlight.single.elapsedMs, 2400);
    expect(a.recent.single.bytesOut, 11);
    expect(a.perMinute, hasLength(30));
    expect([a.totalRequests, a.totalErrors, a.vaultItemsLastHour, a.apkDownloadsLastHour], [1824, 14, 23, 1]);
    expect(a.tunnelState, 'running');
    final s = await api.stats();
    expect(s.uptimeS, 11520);
    expect(s.diskFreeGb, isNull);
    expect(s.hostCpuPct, isNull);
    expect(s.hostRamTotalGb, 15.7);
    expect(formatUptime(s.uptimeS), '3 h 12 min');
    expect(formatUptime(59), '59 s');
    expect(formatUptime(3 * 86400 + 4 * 3600), '3 d 4 h');
  });

  test('level ranks', () {
    expect(logLevelRank('DEBUG'), 0);
    expect(logLevelRank('warning'), 2);
    expect(logLevelRank('ERROR'), 3);
    expect(logLevelRank('???'), 1);
  });
}
