// Local bookkeeping of the encrypted backup (tables of db.dart v14): settings,
// what was pushed, the activity log and the media queue. Holds NO key
// material and no plaintext of user data.
import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import 'item_codec.dart';

typedef Clock = DateTime Function();

DateTime systemClock() => DateTime.now().toUtc();

/// Retention of the activity log.
const activityRetention = Duration(days: 90);

class VaultSettings {
  const VaultSettings({
    required this.userId,
    this.enabled = false,
    this.cursor = 0,
    this.keyCheckOk = false,
    this.categories = const {},
    this.mediaEnabled = false,
    this.wifiOnly = true,
    this.chargingOnly = false,
    this.askBeforeSend = false,
    this.paused = false,
    this.revoked = false,
    this.lastBackupAt,
    this.deviceName = '',
  });

  final String userId;
  final bool enabled;
  final int cursor;
  final bool keyCheckOk;
  final Set<VaultCategory> categories;
  final bool mediaEnabled, wifiOnly, chargingOnly, askBeforeSend, paused, revoked;
  final String? lastBackupAt;
  final String deviceName;

  bool covers(VaultCategory c) => categories.contains(c);

  static VaultSettings fromRow(Map<String, Object?> r) {
    final names = (jsonDecode(r['categories'] as String? ?? '[]') as List).cast<String>();
    return VaultSettings(
      userId: r['user_id'] as String,
      enabled: r['enabled'] == 1,
      cursor: r['cursor'] as int? ?? 0,
      keyCheckOk: r['key_check_ok'] == 1,
      categories: {
        for (final c in VaultCategory.values)
          if (names.contains(c.name)) c,
      },
      mediaEnabled: r['media_enabled'] == 1,
      wifiOnly: r['wifi_only'] != 0,
      chargingOnly: r['charging_only'] == 1,
      askBeforeSend: r['ask_before_send'] == 1,
      paused: r['paused'] == 1,
      revoked: r['revoked'] == 1,
      lastBackupAt: r['last_backup_at'] as String?,
      deviceName: r['device_name'] as String? ?? '',
    );
  }
}

class ActivityEntry {
  const ActivityEntry({
    required this.id,
    required this.at,
    required this.kind,
    required this.counts,
    required this.bytes,
    required this.host,
    required this.result,
    required this.detail,
  });
  final int id;
  final DateTime at;

  /// push | pull | media | restore | keycheck | paused | declined
  final String kind;

  /// Items per category name (e.g. {"workouts": 12}); NO ids, NO content.
  final Map<String, int> counts;
  final int bytes;
  final String host, result, detail;
}

class VaultStore {
  VaultStore(this.db, this.userId, {Clock? clock}) : now = clock ?? systemClock;
  final Database db;
  final String userId;
  final Clock now;

  String stamp() => now().toUtc().toIso8601String();

  // ---- settings -----------------------------------------------------------
  Future<VaultSettings> settings() async {
    final r = await db.query('vault_state', where: 'user_id = ?', whereArgs: [userId]);
    return r.isEmpty ? VaultSettings(userId: userId) : VaultSettings.fromRow(r.first);
  }

  /// Changes the given columns (creating the row on first use).
  Future<void> update(Map<String, Object?> values) async {
    await db.insert('vault_state', {'user_id': userId}, conflictAlgorithm: ConflictAlgorithm.ignore);
    if (values.isNotEmpty) {
      await db.update('vault_state', values, where: 'user_id = ?', whereArgs: [userId]);
    }
  }

  static String encodeCategories(Iterable<VaultCategory> c) => jsonEncode([for (final x in c) x.name]);

  Future<void> setCursor(int cursor) => update({'cursor': cursor});

