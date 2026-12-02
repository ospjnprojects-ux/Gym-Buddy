// ADDENDUM Z3 (PM evidence 2026-11-03): "12 items pending, nothing is ever
// sent; the server log shows only HEAD /api/vault/media/{id} 200 every ~20 s,
// never a successful PUT". Reproduction with a fake server that behaves like
// server/vault.py put_media (a PUT whose body does not fully arrive in time is
// thrown away: the part file keeps only the earlier pieces) and a slow
// upstream with a per-request timeout (virtual time, no real sleeps).
//
// RESULT ON THE OLD CODE (0.14.0+39, 2026-11-03, laptop): loop CONFIRMED:
//   runs=4 heads=20 puts=20 ok_puts=0 timeouts=20 sealed_bytes_produced=125860080
//   file_total=6293004 server_has=0 worst_ui_gap_ms=5133
// i.e. every attempt re-sealed the WHOLE 6 MB file on the UI isolate (5.1 s
// freeze on the laptop), sent it as ONE PUT that cannot finish inside the
// fixed 30 s timeout, the server threw the partial upload away, and _retry
// started again from HEAD: 5 attempts per run, every run, nothing ever stored.
// With only the crypto moved off the UI isolate the loop stayed (same numbers,
// worst_ui_gap_ms=29): the freeze and the loop are two separate bugs.
//
// AFTER THE FIX (vault_sync.dart pieces + transport.dart mediaPutTimeout),
// measured 2026-11-03 on the laptop:
//   heads=1 puts=3 ok_puts=3 timeouts=0 sealed_bytes_produced=6293004
//   file_total=6293004 pieces=[1 MiB, 2 MiB, 3.0 MiB] virtual_s=61 worst_ui_gap_ms=58
// one run, every sealed byte produced and sent exactly once. At 10 KB/s the
// pieces drop to 512 KiB after the first timeout and the file still arrives
// in one run (11 PUTs, 5 timeouts, no accepted piece re-sent).
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/db.dart';
import 'package:gymbuddy/vault/bip39.dart';
import 'package:gymbuddy/vault/crypto.dart';
import 'package:gymbuddy/vault/key_manager.dart';
import 'package:gymbuddy/vault/key_storage.dart';
import 'package:gymbuddy/vault/pacing.dart';
import 'package:gymbuddy/vault/status.dart';
import 'package:gymbuddy/vault/transport.dart';
import 'package:gymbuddy/vault/vault_sync.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

late Directory tmp;
var _n = 0;

/// Upstream of [bytesPerSecond] (virtual time). A PUT that would take longer
/// than [timeoutFor] its size is cut at the timeout: the server discards that
/// piece (earlier pieces stay) and the phone sees 'Timed out' (offline),
/// exactly as HttpVaultTransport reports an aborted piece.
class SlowServer extends FakeVaultTransport {
  SlowServer({required this.bytesPerSecond, required this.timeoutFor}) : super(host: 'gym.example.net');
  int bytesPerSecond;
  final Duration Function(int bytes) timeoutFor;
  int heads = 0, puts = 0, timeouts = 0, okPuts = 0;

  /// Bytes the phone produced for PUT bodies (sealed bytes pulled).
  int bodyBytes = 0;

  /// Bytes of accepted pieces (each byte should be accepted exactly once).
  int acceptedBytes = 0;
  final List<int> pieceSizes = [];
  Duration virtualTime = Duration.zero;

  @override
  Future<int> mediaLength(String id) {
    heads++;
    return super.mediaLength(id);
  }

  /// When set: after this many accepted pieces every PUT fails (link died).
  int? failPutsAfter;

  @override
  Future<void> putMedia(String id, {required int offset, required int end, required int total, required Stream<List<int>> body}) async {
    puts++;
    if (failPutsAfter != null && okPuts >= failPutsAfter!) {
      throw const VaultTransportException(VaultErrorKind.offline, 'No connection');
    }
    final want = end - offset;
    final limit = timeoutFor(want);
    final fits = bytesPerSecond * limit.inMilliseconds ~/ 1000;
    final got = BytesBuilder();
    await for (final part in body) {
      bodyBytes += part.length;
      got.add(part);
    }
    if (got.length != want) throw const VaultTransportException(VaultErrorKind.rejected, 'length', status: 400);
    final have = media.putIfAbsent(id, BytesBuilder.new);
    if (offset != 0 && have.length != offset) {
      throw const VaultTransportException(VaultErrorKind.server, 'Upload position changed', status: 409);
    }
    if (want > fits) {
      virtualTime += limit;
      timeouts++;
      if (offset == 0) media[id] = BytesBuilder(); // part file truncated to 0
      throw const VaultTransportException(VaultErrorKind.offline, 'Timed out');
    }
    virtualTime += Duration(milliseconds: want * 1000 ~/ bytesPerSecond);
    if (offset == 0) media[id] = BytesBuilder();
    media[id]!.add(got.toBytes());
    okPuts++;
    acceptedBytes += want;
    pieceSizes.add(want);
    requests.add(RecordedRequest('putMedia', Uint8List(0), detail: 'offset=$offset end=$end total=$total'));
  }
}

