// ADDENDUM Z (0.13.0): primitives of the encrypted backup ("vault").
//
// ONE audited library does all the maths: the pure-Dart `cryptography`
// package (AES-256-GCM, HKDF-SHA256, HMAC-SHA256). Nothing here implements a
// primitive; this file only fixes the FORMATS (labels, AAD, envelope,
// chunking) so they can be reviewed in one place. The master key and the
// sub-keys are never logged and never put in an exception message.
import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

// ---- where the CPU-heavy work runs (ADDENDUM Z3) ------------------------------
// Measured on the laptop: the pure-Dart AES-GCM does ~5-7 MB/s and blocks the
// calling isolate for the whole call (1 MB = ~200 ms). Large work therefore
// goes to a background isolate; the bytes produced are identical.

/// Runs [job] somewhere and returns its result. The job must only capture
/// sendable data (bytes, strings, numbers, plain maps/lists/objects).
typedef VaultRunner = Future<R> Function<R>(FutureOr<R> Function() job);

/// Production: a short-lived background isolate (same isolate group: the
/// job's data is copied once, the result comes back without a copy).
Future<R> isolateRunner<R>(FutureOr<R> Function() job) => Isolate.run(job);

/// Same thread (tests, and tiny jobs where an isolate costs more than it saves).
Future<R> inlineRunner<R>(FutureOr<R> Function() job) async => job();

/// Work below this many bytes stays on the calling isolate.
const offIsolateBytes = 32 * 1024;

/// Batches with more items than this go off the calling isolate even when
/// small (every seal/open has a fixed cost: key schedule, GHASH, HMAC).
const offIsolateItems = 8;

/// Anything that goes wrong while sealing/opening. Messages are fixed text:
/// never data, ids or key material.
class VaultCryptoException implements Exception {
  const VaultCryptoException(this.message);
  final String message;
  @override
  String toString() => 'VaultCryptoException: $message';
}

/// Random bytes source. Production = the OS CSPRNG; tests may pass a seeded one.
class VaultRandom {
  VaultRandom([Random? random]) : _r = random ?? Random.secure();
  final Random _r;

  Uint8List bytes(int n) {
    final b = Uint8List(n);
    for (var i = 0; i < n; i++) {
      b[i] = _r.nextInt(256);
    }
    return b;
  }

  int nextInt(int max) => _r.nextInt(max);
}

/// Comparison whose time does not depend on where the bytes differ.
bool constantTimeEquals(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var d = 0;
  for (var i = 0; i < a.length; i++) {
    d |= a[i] ^ b[i];
  }
  return d == 0;
}

final _aes = AesGcm.with256bits();
final _hmac = Hmac.sha256();

/// HKDF-SHA256 (RFC 5869).
Future<Uint8List> hkdfSha256({
  required List<int> ikm,
  required List<int> salt,
  required List<int> info,
  int length = 32,
}) async {
  final k = await Hkdf(
    hmac: _hmac,
    outputLength: length,
  ).deriveKey(secretKey: SecretKey(List<int>.of(ikm)), nonce: salt, info: info);
  return Uint8List.fromList(await k.extractBytes());
}

/// HMAC-SHA256.
Future<Uint8List> hmacSha256(List<int> key, List<int> data) async => Uint8List.fromList(
  (await _hmac.calculateMac(data, secretKey: SecretKey(List<int>.of(key)))).bytes,
);

/// AES-256-GCM encrypt: returns ciphertext || 16-byte tag.
Future<Uint8List> aesGcmSeal({
  required List<int> key,
  required List<int> nonce,
  required List<int> plain,
  List<int> aad = const [],
}) async {
  final box = await _aes.encrypt(plain, secretKey: SecretKey(List<int>.of(key)), nonce: nonce, aad: aad);
  final ct = box.cipherText, tag = box.mac.bytes;
  return Uint8List(ct.length + tag.length)
    ..setRange(0, ct.length, ct)
    ..setRange(ct.length, ct.length + tag.length, tag);
}

