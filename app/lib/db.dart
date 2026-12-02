import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

String nowUtc() => DateTime.now().toUtc().toIso8601String();

/// Parses an ISO timestamp; unparseable values sort as oldest.
DateTime parseTs(String s) =>
    DateTime.tryParse(s)?.toUtc() ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

/// The signed-in profile whose rows every query is scoped to.
class Scope {
  static String uid = '';
}

class Note {
  final String id;
  String title;
  String body;
  String updatedAt;
  bool deleted;
  bool dirty;

  Note({
    required this.id,
    this.title = '',
    this.body = '',
    required this.updatedAt,
    this.deleted = false,
    this.dirty = true,
  });

  factory Note.create() => Note(id: const Uuid().v4(), updatedAt: nowUtc());

  /// From a local DB row.
  factory Note.fromRow(Map<String, Object?> r) => Note(
    id: r['id'] as String,
    title: r['title'] as String? ?? '',
    body: r['body'] as String? ?? '',
    updatedAt: r['updated_at'] as String,
    deleted: (r['deleted'] as int? ?? 0) == 1,
    dirty: (r['dirty'] as int? ?? 0) == 1,
  );

  /// From server JSON (contract Note). Server notes are never dirty.
  factory Note.fromJson(Map<String, dynamic> j) => Note(
    id: j['id'] as String,
    title: j['title'] as String? ?? '',
    body: j['body'] as String? ?? '',
    updatedAt: j['updated_at'] as String,
    deleted: j['deleted'] == true,
    dirty: false,
  );

  Map<String, Object?> toRow() => {
    'id': id,
    'title': title,
    'body': body,
    'updated_at': updatedAt,
    'deleted': deleted ? 1 : 0,
    'dirty': dirty ? 1 : 0,
  };

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'body': body,
    'updated_at': updatedAt,
    'deleted': deleted,
  };
}

// v15 is reserved for the food release (0.14.0, ADDENDUM X3); 0.13.2 took
// v16 for the gem ledger and ADDENDUM Q1 took v17 for the food name-check
// answers. Food nutrient tables use v18+ (or run their steps idempotently)
// because phones on v16/v17 skip every `oldV < 15` step.
const dbVersion = 17;
const syncedTables = [
  'notes', 'workouts', 'routines', 'gyms', 'feedback', 'food', //
  'day_marks', 'machines', 'exercise_defs',
];

/// v6 local-only tables: media upload state, Open Food Facts product cache.
const localTables = [
  'media', 'food_products', 'nfc_tags', 'nfc_checkins', //
  'gym_targets', 'reminder_log', 'presence_events', // v12 (ADDENDUM V)
  'vault_state', 'vault_pushed', 'activity_log', 'media_queue', // v14 (ADDENDUM Z)
  'gem_ledger', // v16 (ADDENDUM G1): never synced, backed up by the vault
  'food_review', // v17 (ADDENDUM Q1): name checks; sent only by the review sender
];

// v3: every table is keyed (user_id, id); user_id '' = not yet claimed.
const _owner = "user_id TEXT NOT NULL DEFAULT '', id TEXT NOT NULL";
const _tail = '''updated_at TEXT NOT NULL,
    deleted INTEGER NOT NULL DEFAULT 0,
    dirty INTEGER NOT NULL DEFAULT 1,
    PRIMARY KEY(user_id, id)''';

// v5 (ADDENDUM H): plan/gym fields; unknown wire keys kept in "extra".
const _v5Cols = [
  'estimated_min INTEGER',
  'gym_id TEXT',
  'gym_name TEXT',
  'gym_lat REAL',
  'gym_lon REAL',
  'at_gym INTEGER NOT NULL DEFAULT 0',
  'manual INTEGER NOT NULL DEFAULT 0',
  "extra TEXT NOT NULL DEFAULT '{}'",
];
final _v5Workouts = _v5Cols.join(', ');

