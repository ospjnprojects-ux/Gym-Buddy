// ADDENDUM Z3: the off-isolate crypto gives the SAME bytes, the sender is
// paced, runs never overlap, and the timing lines carry numbers only.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/db.dart';
import 'package:gymbuddy/vault/bip39.dart';
import 'package:gymbuddy/vault/crypto.dart';
import 'package:gymbuddy/vault/item_codec.dart';
import 'package:gymbuddy/vault/key_manager.dart';
import 'package:gymbuddy/vault/key_storage.dart';
import 'package:gymbuddy/vault/pacing.dart';
import 'package:gymbuddy/vault/transport.dart';
import 'package:gymbuddy/vault/vault_sync.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const marker = 'OKAPI-PLAINTEXT-MARKER-5521';
late Directory tmp;
var _n = 0;

Uint8List bytes(int n, [int seed = 1]) {
  final r = Random(seed);
  return Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
}

Future<List<int>> collect(Stream<List<int>> s) => s.fold<List<int>>([], (a, b) => a..addAll(b));

Stream<List<int>> chunked(Uint8List b, [int step = 30000]) async* {
  for (var i = 0; i < b.length; i += step) {
    yield b.sublist(i, min(i + step, b.length));
  }
}

/// Counts jobs sent to the background (and runs them in a real isolate).
class CountingRunner {
  int jobs = 0;
  Future<R> call<R>(FutureOr<R> Function() job) {
    jobs++;
    return isolateRunner(job);
  }
}

/// Records every transport call with its start/end, to prove no overlap.
class OverlapServer extends FakeVaultTransport {
  int inFlight = 0, maxInFlight = 0;
  Future<T> _track<T>(Future<T> Function() f) async {
    inFlight++;
    maxInFlight = max(maxInFlight, inFlight);
    try {
      await Future<void>.delayed(const Duration(milliseconds: 2));
      return await f();
    } finally {
      inFlight--;
    }
  }

  @override
  Future<PutResult> putItems(List<VaultBlob> list) => _track(() => super.putItems(list));
  @override
  Future<ChangesPage> changes({required int since, int limit = 200}) => _track(() => super.changes(since: since, limit: limit));
}

Future<({VaultSync sync, Database db, KeyManager km})> phone(
  FakeVaultTransport server, {
  Database? db,
  KeyManager? km,
  List<String>? lines,
  VaultPacer Function()? pacer,
  MemoryPressure? memory,
  bool foreground = false,
}) async {
  db ??= await openGymDb('${tmp.path}${Platform.pathSeparator}z${_n++}.db');
  if (km == null) {
    km = KeyManager(
      storage: MemoryKeyStorage(),
      bip39: Bip39.fromText(File('assets/vault/bip39_english.txt').readAsStringSync()),
      random: VaultRandom(Random(42 + _n)),
    );
    await km.activate('u1', km.generate());
  }
  final sync = VaultSync(
    db: db,
    userId: 'u1',
    transport: server,
    keyManager: km,
    env: FakeVaultEnv(),
    media: MemoryMediaFiles(),
    delay: (d) async {},
    random: VaultRandom(Random(7)),
    timing: VaultTiming(sink: (l) => lines?.add(l)),
    pacer: pacer,
    memory: memory,
    foreground: () => foreground,
  );
  await sync.enable();
  return (sync: sync, db: db, km: km);
}

Future<void> notes(Database db, int n, {int bodyBytes = 40}) async {
  final b = db.batch();
  for (var i = 0; i < n; i++) {
    b.insert('notes', {
      'user_id': 'u1',
      'id': 'n$i',
      'title': 't$i',
      'body': '$marker ${'x' * bodyBytes}',
      'updated_at': '2026-10-05T10:00:${(i % 60).toString().padLeft(2, '0')}Z',
      'deleted': 0,
      'dirty': 1,
    });
  }
  await b.commit(noResult: true);
}