/// AES-256-GCM decrypt of ciphertext || tag. Any failure (tamper, wrong AAD,
/// wrong key, truncation) is one [VaultCryptoException].
Future<Uint8List> aesGcmOpen({
  required List<int> key,
  required List<int> nonce,
  required List<int> sealed,
  List<int> aad = const [],
}) async {
  if (sealed.length < 16) throw const VaultCryptoException('ciphertext too short');
  final split = sealed.length - 16;
  try {
    final plain = await _aes.decrypt(
      SecretBox(sealed.sublist(0, split), nonce: nonce, mac: Mac(sealed.sublist(split))),
      secretKey: SecretKey(List<int>.of(key)),
      aad: aad,
    );
    return Uint8List.fromList(plain);
  } on SecretBoxAuthenticationError {
    throw const VaultCryptoException('authentication failed');
  } on ArgumentError {
    throw const VaultCryptoException('bad ciphertext');
  }
}

const _hkdfSalt = 'gymbuddy/vault/v1';

/// Sub-keys derived from the master key with distinct labels. The master key
/// itself is never used for anything but this derivation.
class VaultKeys {
  VaultKeys._(this.recordKey, this.mediaKey, this.idMacKey, this.keycheckKey);

  final Uint8List recordKey, mediaKey, idMacKey, keycheckKey;

  static const labelRecord = 'gymbuddy/vault/v1/record';
  static const labelMedia = 'gymbuddy/vault/v1/media';
  static const labelIdMac = 'gymbuddy/vault/v1/id-mac';
  static const labelKeycheck = 'gymbuddy/vault/v1/keycheck';

  static Future<VaultKeys> derive(List<int> masterKey) async {
    if (masterKey.length != 32) throw const VaultCryptoException('master key must be 32 bytes');
    final salt = utf8.encode(_hkdfSalt);
    Future<Uint8List> sub(String label) => hkdfSha256(ikm: masterKey, salt: salt, info: utf8.encode(label));
    return VaultKeys._(
      await sub(labelRecord),
      await sub(labelMedia),
      await sub(labelIdMac),
      await sub(labelKeycheck),
    );
  }

  @override
  String toString() => 'VaultKeys(hidden)';
}

String b64(List<int> b) => base64Encode(b);
Uint8List unb64(String s) {
  try {
    return base64Decode(s);
  } on FormatException {
    throw const VaultCryptoException('bad base64');
  }
}

/// base64url without padding (opaque server ids).
String b64url(List<int> b) => base64Url.encode(b).replaceAll('=', '');

/// The id the server sees: HMAC(idKey, "type|id"), 256 bits, base64url. Stable
/// (so an edit overwrites the same server row) and not linkable to a category.
Future<String> opaqueItemId(VaultKeys keys, String type, String id) async =>
    b64url(await hmacSha256(keys.idMacKey, utf8.encode('$type|$id')));

/// Fixed server id of the key-check item (known before any key exists).
const keycheckItemId = 'keycheck-v1';
const _keycheckPlain = 'gymbuddy-vault-keycheck-v1';

Uint8List _u32(int v) => Uint8List(4)..buffer.asByteData().setUint32(0, v);
Uint8List _u64(int v) => Uint8List(8)..buffer.asByteData().setUint64(0, v);

/// Length-prefixed so no (user, item) pair can be re-read as another.
List<int> itemAad(String userId, String itemId, int version) {
  final u = utf8.encode(userId), i = utf8.encode(itemId);
  return [
    ...utf8.encode('gbv|'),
    ..._u32(u.length),
    ...u,
    ..._u32(i.length),
    ...i,
    ..._u32(version),
  ];
}

/// Item envelope {v:1, n, ct}: AES-256-GCM with a random 96-bit nonce per item
/// and AAD = user | item id | version.
class ItemCrypto {
  ItemCrypto(this.keys, this.userId, {VaultRandom? random, VaultRunner? runner})
    : _random = random ?? VaultRandom(),
      runner = runner ?? isolateRunner;
  final VaultKeys keys;
  final String userId;
  final VaultRandom _random;

  /// Where envelopes larger than [offIsolateBytes] are sealed/opened.
  final VaultRunner runner;

  static const version = 1;

  /// The nonce for the next seal (drawn on the calling isolate, so a seeded
  /// [VaultRandom] gives the same sequence wherever the AES work runs).
  Uint8List nextNonce() => _random.bytes(12);

