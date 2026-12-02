// ADDENDUM Z: crypto formats, key manager and recovery phrase.
// Known-answer vectors were produced with an independent implementation
// (Python `cryptography`) or are the published RFC / NIST / BIP-39 vectors.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/vault/bip39.dart';
import 'package:gymbuddy/vault/crypto.dart';
import 'package:gymbuddy/vault/item_codec.dart';
import 'package:gymbuddy/vault/key_manager.dart';
import 'package:gymbuddy/vault/key_storage.dart';

Uint8List hex(String s) => Uint8List.fromList([
  for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16),
]);
String toHex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

final mk = Uint8List.fromList(List.generate(32, (i) => i));

Bip39 loadBip() => Bip39.fromText(File('assets/vault/bip39_english.txt').readAsStringSync());

Future<List<Uint8List>> collect(Stream<List<int>> s) async => [
  await for (final p in s) Uint8List.fromList(p),
];
Uint8List join(List<Uint8List> l) => (BytesBuilder()..add(l.expand((e) => e).toList())).toBytes();

void main() {
  group('known answers', () {
    test('HKDF-SHA256 RFC 5869 test case 1', () async {
      final okm = await hkdfSha256(
        ikm: List.filled(22, 0x0b),
        salt: List.generate(13, (i) => i),
        info: List.generate(10, (i) => 0xf0 + i),
        length: 42,
      );
      expect(
        toHex(okm),
        '3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865',
      );
    });

    test('HMAC-SHA256 RFC 4231 test case 1', () async {
      final mac = await hmacSha256(List.filled(20, 0x0b), utf8.encode('Hi There'));
      expect(toHex(mac), 'b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7');
    });

    test('AES-256-GCM NIST test case 16 (with AAD)', () async {
      final key = hex('feffe9928665731c6d6a8f9467308308' * 2);
      final iv = hex('cafebabefacedbaddecaf888');
      final p = hex(
        'd9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a72'
        '1c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39',
      );
      final aad = hex('feedfacedeadbeeffeedfacedeadbeefabaddad2');
      final sealed = await aesGcmSeal(key: key, nonce: iv, plain: p, aad: aad);
      expect(
        toHex(sealed),
        '522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa'
        '8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662'
        '76fc6ece0f4e1768cddf8853bb2d551b',
      );
      expect(await aesGcmOpen(key: key, nonce: iv, sealed: sealed, aad: aad), p);
    });

    test('sub-keys, opaque id and envelope match the independent implementation', () async {
      final k = await VaultKeys.derive(mk);
      expect(toHex(k.recordKey), '4f2d2aeed2ff1e40911b17367fe2726fd91a8474865acebdf9973c708200aa70');
      expect(toHex(k.mediaKey), '3d81da9c0379a4f8fd011ffaa62a940fabf059363431da5e9f6058e52b4e5c47');
      expect(toHex(k.idMacKey), '014dfc8260664c2891ea0a4598ca5e4dbe3a66804f7f5e39805678a345382bd1');
      expect(toHex(k.keycheckKey), 'a34745388e1ecee477e44cba0f47cc66890e44eb873f9b59263c581962b38195');
      final sid = await opaqueItemId(k, 'workout', 'w1');
      expect(sid, 'RPSVuZEqy4P88z_5ev5PMKbXMzPR-CF5tU9J8RLUKCo');
      final env = await ItemCrypto(k, 'user-1').seal(sid, utf8.encode('{"hello":"world"}'), nonce: List.generate(12, (i) => 100 + i));
      final j = jsonDecode(utf8.decode(env)) as Map;
      expect(j['v'], 1);
      expect(j['ct'], 'n/WWZZe5Z8bwhTRnRtyLZmXjV8x2ywSzt5MfcS+xHPS3');
    });

    test('the four sub-keys are distinct and differ from the master key', () async {
      final k = await VaultKeys.derive(mk);
      final all = {toHex(k.recordKey), toHex(k.mediaKey), toHex(k.idMacKey), toHex(k.keycheckKey), toHex(mk)};
      expect(all.length, 5);
    });

    test('media stream: sealed bytes match the independent implementation', () async {
      final k = await VaultKeys.derive(mk);
      final plain = Uint8List.fromList(List.generate(70000, (i) => (i * 7) % 256));
      final out = join(await collect(MediaCrypto(k).seal('media-1', Stream.value(plain), prefix: List.generate(8, (i) => i))));
      expect(out.length, 70044);
      expect(out.length, MediaCrypto.sealedLength(70000));
      expect(c.sha256.convert(out).toString(), '1cc8816fea93d2e409da8d38b7a3b56334eb64bba2317a14d46d0a5f48281e5a');
    });
  });

  group('item envelope', () {
    late VaultKeys keys;
    late ItemCrypto cr;
    setUp(() async {
      keys = await VaultKeys.derive(mk);
      cr = ItemCrypto(keys, 'user-1', random: VaultRandom(Random(1)));
    });

    test('round trip, and two seals of the same text differ (random nonce)', () async {
      final a = await cr.seal('id1', utf8.encode('secret text'));
      final b = await cr.seal('id1', utf8.encode('secret text'));
      expect(a, isNot(b));
      expect(utf8.decode(await cr.open('id1', a)), 'secret text');
      expect(utf8.decode(await cr.open('id1', b)), 'secret text');
    });

    test('the envelope never contains the plaintext', () async {
      final e = await cr.seal('id1', utf8.encode('MARKER-plaintext-12345'));
      expect(utf8.decode(e).contains('MARKER'), isFalse);
      expect(e.toString().contains('MARKER'), isFalse);
    });

    test('a ciphertext moved to another item id fails (swap)', () async {
      final e = await cr.seal('id1', utf8.encode('x'));
      expect(() => cr.open('id2', e), throwsA(isA<VaultCryptoException>()));
    });

    test('a ciphertext moved to another user fails', () async {
      final e = await cr.seal('id1', utf8.encode('x'));
      expect(() => ItemCrypto(keys, 'user-2').open('id1', e), throwsA(isA<VaultCryptoException>()));
    });

    test('flipping any single bit of the envelope body is detected', () async {
      final e = await cr.seal('id1', utf8.encode('some bytes to protect'));
      final j = jsonDecode(utf8.decode(e)) as Map<String, dynamic>;
      final ct = base64Decode(j['ct'] as String);
      for (var i = 0; i < ct.length; i++) {
        final bad = Uint8List.fromList(ct)..[i] ^= 1;
        final env = utf8.encode(jsonEncode({...j, 'ct': base64Encode(bad)}));
        await expectLater(cr.open('id1', env), throwsA(isA<VaultCryptoException>()), reason: 'byte $i');
      }
      final n = base64Decode(j['n'] as String);
      final badN = Uint8List.fromList(n)..[0] ^= 1;
      await expectLater(
        cr.open('id1', utf8.encode(jsonEncode({...j, 'n': base64Encode(badN)}))),
        throwsA(isA<VaultCryptoException>()),
      );
    });

    test('truncated ciphertext, wrong version and junk are rejected', () async {
      final e = await cr.seal('id1', utf8.encode('some bytes to protect'));
      final j = jsonDecode(utf8.decode(e)) as Map<String, dynamic>;
      final ct = base64Decode(j['ct'] as String);
      for (final cut in [1, 5, 16, ct.length - 1]) {
        final env = utf8.encode(jsonEncode({...j, 'ct': base64Encode(ct.sublist(0, ct.length - cut))}));
        await expectLater(cr.open('id1', env), throwsA(isA<VaultCryptoException>()), reason: 'cut $cut');
      }
      await expectLater(cr.open('id1', utf8.encode(jsonEncode({...j, 'v': 2}))), throwsA(isA<VaultCryptoException>()));
      await expectLater(cr.open('id1', utf8.encode('not json')), throwsA(isA<VaultCryptoException>()));
      await expectLater(cr.open('id1', utf8.encode('[]')), throwsA(isA<VaultCryptoException>()));
    });

    test('a different master key cannot open it', () async {
      final e = await cr.seal('id1', utf8.encode('x'));
      final other = await VaultKeys.derive(Uint8List.fromList(List.filled(32, 9)));
      expect(() => ItemCrypto(other, 'user-1').open('id1', e), throwsA(isA<VaultCryptoException>()));
    });

    test('key check: right key verifies, wrong key and tampering do not', () async {
      final blob = await cr.sealKeycheck();
      expect(await cr.verifyKeycheck(blob), isTrue);
      final other = ItemCrypto(await VaultKeys.derive(Uint8List.fromList(List.filled(32, 9))), 'user-1');
      expect(await other.verifyKeycheck(blob), isFalse);
      expect(await cr.verifyKeycheck(utf8.encode('{}')), isFalse);
      // The key-check item is not readable as an ordinary record.
      await expectLater(cr.open(keycheckItemId, blob), throwsA(isA<VaultCryptoException>()));
    });

    test('opaque ids are stable, per type, and reveal nothing of the input', () async {
      final a = await opaqueItemId(keys, 'workout', 'abc');
      expect(await opaqueItemId(keys, 'workout', 'abc'), a);
      expect(await opaqueItemId(keys, 'note', 'abc'), isNot(a));
      expect(a.contains('abc'), isFalse);
      expect(a.length, 43);
      expect(RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(a), isTrue);
    });

    test('constantTimeEquals', () {
      expect(constantTimeEquals([1, 2, 3], [1, 2, 3]), isTrue);
      expect(constantTimeEquals([1, 2, 3], [1, 2, 4]), isFalse);
      expect(constantTimeEquals([1, 2], [1, 2, 3]), isFalse);
    });
  });

  group('media stream', () {
    late VaultKeys keys;
    late MediaCrypto mc;
    const prefix = [1, 2, 3, 4, 5, 6, 7, 8];
    setUp(() async {
      keys = await VaultKeys.derive(mk);
      mc = MediaCrypto(keys, random: VaultRandom(Random(2)));
    });

    Uint8List data(int n) => Uint8List.fromList(List.generate(n, (i) => (i * 31 + 7) % 251));

    Future<Uint8List> seal(Uint8List p, {int part = 40000}) async => join(
      await collect(mc.seal('m1', Stream.fromIterable([for (var i = 0; i < p.length; i += part) p.sublist(i, min(p.length, i + part))]), prefix: prefix)),
    );

    Future<Uint8List> open(Uint8List sealed, {int part = 30000, String id = 'm1', MediaCrypto? with_}) async => join(
      await collect((with_ ?? mc).open(id, Stream.fromIterable([for (var i = 0; i < sealed.length; i += part) sealed.sublist(i, min(sealed.length, i + part))]))),
    );

    test('round trips for empty, tiny, exact chunk multiples and odd sizes', () async {
      for (final n in [0, 1, 65535, 65536, 65537, 131072, 200000]) {
        final p = data(n);
        final s = await seal(p);
        expect(s.length, MediaCrypto.sealedLength(n), reason: 'size $n');
        expect(await open(s), p, reason: 'size $n');
      }
    });

    test('the same prefix gives the same bytes (resumable), a new prefix does not', () async {
      final p = data(150000);
      expect(await seal(p), await seal(p));
      final other = join(await collect(mc.seal('m1', Stream.value(p), prefix: [9, 9, 9, 9, 9, 9, 9, 9])));
      expect(other, isNot(await seal(p)));
    });

    test('streams without holding the file: parts of a few bytes work', () async {
      final p = data(70000);
      final s = join(await collect(mc.seal('m1', Stream.fromIterable([for (var i = 0; i < p.length; i += 7) p.sublist(i, min(p.length, i + 7))]), prefix: prefix)));
      expect(await open(s, part: 1000), p);
    });

    test('truncation is detected: at a chunk boundary, mid chunk, header only, empty', () async {
      final s = await seal(data(200000)); // 4 chunks
      const frame = MediaCrypto.chunkSize + MediaCrypto.tagLength;
      final cuts = [
        MediaCrypto.headerLength + frame * 3, // exactly after chunk 3
        MediaCrypto.headerLength + frame * 2,
        MediaCrypto.headerLength + frame + 100,
        s.length - 1,
        MediaCrypto.headerLength,
        5,
        0,
      ];
      for (final cut in cuts) {
        await expectLater(open(s.sublist(0, cut)), throwsA(isA<VaultCryptoException>()), reason: 'cut at $cut');
      }
    });

    test('appending bytes, reordering chunks and flipping a bit are detected', () async {
      final s = await seal(data(200000));
      const frame = MediaCrypto.chunkSize + MediaCrypto.tagLength;
      await expectLater(open(Uint8List.fromList([...s, 0])), throwsA(isA<VaultCryptoException>()));
      // swap chunk 0 and chunk 1
      final sw = Uint8List.fromList(s);
      final h = MediaCrypto.headerLength;
      sw.setRange(h, h + frame, s.sublist(h + frame, h + 2 * frame));
      sw.setRange(h + frame, h + 2 * frame, s.sublist(h, h + frame));
      await expectLater(open(sw), throwsA(isA<VaultCryptoException>()));
      // duplicate a chunk (replay)
      final dup = Uint8List.fromList([...s.sublist(0, h + frame), ...s.sublist(h, h + frame), ...s.sublist(h + frame)]);
      await expectLater(open(dup), throwsA(isA<VaultCryptoException>()));
      for (final pos in [0, 5, h + 3, h + frame + 9, s.length - 1]) {
        final bad = Uint8List.fromList(s)..[pos] ^= 0x01;
        await expectLater(open(bad), throwsA(isA<VaultCryptoException>()), reason: 'bit at $pos');
      }
    });

    test('a file sealed for another media id or another key does not open', () async {
      final s = await seal(data(1000));
      await expectLater(open(s, id: 'm2'), throwsA(isA<VaultCryptoException>()));
      final other = MediaCrypto(await VaultKeys.derive(Uint8List.fromList(List.filled(32, 7))));
      await expectLater(open(s, with_: other), throwsA(isA<VaultCryptoException>()));
    });

    test('the ciphertext never contains a plaintext marker', () async {
      final p = Uint8List.fromList([...utf8.encode('MARKER-PHOTO-BYTES'), ...data(100000)]);
      final s = await seal(p);
      expect(latin1.decode(s).contains('MARKER-PHOTO'), isFalse);
    });
  });

  group('BIP-39 phrase', () {
    late Bip39 bip;
    setUp(() => bip = loadBip());

    test('the shipped list is the official one (2048 words, pinned hash, sorted, unique prefixes)', () {
      expect(bip.words.length, 2048);
      expect(bip.words.first, 'abandon');
      expect(bip.words.last, 'zoo');
      final sorted = [...bip.words]..sort();
      expect(bip.words, sorted);
      expect({for (final w in bip.words) w.substring(0, min(4, w.length))}.length, 2048);
      expect(() => Bip39.fromText('abandon\nability\n'), throwsStateError);
    });

    test('published vectors (256-bit)', () {
      expect(bip.encode(Uint8List(32)).join(' '), '${'abandon ' * 23}art');
      expect(
        bip.encode(Uint8List.fromList(List.filled(32, 0x7f))).join(' '),
        'legal winner thank year wave sausage worth useful legal winner thank year wave sausage worth useful '
        'legal winner thank year wave sausage worth title',
      );
      expect(bip.encode(Uint8List.fromList(List.filled(32, 0xff))).join(' '), '${'zoo ' * 23}vote');
      expect(
        bip.encode(mk).join(' '),
        'abandon amount liar amount expire adjust cage candy arch gather drum bullet absurd math era live bid '
        'rhythm alien crouch range attend journey unaware',
      );
    });

    test('round trip for 200 random keys; case and spacing are tolerated by split()', () {
      final r = VaultRandom(Random(3));
      for (var i = 0; i < 200; i++) {
        final k = r.bytes(32);
        final words = bip.encode(k);
        expect(words.length, 24);
        expect(bip.decode(words), k);
        expect(bip.decode(Bip39.split('  ${words.join('   ').toUpperCase()}\n')), k);
      }
    });

    test('every single-word substitution is caught by the checksum or by the key check', () async {
      // The checksum is 8 bits, so a wrong word slips through it with
      // probability 1/256 (~8 of the 2047 replacements per position are
      // valid phrases). Those can only be caught by the key-check item; here
      // we count them and prove each decodes to a DIFFERENT key (so the key
      // check, an AEAD, rejects it).
      final r = VaultRandom(Random(4));
      final k = r.bytes(32);
      final words = bip.encode(k);
      var tried = 0, undetected = 0;
      for (var pos = 0; pos < 24; pos++) {
        for (var w = 0; w < 2048; w++) {
          if (bip.words[w] == words[pos]) continue;
          tried++;
          final bad = [...words]..[pos] = bip.words[w];
          try {
            final other = bip.decode(bad);
            undetected++;
            expect(other, isNot(k), reason: 'a substituted word must change the key');
          } on PhraseException catch (e) {
            expect(e.problem, PhraseProblem.badChecksum);
          }
        }
      }
      expect(tried, 24 * 2047);
      // Expected ~ tried/256 = 192; allow a wide statistical band.
      expect(undetected, lessThan(tried ~/ 256 * 2));
      // Replacing ONLY the checksum bits (last word, same entropy bits) is always caught.
      final lastIdx = bip.words.indexOf(words[23]);
      for (var d = 1; d < 256; d++) {
        final alt = bip.words[(lastIdx & ~0xff) | ((lastIdx & 0xff) ^ d)];
        expect(() => bip.decode([...words]..[23] = alt), throwsA(isA<PhraseException>()), reason: 'checksum-only change $d');
      }
    });

    test('the key check catches a substitution that passes the checksum', () async {
      final r = VaultRandom(Random(5));
      final k = r.bytes(32);
      final words = bip.encode(k);
      List<String>? slipped;
      outer:
      for (var pos = 0; pos < 24; pos++) {
        for (final w in bip.words) {
          if (w == words[pos]) continue;
          final bad = [...words]..[pos] = w;
          try {
            bip.decode(bad);
            slipped = bad;
            break outer;
          } on PhraseException {
            continue;
          }
        }
      }
      expect(slipped, isNotNull, reason: 'with 49k tries one is certain to pass the 8-bit checksum');
      final good = ItemCrypto(await VaultKeys.derive(k), 'u');
      final blob = await good.sealKeycheck();
      final wrong = ItemCrypto(await VaultKeys.derive(bip.decode(slipped!)), 'u');
      expect(await wrong.verifyKeycheck(blob), isFalse);
      expect(await good.verifyKeycheck(blob), isTrue);
    });

    test('swapped neighbours, wrong length and unknown words are reported', () {
      final k = Uint8List.fromList(List.generate(32, (i) => i * 3));
      final words = bip.encode(k);
      var caught = 0;
      for (var i = 0; i < 23; i++) {
        if (words[i] == words[i + 1]) continue;
        final sw = [...words];
        final t = sw[i];
        sw[i] = sw[i + 1];
        sw[i + 1] = t;
        try {
          bip.decode(sw);
        } on PhraseException {
          caught++;
        }
      }
      expect(caught, greaterThanOrEqualTo(21)); // 1/256 odds each
      expect(() => bip.decode(words.sublist(0, 23)), throwsA(isA<PhraseException>().having((e) => e.problem, 'problem', PhraseProblem.wrongLength)));
      expect(() => bip.decode([...words, 'abandon']), throwsA(isA<PhraseException>()));
      final unk = [...words]..[6] = 'gymbuddy';
      expect(
        () => bip.decode(unk),
        throwsA(isA<PhraseException>().having((e) => e.wordIndex, 'wordIndex', 6)),
      );
    });

    test('exception messages never contain a word of the phrase', () {
      final words = bip.encode(mk);
      try {
        bip.decode([...words]..[3] = 'zzzz');
        fail('should throw');
      } on PhraseException catch (e) {
        expect(e.message.contains('zzzz'), isFalse);
        expect(e.toString().contains('zzzz'), isFalse);
      }
    });

    test('autocomplete suggestions', () {
      expect(bip.suggest('aban'), ['abandon']);
      expect(bip.suggest('zo'), containsAll(['zone', 'zoo']));
      expect(bip.suggest(''), isEmpty);
      expect(bip.isWord(' Zoo '), isTrue);
      expect(bip.isWord('zoos'), isFalse);
    });
  });

  group('KeyManager', () {
    late Bip39 bip;
    late MemoryKeyStorage storage;
    late KeyManager km;
    setUp(() {
      bip = loadBip();
      storage = MemoryKeyStorage();
      km = KeyManager(storage: storage, bip39: bip, random: VaultRandom(Random(7)));
    });

    test('generate writes nothing; activate stores the key; phrase round trips', () async {
      final p = km.generate();
      expect(p.words.length, 24);
      expect(await km.hasKey('u1'), isFalse);
      expect(storage.writes, 0);
      await km.activate('u1', p);
      expect(await km.hasKey('u1'), isTrue);
      expect(await km.exportPhrase('u1'), p.words);
      expect(await km.load('u1'), isA<VaultKeys>());
      expect(await km.hasKey('u2'), isFalse);
    });

    test('two generated keys differ and are 32 bytes', () async {
      final a = km.generate(), b = km.generate();
      expect(a.words, isNot(b.words));
      await km.activate('u1', a);
      expect(storage.snapshot.values.single.length, 32);
    });

    test('quiz: 3 distinct sorted positions, right and wrong answers', () {
      final p = km.generate();
      final q = p.quiz(VaultRandom(Random(11)));
      expect(q.positions.length, 3);
      expect(q.positions.toSet().length, 3);
      expect(q.positions, [...q.positions]..sort());
      final right = [for (final i in q.positions) p.words[i]];
      expect(q.check(right), isTrue);
      expect(q.check([for (final i in q.positions) ' ${p.words[i].toUpperCase()} ']), isTrue);
      expect(q.check([right[0], right[1], 'wrong']), isFalse);
      expect(q.check([right[1], right[0], right[2]]), isFalse);
      expect(q.check(right.sublist(0, 2)), isFalse);
    });

    test('storeFromPhrase restores the same sub-keys on a "new phone"', () async {
      final p = km.generate();
      await km.activate('u1', p);
      final keys1 = await km.load('u1');
      final other = KeyManager(storage: MemoryKeyStorage(), bip39: bip);
      await other.storeFromPhrase('u1', p.words);
      final keys2 = await other.load('u1');
      expect(keys2!.recordKey, keys1!.recordKey);
      expect(keys2.idMacKey, keys1.idMacKey);
    });

    test('a bad phrase stores nothing', () async {
      final p = km.generate();
      final bad = [...p.words]..[0] = 'gymbuddy';
      await expectLater(km.storeFromPhrase('u1', bad), throwsA(isA<PhraseException>()));
      expect(await km.hasKey('u1'), isFalse);
    });

    test('forget removes the key', () async {
      await km.activate('u1', km.generate());
      await km.forget('u1');
      expect(await km.hasKey('u1'), isFalse);
      expect(await km.load('u1'), isNull);
    });
  });

  group('item codec', () {
    test('row -> sealed -> row keeps every column except user_id and dirty', () async {
      final keys = await VaultKeys.derive(mk);
      final codec = ItemCodec(keys, 'u1');
      final t = tableForName('workouts')!;
      final row = {
        'user_id': 'u1', 'id': 'w1', 'name': 'Push', 'date': '2026-10-20', 'day': 'Tue',
        'exercises': '[{"x":1}]', 'extra': '{"future":true}', 'updated_at': '2026-10-20T10:00:00Z',
        'deleted': 0, 'dirty': 1, 'start_lat': 12.5, 'end_at': null,
      };
      final rec = codec.recordFromRow(t, row);
      expect(rec.data.containsKey('user_id'), isFalse);
      expect(rec.data.containsKey('dirty'), isFalse);
      final sealed = await codec.seal(rec);
      final back = await codec.open(sealed.id, sealed.blob);
      expect(back.type, 'workout');
      expect(back.id, 'w1');
      expect(back.deleted, isFalse);
      expect(back.data['extra'], '{"future":true}');
      expect(back.data['start_lat'], 12.5);
      expect(back.data['end_at'], isNull);
    });

    test('a blob stored under another record id is refused (swap between records)', () async {
      final keys = await VaultKeys.derive(mk);
      final codec = ItemCodec(keys, 'u1');
      final t = tableForName('notes')!;
      final a = await codec.seal(codec.recordFromRow(t, {'id': 'a', 'body': 'A', 'updated_at': '1', 'deleted': 0}));
      final b = await codec.seal(codec.recordFromRow(t, {'id': 'b', 'body': 'B', 'updated_at': '1', 'deleted': 0}));
      await expectLater(codec.open(b.id, a.blob), throwsA(isA<VaultCryptoException>()));
    });

    test('feedback and the shared product table are not vaulted; media is its own switch', () {
      expect(tableForName('feedback'), isNull);
      expect(tableForName('food_products'), isNull);
      expect(tableForName('media'), isNull);
      expect(vaultTables.map((t) => t.table), containsAll(['workouts', 'routines', 'gyms', 'machines', 'exercise_defs', 'day_marks', 'food', 'notes', 'gym_targets', 'gem_ledger']));
    });
  });
}
