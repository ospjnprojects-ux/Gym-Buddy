// ADDENDUM Z3 step 1: MEASURE before fixing. Laptop numbers of the vault's
// AES-GCM work on the calling ("UI") isolate vs a background isolate, and how
// long the calling isolate's event loop is blocked meanwhile (max gap of a 1 ms
// heartbeat timer = how long a frame would be stuck).
//
// Default run: small sizes only (fast, part of the normal suite).
// Full run:    set GB_VAULT_BENCH=1 (64 KB, 1 MB, 8 MB + Argon2id 64 MiB).
// Prints one line per measurement; never prints keys or plaintext.
//
// MEASURED 2026-11-03 on the owner's laptop (flutter_tester JIT; AOT exe of
// the same calls in brackets):
//   AES-GCM seal  64 KB 24 ms (2.7 MB/s), 1 MB 201 ms (5.2 MB/s), 8 MB 1178 ms (7.1 MB/s)
//                 [AOT: 6.5 / 3.6 / 4.7 MB/s]
//   AES-GCM open  64 KB 34 ms, 1 MB 159 ms, 8 MB 973 ms (8.6 MB/s) [AOT 5.5 / 4.7 / 7.1 MB/s]
//   UI block on the calling isolate = the whole operation (1 MB: 201 ms, 8 MB: 1178 ms);
//   via Isolate.run the calling isolate's worst gap was 4-13 ms.
//   Media stream seal 8 MB (64 KiB chunks, async*): 1412 ms and block_ms=1412:
//   the async* chunk loop never yields to the event loop, so a whole file
//   freezes the UI. Item envelope 1 MB: seal 185 ms / open 134 ms blocked.
//   Argon2id m=64MiB t=3 p=1: 1274 ms in an isolate (UI gap 19 ms) [AOT 1074 ms,
//   peak RSS +110 MB]; m=32MiB 529 ms; m=16MiB 251 ms.
//
// AFTER THE Z3 FIX (same laptop, busier, GB_VAULT_BENCH=1, 2026-11-03):
//   raw AES 64 KB / 1 MB / 8 MB: seal_ui 36 / 209 / 1614 ms (1.8 / 5.0 / 5.2 MB/s),
//     block = the whole call; via Isolate.run block 20 / 56 / 83 ms (copy + spawn)
//   item envelope 1 MB: inline seal 251 ms (blocked 251) / open 222 ms (blocked 222)
//                       isolate seal 165 ms (blocked 8)  / open 181 ms (blocked 6)
//   media stream 8 MB:  inline 1338 ms blocked 1338 ms; 1 MiB isolate slices 1303 ms, blocked 10 ms
//   Argon2id 64 MiB t=3: 1844 ms (UI gap 26 ms, max RSS 319 MB of the test process);
//     32 MiB 945 ms; 16 MiB 436 ms.
import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/vault/crypto.dart';
import 'package:gymbuddy/vault/recovery.dart';

final bool full = Platform.environment['GB_VAULT_BENCH'] == '1';

/// Max gap between 1 ms heartbeats while [f] runs (= worst UI block).
Future<({Duration took, Duration maxGap, T result})> watch<T>(Future<T> Function() f) async {
  final beat = Stopwatch()..start();
  var last = Duration.zero, maxGap = Duration.zero;
  final t = Timer.periodic(const Duration(milliseconds: 1), (_) {
    final now = beat.elapsed;
    if (now - last > maxGap) maxGap = now - last;
    last = now;
  });
  final sw = Stopwatch()..start();
  final r = await f();
  final took = sw.elapsed;
  // The gap still open when f returned counts too.
  final tail = beat.elapsed - last;
  if (tail > maxGap) maxGap = tail;
  t.cancel();
  return (took: took, maxGap: maxGap, result: r);
}

String mbps(int bytes, Duration d) => d.inMicroseconds == 0 ? 'inf' : (bytes / d.inMicroseconds).toStringAsFixed(2);

Uint8List blob(int n) {
  final r = Random(7);
  return Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
}

Future<Uint8List> _sealJob(({Uint8List key, Uint8List nonce, TransferableTypedData plain}) j) =>
    aesGcmSeal(key: j.key, nonce: j.nonce, plain: j.plain.materialize().asUint8List());