void main() {
  late VaultKeys keys;
  setUpAll(() async {
    databaseFactory = databaseFactoryFfi;
    tmp = Directory.systemTemp.createTempSync('gb_vault_z3_');
    keys = await VaultKeys.derive(List.generate(32, (i) => i * 3));
  });
  tearDownAll(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('off-isolate crypto = the same bytes', () {
    test('item envelope: background isolate and inline give identical ciphertext; each opens the other', () async {
      final nonce = Uint8List.fromList(List.generate(12, (i) => i + 1));
      final runner = CountingRunner();
      final iso = ItemCrypto(keys, 'u1', runner: runner.call);
      final inline = ItemCrypto(keys, 'u1', runner: inlineRunner);
      for (final n in [10, 32 * 1024, 32 * 1024 + 1, 200 * 1024]) {
        final p = bytes(n, n);
        final a = await iso.seal('item', p, nonce: nonce);
        final b = await inline.seal('item', p, nonce: nonce);
        expect(a, b, reason: 'size $n');
        expect(await iso.open('item', b), p);
        expect(await inline.open('item', a), p);
      }
      // 32 KiB + 1 and 200 KiB: seal + open each; 32 KiB: only its (base64,
      // larger) envelope opens off-isolate; 10 bytes: never.
      expect(runner.jobs, 5);
      // A failure inside the isolate comes back as the same fixed-text exception.
      final big = await iso.seal('item', bytes(100 * 1024), nonce: nonce);
      big[big.length - 30] ^= 1;
      await expectLater(iso.open('item', big), throwsA(isA<VaultCryptoException>()));
      await expectLater(iso.open('other-id', await iso.seal('item', bytes(100 * 1024))), throwsA(isA<VaultCryptoException>()));
    });

    test('media: sealed in background slices == the old chunk-by-chunk layout; open works across runners', () async {
      final prefix = Uint8List.fromList([9, 8, 7, 6, 5, 4, 3, 2]);
      final plain = bytes(3 * 1024 * 1024 + 12345, 5);
      final runner = CountingRunner();
      final iso = MediaCrypto(keys, runner: runner.call);
      final inline = MediaCrypto(keys, runner: inlineRunner);
      final a = await collect(iso.seal('mid', chunked(plain), prefix: prefix));
      final b = await collect(inline.seal('mid', chunked(plain), prefix: prefix));
      expect(a.length, MediaCrypto.sealedLength(plain.length));
      expect(a, b);
      expect(runner.jobs, greaterThan(1));
      // Reference: the format written out by hand, chunk by chunk (64 KiB,
      // nonce = prefix | u32 index, AAD = 'gbm|' id 0 u64 index final-flag).
      final key = await mediaFileKey(keys.mediaKey, prefix);
      final ref = BytesBuilder()..add([...utf8.encode('GBM1'), ...prefix]);
      final chunks = (plain.length + MediaCrypto.chunkSize - 1) ~/ MediaCrypto.chunkSize;
      for (var i = 0; i < chunks; i++) {
        final s = i * MediaCrypto.chunkSize;
        final last = i == chunks - 1;
        ref.add(await sealMediaChunks(key, prefix, 'mid', i, plain.sublist(s, min(s + MediaCrypto.chunkSize, plain.length)),
            [min(MediaCrypto.chunkSize, plain.length - s)], last));
      }
      expect(a, ref.toBytes());
      expect(await collect(inline.open('mid', Stream.value(a))), plain);
      expect(await collect(iso.open('mid', chunked(Uint8List.fromList(b), 70000))), plain);
    });

    test('media: sealRange(from) is exactly the tail of the full seal, for any offset', () async {
      final prefix = Uint8List.fromList([1, 1, 2, 3, 5, 8, 13, 21]);
      final plain = bytes(5 * 64 * 1024 + 777, 9);
      final m = MediaCrypto(keys, runner: inlineRunner);
      final full = await collect(m.seal('mid', chunked(plain), prefix: prefix));
      for (final from in [0, 1, 11, 12, 13, 65547, 65548, 65549, 200000, full.length - 1, full.length]) {
        final tail = await collect(m.sealRange('mid', chunked(plain), prefix: prefix, from: from));
        expect(tail, full.sublist(from), reason: 'from $from');
      }
      // Empty file: one empty final chunk.
      final e = await collect(m.seal('mid', const Stream.empty(), prefix: prefix));
      expect(e.length, MediaCrypto.sealedLength(0));
      expect(await collect(m.open('mid', Stream.value(e))), isEmpty);
    });

    test('push batch: sealBatch == sealing one by one with the same nonces (skip > max, stop at batch cap)', () async {
      final codec = ItemCodec(keys, 'u1', random: VaultRandom(Random(1)), runner: isolateRunner);
      final ref = ItemCodec(keys, 'u1', random: VaultRandom(Random(1)), runner: inlineRunner);
      final recs = [
        for (var i = 0; i < 30; i++)
          VaultRecord(type: 'note', id: 'n$i', updatedAt: '2026-10-05T10:00:00Z', deleted: false, data: {
            'id': 'n$i',
            'body': i == 3 ? 'B' * 3000 : '$marker $i',
          }),
      ];
      final batch = await codec.sealBatch(recs, maxItemBytes: 2000, maxBatchBytes: 3000);
      // Reference: same nonce order, the old loop.
      final nonces = [for (final _ in recs) ref.crypto.nextNonce()];
      final want = <({int index, String id, Uint8List blob})>[];
      final skipped = <int>[];
      var total = 0;
      for (var i = 0; i < recs.length; i++) {
        final id = await ref.serverId(recs[i].type, recs[i].id);
        final blob = await ref.crypto.seal(id, ref.encodePlain(recs[i]), nonce: nonces[i]);
        if (blob.length > 2000) {
          skipped.add(i);
          continue;
        }
        if (want.isNotEmpty && total + blob.length > 3000) break;
        total += blob.length;
        want.add((index: i, id: id, blob: blob));
      }
      expect(batch.skipped, skipped);
      expect(skipped, [3]);
      expect(want.length, inInclusiveRange(6, 28), reason: 'the batch cap stopped it early');
      expect([for (final s in batch.sealed) s.index], [for (final s in want) s.index]);
      for (var i = 0; i < want.length; i++) {
        expect(batch.sealed[i].id, want[i].id);
        expect(batch.sealed[i].blob, want[i].blob);
      }
      // And a page opens to the same records; a tampered one is null.
      final page = [for (final s in batch.sealed) (id: s.id, blob: Uint8List.fromList(s.blob))];
      page[2].blob[40] ^= 1;
      final opened = await codec.openMany(page);
      expect(opened[2], isNull);
      expect(opened[0]!.id, 'n0');
      expect(opened[4]!.data['body'], '$marker 5', reason: 'record 3 was skipped');
    });
  });

  group('pacing', () {
    test('the sender yields to the event loop after every batch and page', () async {
      final server = FakeVaultTransport();
      final pacers = <VaultPacer>[];
      final p = await phone(server, pacer: () {
        final x = VaultPacer();
        pacers.add(x);
        return x;
      });
      await notes(p.db, 230);
      final r = await p.sync.backupNow();
      expect(r.pushed, 230);
      final puts = server.of('putItems').length;
      expect(puts, greaterThanOrEqualTo(4)); // keycheck + 3 batches of <= 100
      expect(pacers.single.yields, greaterThanOrEqualTo(puts - 1));
    });

    test('on screen: batches of $foregroundBatchItems; low memory: $lowMemoryBatchItems; background: 100', () async {
      Future<List<int>> sizes({bool fg = false, bool low = false}) async {
        final server = FakeVaultTransport();
        final mem = MemoryPressure();
        if (low) mem.signal();
        final p = await phone(server, foreground: fg, memory: mem);
        await notes(p.db, 120);
        await p.sync.backupNow();
        return [for (final r in server.of('putItems').skip(1)) int.parse(r.detail)];
      }

      expect(await sizes(), [100, 20]);
      expect(await sizes(fg: true), [50, 50, 20]);
      expect(await sizes(low: true), [20, 20, 20, 20, 20, 20]);
    });

    test('VaultPacer: yields when a slice reaches its byte or time budget', () async {
      var yields = 0;
      final pacer = VaultPacer(maxSliceBytes: 1000, maxSliceMs: 1 << 30, yieldNow: () async => yields++);
      for (var i = 0; i < 10; i++) {
        await pacer.step(300);
      }
      expect(yields, 2); // after the 4th and 8th step (1200 bytes each slice)
      final slow = VaultPacer(maxSliceBytes: 1 << 30, maxSliceMs: 0, yieldNow: () async {});
      await slow.step(1);
      expect(slow.yields, 1);
    });
  });

  group('one run at a time', () {
    test('two syncs on the same database never overlap (user switch, auto timer + button)', () async {
      final server = OverlapServer();
      final a = await phone(server);
      final b = await phone(server, db: a.db, km: a.km);
      await notes(a.db, 150);
      final runs = await Future.wait([a.sync.backupNow(), b.sync.backupNow(), a.sync.backupNow()]);
      expect(server.maxInFlight, 1);
      expect(identical(runs[0], runs[2]), isTrue, reason: 'a second press joins the running run');
      expect(runs[0].pushed + runs[1].pushed, 150, reason: 'each row sent once');
      expect(identical(a.sync.runLock, b.sync.runLock), isTrue);
    });

    test('a failed run releases the lock; the next run resumes and sends the rest', () async {
      final server = FakeVaultTransport()..failOnly = {'putItems'};
      final p = await phone(server);
      await notes(p.db, 150);
      server.failures.addAll([null, null, for (var i = 0; i < maxAttempts; i++) const VaultTransportException(VaultErrorKind.server, 'down')]);
      final first = await p.sync.backupNow();
      expect(first.pushed, 100);
      expect(p.sync.runLock.busy, isFalse);
      final second = await p.sync.backupNow();
      expect(second.pushed, 50);
      expect(await p.sync.pendingCount(), 0);
    });
  });

  group('timing lines', () {
    test('one line per phase, strict format, no ids / host / content / key bytes', () async {
      final lines = <String>[];
      final server = FakeVaultTransport(host: 'gym.example.net');
      final p = await phone(server, lines: lines);
      await notes(p.db, 30);
      await p.sync.backupNow();
      // A second phone pulls them (open lines).
      final q = await phone(server, lines: lines);
      await q.sync.backupNow();
      final phases = {for (final l in lines) l.split(' ')[1]};
      expect(phases, containsAll(['phase=seal', 'phase=upload', 'phase=batch', 'phase=open']));
      final k = (await p.km.load('u1'))!;
      final secrets = [
        marker,
        'gym.example.net',
        'n1',
        for (final kb in [k.recordKey, k.mediaKey, k.idMacKey, k.keycheckKey]) ...[base64Encode(kb), hex(kb)],
        ...server.items.keys.where((id) => id != keycheckItemId),
      ];
      for (final l in lines) {
        expect(l, matches(timingLinePattern));
        for (final s in secrets) {
          expect(l.contains(s), isFalse, reason: 'line "$l" contains a secret');
        }
      }
    });

    test('the kdf phase line and the slice line have the same strict shape', () {
      final lines = <String>[];
      final t = VaultTiming(sink: lines.add);
      t.phase('kdf', n: 1, bytes: 64 << 20, ms: 1274);
      t.slice(140);
      expect(lines, ['vault.t phase=kdf n=1 bytes=67108864 ms=1274', 'vault.t slice ms=140']);
      expect(() => t.phase('pin=123456', n: 1, bytes: 1, ms: 1), throwsArgumentError);
    });

    test('lag probe: a blocked event loop of > 100 ms writes one slice line', () async {
      final lines = <String>[];
      final t = VaultTiming(sink: lines.add, lagProbe: true);
      final stop = t.startLagProbe();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      final sw = Stopwatch()..start();
      while (sw.elapsedMilliseconds < 250) {} // block the isolate like the old seal did
      await Future<void>.delayed(const Duration(milliseconds: 60));
      stop();
      expect(lines.where((l) => l.startsWith('vault.t slice ms=')), isNotEmpty);
      for (final l in lines) {
        expect(l, matches(timingLinePattern));
      }
    });
  });
}

String hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