  // ---- what was pushed ------------------------------------------------------
  /// Rows of [t] that changed since they were last pushed (or never were).
  Future<List<Map<String, Object?>>> pendingRows(VaultTable t, {int limit = 100}) => db.rawQuery(
    'SELECT x.* FROM ${t.table} x '
    'LEFT JOIN vault_pushed p ON p.user_id = x.user_id AND p.tbl = ? AND p.id = CAST(x.${t.idColumn} AS TEXT) '
    'WHERE x.user_id = ? AND (p.updated_at IS NULL OR p.updated_at != x.updated_at) '
    'ORDER BY x.updated_at LIMIT ?',
    [t.table, userId, limit],
  );

  Future<int> pendingCount(VaultTable t) async {
    final r = await db.rawQuery(
      'SELECT COUNT(*) AS n FROM ${t.table} x '
      'LEFT JOIN vault_pushed p ON p.user_id = x.user_id AND p.tbl = ? AND p.id = CAST(x.${t.idColumn} AS TEXT) '
      'WHERE x.user_id = ? AND (p.updated_at IS NULL OR p.updated_at != x.updated_at)',
      [t.table, userId],
    );
    return (r.first['n'] as int?) ?? 0;
  }

  Future<void> markPushed(String table, Iterable<({String id, String updatedAt})> rows) async {
    final b = db.batch();
    for (final r in rows) {
      b.insert('vault_pushed', {
        'user_id': userId,
        'tbl': table,
        'id': r.id,
        'updated_at': r.updatedAt,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await b.commit(noResult: true);
  }

  // ---- activity log -----------------------------------------------------------
  Future<void> log({
    required String kind,
    Map<String, int> counts = const {},
    int bytes = 0,
    String host = '',
    required String result,
    String detail = '',
  }) async {
    await db.insert('activity_log', {
      'user_id': userId,
      'at': stamp(),
      'kind': kind,
      'counts': jsonEncode(counts),
      'bytes': bytes,
      'host': host,
      'result': result,
      'detail': detail,
    });
    await pruneLog();
  }

  /// Drops entries older than 90 days.
  Future<int> pruneLog() {
    final cutoff = now().toUtc().subtract(activityRetention).toIso8601String();
    return db.delete('activity_log', where: 'user_id = ? AND at < ?', whereArgs: [userId, cutoff]);
  }

  Future<List<ActivityEntry>> activity({int limit = 200}) async {
    final rows = await db.query(
      'activity_log',
      where: 'user_id = ?',
      whereArgs: [userId],
      orderBy: 'id DESC',
      limit: limit,
    );
    return [
      for (final r in rows)
        ActivityEntry(
          id: r['id'] as int,
          at: DateTime.parse(r['at'] as String).toUtc(),
          kind: r['kind'] as String,
          counts: {
            for (final e in (jsonDecode(r['counts'] as String) as Map).entries) '${e.key}': (e.value as num).toInt(),
          },
          bytes: r['bytes'] as int? ?? 0,
          host: r['host'] as String? ?? '',
          result: r['result'] as String? ?? '',
          detail: r['detail'] as String? ?? '',
        ),
    ];
  }

  // ---- media queue ------------------------------------------------------------
  Future<List<Map<String, Object?>>> mediaRows({String? direction, String? state}) => db.query(
    'media_queue',
    where: 'user_id = ?${direction == null ? '' : ' AND direction = ?'}${state == null ? '' : ' AND state = ?'}',
    whereArgs: [userId, ?direction, ?state],
    orderBy: 'created_at, media_id',
  );

  Future<Map<String, Object?>?> mediaRow(String mediaId) async {
    final r = await db.query('media_queue', where: 'user_id = ? AND media_id = ?', whereArgs: [userId, mediaId]);
    return r.isEmpty ? null : r.first;
  }

  Future<void> upsertMedia(String mediaId, Map<String, Object?> values) async {
    await db.insert('media_queue', {
      'user_id': userId,
      'media_id': mediaId,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    await db.update(
      'media_queue',
      {...values, 'updated_at': stamp()},
      where: 'user_id = ? AND media_id = ?',
      whereArgs: [userId, mediaId],
    );
  }
}