// v8 (ADDENDUM L): description, colour and icon on workouts and sessions
// (routines); sessions also carry their estimated minutes.
const _v8Cols = ["description TEXT NOT NULL DEFAULT ''", 'color TEXT', 'icon TEXT'];
const _v8Routines = [..._v8Cols, 'estimated_min INTEGER'];

// v9 (ADDENDUM O): locations get a kind (gym | home | other).
const _v9Gyms = ["kind TEXT NOT NULL DEFAULT 'gym'"];

// v10 (ADDENDUM P): sessions and workouts get a kind (gym | yoga) and, for
// yoga sessions, the yoga block (JSON text) at the top level.
const _v10Cols = ["kind TEXT NOT NULL DEFAULT 'gym'", 'yoga TEXT'];

// v13 (ADDENDUM W): session variants (JSON text) and the variant a workout
// was started from.
const _v13Routines = ["variants TEXT NOT NULL DEFAULT '[]'"];
const _v13Workouts = ['variant_id TEXT', 'variant_name TEXT'];

final _schema = {
  'notes': '''$_owner,
    title TEXT NOT NULL DEFAULT '',
    body TEXT NOT NULL DEFAULT '',
    $_tail''',
  'workouts':
      '''$_owner,
    name TEXT NOT NULL DEFAULT '',
    routine_id TEXT,
    date TEXT NOT NULL,
    day TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT '',
    start_at TEXT,
    end_at TEXT,
    start_lat REAL, start_lon REAL, end_lat REAL, end_lon REAL,
    exercises TEXT NOT NULL DEFAULT '[]',
    $_v5Workouts,
    checkin TEXT,
    ${_v8Cols.join(', ')},
    ${_v10Cols.join(', ')},
    ${_v13Workouts.join(', ')},
    $_tail''',
  'routines': '''$_owner,
    name TEXT NOT NULL DEFAULT '',
    ${_v8Routines.join(', ')},
    ${_v10Cols.join(', ')},
    ${_v13Routines.join(', ')},
    exercises TEXT NOT NULL DEFAULT '[]',
    $_tail''',
  'gyms': '''$_owner,
    name TEXT NOT NULL DEFAULT '',
    lat REAL NOT NULL DEFAULT 0,
    lon REAL NOT NULL DEFAULT 0,
    radius_m REAL NOT NULL DEFAULT 150,
    ${_v9Gyms.join(', ')},
    $_tail''',
  // v9 (ADDENDUM O): equipment per location and the exercise library. The
  // weight / cardio settings are JSON text; unknown wire keys live in "extra".
  'machines': '''$_owner,
    name TEXT NOT NULL DEFAULT '',
    kind TEXT NOT NULL DEFAULT 'body_machine',
    location_id TEXT,
    description TEXT NOT NULL DEFAULT '',
    muscles TEXT NOT NULL DEFAULT '[]',
    icon TEXT NOT NULL DEFAULT '',
    weight TEXT NOT NULL DEFAULT '{}',
    cardio TEXT,
    settings_note TEXT NOT NULL DEFAULT '',
    extra TEXT NOT NULL DEFAULT '{}',
    $_tail''',
  'exercise_defs': '''$_owner,
    name TEXT NOT NULL DEFAULT '',
    type TEXT NOT NULL DEFAULT 'strength',
    machine_id TEXT,
    muscles TEXT NOT NULL DEFAULT '[]',
    description TEXT NOT NULL DEFAULT '',
    aliases TEXT NOT NULL DEFAULT '[]',
    extra TEXT NOT NULL DEFAULT '{}',
    $_tail''',
  // v6 (ADDENDUM I).
  'feedback': '''$_owner,
    kind TEXT NOT NULL DEFAULT 'other',
    message TEXT NOT NULL DEFAULT '',
    voice TEXT NOT NULL DEFAULT '[]',
    app_version TEXT NOT NULL DEFAULT '',
    screen TEXT,
    created_at TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT 'new',
    extra TEXT NOT NULL DEFAULT '{}',
    $_tail''',
  'food': '''$_owner,
    date TEXT NOT NULL,
    time TEXT NOT NULL DEFAULT '',
    meal TEXT NOT NULL DEFAULT 'other',
    name TEXT NOT NULL DEFAULT '',
    quantity TEXT,
    calories REAL NOT NULL DEFAULT 0,
    protein_g REAL, carbs_g REAL, fat_g REAL,
    barcode TEXT,
    source TEXT NOT NULL DEFAULT 'manual',
    extra TEXT NOT NULL DEFAULT '{}',
    $_tail''',
  // v8 (ADDENDUM L): one mark per (user, date); id == date so the shared
  // sync plumbing (keyed by id) works unchanged.
  'day_marks': '''$_owner,
    date TEXT NOT NULL,
    kind TEXT NOT NULL DEFAULT 'other',
    reason TEXT NOT NULL DEFAULT '',
    note TEXT NOT NULL DEFAULT '',
    $_tail''',
  // Upload queue: pending -> uploaded; "delete" = remove on the server at next sync.
  'media': '''$_owner,
    kind TEXT NOT NULL,
    mime TEXT NOT NULL,
    bytes INTEGER NOT NULL DEFAULT 0,
    duration_s INTEGER,
    created_at TEXT NOT NULL DEFAULT '',
    state TEXT NOT NULL DEFAULT 'pending',
    attempts INTEGER NOT NULL DEFAULT 0,
    last_error TEXT,
    PRIMARY KEY(user_id, id)''',
  // v11 (ADDENDUM T): NFC stickers and check-ins. LOCAL ONLY: never synced.
  'nfc_tags': '''user_id TEXT NOT NULL DEFAULT '',
    uid TEXT NOT NULL,
    kind TEXT NOT NULL,
    target_id TEXT NOT NULL,
    label TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    PRIMARY KEY(user_id, uid)''',
  'nfc_checkins': '''user_id TEXT NOT NULL DEFAULT '',
    id TEXT NOT NULL,
    location_id TEXT NOT NULL,
    at TEXT NOT NULL,
    via TEXT NOT NULL DEFAULT 'nfc',
    PRIMARY KEY(user_id, id)''',
  // v12 (ADDENDUM V): reminders, gym-time targets and presence. LOCAL ONLY.
  // weekday 0 = the global target, 1..7 = Monday..Sunday; minutes since midnight.
  'gym_targets': '''user_id TEXT NOT NULL DEFAULT '',
    weekday INTEGER NOT NULL,
    minutes INTEGER NOT NULL,
    updated_at TEXT NOT NULL,
    PRIMARY KEY(user_id, weekday)''',
  // Sent / snoozed / skipped / acted reminders (dedupe + back-off).
  'reminder_log': '''user_id TEXT NOT NULL DEFAULT '',
    id TEXT NOT NULL,
    dedupe_key TEXT NOT NULL,
    type TEXT NOT NULL DEFAULT '',
    day TEXT NOT NULL,
    at TEXT NOT NULL,
    status TEXT NOT NULL,
    until_at TEXT,
    PRIMARY KEY(user_id, id)''',
  // Geofence enter / exit and periodic samples (90 days retention).
  'presence_events': '''user_id TEXT NOT NULL DEFAULT '',
    id TEXT NOT NULL,
    gym_id TEXT NOT NULL,
    kind TEXT NOT NULL,
    at TEXT NOT NULL,
    lat REAL, lon REAL,
    PRIMARY KEY(user_id, id)''',
  // v14 (ADDENDUM Z): encrypted backup. LOCAL ONLY, never synced and never
  // holding a key or the recovery phrase (a test audits that).
  'vault_state': '''user_id TEXT NOT NULL PRIMARY KEY,
    enabled INTEGER NOT NULL DEFAULT 0,
    cursor INTEGER NOT NULL DEFAULT 0,
    key_check_ok INTEGER NOT NULL DEFAULT 0,
    categories TEXT NOT NULL DEFAULT '[]',
    media_enabled INTEGER NOT NULL DEFAULT 0,
    wifi_only INTEGER NOT NULL DEFAULT 1,
    charging_only INTEGER NOT NULL DEFAULT 0,
    ask_before_send INTEGER NOT NULL DEFAULT 0,
    paused INTEGER NOT NULL DEFAULT 0,
    revoked INTEGER NOT NULL DEFAULT 0,
    last_backup_at TEXT,
    device_name TEXT NOT NULL DEFAULT ''
    ''',
  // What was already pushed: (table, row id) -> the updated_at that went out.
  'vault_pushed': '''user_id TEXT NOT NULL,
    tbl TEXT NOT NULL,
    id TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    PRIMARY KEY(user_id, tbl, id)''',
  // Every send/receive batch; kept 90 days, local only.
  'activity_log': '''id INTEGER PRIMARY KEY AUTOINCREMENT,
    user_id TEXT NOT NULL DEFAULT '',
    at TEXT NOT NULL,
    kind TEXT NOT NULL,
    counts TEXT NOT NULL DEFAULT '{}',
    bytes INTEGER NOT NULL DEFAULT 0,
    host TEXT NOT NULL DEFAULT '',
    result TEXT NOT NULL DEFAULT '',
    detail TEXT NOT NULL DEFAULT ''
    ''',
  // Resumable media transfers; enc_prefix is the public random file prefix
  // (part of the encrypted file's header), not a secret.
  'media_queue': '''user_id TEXT NOT NULL,
    media_id TEXT NOT NULL,
    direction TEXT NOT NULL DEFAULT 'up',
    state TEXT NOT NULL DEFAULT 'pending',
    kind TEXT NOT NULL DEFAULT '',
    mime TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL DEFAULT '',
    total_bytes INTEGER NOT NULL DEFAULT 0,
    enc_prefix TEXT NOT NULL DEFAULT '',
    meta_pushed INTEGER NOT NULL DEFAULT 0,
    attempts INTEGER NOT NULL DEFAULT 0,
    last_error TEXT,
    updated_at TEXT NOT NULL DEFAULT '',
    PRIMARY KEY(user_id, media_id)''',
  // v16 (ADDENDUM G1): the health-gem ledger. key = the idempotent award key
  // (reason + workout id / week / day): one payment per key and user.
  // delta is signed (spending comes later); balance = SUM(delta).
  'gem_ledger': '''user_id TEXT NOT NULL DEFAULT '',
    id TEXT NOT NULL,
    key TEXT NOT NULL,
    at TEXT NOT NULL,
    delta INTEGER NOT NULL,
    reason TEXT NOT NULL DEFAULT '',
    workout_id TEXT,
    updated_at TEXT NOT NULL,
    deleted INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY(user_id, id),
    UNIQUE(user_id, key)''',
  // v17 (ADDENDUM Q1): the user's name checks of the ingredient reference.
  // id = the client_id (uuid) the server de-duplicates on. sent_at = null
  // while unsent; deleted = 1 after "undo". Every change bumps updated_at so
  // the vault backs it up.
  'food_review': '''user_id TEXT NOT NULL DEFAULT '',
    id TEXT NOT NULL,
    ingredient_id TEXT NOT NULL,
    field TEXT NOT NULL,
    verdict TEXT NOT NULL,
    suggestion TEXT,
    note TEXT,
    at TEXT NOT NULL,
    sent_at TEXT,
    updated_at TEXT NOT NULL,
    deleted INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY(user_id, id)''',
  'food_products': '''barcode TEXT PRIMARY KEY,
    json TEXT NOT NULL,
    fetched_at TEXT NOT NULL,
    ${_v7Products.join(', ')}''',
};

