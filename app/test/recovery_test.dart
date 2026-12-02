// ADDENDUM Z2 (0.13.1): PIN + object recovery. Fake server, fast test KDF,
// plus the real Argon2id (RFC 9106 vector and the production parameters).
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/vault/crypto.dart';
import 'package:gymbuddy/vault/key_manager.dart';
import 'package:gymbuddy/vault/key_storage.dart';
import 'package:gymbuddy/vault/recovery.dart';
import 'package:gymbuddy/vault/restore.dart';
import 'package:gymbuddy/vault/transport.dart';
import 'package:gymbuddy/vault_ui/practice_store.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'recovery_fakes.dart';
import 'vault_sync_test.dart' as vs show makePhone, loadBip, tmp;

const pin = '482915';
const obj = 'apple';

String toHex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

ObjectList objects() => ObjectList.fromJson(File('assets/vault/objects.json').readAsStringSync());

int lev(String a, String b) {
  var p = List.generate(b.length + 1, (i) => i);
  for (var i = 1; i <= a.length; i++) {
    final c = [i];
    for (var j = 1; j <= b.length; j++) {
      c.add([p[j] + 1, c[j - 1] + 1, p[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)].reduce(min));
    }
    p = c;
  }
  return p.last;
}

class TestClock {
  DateTime t = DateTime.utc(2026, 10, 23, 9);
  DateTime call() => t;
}

class Rig {
  Rig(this.server, this.clock, this.kdf);
  final FakeRecoveryServer server;
  final TestClock clock;
  final FastTestKdf kdf;
}

Rig newRig() {
  final c = TestClock();
  return Rig(FakeRecoveryServer(c.call), c, FastTestKdf());
}

RecoveryService service(Rig r, {MemoryKeyStorage? storage, KeyManager? km, RecoveryTransport? transport, int seed = 1}) => RecoveryService(
  userId: 'u1',
  transport: transport ?? r.server,
  storage: storage ?? MemoryKeyStorage(),
  objects: objects(),
  keyManager: km,
  kdf: r.kdf,
  params: tinyParams,
  random: VaultRandom(Random(seed)),
  clock: r.clock.call,
);

http.Response jsonRes(int s, Map body, {Map<String, String>? h}) =>
    http.Response(jsonEncode(body), s, headers: {'content-type': 'application/json', ...?h});