class Rig {
  Rig(this.sync, this.files, this.km, this.lines);
  final VaultSync sync;
  final MemoryMediaFiles files;
  final KeyManager km;
  final List<String> lines;
  Future<String> sid(String id) async => opaqueItemId((await km.load('u1'))!, 'media', id);
}

Future<Rig> phone(VaultTransport server) async {
  final db = await openGymDb('${tmp.path}${Platform.pathSeparator}s${_n++}.db');
  final km = KeyManager(
    storage: MemoryKeyStorage(),
    bip39: Bip39.fromText(File('assets/vault/bip39_english.txt').readAsStringSync()),
    random: VaultRandom(Random(42)),
  );
  await km.activate('u1', km.generate());
  final files = MemoryMediaFiles();
  final lines = <String>[];
  final sync = VaultSync(
    db: db,
    userId: 'u1',
    transport: server,
    keyManager: km,
    env: FakeVaultEnv(),
    media: files,
    delay: (d) async {},
    random: VaultRandom(Random(7)),
    timing: VaultTiming(sink: lines.add),
  );
  await sync.enable(media: true);
  return Rig(sync, files, km, lines);
}

Uint8List video(int n) {
  final r = Random(3);
  return Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
}

LocalMedia meta(String id, int n) =>
    LocalMedia(id: id, kind: 'video', mime: 'video/mp4', bytes: n, createdAt: '2026-11-01T10:00:00Z');

/// Worst gap of a 1 ms heartbeat on this isolate while [f] runs.
Future<({T r, int maxGapMs})> heartbeat<T>(Future<T> Function() f) async {
  final sw = Stopwatch()..start();
  var last = 0, gap = 0;
  final t = Timer.periodic(const Duration(milliseconds: 1), (_) {
    final now = sw.elapsedMilliseconds;
    if (now - last > gap) gap = now - last;
    last = now;
  });
  final r = await f();
  if (sw.elapsedMilliseconds - last > gap) gap = sw.elapsedMilliseconds - last;
  t.cancel();
  return (r: r, maxGapMs: gap);
}