// v7 (ADDENDUM J): product cache gains nutrients, ingredients, label photo
// file names per role and the share queue state.
const _v7Products = [
  'name TEXT', 'brand TEXT', 'quantity TEXT', 'serving_size_g REAL', //
  'kcal_100g REAL', 'protein_100g REAL', 'carbs_100g REAL', 'fat_100g REAL',
  'sugars_100g REAL', 'fiber_100g REAL', 'salt_100g REAL', 'sat_fat_100g REAL',
  'ingredients_text TEXT', 'source TEXT',
  'photo_nutrition TEXT', 'photo_ingredients TEXT', 'photo_product TEXT',
  "photos_shared TEXT NOT NULL DEFAULT ''",
  'shared_at TEXT',
  "share_state TEXT NOT NULL DEFAULT ''",
];

// Columns copied across by the rebuilds (v2 -> v3, v3 -> v4).
const _v2Cols = {
  'notes': 'id, title, body, updated_at, deleted, dirty',
  'workouts':
      'id, date, day, start_at, end_at, start_lat, start_lon, end_lat, '
      'end_lon, exercises, updated_at, deleted, dirty',
};
const _v3Workouts =
    'user_id, name, routine_id, id, date, day, start_at, end_at, '
    'start_lat, start_lon, end_lat, end_lon, exercises, updated_at, deleted, dirty';