void main() {
  setUpAll(() {
    databaseFactory = databaseFactoryFfi;
    vs.tmp = Directory.systemTemp.createTempSync('gb_recovery_');
  });
  tearDownAll(() {
    try {
      vs.tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('object list', () {
    final list = objects();
    test('at least 700 objects, no flags, unique words and pictures, plain lowercase words', () {
      expect(list.length, greaterThanOrEqualTo(700));
      expect({for (final o in list.objects) o.word}.length, list.length);
      expect({for (final o in list.objects) o.emoji}.length, list.length);
      for (final o in list.objects) {
        final c = o.emoji.runes.first;
        expect(c >= 0x1F1E6 && c <= 0x1F1FF, isFalse, reason: 'flag: ${o.word}');
      }
      for (final o in list.objects) {
        expect(RegExp(r'^[a-z]{3,14}$').hasMatch(o.word), isTrue, reason: o.word);
        expect(o.emoji.isNotEmpty, isTrue);
      }
    });

    test('no two words are closer than edit distance 2', () {
      final w = [for (final o in list.objects) o.word];
      for (var i = 0; i < w.length; i++) {
        for (var j = i + 1; j < w.length; j++) {
          if ((w[i].length - w[j].length).abs() >= 2) continue;
          expect(lev(w[i], w[j]) >= 2, isTrue, reason: '${w[i]} / ${w[j]}');
        }
      }
    });

    test('nothing offensive (word blocklist, also as substrings; peacock, grapes, cocktail are fine)', () {
      const bad = ['sex', 'porn', 'nazi', 'kill', 'drug', 'slut', 'whore', 'nigg', 'fuck', 'shit', 'bitch', 'dick', 'penis', 'vagina', 'cigar', 'coffin', 'bomb', 'skull'];
      for (final o in list.objects) {
        for (final b in bad) {
          expect(o.word.contains(b), isFalse, reason: '${o.word} contains $b');
        }
      }
    });

    test('autocomplete and normalising', () {
      expect(normalizeObjectWord('  App-LE! '), 'apple');
      expect(list.find(' Apple ')?.word, 'apple');
      expect(list.find('zzzz'), isNull);
      final s = list.suggest('ban');
      expect(s.every((o) => o.word.startsWith('ban')), isTrue);
      expect(s.map((o) => o.word), contains('banana'));
      expect(list.suggest(''), isEmpty);
    });

    test('Show another: at most 5 rerolls, never the same object twice', () {
      final p = ObjectPicker(list, VaultRandom(Random(3)));
      final seen = {p.current.word};
      for (var i = 0; i < 5; i++) {
        expect(p.canReroll, isTrue);
        expect(seen.add(p.reroll().word), isTrue);
      }
      expect(p.canReroll, isFalse);
      final last = p.current;
      expect(p.reroll(), last);
      expect(p.rerolls, 5);
    });

    test('PIN is exactly six digits', () {
      expect(isValidPin('123456'), isTrue);
      for (final b in ['12345', '1234567', '12345a', '', '12 456']) {
        expect(isValidPin(b), isFalse, reason: b);
      }
    });
  });

  group('Argon2id', () {
    test('RFC 9106 Argon2id test vector (the library implementation is correct)', () async {
      final a = DartArgon2id(parallelism: 4, memory: 32, iterations: 3, hashLength: 32);
      final k = await a.deriveKey(
        secretKey: SecretKey(List.filled(32, 1)),
        nonce: List.filled(16, 2),
        optionalSecret: List.filled(8, 3),
        associatedData: List.filled(12, 4),
      );
      expect(toHex(await k.extractBytes()), '0d640df58d78766c08c037a34a8b53c9d01ef0452d75b65eb52520e96b01e659');
    });

    test('production parameters: derive (isolate), deterministic, and timed', () async {
      const p = RecoveryKdfParams.standard;
      expect((p.memoryKiB, p.iterations, p.parallelism, p.length), (65536, 3, 1, 64));
      final sw = Stopwatch()..start();
      final a = await const Argon2idKdf().derive(Uint8List.fromList(utf8.encode('$pin|$obj')), Uint8List(16), p);
      final ms = sw.elapsedMilliseconds;
      final b = await const Argon2idKdf().derive(Uint8List.fromList(utf8.encode('$pin|$obj')), Uint8List(16), p);
      final c = await const Argon2idKdf().derive(Uint8List.fromList(utf8.encode('$pin|cherry')), Uint8List(16), p);
      expect(a.length, 64);
      expect(a, b);
      expect(a, isNot(c));
      // ignore: avoid_print
      print('Argon2id m=64MiB t=3 p=1: first derivation $ms ms on this machine');
      expect(ms, lessThan(30000));
    });

    test('server-supplied params are bounded and strictly validated', () {
      expect(RecoveryKdfParams.fromJson(RecoveryKdfParams.standard.toJson()).canonical(), RecoveryKdfParams.standard.canonical());
      for (final bad in <Object>[
        {'alg': 'argon2id', 'v': 19, 'm': 4000000, 't': 3, 'p': 1, 'len': 64},
        {'alg': 'argon2id', 'v': 19, 'm': 65536, 't': 99, 'p': 1, 'len': 64},
        {'alg': 'argon2i', 'v': 19, 'm': 65536, 't': 3, 'p': 1, 'len': 64},
        {'alg': 'argon2id', 'v': 19, 'm': 65536, 't': 3, 'p': 1, 'len': 16},
        {'alg': 'argon2id', 'v': 19, 'm': '65536', 't': 3, 'p': 1, 'len': 64},
        'nope',
      ]) {
        expect(() => RecoveryKdfParams.fromJson(bad), throwsA(isA<RecoveryCryptoException>()));
      }
    });
  });

  group('derivation split and wrap: known answers', () {
    // Expected values computed independently in Python (hmac/hashlib HKDF and
    // the `cryptography` AES-GCM) for: secret "482915|apple", salt 00..0f,
    // S = 32 x 0xA5, MK = 32 x 0x2a, nonce 00..0b, user u1, tiny params.
    final salt = Uint8List.fromList(List.generate(16, (i) => i));
    final s = Uint8List.fromList(List.filled(32, 0xA5));
    final mk = Uint8List.fromList(List.filled(32, 0x2a));

    test('authToken, wrapPart and proof match the independent vectors', () async {
      final k = await deriveRecoveryKeys(FastTestKdf(), pin: pin, word: obj, salt: salt, params: tinyParams);
      expect(toHex(k.authToken), 'e8157930d649d3b99d9a22e5da67f5e0e57b49a7d8c83aa2480dd2f742336ff1');
      expect(toHex(k.wrapPart), '8cd7772b0255c29865ecce71e358ae454df62b46cf65fbb84413050246598097');
      expect(toHex(await recoveryProof(mk)), '6a23c80951298bd45ab05ead71cd34d9d995ef9839480897ee43da3369107dc1');
      expect(k.toString(), isNot(contains(toHex(k.authToken))));
    });

    test('the sealed master key matches the independent vector and opens', () async {
      final k = await deriveRecoveryKeys(FastTestKdf(), pin: pin, word: obj, salt: salt, params: tinyParams);
      final blob = await wrapMasterKey(masterKey: mk, keys: k, serverSecret: s, userId: 'u1', params: tinyParams, nonce: Uint8List.fromList(List.generate(12, (i) => i)));
      final env = jsonDecode(utf8.decode(blob)) as Map;
      expect(toHex(base64Decode(env['ct'] as String)), '46a23bfa087a64cdd7312d1f56dd1e0787705c2aba8ecdf9575135fe86905e7e31f3ae285bfdabc54858cfdea12eaed9');
      expect(await unwrapMasterKey(blob: blob, keys: k, serverSecret: s, userId: 'u1', params: tinyParams), mk);
    });

    test('tamper, wrong S, wrong part, other user, other params all fail the same way', () async {
      final k = await deriveRecoveryKeys(FastTestKdf(), pin: pin, word: obj, salt: salt, params: tinyParams);
      final blob = await wrapMasterKey(masterKey: mk, keys: k, serverSecret: s, userId: 'u1', params: tinyParams, nonce: Uint8List(12));
      Future<void> bad(Future<Uint8List> f) => expectLater(f, throwsA(isA<RecoveryCryptoException>()));
      Future<Uint8List> open({Uint8List? b, RecoveryKeys? keys, Uint8List? secret, String user = 'u1', RecoveryKdfParams p = tinyParams}) =>
          unwrapMasterKey(blob: b ?? blob, keys: keys ?? k, serverSecret: secret ?? s, userId: user, params: p);
      final env = jsonDecode(utf8.decode(blob)) as Map;
      final ct = base64Decode(env['ct'] as String)..[3] ^= 1;
      await bad(open(b: Uint8List.fromList(utf8.encode(jsonEncode({...env, 'ct': base64Encode(ct)})))));
      await bad(open(secret: Uint8List.fromList(List.filled(32, 0xA4))));
      await bad(open(keys: await deriveRecoveryKeys(FastTestKdf(), pin: '482916', word: obj, salt: salt, params: tinyParams)));
      await bad(open(keys: await deriveRecoveryKeys(FastTestKdf(), pin: pin, word: 'cherry', salt: salt, params: tinyParams)));
      await bad(open(user: 'u2'));
      await bad(open(p: const RecoveryKdfParams(memoryKiB: 16, iterations: 1)));
      await bad(open(b: Uint8List.fromList(utf8.encode('{"v":2}'))));
      await bad(open(b: Uint8List.fromList([1, 2, 3])));
    });

    test('object is normalised before it is mixed in: Apple! == apple', () async {
      final a = await deriveRecoveryKeys(FastTestKdf(), pin: pin, word: ' Apple! ', salt: salt, params: tinyParams);
      expect(toHex(a.authToken), 'e8157930d649d3b99d9a22e5da67f5e0e57b49a7d8c83aa2480dd2f742336ff1');
    });
  });

  group('service: phone A sets up, phone B restores with PIN + object only', () {
    late Rig r;
    setUp(() => r = newRig());

    test('full round trip with the real vault restore; the optional words still work', () async {
      final server = FakeVaultTransport();
      final a = await vs.makePhone(server);
      await a.seedEverything();
      await a.sync.backupNow();
      final svcA = service(r, km: a.km);
      expect((await svcA.setup(pin: pin, object: obj)).ok, isTrue);
      expect(r.server.version, 1);
      expect(await svcA.hasLocalVerifier(), isTrue);

      final b = await vs.makePhone(server, withKey: false, enable: false);
      final svcB = service(r, seed: 2);
      final steps = <RestoreProgress>[];
      final out = await svcB.restoreOnNewPhone(
        pin: pin,
        object: ' Apple ',
        restore: VaultRestore(sync: b.sync, bip39: vs.loadBip()),
        bip39: vs.loadBip(),
        onProgress: steps.add,
      );
      expect(out.ok, isTrue, reason: '${out.restore?.failure} ${out.recovery?.failure}');
      expect(out.restore!.rows, 11);
      expect(await b.km.hasKey('u1'), isTrue);
      expect(steps.last.phase, RestorePhase.done);
      expect(await svcB.checkLocal(pin: pin, object: obj), isTrue);

      // The 24 words (existing optional path) restore a third phone as before.
      final c = await vs.makePhone(server, withKey: false, enable: false);
      final words = (await a.km.exportPhrase('u1'))!;
      expect((await VaultRestore(sync: c.sync, bip39: vs.loadBip()).run(words)).ok, isTrue);
    });

    test('unlockOnNewPhone returns exactly the master key', () async {
      final a = await vs.makePhone(FakeVaultTransport());
      await service(r, km: a.km).setup(pin: pin, object: obj);
      final mk = (await a.km.masterKeyBytes('u1'))!;
      final got = await service(r, seed: 9).unlockOnNewPhone(pin: pin, object: obj);
      expect(got.ok, isTrue);
      expect(got.value, mk);
    });

    test('wrong PIN and wrong object are indistinguishable', () async {
      final a = await vs.makePhone(FakeVaultTransport());
      await service(r, km: a.km).setup(pin: pin, object: obj);
      final svc = service(r, seed: 4);
      final wrongPin = await svc.unlockOnNewPhone(pin: '000000', object: obj);
      final wrongObj = await svc.unlockOnNewPhone(pin: pin, object: 'cherry');
      final both = await svc.unlockOnNewPhone(pin: '000000', object: 'cherry');
      for (final x in [wrongPin, wrongObj, both]) {
        expect(x.failure, RecoveryFailure.wrongSecret);
        expect(x.value, isNull);
        expect(x.lock, isNull);
      }
      expect([wrongPin.fails, wrongObj.fails, both.fails], [1, 2, 3]);
    });

    test('bad input never reaches the server and never counts as a try', () async {
      final a = await vs.makePhone(FakeVaultTransport());
      await service(r, km: a.km).setup(pin: pin, object: obj);
      final svc = service(r, seed: 4);
      r.server.calls.clear();
      expect((await svc.unlockOnNewPhone(pin: '12345', object: obj)).failure, RecoveryFailure.badPin);
      expect((await svc.unlockOnNewPhone(pin: pin, object: 'notanobject')).failure, RecoveryFailure.unknownObject);
      expect(r.server.calls, isEmpty);
      expect(r.server.fails, 0);
    });

    test('lockout is mapped to a countdown, even the right answer waits', () async {
      final a = await vs.makePhone(FakeVaultTransport());
      await service(r, km: a.km).setup(pin: pin, object: obj);
      final svc = service(r, seed: 4);
      RecoveryResult<Uint8List>? last;
      for (var i = 0; i < 5; i++) {
        last = await svc.unlockOnNewPhone(pin: '000000', object: obj);
      }
      expect(last!.failure, RecoveryFailure.wrongSecret);
      expect(last.fails, 5);
      expect(last.lock!.remaining(r.clock.t), const Duration(minutes: 1));
      expect(last.lock!.needsOwner, isFalse);
      expect(triesBeforeNextLock(5), 2);
      expect(triesBeforeNextLock(0), 5);
      expect(triesBeforeNextLock(20), 0);

      final locked = await svc.unlockOnNewPhone(pin: pin, object: obj); // right, but waiting
      expect(locked.failure, RecoveryFailure.locked);
      expect(locked.lock!.remaining(r.clock.t), const Duration(minutes: 1));
      r.clock.t = r.clock.t.add(const Duration(seconds: 30));
      expect((await svc.unlockOnNewPhone(pin: pin, object: obj)).lock!.remaining(r.clock.t), const Duration(seconds: 30));
      r.clock.t = r.clock.t.add(const Duration(seconds: 31));
      expect(locked.lock!.activeAt(r.clock.t), isFalse);
      final ok = await svc.unlockOnNewPhone(pin: pin, object: obj);
      expect(ok.ok, isTrue);
      expect(r.server.fails, 0); // success resets
    });

    test('escalation and the permanent lock need the owner', () async {
      final a = await vs.makePhone(FakeVaultTransport());
      await service(r, km: a.km).setup(pin: pin, object: obj);
      final svc = service(r, seed: 4);
      final waits = <int, Duration>{};
      for (var i = 1; i <= 20; i++) {
        r.clock.t = r.clock.t.add(const Duration(days: 2)); // always past any wait
        final x = await svc.unlockOnNewPhone(pin: '000000', object: obj);
        if (x.lock != null && !x.lock!.needsOwner) waits[i] = x.lock!.remaining(r.clock.t);
      }
      expect(waits, {5: const Duration(minutes: 1), 7: const Duration(minutes: 10), 9: const Duration(hours: 1), 12: const Duration(hours: 24)});
      final perm = await svc.unlockOnNewPhone(pin: pin, object: obj);
      expect(perm.failure, RecoveryFailure.locked);
      expect(perm.lock!.needsOwner, isTrue);
      expect(perm.lock!.activeAt(DateTime.utc(2100)), isTrue);
      r.server.adminUnlock();
      expect((await svc.unlockOnNewPhone(pin: pin, object: obj)).ok, isTrue);
    });

    test('change PIN and object: old pair stops working, new works, key unchanged', () async {
      final a = await vs.makePhone(FakeVaultTransport());
      final svcA = service(r, km: a.km);
      await svcA.setup(pin: pin, object: obj);
      final oldSalt = r.server.salt;
      final oldSecret = r.server.secret;
      expect((await svcA.change(newPin: '135790', newObject: 'banana')).ok, isTrue);
      expect(r.server.version, 2);
      expect(r.server.salt, isNot(oldSalt));
      expect(r.server.secret, isNot(oldSecret));
      final svc = service(r, seed: 8);
      expect((await svc.unlockOnNewPhone(pin: pin, object: obj)).failure, RecoveryFailure.wrongSecret);
      final n = await svc.unlockOnNewPhone(pin: '135790', object: 'banana');
      expect(n.value, await a.km.masterKeyBytes('u1'));
      expect(await svcA.checkLocal(pin: '135790', object: 'banana'), isTrue);
      expect(await svcA.checkLocal(pin: pin, object: obj), isFalse);
    });

    test('a different key cannot replace or delete the package (proof)', () async {
      final a = await vs.makePhone(FakeVaultTransport());
      await service(r, km: a.km).setup(pin: pin, object: obj);
      final thiefStore = MemoryKeyStorage();
      await thiefStore.write('vault_master_u1', Uint8List.fromList(List.filled(32, 9)));
      final thief = service(r, km: KeyManager(storage: thiefStore, bip39: vs.loadBip()));
      expect((await thief.setup(pin: '111111', object: 'cherry')).failure, RecoveryFailure.proofRejected);
      expect((await thief.remove()).failure, RecoveryFailure.proofRejected);
      expect((await service(r, seed: 3).unlockOnNewPhone(pin: pin, object: obj)).ok, isTrue);
    });

    test('remove deletes the package and the local verifier', () async {
      final a = await vs.makePhone(FakeVaultTransport());
      final svc = service(r, km: a.km);
      await svc.setup(pin: pin, object: obj);
      expect((await svc.remove()).ok, isTrue);
      expect(await svc.hasLocalVerifier(), isFalse);
      expect((await service(r, seed: 3).unlockOnNewPhone(pin: pin, object: obj)).failure, RecoveryFailure.noPackage);
    });

    test('no key on this phone, offline, revoked and server errors map cleanly', () async {
      expect((await service(r, km: KeyManager(storage: MemoryKeyStorage(), bip39: vs.loadBip())).setup(pin: pin, object: obj)).failure, RecoveryFailure.noKey);
      final a = await vs.makePhone(FakeVaultTransport());
      final svc = service(r, km: a.km);
      r.server.failNext = const RecoveryTransportException(RecoveryErrorKind.offline);
      expect((await svc.setup(pin: pin, object: obj)).failure, RecoveryFailure.offline);
      expect(await svc.hasLocalVerifier(), isFalse, reason: 'no verifier when the upload failed');
      r.server.failNext = const RecoveryTransportException(RecoveryErrorKind.revoked);
      expect((await svc.setup(pin: pin, object: obj)).failure, RecoveryFailure.revoked);
      r.server.failNext = const RecoveryTransportException(RecoveryErrorKind.server);
      expect((await svc.status()).failure, RecoveryFailure.server);
      expect((await svc.status()).value!.exists, isFalse);
    });

    test('a package the server accepted but that does not open is "corrupt", not a wrong guess', () async {
      final a = await vs.makePhone(FakeVaultTransport());
      await service(r, km: a.km).setup(pin: pin, object: obj);
      r.server.blob = Uint8List.fromList(utf8.encode('{"v":1,"n":"AAAAAAAAAAAAAAAA","ct":"AAAA"}'));
      expect((await service(r, seed: 3).unlockOnNewPhone(pin: pin, object: obj)).failure, RecoveryFailure.corrupt);
    });
  });

  group('practice schedule', () {
    late Rig r;
    late MemoryPracticeStore store;
    late RecoveryService svc;
    late PinPractice practice;
    setUp(() async {
      r = newRig();
      store = MemoryPracticeStore();
      final a = await vs.makePhone(FakeVaultTransport());
      svc = service(r, km: a.km);
      await svc.setup(pin: pin, object: obj);
      practice = PinPractice(userId: 'u1', service: svc, store: store, clock: r.clock.call);
      await practice.started();
    });

    test('first due after a week; weekly for four successes; then monthly', () async {
      expect(await practice.isDue(), isFalse);
      r.clock.t = r.clock.t.add(const Duration(days: 7));
      expect(await practice.isDue(), isTrue);
      final gaps = <int>[];
      for (var i = 0; i < 6; i++) {
        expect(await practice.attempt(pin: pin, object: obj), PracticeOutcome.success);
        expect(await practice.isDue(), isFalse);
        final due = (await practice.dueAt())!;
        gaps.add(due.difference(r.clock.t).inDays);
        r.clock.t = due;
        expect(await practice.isDue(), isTrue);
      }
      expect(gaps, [7, 7, 7, 30, 30, 30]);
      expect((await practice.state()).successes, 6);
    });

    test('snooze hides it for one day only', () async {
      r.clock.t = r.clock.t.add(const Duration(days: 8));
      expect(await practice.isDue(), isTrue);
      await practice.snoozeOneDay();
      expect(await practice.isDue(), isFalse);
      r.clock.t = r.clock.t.add(const Duration(hours: 23));
      expect(await practice.isDue(), isFalse);
      r.clock.t = r.clock.t.add(const Duration(hours: 2));
      expect(await practice.isDue(), isTrue);
    });

    test('three wrong tries in a row offer a reset; a success clears it; no server calls', () async {
      r.server.calls.clear();
      expect(await practice.attempt(pin: '000000', object: obj), PracticeOutcome.wrong);
      expect(await practice.attempt(pin: pin, object: 'cherry'), PracticeOutcome.wrong);
      expect(await practice.offerReset(), isFalse);
      expect(await practice.attempt(pin: '999999', object: 'cherry'), PracticeOutcome.wrongOfferReset);
      expect(await practice.offerReset(), isTrue);
      expect(await practice.attempt(pin: pin, object: obj), PracticeOutcome.success);
      expect(await practice.offerReset(), isFalse);
      expect(r.server.calls, isEmpty);
      expect(r.server.fails, 0);
    });

    test('invalid input is not a wrong try; started() restarts the weekly schedule', () async {
      expect(await practice.attempt(pin: '12', object: obj), PracticeOutcome.invalidInput);
      expect(await practice.attempt(pin: pin, object: 'nonsense'), PracticeOutcome.invalidInput);
      expect((await practice.state()).wrongStreak, 0);
      await practice.attempt(pin: pin, object: obj);
      await practice.started();
      expect((await practice.state()).successes, 0);
      await practice.stop();
      expect(await practice.dueAt(), isNull);
      expect(await practice.attempt(pin: pin, object: obj), PracticeOutcome.success, reason: 'verifier still exists');
    });

    test('the prefs store keeps counters only', () async {
      SharedPreferences.setMockInitialValues({});
      final p = PrefsPracticeStore();
      expect(await p.read('u1'), isNull);
      await p.write('u1', const PracticeState(successes: 2, nextDueMs: 5, wrongStreak: 1));
      final back = (await p.read('u1'))!;
      expect((back.successes, back.nextDueMs, back.wrongStreak), (2, 5, 1));
      await p.delete('u1');
      expect(await p.read('u1'), isNull);
    });
  });

  group('audit: PIN, object and keys never leak', () {
    test('not in key storage, prefs, the server copy, exceptions or on the wire', () async {
      SharedPreferences.setMockInitialValues({});
      final r = newRig();
      final st = MemoryKeyStorage();
      final a = await vs.makePhone(FakeVaultTransport());
      final svc = service(r, km: a.km, storage: st);
      await svc.setup(pin: pin, object: obj);
      final practice = PinPractice(userId: 'u1', service: svc, store: PrefsPracticeStore(), clock: r.clock.call);
      await practice.started();
      await practice.attempt(pin: '000000', object: obj);
      await practice.attempt(pin: pin, object: obj);
      final mk = (await a.km.masterKeyBytes('u1'))!;

      String lat(List<int> b) => latin1.decode(b, allowInvalid: true);

      // 1. what the phone stores for recovery (verifier slot) is hashed
      final slot = st.snapshot['recovery_verifier_u1']!;
      expect(utf8.decode(slot).contains(pin), isFalse);
      expect(utf8.decode(slot).contains(obj), isFalse);
      expect(st.snapshot.keys.where((k) => k.startsWith('recovery_')), ['recovery_verifier_u1']);
      expect(lat(slot).contains(lat(mk)), isFalse);

      // 2. prefs: counters only
      final prefs = await SharedPreferences.getInstance();
      final all = jsonEncode({for (final k in prefs.getKeys()) k: prefs.get(k)});
      expect(all.contains(pin), isFalse);
      expect(all.contains(obj), isFalse);
      expect(all.contains(base64Encode(mk)), isFalse);

      // 3. everything the server saw: no PIN, no object, no master key, no
      //    wrap part; only S (by design) and the sealed blob
      final wire = BytesBuilder();
      for (final w in r.server.wire) {
        wire.add(w);
        wire.addByte(0);
      }
      final seen = lat(wire.toBytes());
      expect(seen.contains(pin), isFalse);
      expect(seen.contains(obj), isFalse);
      expect(seen.contains(lat(mk)), isFalse);
      expect(seen.contains(base64Encode(mk)), isFalse);
      final k = await deriveRecoveryKeys(r.kdf, pin: pin, word: obj, salt: r.server.salt!, params: tinyParams);
      expect(seen.contains(lat(k.wrapPart)), isFalse);
      expect(r.server.authHash, isNot(k.authToken), reason: 'server keeps only a hash of the token');

      // 4. error text carries no secrets
      final wrong = await svc.unlockOnNewPhone(pin: '000000', object: obj);
      for (final t in ['${wrong.failure}', '${wrong.lock}', const RecoveryTransportException(RecoveryErrorKind.wrongPin).toString(), k.toString()]) {
        expect(t.contains(pin), isFalse);
        expect(t.contains(obj), isFalse);
      }
    });

    test('the source never logs: no print/debugPrint/log call in recovery.dart', () {
      final src = File('lib/vault/recovery.dart').readAsStringSync();
      for (final bad in ['print(', 'debugPrint', 'developer.log']) {
        expect(src.contains(bad), isFalse, reason: bad);
      }
    });
  });

  group('HttpRecoveryTransport (mock client, exact shapes)', () {
    late List<http.Request> seen;
    HttpRecoveryTransport make(http.Response Function(http.Request) h) {
      seen = [];
      return HttpRecoveryTransport(
        baseUrl: 'https://gym.test',
        headers: () async => {'Authorization': 'Bearer t'},
        client: MockClient((req) async {
          seen.add(req);
          return h(req);
        }),
      );
    }

    test('put / unlock / status / delete use the agreed paths and fields', () async {
      final t = make((req) {
        if (req.method == 'PUT') return jsonRes(200, {'version': 3});
        if (req.url.path.endsWith('/unlock')) {
          return jsonRes(200, {'salt': base64Encode([1, 2]), 'params': {'m': 8}, 'blob': base64Encode([3]), 'secret': base64Encode([4]), 'version': 3});
        }
        if (req.method == 'GET') {
          return jsonRes(200, {'exists': true, 'version': 3, 'fails': 2, 'retry_after': 0, 'permanent': false, 'salt': base64Encode([1, 2]), 'params': {'m': 8}});
        }
        return jsonRes(200, {'ok': true});
      });
      final v = await t.putRecovery(RecoveryUpload(salt: Uint8List.fromList([1]), params: {'m': 8}, authToken: Uint8List.fromList([2]), blob: Uint8List.fromList([3]), secret: Uint8List.fromList([4]), proof: Uint8List.fromList([5])));
      expect(v, 3);
      expect(seen.last.url.toString(), 'https://gym.test/api/vault/recovery');
      expect(seen.last.headers['Authorization'], 'Bearer t');
      expect((jsonDecode(seen.last.body) as Map).keys.toSet(), {'salt', 'params', 'authToken', 'blob', 'secret', 'proof'});
      final p = await t.unlock(Uint8List.fromList([9]));
      expect(seen.last.url.path, '/api/vault/recovery/unlock');
      expect(jsonDecode(seen.last.body), {'authToken': base64Encode([9])});
      expect(p.salt, [1, 2]);
      expect(p.secret, [4]);
      expect(p.version, 3);
      final s = await t.recoveryStatus();
      expect((s.exists, s.fails, s.retryAfter), (true, 2, null));
      expect(s.salt, [1, 2]);
      await t.deleteRecovery(Uint8List.fromList([5]));
      expect(seen.last.method, 'DELETE');
      expect(jsonDecode(seen.last.body), {'proof': base64Encode([5])});
    });

    Future<RecoveryTransportException> failing(http.Response r) async {
      final t = make((_) => r);
      try {
        await t.unlock(Uint8List(32));
      } on RecoveryTransportException catch (e) {
        return e;
      }
      throw StateError('did not throw');
    }

    test('error mapping: wrong_pin, locked, permanent, not found, proof, revoked, 5xx', () async {
      var e = await failing(jsonRes(401, {'error': 'wrong_pin', 'fails': 4, 'retry_after': 60, 'permanent': false}));
      expect((e.kind, e.fails, e.retryAfter, e.permanent), (RecoveryErrorKind.wrongPin, 4, const Duration(seconds: 60), false));
      e = await failing(jsonRes(401, {'error': 'wrong_pin', 'fails': 1, 'retry_after': 0}));
      expect((e.kind, e.retryAfter), (RecoveryErrorKind.wrongPin, null));
      e = await failing(jsonRes(429, {'error': 'locked', 'retry_after': 540, 'fails': 5}));
      expect((e.kind, e.retryAfter), (RecoveryErrorKind.locked, const Duration(seconds: 540)));
      e = await failing(jsonRes(429, {'error': 'locked', 'permanent': true, 'retry_after': 0}));
      expect((e.kind, e.permanent), (RecoveryErrorKind.locked, true));
      expect((await failing(jsonRes(404, {'error': 'no_recovery'}))).kind, RecoveryErrorKind.notFound);
      expect((await failing(jsonRes(403, {'error': 'bad_proof'}))).kind, RecoveryErrorKind.proofRejected);
      expect((await failing(jsonRes(401, {'error': 'device_revoked'}))).kind, RecoveryErrorKind.revoked);
      expect((await failing(jsonRes(401, {'error': 'invalid_token'}))).kind, RecoveryErrorKind.unauthorized);
      expect((await failing(jsonRes(429, {'error': 'rate_limited'}, h: {'retry-after': '3'}))).kind, RecoveryErrorKind.rateLimited);
      expect((await failing(http.Response('boom', 502))).kind, RecoveryErrorKind.server);
      expect((await failing(jsonRes(400, {'error': 'bad_body'}))).kind, RecoveryErrorKind.rejected);
    });

    test('offline and unreadable answers', () async {
      final off = HttpRecoveryTransport(baseUrl: 'https://x', headers: () async => {}, client: MockClient((_) async => throw http.ClientException('down')));
      await expectLater(off.recoveryStatus(), throwsA(isA<RecoveryTransportException>().having((e) => e.kind, 'kind', RecoveryErrorKind.offline)));
      final junk = make((_) => http.Response('<html>', 200));
      await expectLater(junk.recoveryStatus(), throwsA(isA<RecoveryTransportException>().having((e) => e.kind, 'kind', RecoveryErrorKind.server)));
    });

    test('service over HTTP: setup, restore key and a wrong try through a mock that behaves like the server', () async {
      final r = newRig();
      final fake = r.server;
      Future<http.Response> handler(http.Request req) async {
        final b = req.body.isEmpty ? <String, dynamic>{} : jsonDecode(req.body) as Map<String, dynamic>;
        Uint8List d(String k) => base64Decode(b[k] as String);
        try {
          if (req.method == 'PUT') {
            final v = await fake.putRecovery(RecoveryUpload(salt: d('salt'), params: Map<String, Object?>.from(b['params'] as Map), authToken: d('authToken'), blob: d('blob'), secret: d('secret'), proof: d('proof')));
            return jsonRes(200, {'version': v});
          }
          if (req.url.path.endsWith('/unlock')) {
            final p = await fake.unlock(d('authToken'));
            return jsonRes(200, {'salt': base64Encode(p.salt), 'params': p.params, 'blob': base64Encode(p.blob), 'secret': base64Encode(p.secret), 'version': p.version});
          }
          final s = await fake.recoveryStatus();
          return jsonRes(200, {'exists': s.exists, 'version': s.version, 'fails': s.fails, 'salt': base64Encode(s.salt!), 'params': s.params});
        } on RecoveryTransportException catch (e) {
          return jsonRes(e.status ?? 500, {'error': e.kind == RecoveryErrorKind.wrongPin ? 'wrong_pin' : 'locked', 'fails': e.fails, 'retry_after': e.retryAfter?.inSeconds ?? 0, 'permanent': e.permanent});
        }
      }

      final t = HttpRecoveryTransport(baseUrl: 'https://gym.test', headers: () async => {}, client: MockClient(handler));
      final a = await vs.makePhone(FakeVaultTransport());
      expect((await service(r, km: a.km, transport: t).setup(pin: pin, object: obj)).ok, isTrue);
      final got = await service(r, transport: t, seed: 5).unlockOnNewPhone(pin: pin, object: obj);
      expect(got.value, await a.km.masterKeyBytes('u1'));
      final bad = await service(r, transport: t, seed: 5).unlockOnNewPhone(pin: '111111', object: obj);
      expect((bad.failure, bad.fails), (RecoveryFailure.wrongSecret, 1));
    });
  });
}