void main() {
  setUpAll(() {
    databaseFactory = databaseFactoryFfi;
    tmp = Directory.systemTemp.createTempSync('gb_vault_slow_');
  });
  tearDownAll(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('a 6 MB video over a 100 KB/s upstream goes up in ONE run (old code: HEAD/timeout loop forever)', () async {
    final server = SlowServer(bytesPerSecond: 100 * 1024, timeoutFor: mediaPutTimeout);
    final p = await phone(server);
    final v = video(6 * 1024 * 1024);
    p.files.add(meta('v1', v.length), v);
    final total = MediaCrypto.sealedLength(v.length);
    final h = await heartbeat(() => p.sync.backupNow());
    final got = server.media[await p.sid('v1')]?.length ?? 0;
    // ignore: avoid_print
    print(
      'FIXED media 6MB@100KB/s heads=${server.heads} puts=${server.puts} ok_puts=${server.okPuts} '
      'timeouts=${server.timeouts} sealed_bytes_produced=${server.bodyBytes} file_total=$total '
      'server_has=$got pieces=${server.pieceSizes} virtual_s=${server.virtualTime.inSeconds} worst_ui_gap_ms=${h.maxGapMs}',
    );
    expect(got, total, reason: 'the file must arrive');
    expect(h.r.mediaSent, 1);
    expect(h.r.status.state, VaultState.idle);
    expect(server.timeouts, 0);
    expect(server.heads, 1, reason: 'one HEAD, then pieces');
    expect(server.bodyBytes, total, reason: 'every sealed byte produced and sent exactly once');
    for (final s in server.pieceSizes) {
      expect(s, lessThanOrEqualTo(mediaPieceMax));
    }
    expect(server.pieceSizes.first, mediaPieceStart);
    // Every timing line is numbers only and names no id, host or content.
    expect(p.lines, isNotEmpty);
    final sid = await p.sid('v1');
    for (final l in p.lines) {
      expect(l, matches(timingLinePattern));
      expect(l.contains(sid), isFalse);
      expect(l.contains('gym.example.net'), isFalse);
    }
    expect(p.lines.where((l) => l.startsWith('vault.t phase=media-seal ')).length, server.okPuts);
    expect(p.lines.where((l) => l.startsWith('vault.t phase=media-put ')).length, server.okPuts);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('the old fixed 30 s timeout cannot carry a 4 MiB piece at 100 KB/s, the scaled one can', () {
    const piece = 4 * 1024 * 1024;
    expect(piece / (100 * 1024), greaterThan(30)); // 41 s of upload
    expect(mediaPutTimeout(piece).inSeconds, greaterThan(41));
    expect(mediaPutTimeout(mediaPieceStart), const Duration(seconds: 94));
    expect(mediaPutTimeout(0), const Duration(seconds: 30));
  });

  test('a very slow upstream (10 KB/s): pieces shrink after a timeout and the file still arrives', () async {
    final server = SlowServer(bytesPerSecond: 10 * 1024, timeoutFor: mediaPutTimeout);
    final p = await phone(server);
    final v = video(3 * 1024 * 1024);
    p.files.add(meta('v1', v.length), v);
    final total = MediaCrypto.sealedLength(v.length);
    var runs = 0;
    while (runs < 4 && (server.media[await p.sid('v1')]?.length ?? 0) < total) {
      runs++;
      await p.sync.backupNow();
    }
    // ignore: avoid_print
    print('SLOW media 3MB@10KB/s runs=$runs puts=${server.puts} ok=${server.okPuts} timeouts=${server.timeouts} '
        'pieces=${server.pieceSizes}');
    expect(server.media[await p.sid('v1')]!.length, total);
    expect(server.acceptedBytes, total, reason: 'no accepted piece was ever sent again');
    expect(server.timeouts, greaterThan(0));
    for (final s in server.pieceSizes) {
      expect(s, lessThan(mediaPieceStart), reason: 'only pieces smaller than the 1 MiB start fit a 10 KB/s link');
    }
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('server reachable but no piece ever gets through: the file is given up after $maxMediaRuns runs, clearly', () async {
    // 1 byte/s: nothing fits any timeout.
    final server = SlowServer(bytesPerSecond: 1, timeoutFor: mediaPutTimeout);
    final p = await phone(server);
    final v = video(300 * 1024);
    p.files.add(meta('v1', v.length), v);
    late SyncReport r;
    for (var run = 1; run <= maxMediaRuns; run++) {
      r = await p.sync.backupNow();
      if (run < maxMediaRuns) {
        expect(r.status.state, VaultState.paused, reason: 'run $run: offline/slow, kept pending');
      }
    }
    expect(r.status.state, VaultState.error, reason: 'the last run says it gave up');
    expect(r.status.error, ErrorReason.server);
    final heads = server.heads, puts = server.puts;
    expect(puts, maxMediaRuns * maxAttempts, reason: '$maxAttempts tries per run, $maxMediaRuns runs');
    // The next runs do not touch the file any more (no endless loop).
    final again = await p.sync.backupNow();
    expect(again.status.state, VaultState.idle);
    expect(server.heads, heads);
    expect(server.puts, puts);
    expect(await p.sync.pendingCount(), 0);
    final log = await p.sync.store.activity();
    final gaveUp = log.firstWhere((e) => e.result.startsWith('failed: gave up'));
    expect(gaveUp.detail, contains('no progress'));
    // Retry on request puts it back in the queue.
    expect(await p.sync.retryFailedMedia(), 1);
    expect(await p.sync.pendingCount(), 1);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('the server offline (HEAD fails) never gives a file up', () async {
    final server = SlowServer(bytesPerSecond: 100 * 1024, timeoutFor: mediaPutTimeout)
      ..failOnly = {'mediaLength'}
      ..alwaysFail = const VaultTransportException(VaultErrorKind.offline, 'down');
    final p = await phone(server);
    final v = video(100 * 1024);
    p.files.add(meta('v1', v.length), v);
    for (var run = 0; run < maxMediaRuns + 2; run++) {
      final r = await p.sync.backupNow();
      expect(r.status.pause, PauseReason.offline);
    }
    expect(await p.sync.pendingCount(), 1, reason: 'still pending: waiting for the server is not a failure');
    server.alwaysFail = null;
    final r = await p.sync.backupNow();
    expect(r.mediaSent, 1);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('progress survives: a run cut off mid-file continues at the server offset in the next run', () async {
    final server = SlowServer(bytesPerSecond: 1 << 30, timeoutFor: mediaPutTimeout);
    final p = await phone(server);
    final v = video(5 * 1024 * 1024);
    p.files.add(meta('v1', v.length), v);
    final total = MediaCrypto.sealedLength(v.length);
    // The link dies after 2 pieces: every PUT fails from then on.
    server.failPutsAfter = 2;
    final first = await p.sync.backupNow();
    final okBefore = server.okPuts;
    expect(first.status.pause, PauseReason.offline);
    expect(okBefore, 2);
    final held = server.media[await p.sid('v1')]!.length;
    expect(held, greaterThan(0));
    expect(held, lessThan(total));
    server.failPutsAfter = null;
    final second = await p.sync.backupNow();
    expect(second.mediaSent, 1);
    expect(server.media[await p.sid('v1')]!.length, total);
    expect(server.acceptedBytes, total, reason: 'the 2 accepted pieces were not sent again');
    expect(server.of('putMedia')[okBefore].detail, startsWith('offset=$held '));
    // The cut run did not count against the file (it made progress).
    expect(await p.sync.store.mediaRow('v1').then((r) => r!['attempts']), 0);
  }, timeout: const Timeout(Duration(minutes: 5)));
}