Future<void> _create(DatabaseExecutor db, String t) => db.execute('CREATE TABLE IF NOT EXISTS $t(${_schema[t]})');

/// Adds the columns of [defs] ("name TYPE ...") that [t] does not have yet.
Future<void> _addMissing(DatabaseExecutor db, String t, List<String> defs) async {
  final have = {
    for (final r in await db.rawQuery('PRAGMA table_info($t)')) (r['name'] as String),
  };
  if (have.isEmpty) {
    await _create(db, t); // the table was missing altogether
    return;
  }
  for (final d in defs) {
    if (!have.contains(d.split(' ').first)) await db.execute('ALTER TABLE $t ADD COLUMN $d');
  }
}

/// Recreates [t] with the current schema, copying [cols] (SQLite cannot
/// relax NOT NULL in place). Runs inside onUpgrade's transaction.
Future<void> _rebuild(DatabaseExecutor db, String t, String cols) async {
  await db.execute('ALTER TABLE $t RENAME TO ${t}_old');
  await _create(db, t);
  await db.execute('INSERT INTO $t($cols) SELECT $cols FROM ${t}_old');
  await db.execute('DROP TABLE ${t}_old');
}

/// v4: fills status for rows that have none (same rule as deriveStatus).
const _deriveStatus = """UPDATE workouts SET status = CASE
    WHEN end_at IS NOT NULL AND end_at != '' THEN 'done'
    WHEN start_at IS NOT NULL AND start_at != '' THEN 'running'
    ELSE 'planned' END
  WHERE status NOT IN ('planned', 'running', 'done')""";