  Future<Uint8List> seal(String itemId, List<int> plain, {List<int>? nonce}) =>
      _seal(keys.recordKey, itemId, plain, nonce);

  Future<Uint8List> open(String itemId, List<int> envelope) => _open(keys.recordKey, itemId, envelope);

  Future<Uint8List> _seal(List<int> key, String itemId, List<int> plain, List<int>? nonce) async {
    final n = nonce ?? _random.bytes(12);
    if (n.length != 12) throw const VaultCryptoException('nonce must be 12 bytes');
    if (plain.length <= offIsolateBytes) return sealEnvelope(key, userId, itemId, plain, n);
    return _sealOff(runner, Uint8List.fromList(key), userId, itemId, Uint8List.fromList(plain), Uint8List.fromList(n));
  }

  Future<Uint8List> _open(List<int> key, String itemId, List<int> envelope) async {
    if (envelope.length <= offIsolateBytes) return openEnvelope(key, userId, itemId, envelope);
    return _openOff(runner, Uint8List.fromList(key), userId, itemId, Uint8List.fromList(envelope));
  }

  // Top-level-like statics so the job closure captures only these arguments.
  static Future<Uint8List> _sealOff(VaultRunner r, Uint8List k, String u, String id, Uint8List p, Uint8List n) =>
      runGuarded(r, () => sealEnvelope(k, u, id, p, n));

  static Future<Uint8List> _openOff(VaultRunner r, Uint8List k, String u, String id, Uint8List e) =>
      runGuarded(r, () => openEnvelope(k, u, id, e));

  /// The encrypted known constant stored under [keycheckItemId].
  Future<Uint8List> sealKeycheck() =>
      _seal(keys.keycheckKey, keycheckItemId, utf8.encode(_keycheckPlain), null);

  /// True only when [envelope] opens with THIS key (constant-time compare).
  Future<bool> verifyKeycheck(List<int> envelope) async {
    try {
      final p = await _open(keys.keycheckKey, keycheckItemId, envelope);
      return constantTimeEquals(p, utf8.encode(_keycheckPlain));
    } on VaultCryptoException {
      return false;
    }
  }
}

/// The item envelope {v:1, n, ct} (pure function: runs on any isolate).
Future<Uint8List> sealEnvelope(List<int> key, String userId, String itemId, List<int> plain, List<int> nonce) async {
  final ct = await aesGcmSeal(key: key, nonce: nonce, plain: plain, aad: itemAad(userId, itemId, ItemCrypto.version));
  return Uint8List.fromList(utf8.encode(jsonEncode({'v': ItemCrypto.version, 'n': b64(nonce), 'ct': b64(ct)})));
}

/// Opens an envelope made by [sealEnvelope]; any problem = [VaultCryptoException].
Future<Uint8List> openEnvelope(List<int> key, String userId, String itemId, List<int> envelope) async {
  final Object? j;
  try {
    j = jsonDecode(utf8.decode(envelope));
  } on FormatException {
    throw const VaultCryptoException('bad envelope');
  }
  if (j is! Map || j['v'] != ItemCrypto.version || j['n'] is! String || j['ct'] is! String) {
    throw const VaultCryptoException('bad envelope');
  }
  final n = unb64(j['n'] as String);
  if (n.length != 12) throw const VaultCryptoException('bad envelope');
  return aesGcmOpen(
    key: key,
    nonce: n,
    sealed: unb64(j['ct'] as String),
    aad: itemAad(userId, itemId, ItemCrypto.version),
  );
}

/// A job result that crosses the isolate boundary as plain data: the bytes,
/// or the fixed text of a [VaultCryptoException] (never data or keys).
class JobResult<T> {
  const JobResult.ok(T this.value) : error = null;
  const JobResult.failed(String this.error) : value = null;
  final T? value;
  final String? error;
}

Future<JobResult<T>> _guardJob<T>(Future<T> Function() f) async {
  try {
    return JobResult.ok(await f());
  } on VaultCryptoException catch (e) {
    return JobResult.failed(e.message);
  }
}

T _unwrap<T>(JobResult<T> r) {
  final e = r.error;
  if (e != null) throw VaultCryptoException(e);
  return r.value as T;
}

