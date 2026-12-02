// ADDENDUM Z: backup sync, merge, restore, media, status, audit, migration.
// Fake transport + in-memory key storage; no network, no real sleeps.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/db.dart';
import 'package:gymbuddy/vault/bip39.dart';
import 'package:gymbuddy/vault/crypto.dart';
import 'package:gymbuddy/vault/item_codec.dart';
import 'package:gymbuddy/vault/key_manager.dart';
import 'package:gymbuddy/vault/key_storage.dart';
import 'package:gymbuddy/vault/restore.dart';
import 'package:gymbuddy/vault/status.dart';
import 'package:gymbuddy/vault/transport.dart';
import 'package:gymbuddy/vault/vault_store.dart';
import 'package:gymbuddy/vault/vault_sync.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const marker = 'ZEBRA-PLAINTEXT-MARKER-7731';

late Directory tmp;
var _n = 0;

Bip39 loadBip() => Bip39.fromText(File('assets/vault/bip39_english.txt').readAsStringSync());

/// One simulated phone: its own database, key storage and settings.
class Phone {
  Phone(this.db, this.sync, this.storage, this.km, this.env, this.files, this.delays, this.clock, this.userId);
  final Database db;
  final VaultSync sync;
  final MemoryKeyStorage storage;
  final KeyManager km;
  final FakeVaultEnv env;
  final MemoryMediaFiles files;
  final List<Duration> delays;
  final TestClock clock;
  final String userId;

  Future<void> note(String id, String body, String at, {bool deleted = false}) => db.insert('notes', {
    'user_id': userId, 'id': id, 'title': 't-$id', 'body': body, 'updated_at': at,
    'deleted': deleted ? 1 : 0, 'dirty': 1,
  }, conflictAlgorithm: ConflictAlgorithm.replace);

  Future<Map<String, Object?>?> noteRow(String id) async {
    final r = await db.query('notes', where: 'user_id = ? AND id = ?', whereArgs: [userId, id]);
    return r.isEmpty ? null : r.first;
  }

  Future<void> seedEverything() async {
    final u = userId;
    await db.insert('workouts', {'user_id': u, 'id': 'w1', 'name': 'Push $marker', 'date': '2026-10-20', 'day': 'Tue', 'exercises': '[{"n":"bench $marker"}]', 'updated_at': '2026-10-20T10:00:00Z', 'start_lat': 12.97, 'start_lon': 77.59});
    await db.insert('workouts', {'user_id': u, 'id': 'w2', 'name': 'Pull', 'date': '2026-10-21', 'day': 'Wed', 'updated_at': '2026-10-21T10:00:00Z', 'deleted': 1});
    await db.insert('routines', {'user_id': u, 'id': 'r1', 'name': 'Session $marker', 'updated_at': '2026-10-01T10:00:00Z', 'variants': '[{"id":"v"}]'});
    await db.insert('exercise_defs', {'user_id': u, 'id': 'e1', 'name': 'Curl $marker', 'updated_at': '2026-10-02T10:00:00Z', 'extra': '{"future":1}'});
    await db.insert('machines', {'user_id': u, 'id': 'm1', 'name': 'Leg press $marker', 'updated_at': '2026-10-03T10:00:00Z'});
    await db.insert('gyms', {'user_id': u, 'id': 'g1', 'name': 'Home gym $marker', 'lat': 1.5, 'lon': 2.5, 'updated_at': '2026-10-04T10:00:00Z'});
    await db.insert('day_marks', {'user_id': u, 'id': '2026-10-19', 'date': '2026-10-19', 'kind': 'rest', 'reason': marker, 'updated_at': '2026-10-19T10:00:00Z'});
    await db.insert('food', {'user_id': u, 'id': 'f1', 'date': '2026-10-20', 'name': 'Dal $marker', 'calories': 250.5, 'updated_at': '2026-10-20T12:00:00Z'});
    await note('n1', 'Body $marker', '2026-10-05T10:00:00Z');
    await note('n2', 'Gone', '2026-10-06T10:00:00Z', deleted: true);
    await db.insert('gym_targets', {'user_id': u, 'weekday': 3, 'minutes': 1080, 'updated_at': '2026-10-07T10:00:00Z'});
  }

  Future<VaultKeys> keys() async => (await km.load(userId))!;
}

class TestClock {
  DateTime t = DateTime.utc(2026, 10, 22, 12);
  DateTime call() => t;
}

Future<Phone> makePhone(
  FakeVaultTransport server, {
  String user = 'u1',
  MemoryKeyStorage? storage,
  Bip39? bip,
  bool withKey = true,
  bool enable = true,
  Set<VaultCategory>? categories,
  bool media = false,
  List<String>? words,
}) async {
  final db = await openGymDb('${tmp.path}${Platform.pathSeparator}p${_n++}.db');
  final st = storage ?? MemoryKeyStorage();
  final km = KeyManager(storage: st, bip39: bip ?? loadBip(), random: VaultRandom(Random(42 + _n)));
  if (withKey && !await km.hasKey(user)) {
    if (words != null) {
      await km.storeFromPhrase(user, words);
    } else {
      await km.activate(user, km.generate());
    }
  }
  final env = FakeVaultEnv();
  final files = MemoryMediaFiles();
  final delays = <Duration>[];
  final clock = TestClock();
  final sync = VaultSync(
    db: db,
    userId: user,
    transport: server,
    keyManager: km,
    env: env,
    media: files,
    delay: (d) async => delays.add(d),
    clock: clock.call,
    random: VaultRandom(Random(99 + _n)),
  );
  if (enable && withKey) await sync.enable(categories: categories, media: media);
  return Phone(db, sync, st, km, env, files, delays, clock, user);
}

const vaultTableNames = ['workouts', 'routines', 'exercise_defs', 'machines', 'gyms', 'day_marks', 'food', 'notes', 'gym_targets', 'gem_ledger'];

Future<Map<String, List<Map<String, Object?>>>> dump(Database db, String user) async => {
  for (final t in vaultTableNames)
    t: [
      for (final r in await db.query(t, where: 'user_id = ?', whereArgs: [user], orderBy: t == 'gym_targets' ? 'weekday' : 'id'))
        {...r}..remove('dirty'),
    ],
};

Uint8List utf(String s) => Uint8List.fromList(utf8.encode(s));
bool wireHas(List<int> haystack, String needle) => latin1.decode(haystack, allowInvalid: true).contains(needle);