/// Opens (creating or migrating) the app database at [path].
Future<Database> openGymDb(String path) => openDatabase(
  path,
  version: dbVersion,
  onCreate: (db, _) async {
    for (final t in [...syncedTables, ...localTables]) {
      await _create(db, t);
    }
  },
  // Never drops data: v1 (notes) / v2 (+workouts) / v3 / v4 rows are carried
  // over; any older version jumps straight to the current schema.
  onUpgrade: (db, oldV, _) async {
    if (oldV < 3) {
      await _rebuild(db, 'notes', _v2Cols['notes']!);
      if (oldV < 2) {
        await _create(db, 'workouts');
      } else {
        await _rebuild(db, 'workouts', _v2Cols['workouts']!);
      }
      await _create(db, 'routines');
    } else if (oldV < 4) {
      // start_at becomes nullable; the rebuilt table already has the v5 columns.
      await _rebuild(db, 'workouts', _v3Workouts);
    } else if (oldV < 5) {
      for (final c in _v5Cols) {
        await db.execute('ALTER TABLE workouts ADD COLUMN $c');
      }
    }
    if (oldV < 5) await _create(db, 'gyms');
    // v6: check-in column (tables rebuilt above already have it) + new tables.
    if (oldV >= 4 && oldV < 6) await db.execute('ALTER TABLE workouts ADD COLUMN checkin TEXT');
    if (oldV < 6) {
      for (final t in ['feedback', 'food', ...localTables]) {
        await _create(db, t);
      }
    }
    // v7: tables created above already have the new product columns.
    if (oldV == 6) {
      for (final c in _v7Products) {
        await db.execute('ALTER TABLE food_products ADD COLUMN $c');
      }
    }
    // v8: tables created or rebuilt above already have the new columns.
    if (oldV < 8) {
      await _addMissing(db, 'routines', _v8Routines);
      await _addMissing(db, 'workouts', _v8Cols);
      await _create(db, 'day_marks');
    }
    // v9: tables created or rebuilt above already have the new columns/tables.
    if (oldV < 9) {
      await _addMissing(db, 'gyms', _v9Gyms);
      await _create(db, 'machines');
      await _create(db, 'exercise_defs');
    }
    // v10: kind + yoga block. Old yoga exercise JSON (pose / flow / timed)
    // is migrated on read and rewritten on the next save.
    if (oldV < 10) {
      await _addMissing(db, 'workouts', _v10Cols);
      await _addMissing(db, 'routines', _v10Cols);
    }
    // v11: the NFC tables (local only).
    if (oldV < 11) {
      await _create(db, 'nfc_tags');
      await _create(db, 'nfc_checkins');
    }
    // v12: reminders, gym-time targets and presence (local only).
    if (oldV < 12) {
      await _create(db, 'gym_targets');
      await _create(db, 'reminder_log');
      await _create(db, 'presence_events');
    }
    // v13: variants on sessions, variant on workouts (existing rows untouched).
    if (oldV < 13) {
      await _addMissing(db, 'routines', _v13Routines);
      await _addMissing(db, 'workouts', _v13Workouts);
    }
    // v14: the encrypted-backup bookkeeping tables (local only, additive).
    if (oldV < 14) {
      for (final t in ['vault_state', 'vault_pushed', 'activity_log', 'media_queue']) {
        await _create(db, t);
      }
    }
    // v16 (v15 is reserved for food): the gem ledger (local, additive).
    if (oldV < 16) await _create(db, 'gem_ledger');
    // v17 (ADDENDUM Q1): the food name-check answers (local, additive).
    if (oldV < 17) await _create(db, 'food_review');
    await db.execute(_deriveStatus);
  },
);