/// Runs [f] through [runner] and turns a failure back into a
/// [VaultCryptoException] on the calling side. [f] must capture only sendable data.
Future<T> runGuarded<T>(VaultRunner runner, Future<T> Function() f) async => _unwrap(await runner(() => _guardJob(f)));

/// Chunked, streamed media encryption (never holds a whole file in memory).
///
/// Layout: "GBM1" | 8-byte random prefix | chunk* where every chunk is
/// AES-GCM(ciphertext || tag) of up to [chunkSize] plaintext bytes.
/// Per-file key = HKDF(mediaKey, salt = prefix, "file"); nonce = prefix | u32
/// chunk counter; AAD = media id | u64 chunk index | final-flag byte, so
/// chunks cannot be reordered, dropped from the end, or moved to another file.
class MediaCrypto {
  MediaCrypto(this.keys, {VaultRandom? random, VaultRunner? runner})
    : _random = random ?? VaultRandom(),
      runner = runner ?? isolateRunner;
  final VaultKeys keys;
  final VaultRandom _random;

  /// Where slices larger than [offIsolateBytes] are sealed/opened.
  final VaultRunner runner;

  static const chunkSize = 64 * 1024;
  static const tagLength = 16;
  static const headerLength = 12;
  static const frameLength = chunkSize + tagLength;
  static final _magic = utf8.encode('GBM1');

  /// Chunks per off-isolate job (1 MiB of plaintext): the calling isolate
  /// only regroups bytes; the AES work of a slice runs in the background.
  static const sliceChunks = 16;

  Uint8List newPrefix() => _random.bytes(8);

  /// Exact size of the sealed stream for [plainLength] bytes (for Content-Range).
  static int sealedLength(int plainLength) {
    final chunks = plainLength == 0 ? 1 : (plainLength + chunkSize - 1) ~/ chunkSize;
    return headerLength + plainLength + chunks * tagLength;
  }

  Future<Uint8List> _fileKey(List<int> prefix) => mediaFileKey(keys.mediaKey, prefix);

  /// Encrypts [plain] to the sealed stream. The same [prefix] gives the same
  /// bytes, which is what makes an interrupted upload resumable.
  Stream<Uint8List> seal(String mediaId, Stream<List<int>> plain, {required List<int> prefix}) =>
      sealRange(mediaId, plain, prefix: prefix);

  /// The sealed stream from byte [from] on (resume): chunks before the one
  /// holding [from] are skipped WITHOUT encrypting them (their plaintext is
  /// only read past). Output = `seal(...)` bytes [from, end), byte for byte.
  Stream<Uint8List> sealRange(String mediaId, Stream<List<int>> plain, {required List<int> prefix, int from = 0}) async* {
    if (prefix.length != 8) throw const VaultCryptoException('prefix must be 8 bytes');
    if (from < 0) throw const VaultCryptoException('bad offset');
    final key = await _fileKey(prefix);
    final pre = Uint8List.fromList(prefix);
    final startChunk = from < headerLength ? 0 : (from - headerLength) ~/ frameLength;
    var drop = from - (startChunk == 0 ? 0 : headerLength + startChunk * frameLength);
    Uint8List? cut(Uint8List b) {
      if (drop == 0) return b;
      if (drop >= b.length) {
        drop -= b.length;
        return null;
      }
      final r = Uint8List.sublistView(b, drop);
      drop = 0;
      return r;
    }

    if (startChunk == 0) {
      final h = cut(Uint8List.fromList([..._magic, ...prefix]));
      if (h != null) yield h;
    }
    var index = 0, first = startChunk;
    final pending = <Uint8List>[];
    Uint8List? held;
    await for (final chunk in _regroup(plain, chunkSize)) {
      if (index++ < startChunk) continue; // before the resume point: no crypto
      if (held != null) {
        pending.add(held);
        if (pending.length == sliceChunks) {
          final out = await _sealSlice(key, pre, mediaId, first, pending, false);
          first += pending.length;
          pending.clear();
          final c = cut(out);
          if (c != null) yield c;
        }
      }
      held = chunk;
    }
    if (held == null) {
      if (startChunk > 0) return; // [from] is at/after the end: nothing left
      held = Uint8List(0); // empty file: one empty final chunk
    }
    // The last chunk (possibly empty) carries the final flag: dropping it or
    // anything after it is detected.
    pending.add(held);
    final out = await _sealSlice(key, pre, mediaId, first, pending, true);
    final c = cut(out);
    if (c != null) yield c;
  }

