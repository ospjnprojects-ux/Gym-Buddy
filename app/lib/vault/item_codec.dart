// Local rows <-> typed JSON <-> sealed items.
//
// One generic, column-complete codec instead of one per model: every column of
// a vaulted table (except `user_id`, which is the account, and `dirty`, which
// is local sync bookkeeping) travels inside the encrypted plaintext
// {type, id, updated_at, deleted, data}. That keeps unknown/extra JSON columns
// byte-for-byte and means a restore reproduces the rows exactly.
import 'dart:convert';
import 'dart:typed_data';

import 'crypto.dart';

/// The per-category switches of the setup screen. All default ON.
enum VaultCategory {
  workouts('Workouts'),
  sessions('Sessions and routines'),
  library('Exercise library'),
  places('Machines and gyms'),
  streaks('Streak marks'),
  food('Food diary'),
  notes('Notes'),
  reminders('Reminder settings'),
  media('Photos, voice and video');

  const VaultCategory(this.label);
  final String label;
}

/// How one SQLite table is vaulted.
class VaultTable {
  const VaultTable(this.table, this.type, this.category, {this.idColumn = 'id', this.hasDeleted = true});
  final String table;

  /// Inside the plaintext (never visible to the server).
  final String type;
  final VaultCategory category;
  final String idColumn;

  /// Local-only tables without tombstones (gym targets) are overwritten, not deleted.
  final bool hasDeleted;
}

/// `feedback` is deliberately absent: it stays readable by the server.
/// `food_products` is the shared anonymous database: also absent.
const vaultTables = <VaultTable>[
  VaultTable('workouts', 'workout', VaultCategory.workouts),
  VaultTable('routines', 'routine', VaultCategory.sessions),
  VaultTable('exercise_defs', 'exercise_def', VaultCategory.library),
  VaultTable('machines', 'machine', VaultCategory.places),
  VaultTable('gyms', 'gym', VaultCategory.places),
  VaultTable('day_marks', 'day_mark', VaultCategory.streaks),
  VaultTable('food', 'food_entry', VaultCategory.food),
  VaultTable('notes', 'note', VaultCategory.notes),
  VaultTable('gym_targets', 'gym_target', VaultCategory.reminders, idColumn: 'weekday', hasDeleted: false),
  // 0.13.2 (ADDENDUM G1): the health-gem ledger travels with the workouts
  // that earned it (no new switch, so existing backups include it at once).
  VaultTable('gem_ledger', 'gem_entry', VaultCategory.workouts),
  // 0.14.0 (ADDENDUM Q1): the user's food name checks (also readable by the
  // server once SENT, like feedback); backed up with the food diary.
  VaultTable('food_review', 'food_review', VaultCategory.food),
];

/// Item type of a media manifest entry (file bytes travel as media blobs).
const mediaMetaType = 'media_meta';

VaultTable? tableForType(String type) {
  for (final t in vaultTables) {
    if (t.type == type) return t;
  }
  return null;
}

VaultTable? tableForName(String table) {
  for (final t in vaultTables) {
    if (t.table == table) return t;
  }
  return null;
}

/// Columns that never leave the phone inside an item.
const _localOnly = {'user_id', 'dirty'};

/// A decrypted item.
class VaultRecord {
  const VaultRecord({
    required this.type,
    required this.id,
    required this.updatedAt,
    required this.deleted,
    required this.data,
  });
  final String type, id, updatedAt;
  final bool deleted;
  final Map<String, Object?> data;
}

class ItemCodec {
  ItemCodec(this.keys, this.userId, {VaultRandom? random, VaultRunner? runner})
    : runner = runner ?? isolateRunner,
      crypto = ItemCrypto(keys, userId, random: random, runner: runner);
  final VaultKeys keys;
  final String userId;
  final ItemCrypto crypto;

  /// Where batches/pages too big for the calling isolate are sealed/opened.
  final VaultRunner runner;

  /// Row -> record. The row id column is read as text.
  VaultRecord recordFromRow(VaultTable t, Map<String, Object?> row) {
    final data = <String, Object?>{
      for (final e in row.entries)
        if (!_localOnly.contains(e.key)) e.key: e.value,
    };
    return VaultRecord(
      type: t.type,
      id: '${row[t.idColumn]}',
      updatedAt: row['updated_at'] as String? ?? '',
      deleted: t.hasDeleted && (row['deleted'] as int? ?? 0) == 1,
      data: data,
    );
  }

  Uint8List encodePlain(VaultRecord r) => encodeRecordPlain(r);

  VaultRecord decodePlain(List<int> plain) => decodeRecordPlain(plain);

  /// Server id for a record.
  Future<String> serverId(String type, String id) => opaqueItemId(keys, type, id);

  /// Record -> (server id, envelope bytes).
  Future<({String id, Uint8List blob})> seal(VaultRecord r) async {
    final id = await serverId(r.type, r.id);
    return (id: id, blob: await crypto.seal(id, encodePlain(r)));
  }

  /// Envelope -> record. Also checks that the opaque id the server stored is
  /// the MAC of the type and id inside (a swapped blob fails twice: the AAD
  /// binds the id, and this binds the content to it).
  Future<VaultRecord> open(String serverItemId, List<int> blob) async {
    final r = decodePlain(await crypto.open(serverItemId, blob));
    if (await serverId(r.type, r.id) != serverItemId) {
      throw const VaultCryptoException('item id mismatch');
    }
    return r;
  }