/// Gives rows from before profiles existed to [uid] (first login on the
/// device). Marked dirty so they reach that account on the next sync.
Future<int> claimUnowned(Database db, String uid) async {
  var n = 0;
  for (final t in syncedTables) {
    n += await db.rawUpdate("UPDATE OR IGNORE $t SET user_id = ?, dirty = 1 WHERE user_id = ''", [
      uid,
    ]);
  }
  return n;
}

/// Shared sync plumbing for the per-user tables.
mixin UserTable {
  String get table;
  Future<Database> get db => NotesDb.instance.db;

  String scoped(String? where) => where == null ? 'user_id = ?' : 'user_id = ? AND ($where)';

  Future<List<Map<String, Object?>>> rows({
    String? where,
    List<Object?> args = const [],
    String? orderBy,
    int? limit,
  }) async => (await db).query(
    table,
    where: scoped(where),
    whereArgs: [Scope.uid, ...args],
    orderBy: orderBy,
    limit: limit,
  );

  Future<void> put(Map<String, Object?> row) async => (await db).insert(table, {
    ...row,
    'user_id': Scope.uid,
  }, conflictAlgorithm: ConflictAlgorithm.replace);

  /// Clears dirty for rows that were sent, unless edited again since.
  Future<void> markCleanRows(Iterable<Map<String, Object?>> sent) async {
    final batch = (await db).batch();
    for (final r in sent) {
      batch.update(
        table,
        {'dirty': 0},
        where: 'user_id = ? AND id = ? AND updated_at = ?',
        whereArgs: [Scope.uid, r['id'], r['updated_at']],
      );
    }
    await batch.commit(noResult: true);
  }

  /// Applies server rows with last-write-wins on updated_at.
  Future<int> applyRemoteRows(Iterable<Map<String, Object?>> remote) async {
    var applied = 0;
    for (final r in remote) {
      final local = await rows(where: 'id = ?', args: [r['id']]);
      if (local.isEmpty ||
          parseTs(r['updated_at'] as String)
              .isAfter(parseTs(local.first['updated_at'] as String))) {
        await put({...r, 'dirty': 0});
        applied++;
      }
    }
    return applied;
  }
}