void main() {
  setUpAll(() {
    databaseFactory = databaseFactoryFfi;
    tmp = Directory.systemTemp.createTempSync('gb_vault_');
  });
  tearDownAll(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('off means off', () {
    test('with backup off (never enabled) not one call reaches the transport', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server, enable: false);
      await p.seedEverything();
      final r = await p.sync.backupNow();
      expect(r.status.state, VaultState.off);
      expect(await p.sync.refreshStatus(), const VaultStatus.off());
      expect(server.requests, isEmpty);
    });

    test('turning it off again stops all calls; turning it on again resumes', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server);
      await p.seedEverything();
      await p.sync.disable();
      await p.sync.backupNow();
      expect(server.requests, isEmpty);
      expect(p.sync.status.state, VaultState.off);
      await p.sync.enable();
      await p.sync.backupNow();
      expect(server.of('putItems'), isNotEmpty);
    });

    test('enabling sends nothing by itself; paused sends nothing', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server);
      await p.seedEverything();
      expect(server.requests, isEmpty);
      await p.sync.pause();
      expect(p.sync.status.state, VaultState.paused);
      expect(p.sync.status.pause, PauseReason.user);
      await p.sync.backupNow();
      expect(server.requests, isEmpty);
      await p.sync.resume();
      await p.sync.backupNow();
      expect(server.requests, isNotEmpty);
    });

    test('enable without a key on the phone is refused', () async {
      final p = await makePhone(FakeVaultTransport(), withKey: false, enable: false);
      await expectLater(p.sync.enable(), throwsStateError);
    });

    test('enabled but the key is gone: error(noKey), still no network', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server);
      await p.km.forget('u1');
      final r = await p.sync.backupNow();
      expect(r.status.error, ErrorReason.noKey);
      expect(server.requests, isEmpty);
    });
  });

  group('push', () {
    test('no plaintext marker, no row id and no column text in ANY upload body', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server);
      await p.seedEverything();
      final r = await p.sync.backupNow();
      expect(r.pushed, 11, reason: 'every vaulted row');
      final wire = server.everythingSent;
      expect(wire.length, greaterThan(500));
      for (final needle in [marker, 'ZEBRA', 'Push', 'Leg press', 'Home gym', 'bench', 'workout', '"name"', 'updated_at', '2026-10-2', 'row-0']) {
        expect(wireHas(wire, needle), isFalse, reason: 'wire leaked "$needle"');
      }
      // The ids the server stores are opaque and carry no table or row id.
      for (final id in server.items.keys) {
        expect(id, isNot(anyOf(contains('w1'), contains('notes'))));
      }
      expect(server.items.containsKey(keycheckItemId), isTrue);
      expect(server.items.length, 12, reason: '11 rows + key check');
    });

    test('feedback, the product cache and local-only tables never go out', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server);
      await p.db.insert('feedback', {'user_id': 'u1', 'id': 'fb1', 'message': 'FEEDBACK-READABLE', 'updated_at': '2026-10-05T10:00:00Z'});
      await p.db.insert('food_products', {'barcode': '123', 'json': '{}', 'fetched_at': 'x'});
      await p.db.insert('presence_events', {'user_id': 'u1', 'id': 'pe', 'gym_id': 'g', 'kind': 'enter', 'at': 'x'});
      await p.sync.backupNow();
      expect(server.items.keys.toList(), [keycheckItemId]);
      expect(await p.sync.pendingCount(), 0);
    });

    test('only the switched-on categories are sent', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server, categories: {VaultCategory.notes});
      await p.seedEverything();
      final r = await p.sync.backupNow();
      expect(r.pushed, 2);
      expect(server.items.length, 3); // 2 notes + key check
      await p.sync.setCategories({VaultCategory.notes, VaultCategory.workouts});
      await p.sync.backupNow();
      expect(server.items.length, 5);
    });

    test('batches of at most 100 items; nothing is re-sent when nothing changed', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server);
      for (var i = 0; i < 250; i++) {
        await p.note('n$i', 'b$i', '2026-10-05T10:00:${(i % 60).toString().padLeft(2, '0')}Z');
      }
      await p.sync.backupNow();
      final puts = server.of('putItems');
      expect(puts.map((r) => r.detail), ['1', '100', '100', '50']); // key check first
      final before = server.requests.length;
      final again = await p.sync.backupNow();
      expect(again.pushed, 0);
      expect(server.of('putItems').length, puts.length);
      expect(server.requests.length, greaterThan(before)); // only the (empty) pull
    });

    test('an edit is pushed again once, a tombstone is an ordinary item', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server);
      await p.note('n1', 'first', '2026-10-05T10:00:00Z');
      await p.sync.backupNow();
      await p.note('n1', 'second', '2026-10-06T10:00:00Z');
      expect((await p.sync.backupNow()).pushed, 1);
      await p.note('n1', 'second', '2026-10-07T10:00:00Z', deleted: true);
      expect((await p.sync.backupNow()).pushed, 1);
      expect(server.items.length, 2, reason: 'one item per record: key check + n1 (latest blob only)');
      final k = await p.keys();
      final codec = ItemCodec(k, 'u1');
      final id = await codec.serverId('note', 'n1');
      final rec = await codec.open(id, server.items[id]!.blob);
      expect(rec.deleted, isTrue);
      expect(rec.updatedAt, '2026-10-07T10:00:00Z');
    });

    test('an item over 1 MiB is skipped and logged, others still go', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server);
      await p.note('big', 'x' * (1100 * 1024), '2026-10-05T10:00:00Z');
      await p.note('small', 'y', '2026-10-05T10:00:01Z');
      await p.sync.backupNow();
      expect(server.items.length, 2);
      final log = await p.sync.store.activity();
      expect(log.any((e) => e.detail.contains('1 MiB')), isTrue);
    });

    test('the key check is uploaded once and stays under its fixed id', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server);
      await p.sync.backupNow();
      await p.note('a', 'a', '2026-10-05T10:00:00Z');
      await p.sync.backupNow();
      final first = server.of('putItems').first;
      expect(first.detail, '1');
      expect(server.items.keys.where((k) => k == keycheckItemId).length, 1);
      expect(server.items[keycheckItemId]!.seq, 1, reason: 'never rewritten: stays the first item');
      expect((await p.sync.store.settings()).keyCheckOk, isTrue);
    });
  });

  group('retry, offline queue, errors', () {
    test('transient errors are retried with backoff 1s,2s and then succeed', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server);
      await p.note('a', 'a', '2026-10-05T10:00:00Z');
      server.failures.addAll([
        const VaultTransportException(VaultErrorKind.offline, 'x'),
        const VaultTransportException(VaultErrorKind.server, 'x', status: 503),
      ]);
      final r = await p.sync.backupNow();
      expect(r.status.state, VaultState.idle);
      expect(p.delays, [const Duration(seconds: 1), const Duration(seconds: 2)]);
      expect(server.items.length, 2);
    });

    test('rate limiting honours Retry-After', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server);
      await p.note('a', 'a', '2026-10-05T10:00:00Z');
      server.failures.add(const VaultTransportException(VaultErrorKind.rateLimited, 'slow', status: 429, retryAfter: Duration(seconds: 7)));
      await p.sync.backupNow();
      expect(p.delays, [const Duration(seconds: 7)]);
    });

    test('offline: rows stay queued, status paused(offline), later run sends everything', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server);
      await p.seedEverything();
      server.alwaysFail = const VaultTransportException(VaultErrorKind.offline, 'no connection');
      final r = await p.sync.backupNow();
      expect(r.status.state, VaultState.paused);
      expect(r.status.pause, PauseReason.offline);
      expect(r.status.pending, 11);
      expect(p.delays.length, maxAttempts - 1);
      expect(server.items, isEmpty);
      await p.note('late', 'edit while offline', '2026-10-08T10:00:00Z');
      expect(await p.sync.pendingCount(), 12);
      server.alwaysFail = null;
      final ok = await p.sync.backupNow();
      expect(ok.status.state, VaultState.idle);
      expect(ok.status.pending, 0);
      expect(server.items.length, 13);
      final log = await p.sync.store.activity();
      expect(log.any((e) => e.result.startsWith('failed: offline')), isTrue);
    });

    test('quota and rejected stop with an error status and keep the queue', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server);
      await p.note('a', 'a', '2026-10-05T10:00:00Z');
      server.alwaysFail = const VaultTransportException(VaultErrorKind.quota, 'full', status: 507);
      var r = await p.sync.backupNow();
      expect(r.status.error, ErrorReason.quota);
      expect(p.delays, isEmpty, reason: 'quota is not retried');
      expect(r.status.pending, greaterThan(0));
      server.alwaysFail = const VaultTransportException(VaultErrorKind.server, 'boom', status: 500);
      r = await p.sync.backupNow();
      expect(r.status.error, ErrorReason.server);
    });

    test('revoked (401 device_revoked): stop, keep local data, stay stopped across restarts', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server);
      await p.seedEverything();
      await p.sync.backupNow();
      await p.note('after', 'x', '2026-10-09T10:00:00Z');
      server.alwaysFail = const VaultTransportException(VaultErrorKind.revoked, 'signed out', status: 401);
      final r = await p.sync.backupNow();
      expect(r.status.state, VaultState.revoked);
      expect(await p.noteRow('after'), isNotNull);
      expect((await dump(p.db, 'u1'))['workouts'], hasLength(2));
      expect(await p.km.hasKey('u1'), isTrue, reason: 'the key stays so backup can resume');
      // A fresh VaultSync (app restart) still refuses to talk.
      server.alwaysFail = null;
      server.requests.clear();
      final again = VaultSync(db: p.db, userId: 'u1', transport: server, keyManager: p.km, env: p.env, delay: (_) async {});
      expect((await again.refreshStatus()).state, VaultState.revoked);
      await again.backupNow();
      expect(server.requests, isEmpty);
      // After logging in again: merges and resumes.
      await again.clearRevoked();
      final ok = await again.backupNow();
      expect(ok.status.state, VaultState.idle);
      expect(server.items.length, greaterThan(12));
    });

    test('ask-before-send: Not now sends nothing; Send sends', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server);
      await p.seedEverything();
      SendPlan? shown;
      p.sync.confirm = (plan) async {
        shown = plan;
        return false;
      };
      await p.sync.setAskBeforeSend(true);
      final r = await p.sync.backupNow();
      expect(r.status.pause, PauseReason.askDeclined);
      expect(server.requests, isEmpty);
      expect(shown!.items, 11);
      expect(shown!.host, 'vault.test');
      expect(shown!.counts['notes'], 2);
      p.sync.confirm = (_) async => true;
      await p.sync.backupNow();
      expect(server.items.length, 12);
    });
  });

  group('pull and merge (last write wins)', () {
    Future<void> inject(FakeVaultTransport server, Phone p, VaultTable t, Map<String, Object?> row, {bool deleted = false}) async {
      final codec = ItemCodec(await p.keys(), 'u1');
      final rec = codec.recordFromRow(t, {...row, 'deleted': deleted ? 1 : 0});
      final s = await codec.seal(rec);
      await server.putItems([VaultBlob(s.id, s.blob)]);
    }

    final notes = tableForName('notes')!;
    Map<String, Object?> n(String id, String body, String at) => {'id': id, 'title': '', 'body': body, 'updated_at': at};

    test('newer remote wins, older remote is ignored, equal keeps local', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server);
      await p.note('newer', 'local', '2026-10-05T10:00:00Z');
      await p.note('older', 'local', '2026-10-05T10:00:00Z');
      await p.note('same', 'local', '2026-10-05T10:00:00Z');
      await p.sync.backupNow(); // marks them pushed
      server.items.clear();
      await inject(server, p, notes, n('newer', 'remote', '2026-10-06T10:00:00Z'));
      await inject(server, p, notes, n('older', 'remote', '2026-10-04T10:00:00Z'));
      await inject(server, p, notes, n('same', 'remote', '2026-10-05T10:00:00Z'));
      await inject(server, p, notes, n('fresh', 'remote', '2026-10-01T10:00:00Z'));
      final r = await p.sync.backupNow();
      expect(r.applied, 2);
      expect((await p.noteRow('newer'))!['body'], 'remote');
      expect((await p.noteRow('older'))!['body'], 'local');
      expect((await p.noteRow('same'))!['body'], 'local');
      expect((await p.noteRow('fresh'))!['body'], 'remote');
      expect((await p.noteRow('fresh'))!['dirty'], 0, reason: 'applied rows are clean, so nothing echoes back');
    });

    test('a newer local row is never overwritten and is pushed on the next run', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server);
      await p.sync.backupNow();
      await inject(server, p, notes, n('x', 'remote-old', '2026-10-01T10:00:00Z'));
      await p.note('x', 'local-new', '2026-10-09T10:00:00Z');
      final r = await p.sync.backupNow();
      expect(r.keptLocal, 1);
      expect((await p.noteRow('x'))!['body'], 'local-new');
      final codec = ItemCodec(await p.keys(), 'u1');
      final id = await codec.serverId('note', 'x');
      expect((await codec.open(id, server.items[id]!.blob)).data['body'], 'local-new');
    });

    test('out of order, duplicates and tombstones converge to the same state in any order', () async {
      // Versions of one note, delivered in every permutation of arrival order
      // (the server keeps only the latest blob per id, so we feed them as
      // separate ids-with-same-record via direct apply through two phones).
      final versions = [
        n('a', 'v1', '2026-10-01T10:00:00Z'),
        n('a', 'v2', '2026-10-02T10:00:00Z'),
        n('a', 'v3', '2026-10-03T10:00:00Z'),
      ];
      final orders = [
        [0, 1, 2], [2, 1, 0], [1, 2, 0], [1, 0, 2], [2, 0, 1], [0, 2, 1], [2, 2, 1, 0, 0, 2],
      ];
      for (final order in orders) {
        final server = FakeVaultTransport();
        final p = await makePhone(server);
        final codec = ItemCodec(await p.keys(), 'u1');
        // Build the blobs once, then deliver them one page at a time in this order.
        for (final i in order) {
          final s = await codec.seal(codec.recordFromRow(notes, {...versions[i], 'deleted': 0}));
          server.items.clear();
          await server.putItems([VaultBlob(s.id, s.blob)]);
          await p.sync.pullAll(codec);
          // reset cursor so the next single-item server state is read from 0
          await p.sync.store.setCursor(0);
        }
        expect((await p.noteRow('a'))!['body'], 'v3', reason: 'order $order');
      }
    });

    test('a tombstone newer than the local row deletes it; an older one does not', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server);
      await p.note('d1', 'live', '2026-10-05T10:00:00Z');
      await p.note('d2', 'live', '2026-10-05T10:00:00Z');
      await p.sync.backupNow();
      server.items.clear();
      await inject(server, p, notes, n('d1', 'live', '2026-10-06T10:00:00Z'), deleted: true);
      await inject(server, p, notes, n('d2', 'live', '2026-10-04T10:00:00Z'), deleted: true);
      await inject(server, p, notes, n('d3', 'never seen here', '2026-10-06T10:00:00Z'), deleted: true);
      await p.sync.backupNow();
      expect((await p.noteRow('d1'))!['deleted'], 1);
      expect((await p.noteRow('d2'))!['deleted'], 0);
      expect((await p.noteRow('d3'))!['deleted'], 1, reason: 'kept as tombstone so an older edit cannot revive it');
    });

    test('paging: many pages, cursor is stored, second run asks only for what is new', () async {
      final server = FakeVaultTransport()..maxPage = 7;
      final a = await makePhone(server);
      for (var i = 0; i < 30; i++) {
        await a.note('n$i', 'b', '2026-10-05T10:00:${i.toString().padLeft(2, '0')}Z');
      }
      await a.sync.backupNow();
      final b = await makePhone(server, user: 'u1', storage: a.storage);
      server.requests.clear();
      final r = await b.sync.backupNow();
      expect(r.applied, 30);
      expect(server.of('changes').length, greaterThanOrEqualTo(5));
      final cursor = (await b.sync.store.settings()).cursor;
      expect(cursor, server.seqMax);
      server.requests.clear();
      await b.sync.backupNow();
      expect(server.of('changes').single.detail, 'since=$cursor');
    });

    test('a tampered or foreign blob is counted as unreadable; the rest still applies', () async {
      final server = FakeVaultTransport();
      final a = await makePhone(server);
      await a.note('ok', 'fine', '2026-10-05T10:00:00Z');
      await a.note('bad', 'will be tampered', '2026-10-05T10:00:01Z');
      await a.sync.backupNow();
      final codec = ItemCodec(await a.keys(), 'u1');
      final badId = await codec.serverId('note', 'bad');
      final blob = Uint8List.fromList(server.items[badId]!.blob);
      blob[blob.length - 5] ^= 1;
      server.items[badId] = (seq: server.items[badId]!.seq, blob: blob);
      server.items['foreign-junk'] = (seq: server.seqMax + 100, blob: utf('not an envelope'));
      final b = await makePhone(server, storage: a.storage);
      final r = await b.sync.backupNow();
      expect(r.unreadable, 2);
      expect(r.applied, 1);
      expect(await b.noteRow('ok'), isNotNull);
      expect(await b.noteRow('bad'), isNull);
    });

    test('an item of a type this build does not know is skipped, not fatal', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server);
      final codec = ItemCodec(await p.keys(), 'u1');
      final rec = const VaultRecord(type: 'hologram', id: 'h1', updatedAt: '2030-01-01T00:00:00Z', deleted: false, data: {'x': 1});
      final s = await codec.seal(rec);
      await server.putItems([VaultBlob(s.id, s.blob)]);
      final r = await p.sync.backupNow();
      expect(r.status.state, VaultState.idle);
      expect(r.applied, 0);
    });

    test('columns this build does not have are ignored on apply (forward compatible)', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server);
      await inject(server, p, notes, {...n('f', 'body', '2026-10-06T10:00:00Z'), 'from_the_future': 'zzz'});
      await p.sync.backupNow();
      expect((await p.noteRow('f'))!['body'], 'body');
    });
  });

  group('restore on a new phone', () {
    test('an empty database gets every row back, byte for byte', () async {
      final server = FakeVaultTransport();
      final a = await makePhone(server);
      await a.seedEverything();
      await a.sync.backupNow();
      final words = (await a.km.exportPhrase('u1'))!;

      final b = await makePhone(server, withKey: false, enable: false);
      final restore = VaultRestore(sync: b.sync, bip39: loadBip());
      final steps = <RestoreProgress>[];
      final r = await restore.run(words, onProgress: steps.add);
      expect(r.ok, isTrue);
      expect(r.rows, 11);
      expect(await dump(b.db, 'u1'), await dump(a.db, 'u1'));
      expect((await b.sync.store.settings()).enabled, isTrue);
      expect(await b.km.hasKey('u1'), isTrue);
      expect(steps.first.phase, RestorePhase.checking);
      expect(steps.last.phase, RestorePhase.done);
      expect(steps.any((s) => s.phase == RestorePhase.items && s.total == 12), isTrue);
      // After restore the phone is quiet: nothing to send, status idle.
      server.requests.clear();
      final next = await b.sync.backupNow();
      expect(next.pushed, 0);
      expect(next.status.state, VaultState.idle);
      expect(server.of('putItems'), isEmpty);
    });

    test('0.13.2: the gem ledger is backed up and restored; the balance and the keys survive', () async {
      final server = FakeVaultTransport();
      final a = await makePhone(server);
      Future<void> gem(String id, String key, int delta) => a.db.insert('gem_ledger', {
        'user_id': 'u1', 'id': id, 'key': key, 'at': '2026-10-29T10:00:00.000Z', 'delta': delta,
        'reason': key.split(':').first, 'workout_id': 'w1', 'updated_at': '2026-10-29T10:00:00.000Z',
      });
      await gem('g1', 'workout:w1', 10);
      await gem('g2', 'photo:w1', 5);
      await gem('g3', 'spend:test', -4); // a future negative entry travels too
      await a.sync.backupNow();
      final words = (await a.km.exportPhrase('u1'))!;
      final b = await makePhone(server, withKey: false, enable: false);
      final r = await VaultRestore(sync: b.sync, bip39: loadBip()).run(words);
      expect(r.ok, isTrue);
      expect(r.rows, 3);
      expect(await dump(b.db, 'u1'), await dump(a.db, 'u1'));
      final sum = await b.db.rawQuery("SELECT SUM(delta) AS s FROM gem_ledger WHERE user_id = 'u1'");
      expect(sum.single['s'], 11);
      // The UNIQUE key still guards against a second payment after restore.
      await expectLater(
        b.db.insert('gem_ledger', {
          'user_id': 'u1', 'id': 'other', 'key': 'workout:w1', 'at': 'x', 'delta': 10, 'updated_at': 'x',
        }),
        throwsA(anything),
      );
      expect(tableForName('gem_ledger')!.category, VaultCategory.workouts);
    });

    test('the old phone found later merges back: edits on both sides survive', () async {
      final server = FakeVaultTransport();
      final a = await makePhone(server);
      await a.note('shared', 'orig', '2026-10-01T10:00:00Z');
      await a.sync.backupNow();
      final words = (await a.km.exportPhrase('u1'))!;
      final b = await makePhone(server, withKey: false, enable: false);
      await VaultRestore(sync: b.sync, bip39: loadBip()).run(words);
      await b.note('shared', 'edited on new phone', '2026-10-10T10:00:00Z');
      await b.note('only-b', 'b', '2026-10-10T10:00:00Z');
      await b.sync.backupNow();
      await a.note('only-a', 'a', '2026-10-11T10:00:00Z'); // old phone, back online
      await a.sync.backupNow();
      expect((await a.noteRow('shared'))!['body'], 'edited on new phone');
      expect(await a.noteRow('only-b'), isNotNull);
      await b.sync.backupNow();
      expect(await b.noteRow('only-a'), isNotNull);
      expect(await dump(a.db, 'u1'), await dump(b.db, 'u1'));
    });

    test('a typo is reported by the checksum; wrong-but-valid phrase by the key check; neither stores a key', () async {
      final server = FakeVaultTransport();
      final a = await makePhone(server);
      await a.sync.backupNow();
      final words = (await a.km.exportPhrase('u1'))!;
      final bip = loadBip();

      final b = await makePhone(server, withKey: false, enable: false);
      final restore = VaultRestore(sync: b.sync, bip39: bip, limiter: AttemptLimiter(clock: b.clock.call));
      var r = await restore.run([...words]..[5] = 'gymbuddy');
      expect(r.failure, RestoreFailure.badPhrase);
      expect(r.phraseError!.wordIndex, 5);
      r = await restore.run(words.sublist(0, 20));
      expect(r.failure, RestoreFailure.badPhrase);

      final other = bip.encode(VaultRandom(Random(5)).bytes(32)); // a valid phrase of another vault
      r = await restore.run(other);
      expect(r.failure, RestoreFailure.wrongPhrase);
      expect(await b.km.hasKey('u1'), isFalse);
      expect((await b.sync.store.settings()).enabled, isFalse);
      expect(await b.db.query('notes'), isEmpty);
    });

    test('five wrong tries lock for one minute, then it works', () async {
      final server = FakeVaultTransport();
      final a = await makePhone(server);
      await a.sync.backupNow();
      final words = (await a.km.exportPhrase('u1'))!;
      final b = await makePhone(server, withKey: false, enable: false);
      final restore = VaultRestore(sync: b.sync, bip39: loadBip(), limiter: AttemptLimiter(clock: b.clock.call));
      for (var i = 0; i < 5; i++) {
        expect((await restore.run([...words]..[0] = 'gymbuddy')).failure, RestoreFailure.badPhrase);
      }
      var r = await restore.run(words);
      expect(r.failure, RestoreFailure.locked);
      expect(r.retryAt, b.clock.t.add(const Duration(minutes: 1)));
      b.clock.t = b.clock.t.add(const Duration(seconds: 59));
      expect((await restore.run(words)).failure, RestoreFailure.locked);
      b.clock.t = b.clock.t.add(const Duration(seconds: 2));
      r = await restore.run(words);
      expect(r.ok, isTrue);
    });

    test('no vault on the server, and a network failure, are reported plainly', () async {
      final server = FakeVaultTransport();
      final bip = loadBip();
      final words = bip.encode(VaultRandom(Random(8)).bytes(32));
      final b = await makePhone(server, withKey: false, enable: false);
      final restore = VaultRestore(sync: b.sync, bip39: bip);
      expect((await restore.run(words)).failure, RestoreFailure.noVault);
      server.alwaysFail = const VaultTransportException(VaultErrorKind.offline, 'x');
      final r = await restore.run(words);
      expect(r.failure, RestoreFailure.transport);
      expect(r.transportError, VaultErrorKind.offline);
    });

    test('keycheck is found even when it is not on the first page', () async {
      final server = FakeVaultTransport()..maxPage = 3;
      final a = await makePhone(server);
      for (var i = 0; i < 10; i++) {
        await a.note('n$i', 'b', '2026-10-05T10:00:0${i}Z');
      }
      await a.sync.backupNow();
      // Re-put the key check last so it sits on a later page.
      final kc = server.items[keycheckItemId]!;
      server.items[keycheckItemId] = (seq: server.seqMax + 1, blob: kc.blob);
      final words = (await a.km.exportPhrase('u1'))!;
      final b = await makePhone(server, withKey: false, enable: false);
      expect((await VaultRestore(sync: b.sync, bip39: loadBip()).run(words)).ok, isTrue);
      expect((await b.db.query('notes')).length, 10);
    });
  });

  group('media', () {
    LocalMedia meta(String id, int bytes) => LocalMedia(id: id, kind: 'photo', mime: 'image/jpeg', bytes: bytes, createdAt: '2026-10-05T10:00:00Z');
    Uint8List photo(int n) => Uint8List.fromList([...utf8.encode(marker), ...List.generate(n, (i) => (i * 13) % 256)]);

    test('off by default: no media call even with files present', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server);
      p.files.add(meta('p1', photo(100).length), photo(100));
      await p.sync.backupNow();
      expect(server.of('putMedia'), isEmpty);
      expect(server.media, isEmpty);
    });

    test('uploads encrypted, decrypts on a new phone; the server never sees the plaintext', () async {
      final server = FakeVaultTransport();
      final a = await makePhone(server, media: true);
      final bytes = photo(200000);
      a.files.add(meta('p1', bytes.length), bytes);
      final r = await a.sync.backupNow();
      expect(r.mediaSent, 1);
      expect(wireHas(server.everythingSent, marker), isFalse);
      expect(wireHas(server.everythingSent, 'photo'), isFalse);
      expect(server.media.length, 1);
      expect(server.media.values.single.length, MediaCrypto.sealedLength(bytes.length));
      expect((await a.db.query('media_queue')).single['state'], 'done');

      final b = await makePhone(server, withKey: false, enable: false);
      final restore = await VaultRestore(sync: b.sync, bip39: loadBip()).run((await a.km.exportPhrase('u1'))!);
      expect(restore.media, 1);
      expect(b.files.files['p1']!.bytes, bytes);
      expect(b.files.files['p1']!.meta.mime, 'image/jpeg');
    });

    test('an interrupted upload resumes from what the server holds (no restart)', () async {
      final server = FakeVaultTransport();
      final a = await makePhone(server, media: true);
      final bytes = photo(300000);
      a.files.add(meta('p1', bytes.length), bytes);
      server.dropMediaAfter = 100000;
      // The first HEAD passes, the connection drops mid-body, then four more
      // HEADs fail: the run gives up with the partial upload on the server.
      server.failOnly = {'mediaLength'};
      server.failures.addAll([null, for (var i = 0; i < 4; i++) const VaultTransportException(VaultErrorKind.offline, 'down')]);
      final first = await a.sync.backupNow();
      expect(first.status.state, VaultState.paused);
      expect(first.status.pause, PauseReason.offline);
      final partial = server.media.values.single.length;
      expect(partial, 100000);
      expect((await a.db.query('media_queue')).single['state'], 'pending');
      final prefix = (await a.db.query('media_queue')).single['enc_prefix'];

      server.requests.clear();
      server.failOnly = null;
      final second = await a.sync.backupNow();
      expect(second.status.state, VaultState.idle);
      final put = server.of('putMedia').single;
      expect(put.detail, startsWith('offset=100000 '));
      expect(put.bytes.length, MediaCrypto.sealedLength(bytes.length) - 100000, reason: 'only the missing tail was sent');
      expect((await a.db.query('media_queue')).single['enc_prefix'], prefix, reason: 'same file prefix = same ciphertext');
      // The reassembled file decrypts to the original.
      final k = await a.keys();
      final sid = await opaqueItemId(k, 'media', 'p1');
      final plain = await MediaCrypto(k).open(sid, Stream.value(server.media[sid]!.toBytes())).fold<List<int>>([], (a, b) => a..addAll(b));
      expect(plain, bytes);
    });

    test('Wi-Fi only (default) and charging-only rules pause the media queue', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server, media: true);
      p.files.add(meta('p1', photo(10).length), photo(10));
      p.env.wifi = false;
      var r = await p.sync.backupNow();
      expect(r.status.pause, PauseReason.noWifi);
      expect(server.of('putMedia'), isEmpty);
      p.env.wifi = true;
      await p.sync.setMedia(chargingOnly: true);
      r = await p.sync.backupNow();
      expect(r.status.pause, PauseReason.notCharging);
      p.env.isCharging = true;
      r = await p.sync.backupNow();
      expect(r.status.state, VaultState.idle);
      expect(server.of('putMedia'), hasLength(1));
      // Wi-Fi rule switched off: mobile data is allowed.
      p.files.add(meta('p2', photo(10).length), photo(10));
      p.env.wifi = false;
      await p.sync.setMedia(wifiOnly: false);
      await p.sync.backupNow();
      expect(server.of('putMedia'), hasLength(2));
    });

    test('tampered media on the server fails restore for that file only', () async {
      final server = FakeVaultTransport();
      final a = await makePhone(server, media: true);
      a.files.add(meta('p1', photo(70000).length), photo(70000));
      a.files.add(meta('p2', photo(100).length), photo(100));
      await a.sync.backupNow();
      final k = await a.keys();
      final sid = await opaqueItemId(k, 'media', 'p1');
      final b0 = server.media[sid]!.toBytes();
      b0[500] ^= 1;
      server.media[sid] = BytesBuilder()..add(b0);
      final b = await makePhone(server, withKey: false, enable: false);
      final r = await VaultRestore(sync: b.sync, bip39: loadBip()).run((await a.km.exportPhrase('u1'))!);
      expect(r.media, 1);
      expect(r.mediaFailed, 1);
      expect(b.files.files.containsKey('p1'), isFalse, reason: 'nothing half-written is kept');
      expect(b.files.files.containsKey('p2'), isTrue);
    });
  });

  group('status and activity log', () {
    test('status stream: off -> idle(pending) -> sending -> idle, no duplicates', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server, enable: false);
      final seen = <VaultStatus>[];
      final sub = p.sync.statuses.listen(seen.add);
      await p.sync.refreshStatus(); // off == initial, no event
      await p.note('a', 'a', '2026-10-05T10:00:00Z');
      await p.note('b', 'b', '2026-10-05T10:00:01Z');
      await p.sync.enable();
      await p.sync.backupNow();
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(seen.first, const VaultStatus.idle(pending: 2));
      expect(seen.any((s) => s.state == VaultState.sending && s.total == 2), isTrue);
      expect(seen.where((s) => s.state == VaultState.sending).last.done, 2);
      expect(seen.last.state, VaultState.idle);
      expect(seen.last.lastBackupAt, DateTime.utc(2026, 10, 22, 12));
      expect(seen.last.pending, 0);
      for (var i = 1; i < seen.length; i++) {
        expect(seen[i], isNot(seen[i - 1]));
      }
    });

    test('every batch is logged: time, counts per category, bytes, host, result', () async {
      final server = FakeVaultTransport(host: 'gym.example.net');
      final p = await makePhone(server);
      await p.seedEverything();
      await p.sync.backupNow();
      final log = await p.sync.store.activity();
      final pushes = log.where((e) => e.kind == 'push').toList();
      expect(pushes.map((e) => e.counts.keys.single).toSet(), containsAll(['workouts', 'notes', 'food', 'places', 'sessions']));
      expect(pushes.every((e) => e.host == 'gym.example.net' && e.result == 'ok' && e.bytes > 0), isTrue);
      expect(pushes.firstWhere((e) => e.counts.containsKey('notes')).counts['notes'], 2);
      expect(pushes.first.at, DateTime.utc(2026, 10, 22, 12));
      expect(log.any((e) => e.kind == 'keycheck'), isTrue);
    });

    test('the log keeps 90 days and drops older entries', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server);
      await p.sync.store.log(kind: 'push', result: 'old');
      p.clock.t = p.clock.t.add(const Duration(days: 89));
      await p.sync.store.log(kind: 'push', result: 'recent');
      expect((await p.sync.store.activity()).map((e) => e.result), containsAll(['old', 'recent']));
      p.clock.t = p.clock.t.add(const Duration(days: 2));
      await p.sync.store.log(kind: 'push', result: 'newest');
      expect((await p.sync.store.activity()).map((e) => e.result), ['newest', 'recent']);
    });

    test('the log holds counts and bytes, never ids or content', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server);
      await p.seedEverything();
      await p.sync.backupNow();
      final rows = await p.db.query('activity_log');
      final text = rows.map((r) => r.values.join(' ')).join('\n');
      for (final needle in [marker, 'w1', 'n1', 'Push']) {
        expect(text.contains(needle), isFalse, reason: needle);
      }
    });

    test('settings (categories, media, wifi, ask) persist in the local table', () async {
      final server = FakeVaultTransport();
      final p = await makePhone(server, categories: {VaultCategory.notes, VaultCategory.food});
      await p.sync.setMedia(enabled: true, wifiOnly: false);
      await p.sync.setAskBeforeSend(true);
      await p.sync.setDeviceName('Pixel 8');
      final s = await VaultStore(p.db, 'u1').settings();
      expect(s.categories, {VaultCategory.notes, VaultCategory.food});
      expect(s.mediaEnabled, isTrue);
      expect(s.wifiOnly, isFalse);
      expect(s.askBeforeSend, isTrue);
      expect(s.deviceName, 'Pixel 8');
      expect(s.enabled, isTrue);
    });
  });

  group('audit: keys and the phrase never leak', () {
    test('not in the database file, any table, prefs, logs, activity log or exception text', () async {
      SharedPreferences.setMockInitialValues({});
      final printed = <String>[];
      final oldDebug = debugPrint;
      debugPrint = (String? m, {int? wrapWidth}) => printed.add(m ?? '');
      addTearDown(() => debugPrint = oldDebug);

      final server = FakeVaultTransport();
      late Phone a;
      late String words;
      late Uint8List mkBytes;
      await runZoned(() async {
        a = await makePhone(server, media: true);
        mkBytes = (await a.storage.read('vault_master_u1'))!;
        words = (await a.km.exportPhrase('u1'))!.join(' ');
        await a.seedEverything();
        a.files.add(LocalMedia(id: 'p1', kind: 'photo', mime: 'image/jpeg', bytes: 5, createdAt: 'x'), Uint8List(5));
        await a.sync.backupNow();
        server.alwaysFail = const VaultTransportException(VaultErrorKind.offline, 'down');
        await a.note('z', 'z', '2026-10-30T10:00:00Z');
        await a.sync.backupNow();
        server.alwaysFail = null;
        final b = await makePhone(server, withKey: false, enable: false);
        await VaultRestore(sync: b.sync, bip39: loadBip()).run(words.split(' '));
        await b.db.close();
      }, zoneSpecification: ZoneSpecification(print: (self, parent, zone, line) => printed.add(line)));

      final k = await a.keys();
      final secrets = <String, List<int>>{
        'master': mkBytes, 'record': k.recordKey, 'media': k.mediaKey, 'idmac': k.idMacKey, 'keycheck': k.keycheckKey,
      };
      String hexOf(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
      final forms = <String>[
        for (final e in secrets.entries) ...[hexOf(e.value), base64Encode(e.value), b64url(e.value)],
      ];
      final wordList = words.split(' ');
      final phraseBits = <String>[words, for (var i = 0; i + 2 < wordList.length; i++) wordList.sublist(i, i + 3).join(' ')];

      // 1. every row of every table in the database
      final tables = (await a.db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table'")).map((r) => r['name'] as String);
      final sb = StringBuffer();
      for (final t in tables) {
        for (final r in await a.db.query(t)) {
          sb.writeln(r.values.join('\u0001'));
        }
      }
      final dbText = sb.toString();
      // 2. the raw database file
      final path = a.db.path;
      await a.db.close();
      final fileText = latin1.decode(File(path).readAsBytesSync(), allowInvalid: true);
      // 3. prefs, prints, activity log text, status text
      final prefs = (await SharedPreferences.getInstance()).getKeys();
      for (final hay in {'db rows': dbText, 'db file': fileText, 'prints': printed.join('\n'), 'prefs': prefs.join(',')}.entries) {
        for (final f in [...forms, ...phraseBits]) {
          expect(hay.value.contains(f), isFalse, reason: '${hay.key} contains key material');
        }
      }
      expect(prefs, isEmpty);
      // 4. exceptions and status text
      for (final text in [
        const VaultCryptoException('authentication failed').toString(),
        const PhraseException(PhraseProblem.badChecksum).message,
        const VaultStatus.error(ErrorReason.noKey).toString(),
        k.toString(),
        a.sync.status.toString(),
      ]) {
        for (final f in [...forms, ...phraseBits]) {
          expect(text.contains(f), isFalse);
        }
      }
      // 5. the only place the key lives is the KeyStorage
      expect(a.storage.snapshot.keys, ['vault_master_u1']);
    });

    test('source scan: lib/vault never prints, logs or touches prefs / the database with keys', () {
      final files = Directory('lib/vault').listSync().whereType<File>().where((f) => f.path.endsWith('.dart'));
      expect(files, isNotEmpty);
      for (final f in files) {
        final src = f.readAsStringSync();
        for (final bad in ['print(', 'debugPrint', 'developer.log', 'SharedPreferences', 'stderr', 'stdout', 'FlutterSecureStorage']) {
          expect(src.contains(bad), isFalse, reason: '${f.path} uses $bad');
        }
      }
      // Keys are only handed out by KeyManager / KeyStorage: the DB schema has no column for them.
    });

    test('the vault tables have no column that could hold a key or phrase', () async {
      final db = await openGymDb('${tmp.path}${Platform.pathSeparator}schema${_n++}.db');
      for (final t in ['vault_state', 'vault_pushed', 'activity_log', 'media_queue']) {
        final cols = (await db.rawQuery('PRAGMA table_info($t)')).map((r) => r['name'] as String);
        for (final c in cols.where((c) => c != 'key_check_ok')) {
          expect(c, isNot(anyOf(contains('phrase'), contains('secret'), contains('word'))), reason: '$t.$c');
        }
      }
      await db.close();
    });
  });

  group('HttpVaultTransport (against a mock client)', () {
    HttpVaultTransport make(Future<http.Response> Function(http.Request) h) => HttpVaultTransport(
      baseUrl: 'https://gym.example.net',
      headers: () async => {'Authorization': 'Bearer t'},
      client: MockClient(h),
    );

    test('putItems sends base64 blobs to PUT /api/vault/items and parses the answer', () async {
      late http.Request seen;
      final t = make((r) async {
        seen = r;
        return http.Response('{"accepted": 2, "seq_max": 9}', 200);
      });
      final res = await t.putItems([VaultBlob('a', utf('x')), VaultBlob('b', utf('y'))]);
      expect(res.accepted, 2);
      expect(res.seqMax, 9);
      expect(seen.method, 'PUT');
      expect(seen.url.path, '/api/vault/items');
      expect(seen.headers['Authorization'], 'Bearer t');
      final body = jsonDecode(seen.body) as Map;
      expect((body['items'] as List).first, {'id': 'a', 'blob': base64Encode(utf('x'))});
      expect(t.host, 'gym.example.net');
    });

    test('changes parses items, next_seq and more', () async {
      final t = make((r) async {
        expect(r.url.path, '/api/vault/changes');
        expect(r.url.queryParameters, {'since': '5', 'limit': '200'});
        return http.Response(jsonEncode({'items': [{'id': 'a', 'seq': 6, 'blob': base64Encode(utf('x'))}], 'next_seq': 6, 'more': true}), 200);
      });
      final p = await t.changes(since: 5);
      expect(p.items.single.seq, 6);
      expect(p.items.single.blob, utf('x'));
      expect(p.nextSeq, 6);
      expect(p.more, isTrue);
    });

    test('errors map to kinds: device_revoked, 401, 413/507, 429+Retry-After, 5xx, network', () async {
      Future<VaultTransportException> fail(http.Response r) async {
        try {
          await make((_) async => r).stats();
        } on VaultTransportException catch (e) {
          return e;
        }
        throw StateError('did not throw');
      }

      expect((await fail(http.Response('{"error":"device_revoked"}', 401))).kind, VaultErrorKind.revoked);
      expect((await fail(http.Response('{"error":{"code":"device_revoked"}}', 401))).kind, VaultErrorKind.revoked);
      expect((await fail(http.Response('{"error":"bad_token"}', 401))).kind, VaultErrorKind.unauthorized);
      expect((await fail(http.Response('{"error":"item_too_large"}', 413))).kind, VaultErrorKind.rejected);
      expect((await fail(http.Response('{"error":"quota_exceeded"}', 507))).kind, VaultErrorKind.quota);
      expect((await fail(http.Response('', 507))).kind, VaultErrorKind.quota);
      final rl = await fail(http.Response('', 429, headers: {'retry-after': '12'}));
      expect(rl.kind, VaultErrorKind.rateLimited);
      expect(rl.retryAfter, const Duration(seconds: 12));
      expect((await fail(http.Response('', 503))).kind, VaultErrorKind.server);
      expect((await fail(http.Response('', 426))).kind, VaultErrorKind.rejected);
      final net = make((_) async => throw const SocketException('down'));
      await expectLater(net.stats(), throwsA(isA<VaultTransportException>().having((e) => e.kind, 'kind', VaultErrorKind.offline)));
      final junk = make((_) async => http.Response('not json', 200));
      await expectLater(junk.stats(), throwsA(isA<VaultTransportException>().having((e) => e.kind, 'kind', VaultErrorKind.server)));
    });

    test('media: HEAD length, Content-Range PUT and Range GET', () async {
      final seen = <http.Request>[];
      final t = make((r) async {
        seen.add(r);
        if (r.method == 'HEAD') return http.Response('', 200, headers: {'x-vault-received': '123'});
        return http.Response('ok', 200);
      });
      expect(await t.mediaLength('m/1'), 123);
      expect(seen.single.url.path, '/api/vault/media/m%2F1');
      await t.putMedia('m1', offset: 100, end: 1000, total: 1000, body: Stream.value([1, 2, 3]));
      final put = seen.last;
      expect(put.method, 'PUT');
      expect(put.headers['Content-Range'], 'bytes 100-999/1000');
    });

    test('devices and revoke', () async {
      final calls = <String>[];
      final t = make((r) async {
        calls.add('${r.method} ${r.url.path}');
        if (r.method == 'GET') {
          return http.Response(jsonEncode({'devices': [{'id': 'd1', 'name': 'Pixel', 'last_seen_at': 'x', 'current': true}]}), 200);
        }
        return http.Response('{}', 200);
      });
      final list = await t.devices();
      expect(list.single.name, 'Pixel');
      expect(list.single.current, isTrue);
      await t.revokeDevice('d1');
      expect(calls, ['GET /api/devices', 'DELETE /api/devices/d1']);
    });
  });

  group('migration to v14', () {
    test('a v13 database opens, keeps its rows and gains the vault tables', () async {
      final path = '${tmp.path}${Platform.pathSeparator}mig${_n++}.db';
      var db = await openGymDb(path);
      await db.insert('notes', {'user_id': 'u1', 'id': 'n1', 'title': 'keep', 'updated_at': '2026-10-05T10:00:00Z'});
      for (final t in ['vault_state', 'vault_pushed', 'activity_log', 'media_queue']) {
        await db.execute('DROP TABLE $t');
      }
      await db.execute('PRAGMA user_version = 13');
      await db.close();
      db = await openGymDb(path);
      expect(await db.getVersion(), dbVersion); // 16 since 0.13.2
      expect((await db.query('notes')).single['title'], 'keep');
      for (final t in ['vault_state', 'vault_pushed', 'activity_log', 'media_queue']) {
        expect(await db.query(t), isEmpty, reason: t);
      }
      await VaultStore(db, 'u1').update({'enabled': 1});
      expect((await VaultStore(db, 'u1').settings()).enabled, isTrue);
      await db.close();
    });

    test('a v1 notes-only database walks the whole chain to v14 with the vault tables', () async {
      final path = '${tmp.path}${Platform.pathSeparator}mig${_n++}.db';
      final old = await openDatabase(path, version: 1, onCreate: (db, _) async {
        await db.execute('''CREATE TABLE notes(id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '',
          body TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL,
          deleted INTEGER NOT NULL DEFAULT 0, dirty INTEGER NOT NULL DEFAULT 1)''');
        await db.insert('notes', {'id': 'n1', 'title': 'old', 'updated_at': '2026-01-01T00:00:00Z'});
      });
      await old.close();
      final db = await openGymDb(path);
      expect(await db.getVersion(), dbVersion);
      expect((await db.query('notes')).single['title'], 'old');
      for (final t in ['vault_state', 'vault_pushed', 'activity_log', 'media_queue']) {
        expect(await db.query(t), isEmpty, reason: t);
      }
      await db.close();
    });

    test('the vault tables are local-only: not in syncedTables', () {
      for (final t in ['vault_state', 'vault_pushed', 'activity_log', 'media_queue']) {
        expect(syncedTables, isNot(contains(t)));
        expect(localTables, contains(t));
      }
    });
  });
}