  /// One push batch, exactly like sealing [records] one by one in order:
  /// an item whose envelope is over [maxItemBytes] is skipped; the batch stops
  /// before the item that would take it over [maxBatchBytes] (the first item
  /// always fits). Nonces are drawn HERE in record order; the AES/HMAC/JSON
  /// work runs off the calling isolate unless the batch is tiny.
  Future<SealBatch> sealBatch(List<VaultRecord> records, {required int maxItemBytes, required int maxBatchBytes}) {
    final nonces = [for (final _ in records) crypto.nextNonce()];
    if (records.length <= offIsolateItems && estimateRecordsBytes(records) <= offIsolateBytes) {
      return sealBatchJob(keys, userId, records, nonces, maxItemBytes, maxBatchBytes);
    }
    return _sealBatchOff(runner, keys, userId, records, nonces, maxItemBytes, maxBatchBytes);
  }

  static Future<SealBatch> _sealBatchOff(
    VaultRunner r,
    VaultKeys k,
    String u,
    List<VaultRecord> recs,
    List<Uint8List> nonces,
    int maxItem,
    int maxBatch,
  ) => runGuarded(r, () => sealBatchJob(k, u, recs, nonces, maxItem, maxBatch));

  /// Opens a page of (server id, blob); null = unreadable (wrong key, tamper,
  /// swapped id, bad JSON), exactly what [open] would have thrown for.
  Future<List<VaultRecord?>> openMany(List<({String id, Uint8List blob})> items) {
    var bytes = 0;
    for (final i in items) {
      bytes += i.blob.length;
    }
    if (items.length <= offIsolateItems && bytes <= offIsolateBytes) return openManyJob(keys, userId, items);
    return _openManyOff(runner, keys, userId, items);
  }

  static Future<List<VaultRecord?>> _openManyOff(VaultRunner r, VaultKeys k, String u, List<({String id, Uint8List blob})> items) =>
      runGuarded(r, () => openManyJob(k, u, items));
}

/// The plaintext inside an item: {type, id, updated_at, deleted, data}.
Uint8List encodeRecordPlain(VaultRecord r) => Uint8List.fromList(
  utf8.encode(
    jsonEncode({'type': r.type, 'id': r.id, 'updated_at': r.updatedAt, 'deleted': r.deleted, 'data': r.data}),
  ),
);

VaultRecord decodeRecordPlain(List<int> plain) {
  final Object? j;
  try {
    j = jsonDecode(utf8.decode(plain));
  } on FormatException {
    throw const VaultCryptoException('bad item');
  }
  if (j is! Map || j['type'] is! String || j['id'] is! String || j['updated_at'] is! String || j['data'] is! Map) {
    throw const VaultCryptoException('bad item');
  }
  return VaultRecord(
    type: j['type'] as String,
    id: j['id'] as String,
    updatedAt: j['updated_at'] as String,
    deleted: j['deleted'] == true,
    data: Map<String, Object?>.from(j['data'] as Map),
  );
}

/// Cheap upper-bound guess of the plaintext size (decides inline vs isolate).
int estimateRecordsBytes(List<VaultRecord> records) {
  var n = 0;
  for (final r in records) {
    n += 96 + r.id.length + r.type.length + r.updatedAt.length;
    for (final e in r.data.entries) {
      final v = e.value;
      n += e.key.length + 8 + (v is String ? v.length : (v is List ? v.length : 24));
    }
  }
  return n;
}

/// Result of [ItemCodec.sealBatch]: positions refer to the input records.
class SealBatch {
  const SealBatch(this.sealed, this.skipped, this.plainBytes);
  final List<({int index, String id, Uint8List blob})> sealed;
  final List<int> skipped;

  /// Plaintext bytes sealed (for the timing line).
  final int plainBytes;
}

/// Pure batch seal (runs on any isolate). See [ItemCodec.sealBatch].
Future<SealBatch> sealBatchJob(
  VaultKeys keys,
  String userId,
  List<VaultRecord> records,
  List<Uint8List> nonces,
  int maxItemBytes,
  int maxBatchBytes,
) async {
  final sealed = <({int index, String id, Uint8List blob})>[];
  final skipped = <int>[];
  var batchBytes = 0, plainBytes = 0;
  for (var i = 0; i < records.length; i++) {
    final r = records[i];
    final id = await opaqueItemId(keys, r.type, r.id);
    final plain = encodeRecordPlain(r);
    plainBytes += plain.length;
    final blob = await sealEnvelope(keys.recordKey, userId, id, plain, nonces[i]);
    if (blob.length > maxItemBytes) {
      skipped.add(i);
      continue;
    }
    if (sealed.isNotEmpty && batchBytes + blob.length > maxBatchBytes) break;
    batchBytes += blob.length;
    sealed.add((index: i, id: id, blob: blob));
  }
  return SealBatch(sealed, skipped, plainBytes);
}

/// Pure page open (runs on any isolate). See [ItemCodec.openMany].
Future<List<VaultRecord?>> openManyJob(VaultKeys keys, String userId, List<({String id, Uint8List blob})> items) async {
  final out = <VaultRecord?>[];
  for (final c in items) {
    try {
      final r = decodeRecordPlain(await openEnvelope(keys.recordKey, userId, c.id, c.blob));
      if (await opaqueItemId(keys, r.type, r.id) != c.id) throw const VaultCryptoException('item id mismatch');
      out.add(r);
    } on VaultCryptoException {
      out.add(null);
    }
  }
  return out;
}