class NotesDb with UserTable {
  NotesDb._();
  static final NotesDb instance = NotesDb._();
  Future<Database>? _db;
  bool _dbOpen = false;
  int _opening = 0; // which open the cached future belongs to

  @override
  String get table => 'notes';

  /// Shared handle; the future is cached so concurrent callers open it once
  /// (and reset on failure so a later call can retry).
  @override
  Future<Database> get db {
    final cached = _db;
    if (cached != null) return cached;
    final n = ++_opening;
    return _db = () async {
      await null; // the cache is set before anything below can run
      try {
        final d = await openGymDb(p.join(await getDatabasesPath(), 'gymbuddy.db'));
        if (n == _opening) _dbOpen = true;
        return d;
      } catch (_) {
        if (n == _opening) _db = null;
        rethrow;
      }
    }();
  }

  /// Tests: forgets a handle whose opening never finished. A widget test runs
  /// in fake async; if it starts opening the shared database (e.g. a widget
  /// loading the rubies balance) and ends before the open completes, the
  /// rest of that open is queued in the dead test's zone and never runs, so
  /// the cached future would block every later caller of [db] in the same
  /// file forever. An opened handle is kept.
  @visibleForTesting
  void dropPendingOpenForTests() {
    if (_dbOpen) return;
    _db = null;
    _opening++; // a late finish of the dropped open changes nothing here
  }

  /// 'Delete my account' / 'Delete all data on this phone' (Dart-side erase):
  /// closes the shared handle and deletes the database file. The next use of
  /// [db] creates a new, empty database.
  Future<void> closeAndDelete() async {
    final cached = _db;
    _db = null;
    _dbOpen = false;
    _opening++;
    if (cached != null) {
      try {
        await (await cached).close();
      } catch (_) {}
    }
    await deleteDatabase(p.join(await getDatabasesPath(), 'gymbuddy.db'));
  }

  Future<List<Note>> visibleNotes() async =>
      (await rows(where: 'deleted = 0', orderBy: 'updated_at DESC')).map(Note.fromRow).toList();

  /// Local edit: bumps updated_at and marks dirty.
  Future<void> save(Note n) async {
    n
      ..updatedAt = nowUtc()
      ..dirty = true;
    await put(n.toRow());
  }

  /// Soft delete (tombstone), synced like any other edit.
  Future<void> softDelete(Note n) async {
    n.deleted = true;
    await save(n);
  }

  Future<List<Note>> dirtyNotes() async =>
      (await rows(where: 'dirty = 1')).map(Note.fromRow).toList();

  Future<void> markClean(List<Note> sent) => markCleanRows(sent.map((n) => n.toRow()));

  Future<int> applyRemote(List<Note> remote) => applyRemoteRows(remote.map((n) => n.toRow()));
}