void main() {
  final key = Uint8List.fromList(List.generate(32, (i) => i));
  final nonce = Uint8List.fromList(List.generate(12, (i) => 100 + i));
  final sizes = full ? [64 * 1024, 1024 * 1024, 8 * 1024 * 1024] : [64 * 1024, 256 * 1024];

  test('AES-GCM seal/open throughput: UI isolate vs Isolate.run', () async {
    // Warm-up (JIT) so the first size is not penalised.
    await aesGcmSeal(key: key, nonce: nonce, plain: blob(64 * 1024));
    for (final n in sizes) {
      final p = blob(n);
      final s = await watch(() => aesGcmSeal(key: key, nonce: nonce, plain: p));
      final o = await watch(() => aesGcmOpen(key: key, nonce: nonce, sealed: s.result));
      expect(o.result, p);
      final iso = await watch(
        () => Isolate.run(() => _sealJob((key: key, nonce: nonce, plain: TransferableTypedData.fromList([p])))),
      );
      expect(iso.result, s.result, reason: 'same bytes off the UI isolate');
      // ignore: avoid_print
      print(
        'BENCH aes size=${n ~/ 1024}KB '
        'seal_ui ms=${s.took.inMilliseconds} MB/s=${mbps(n, s.took)} block_ms=${s.maxGap.inMilliseconds} | '
        'open_ui ms=${o.took.inMilliseconds} MB/s=${mbps(n, o.took)} block_ms=${o.maxGap.inMilliseconds} | '
        'seal_isolate ms=${iso.took.inMilliseconds} block_ms=${iso.maxGap.inMilliseconds}',
      );
    }
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('item envelope (seal = AES + base64 + JSON) of a large item', () async {
    final keys = await VaultKeys.derive(key);
    final n = full ? 1024 * 1024 : 128 * 1024;
    final p = blob(n);
    for (final (name, runner) in [('inline', inlineRunner), ('isolate', isolateRunner)]) {
      final c = ItemCrypto(keys, 'u1', runner: runner);
      final s = await watch(() => c.seal('x', p));
      final o = await watch(() => c.open('x', s.result));
      expect(o.result, p);
      // ignore: avoid_print
      print(
        'BENCH item size=${n ~/ 1024}KB seal_$name ms=${s.took.inMilliseconds} block_ms=${s.maxGap.inMilliseconds} '
        'open_$name ms=${o.took.inMilliseconds} block_ms=${o.maxGap.inMilliseconds}',
      );
    }
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('media stream seal (64 KiB chunks): inline (old) vs 1 MiB background slices (Z3)', () async {
    final keys = await VaultKeys.derive(key);
    final n = full ? 8 * 1024 * 1024 : 512 * 1024;
    final p = blob(n);
    Stream<List<int>> src() async* {
      for (var i = 0; i < p.length; i += 30000) {
        yield p.sublist(i, min(i + 30000, p.length));
      }
    }

    for (final (name, runner) in [('inline', inlineRunner), ('isolate', isolateRunner)]) {
      final m = MediaCrypto(keys, runner: runner);
      final s = await watch(() async {
        var total = 0;
        await for (final part in m.seal('m', src(), prefix: Uint8List(8))) {
          total += part.length;
        }
        return total;
      });
      expect(s.result, MediaCrypto.sealedLength(n));
      // ignore: avoid_print
      print(
        'BENCH media size=${n ~/ 1024}KB seal_$name ms=${s.took.inMilliseconds} MB/s=${mbps(n, s.took)} '
        'block_ms=${s.maxGap.inMilliseconds}',
      );
    }
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('Argon2id recovery KDF (full run only)', () async {
    final rssBefore = ProcessInfo.currentRss;
    final r = await watch(() => Argon2idKdf.benchmark());
    final rssAfter = ProcessInfo.maxRss;
    // ignore: avoid_print
    print(
      'BENCH argon2id m=64MiB t=3 p=1 isolate ms=${r.took.inMilliseconds} block_ms=${r.maxGap.inMilliseconds} '
      'rss_before_mb=${rssBefore >> 20} max_rss_mb=${rssAfter >> 20}',
    );
    for (final m in [16384, 32768]) {
      final rr = await watch(() => Argon2idKdf.benchmark(RecoveryKdfParams(memoryKiB: m)));
      // ignore: avoid_print
      print('BENCH argon2id m=${m ~/ 1024}MiB t=3 p=1 isolate ms=${rr.took.inMilliseconds}');
    }
  }, skip: full ? false : 'set GB_VAULT_BENCH=1', timeout: const Timeout(Duration(minutes: 10)));
}