  /// Seals consecutive chunks [first..] (the last one final when [lastFinal]).
  Future<Uint8List> _sealSlice(Uint8List key, Uint8List prefix, String id, int first, List<Uint8List> chunks, bool lastFinal) {
    var plainLen = 0;
    for (final c in chunks) {
      plainLen += c.length;
    }
    final lengths = [for (final c in chunks) c.length];
    if (plainLen <= offIsolateBytes) {
      return sealMediaChunks(key, prefix, id, first, _concat(chunks, plainLen), lengths, lastFinal);
    }
    final data = TransferableTypedData.fromList(chunks);
    return _sealOff(runner, key, prefix, id, first, data, lengths, lastFinal);
  }

  static Future<Uint8List> _sealOff(
    VaultRunner r,
    Uint8List key,
    Uint8List prefix,
    String id,
    int first,
    TransferableTypedData data,
    List<int> lengths,
    bool lastFinal,
  ) => runGuarded(r, () => sealMediaChunks(key, prefix, id, first, data.materialize().asUint8List(), lengths, lastFinal));

  /// Decrypts a sealed stream; throws [VaultCryptoException] on any tamper,
  /// reorder, truncation (including at a chunk boundary) or wrong file/key.
  Stream<Uint8List> open(String mediaId, Stream<List<int>> sealed) async* {
    final it = StreamIterator<Uint8List>(_frames(sealed));
    try {
      if (!await it.moveNext()) throw const VaultCryptoException('truncated');
      final header = it.current;
      if (header.length != headerLength || !constantTimeEquals(header.sublist(0, 4), _magic)) {
        throw const VaultCryptoException('bad media header');
      }
      final prefix = Uint8List.fromList(header.sublist(4));
      final key = await _fileKey(prefix);
      var first = 0;
      final pending = <Uint8List>[];
      Uint8List? held;
      while (await it.moveNext()) {
        if (held != null) {
          pending.add(held);
          if (pending.length == sliceChunks) {
            yield await _openSlice(key, prefix, mediaId, first, pending, false);
            first += pending.length;
            pending.clear();
          }
        }
        held = it.current;
      }
      if (held == null) throw const VaultCryptoException('truncated');
      pending.add(held);
      yield await _openSlice(key, prefix, mediaId, first, pending, true);
    } finally {
      await it.cancel();
    }
  }

  Future<Uint8List> _openSlice(Uint8List key, Uint8List prefix, String id, int first, List<Uint8List> frames, bool lastFinal) {
    var len = 0;
    for (final f in frames) {
      len += f.length;
    }
    final lengths = [for (final f in frames) f.length];
    if (len <= offIsolateBytes) {
      return openMediaFrames(key, prefix, id, first, _concat(frames, len), lengths, lastFinal);
    }
    final data = TransferableTypedData.fromList(frames);
    return _openOff(runner, key, prefix, id, first, data, lengths, lastFinal);
  }

  static Future<Uint8List> _openOff(
    VaultRunner r,
    Uint8List key,
    Uint8List prefix,
    String id,
    int first,
    TransferableTypedData data,
    List<int> lengths,
    bool lastFinal,
  ) => runGuarded(r, () => openMediaFrames(key, prefix, id, first, data.materialize().asUint8List(), lengths, lastFinal));
  /// Header (12 bytes) first, then frames of chunkSize + tag (last may be short).
  Stream<Uint8List> _frames(Stream<List<int>> s) async* {
    const frame = chunkSize + tagLength;
    final buf = BytesBuilder(copy: false);
    var headerDone = false;
    await for (final part in s) {
      buf.add(part);
      final bytes = buf.takeBytes();
      var off = 0;
      if (!headerDone && bytes.length >= headerLength) {
        yield Uint8List.sublistView(bytes, 0, headerLength);
        off = headerLength;
        headerDone = true;
      }
      if (headerDone) {
        while (bytes.length - off >= frame) {
          yield Uint8List.sublistView(bytes, off, off + frame);
          off += frame;
        }
      }
      if (off < bytes.length) buf.add(Uint8List.sublistView(bytes, off));
    }
    final rest = buf.takeBytes();
    if (rest.isNotEmpty) yield rest; // a short header, or the final short frame
  }

