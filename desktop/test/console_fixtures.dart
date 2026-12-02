// Realistic Console data (shapes from CONTRACT ADDENDUM L1) for widget tests and goldens.
import 'package:gymbuddy_server_gui/api.dart';

import 'fake_api.dart';

/// Fixed times, so the clock column of the goldens never changes.
const _day = '2026-11-02T';

List<LogEvent> sampleEvents() => [
  for (final (i, (lv, cat, msg, route, st, ms)) in [
    ('INFO', 'system', 'GymBuddy server 0.14.0 started on port 8000', null, null, null),
    ('INFO', 'tunnel', 'tunnel state: stopped', null, null, null),
    ('DEBUG', 'http', 'GET /api/health 200 1ms', '/api/health', 200, 1),
    ('INFO', 'sync', 'POST /api/sync 200 84ms', '/api/sync', 200, 84),
    ('INFO', 'vault', 'PUT /api/vault/items/{id} 200 412ms', '/api/vault/items/{id}', 200, 412),
    ('WARN', 'http', 'POST /api/auth/login 401 12ms', '/api/auth/login', 401, 12),
    ('INFO', 'food', 'GET /api/food/ingredients 200 35ms', '/api/food/ingredients', 200, 35),
    ('ERROR', 'vault', 'HEAD /api/vault/media/{id} 500 3ms', '/api/vault/media/{id}', 500, 3),
    ('INFO', 'admin', 'backup written: server/data/backups/gymbuddy-20261102-2127.db', null, null, null),
    ('INFO', 'sync', 'GET /api/sync/changes 200 22ms', '/api/sync/changes', 200, 22),
    ('WARN', 'update', 'client build 13 is below min_build 16: asked to update', null, null, null),
    ('INFO', 'update', 'GET /download/gymbuddy-0.14.0.apk 200 1840ms', '/download/{file}', 200, 1840),
  ].indexed)
    LogEvent(
      seq: i + 1,
      ts: '${_day}15:${(40 + i ~/ 6).toString().padLeft(2, '0')}:${((i * 7) % 60).toString().padLeft(2, '0')}.000Z',
      level: lv,
      cat: cat,
      msg: msg,
      route: route,
      status: st,
      ms: ms,
      clientKind: route == null ? null : 'lan',
    ),
];

String _ago(Duration d) => DateTime.now().toUtc().subtract(d).toIso8601String();

List<ServerErrorInfo> sampleErrors() => [
  ServerErrorInfo(
    id: 'e1',
    fingerprint: 'KeyError|/api/vault/media/{id}|media.py:211',
    firstSeen: _ago(const Duration(hours: 5)),
    lastSeen: _ago(const Duration(minutes: 3)),
    count: 14,
    cat: 'vault',
    message: "KeyError: 'content-length'",
    route: '/api/vault/media/{id}',
    status: 500,
  ),
  ServerErrorInfo(
    id: 'e2',
    fingerprint: 'OperationalError|/api/sync|models.py:88',
    firstSeen: _ago(const Duration(hours: 30)),
    lastSeen: _ago(const Duration(hours: 26)),
    count: 2,
    cat: 'sync',
    message: 'sqlite3.OperationalError: database is locked',
    route: '/api/sync',
    status: 500,
    acked: true,
  ),
];

const sampleTrace = '''Traceback (most recent call last):
  File "server\\vault.py", line 402, in media_head
    size = int(meta["content-length"])
KeyError: 'content-length'
(request headers removed; token [redacted])''';

ActivityInfo sampleActivity() => ActivityInfo(
  inFlight: const [
    InFlightRequest(
      id: 'r1',
      method: 'PUT',
      route: '/api/vault/items/{id}',
      elapsedMs: 2400,
      clientKind: 'lan',
      bytesIn: 3250000,
    ),
    InFlightRequest(id: 'r2', method: 'GET', route: '/download/{file}', elapsedMs: 1200, clientKind: 'tunnel'),
  ],
  recent: [
    for (final (i, (m, r, s, ms, bi, bo, k)) in [
      ('POST', '/api/sync', 200, 84, 5120, 18400, 'lan'),
      ('GET', '/api/health', 200, 1, 0, 11, 'lan'),
      ('HEAD', '/api/vault/media/{id}', 500, 3, 0, 98, 'tunnel'),
      ('PUT', '/api/vault/items/{id}', 200, 412, 1048576, 64, 'lan'),
      ('POST', '/api/auth/login', 401, 12, 96, 40, 'tunnel'),
      ('GET', '/api/food/ingredients', 200, 35, 0, 220400, 'lan'),
      ('GET', '/download/{file}', 200, 1840, 0, 61865984, 'lan'),
      ('GET', '/version.json', 200, 2, 0, 812, 'local'),
    ].indexed)
      RecentRequest(
        ts: '${_day}15:4${9 - i}:0$i.000Z',
        method: m,
        route: r,
        status: s,
        ms: ms,
        bytesIn: bi,
        bytesOut: bo,
        clientKind: k,
      ),
  ],
  perMinute: const [0, 0, 1, 3, 2, 0, 0, 4, 12, 18, 9, 3, 2, 2, 0, 1, 6, 8, 7, 3, 2, 0, 0, 0, 5, 14, 22, 11, 6, 4],
  totalRequests: 1824,
  totalErrors: 14,
  totalBytesIn: 48 * 1024 * 1024,
  totalBytesOut: 312 * 1024 * 1024,
  vaultBytesLastHour: 7340032,
  vaultItemsLastHour: 23,
  apkDownloadsLastHour: 1,
  tunnelState: 'stopped',
);

const sampleStats = ServerStats(
  uptimeS: 3 * 3600 + 12 * 60,
  pid: 18820,
  threads: 9,
  devicesConnected: 2,
  cpuPct: 2.4,
  rssMb: 84.2,
  dbMb: 12.4,
  vaultMb: 812.5,
  mediaMb: 120.3,
  diskFreeGb: 211.7,
  hostCpuPct: 13.5,
  hostRamUsedGb: 9.8,
  hostRamTotalGb: 15.7,
);

FakeAdminApi consoleApi() => FakeAdminApi()
  ..eventList = sampleEvents()
  ..errorList = sampleErrors()
  ..traces = {'e1': sampleTrace}
  ..activityInfo = sampleActivity()
  ..statsInfo = sampleStats;