  /// Regroups arbitrary stream parts into exact [size] pieces (last may be short).
  static Stream<Uint8List> _regroup(Stream<List<int>> s, int size) async* {
    final buf = BytesBuilder(copy: false);
    await for (final part in s) {
      buf.add(part);
      final bytes = buf.takeBytes();
      var off = 0;
      while (bytes.length - off >= size) {
        yield Uint8List.sublistView(bytes, off, off + size);
        off += size;
      }
      if (off < bytes.length) buf.add(Uint8List.sublistView(bytes, off));
    }
    final rest = buf.takeBytes();
    if (rest.isNotEmpty) yield rest;
  }
}

// ---- media chunk work (pure functions: run on any isolate) --------------------

/// Per-file key = HKDF(mediaKey, salt = prefix, "gymbuddy/vault/v1/file").
Future<Uint8List> mediaFileKey(List<int> mediaKey, List<int> prefix) =>
    hkdfSha256(ikm: mediaKey, salt: prefix, info: utf8.encode('gymbuddy/vault/v1/file'));

List<int> _mediaNonce(List<int> prefix, int index) => [...prefix, ..._u32(index)];

List<int> _mediaAad(String mediaId, int index, bool last) => [
  ...utf8.encode('gbm|'),
  ...utf8.encode(mediaId),
  0,
  ..._u64(index),
  last ? 1 : 0,
];

Uint8List _concat(List<Uint8List> parts, int length) {
  final out = Uint8List(length);
  var at = 0;
  for (final p in parts) {
    out.setRange(at, at + p.length, p);
    at += p.length;
  }
  return out;
}

/// Seals consecutive plaintext chunks (sizes in [lengths], packed in [plain])
/// starting at chunk index [first]; the last one carries the final flag when
/// [lastFinal]. Returns the frames back to back.
Future<Uint8List> sealMediaChunks(
  List<int> key,
  List<int> prefix,
  String mediaId,
  int first,
  Uint8List plain,
  List<int> lengths,
  bool lastFinal,
) async {
  final out = Uint8List(plain.length + lengths.length * MediaCrypto.tagLength);
  var src = 0, dst = 0;
  for (var i = 0; i < lengths.length; i++) {
    final index = first + i;
    final last = lastFinal && i == lengths.length - 1;
    final frame = await aesGcmSeal(
      key: key,
      nonce: _mediaNonce(prefix, index),
      plain: Uint8List.sublistView(plain, src, src + lengths[i]),
      aad: _mediaAad(mediaId, index, last),
    );
    out.setRange(dst, dst + frame.length, frame);
    src += lengths[i];
    dst += frame.length;
  }
  return out;
}

/// Opens consecutive frames (sizes in [lengths], packed in [sealed]) starting
/// at chunk index [first]. Any failure = [VaultCryptoException].
Future<Uint8List> openMediaFrames(
  List<int> key,
  List<int> prefix,
  String mediaId,
  int first,
  Uint8List sealed,
  List<int> lengths,
  bool lastFinal,
) async {
  var plainLen = 0;
  for (final l in lengths) {
    if (l < MediaCrypto.tagLength) throw const VaultCryptoException('ciphertext too short');
    plainLen += l - MediaCrypto.tagLength;
  }
  final out = Uint8List(plainLen);
  var src = 0, dst = 0;
  for (var i = 0; i < lengths.length; i++) {
    final index = first + i;
    final last = lastFinal && i == lengths.length - 1;
    final p = await aesGcmOpen(
      key: key,
      nonce: _mediaNonce(prefix, index),
      sealed: Uint8List.sublistView(sealed, src, src + lengths[i]),
      aad: _mediaAad(mediaId, index, last),
    );
    out.setRange(dst, dst + p.length, p);
    src += lengths[i];
    dst += p.length;
  }
  return out;
}