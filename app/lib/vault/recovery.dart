// ADDENDUM Z2 (0.13.1): PIN + OBJECT recovery of the master key.
//
// secret = PIN + '|' + object word -> Argon2id(salt) -> 64 bytes -> HKDF split:
//   authToken (sent to the server, which only stores a hash of it) and
//   wrapPart (never leaves the phone). The server also holds a random 32-byte
//   secret S that it releases only for the right authToken. The master key is
//   AES-256-GCM sealed under HKDF(wrapPart || S). A stolen blob alone, or a
//   stolen server disk alone, is not enough: the attacker still needs ~2^29
//   slow Argon2 guesses. The PIN and the object are never stored, logged or
//   put in an exception message. The phone keeps only a LOCAL verifier
//   (Argon2id hash, own salt) inside [KeyStorage] (Keystore wrapped) so that
//   practice never touches the server.
import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;

import 'bip39.dart';
import 'crypto.dart';
import 'key_manager.dart';
import 'key_storage.dart';
import 'pacing.dart' show VaultTiming;
import 'restore.dart';
import 'vault_store.dart' show Clock, systemClock;

// ---------------------------------------------------------------- objects

class RecoveryObject {
  const RecoveryObject(this.word, this.emoji);
  final String word, emoji;
  @override
  bool operator ==(Object other) => other is RecoveryObject && other.word == word;
  @override
  int get hashCode => word.hashCode;
}

/// Lower-case letters only: "  Apple! " -> "apple".
String normalizeObjectWord(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');

/// PIN is exactly six digits (surrounding spaces ignored).
bool isValidPin(String s) => RegExp(r'^[0-9]{6}$').hasMatch(s.trim());

class ObjectList {
  ObjectList(List<RecoveryObject> objects)
    : objects = List.unmodifiable(objects),
      _byWord = {for (final o in objects) o.word: o};

  factory ObjectList.fromJson(String json) {
    final l = jsonDecode(json) as List;
    return ObjectList([
      for (final e in l) RecoveryObject((e as Map)['word'] as String, e['emoji'] as String),
    ]);
  }

  /// From the app bundle (assets/vault/objects.json).
  static Future<ObjectList> load() async => ObjectList.fromJson(await rootBundle.loadString('assets/vault/objects.json'));

  final List<RecoveryObject> objects;
  final Map<String, RecoveryObject> _byWord;

  int get length => objects.length;

  /// The object for a typed word, or null when it is not in the list.
  RecoveryObject? find(String typed) => _byWord[normalizeObjectWord(typed)];

  /// Autocomplete: words starting with the typed text (at most [limit]).
  List<RecoveryObject> suggest(String typed, {int limit = 6}) {
    final p = normalizeObjectWord(typed);
    if (p.isEmpty) return const [];
    return [
      for (final o in objects)
        if (o.word.startsWith(p)) o,
    ].take(limit).toList();
  }

  /// A random object different from [exclude].
  RecoveryObject pick(VaultRandom random, {Iterable<RecoveryObject> exclude = const []}) {
    final skip = exclude.toSet();
    while (true) {
      final o = objects[random.nextInt(objects.length)];
      if (!skip.contains(o)) return o;
    }
  }
}

/// The "Show another" rule: the first pick plus at most [maxRerolls] others.
class ObjectPicker {
  ObjectPicker(this.list, this._random, {this.maxRerolls = 5}) {
    current = list.pick(_random);
    _seen.add(current);
  }
  final ObjectList list;
  final VaultRandom _random;
  final int maxRerolls;
  late RecoveryObject current;
  int rerolls = 0;
  final Set<RecoveryObject> _seen = {};

  bool get canReroll => rerolls < maxRerolls;

  /// Shows another object (never one already shown); no-op at the limit.
  RecoveryObject reroll() {
    if (!canReroll) return current;
    rerolls++;
    current = list.pick(_random, exclude: _seen);
    _seen.add(current);
    return current;
  }
}

// ------------------------------------------------------------------- KDF

/// Argon2id cost, stored WITH the package so it can be raised later.
class RecoveryKdfParams {
  const RecoveryKdfParams({this.memoryKiB = 65536, this.iterations = 3, this.parallelism = 1, this.length = 64});

  /// Chosen default: 64 MiB, t=3, p=1 (see report for the measurements).
  static const standard = RecoveryKdfParams();
  final int memoryKiB, iterations, parallelism, length;

  Map<String, Object?> toJson() => {
    'alg': 'argon2id',
    'v': 19,
    'm': memoryKiB,
    't': iterations,
    'p': parallelism,
    'len': length,
  };

  /// Params come from the server: bounded so a hostile server cannot make the
  /// phone allocate gigabytes. Throws [RecoveryCryptoException].
  static RecoveryKdfParams fromJson(Object? j) {
    if (j is! Map || j['alg'] != 'argon2id' || j['v'] != 19) throw const RecoveryCryptoException('bad params');
    int n(String k) => j[k] is int ? j[k] as int : throw const RecoveryCryptoException('bad params');
    final p = RecoveryKdfParams(memoryKiB: n('m'), iterations: n('t'), parallelism: n('p'), length: n('len'));
    if (p.memoryKiB < 8 || p.memoryKiB > 262144 || p.iterations < 1 || p.iterations > 10 || p.parallelism < 1 || p.parallelism > 4 || p.length != 64) {
      throw const RecoveryCryptoException('bad params');
    }
    return p;
  }

  /// Fixed text for the AAD (field order never changes).
  String canonical() => 'argon2id|v19|m=$memoryKiB|t=$iterations|p=$parallelism|len=$length';
}

class RecoveryCryptoException implements Exception {
  const RecoveryCryptoException(this.message);
  final String message;
  @override
  String toString() => 'RecoveryCryptoException: $message';
}

abstract class RecoveryKdf {
  Future<Uint8List> derive(Uint8List secret, Uint8List salt, RecoveryKdfParams params);
}

class _Job {
  _Job(this.secret, this.salt, this.p);
  final Uint8List secret, salt;
  final RecoveryKdfParams p;
}

Future<Uint8List> _argon2Job(_Job j) async {
  final a = DartArgon2id(parallelism: j.p.parallelism, memory: j.p.memoryKiB, iterations: j.p.iterations, hashLength: j.p.length);
  final k = await a.deriveKey(secretKey: SecretKey(j.secret), nonce: j.salt);
  return Uint8List.fromList(await k.extractBytes());
}

/// The real KDF: pure-Dart Argon2id of the audited `cryptography` package
/// (RFC 9106 vector test), run in a background isolate so the UI never freezes.
class Argon2idKdf implements RecoveryKdf {
  const Argon2idKdf({this.useIsolate = true});
  final bool useIsolate;

  @override
  Future<Uint8List> derive(Uint8List secret, Uint8List salt, RecoveryKdfParams params) async {
    final job = _Job(secret, salt, params);
    final sw = Stopwatch()..start();
    final out = await (useIsolate ? Isolate.run(() => _argon2Job(job)) : _argon2Job(job));
    // ADDENDUM Z3 timing line: numbers only (memory cost in bytes, never the secret).
    VaultTiming.shared.phase('kdf', n: 1, bytes: params.memoryKiB * 1024, ms: sw.elapsedMilliseconds);
    return out;
  }

  /// Wall time of one derivation: call on the phone to tune [RecoveryKdfParams].
  static Future<Duration> benchmark([RecoveryKdfParams params = RecoveryKdfParams.standard]) async {
    final sw = Stopwatch()..start();
    await const Argon2idKdf().derive(Uint8List.fromList(utf8.encode('000000|benchmark')), Uint8List(16), params);
    return sw.elapsed;
  }
}

// ------------------------------------------------------- derivation / wrap

final _salt = utf8.encode('gymbuddy/recovery/v1');

class RecoveryKeys {
  RecoveryKeys(this.authToken, this.wrapPart);
  final Uint8List authToken, wrapPart;
  @override
  String toString() => 'RecoveryKeys(hidden)';
}

/// secret -> Argon2id -> HKDF split. [pin] and [word] must already be valid.
Future<RecoveryKeys> deriveRecoveryKeys(
  RecoveryKdf kdf, {
  required String pin,
  required String word,
  required Uint8List salt,
  required RecoveryKdfParams params,
}) async {
  final okm = await kdf.derive(Uint8List.fromList(utf8.encode('${pin.trim()}|${normalizeObjectWord(word)}')), salt, params);
  if (okm.length != 64) throw const RecoveryCryptoException('kdf output must be 64 bytes');
  return RecoveryKeys(
    await hkdfSha256(ikm: okm, salt: _salt, info: utf8.encode('recovery/auth')),
    await hkdfSha256(ikm: okm, salt: _salt, info: utf8.encode('recovery/wrap')),
  );
}

Future<Uint8List> _wrapKey(Uint8List wrapPart, Uint8List serverSecret) =>
    hkdfSha256(ikm: [...wrapPart, ...serverSecret], salt: _salt, info: utf8.encode('recovery/final'));

/// Proof that the caller holds the master key (replace/delete of a package).
Future<Uint8List> recoveryProof(List<int> masterKey) =>
    hkdfSha256(ikm: masterKey, salt: _salt, info: utf8.encode('recovery/proof'));

Uint8List _u32(int v) => Uint8List(4)..buffer.asByteData().setUint32(0, v);

List<int> recoveryAad(String userId, int version, RecoveryKdfParams params) {
  final u = utf8.encode(userId), p = utf8.encode(params.canonical());
  return [...utf8.encode('gbr|'), ..._u32(u.length), ...u, ..._u32(version), ..._u32(p.length), ...p];
}

const recoveryFormatVersion = 1;

/// Seals the 32-byte master key. Envelope {v, n, ct} as UTF-8 JSON.
Future<Uint8List> wrapMasterKey({
  required Uint8List masterKey,
  required RecoveryKeys keys,
  required Uint8List serverSecret,
  required String userId,
  required RecoveryKdfParams params,
  required Uint8List nonce,
}) async {
  final ct = await aesGcmSeal(
    key: await _wrapKey(keys.wrapPart, serverSecret),
    nonce: nonce,
    plain: masterKey,
    aad: recoveryAad(userId, recoveryFormatVersion, params),
  );
  return Uint8List.fromList(utf8.encode(jsonEncode({'v': recoveryFormatVersion, 'n': b64(nonce), 'ct': b64(ct)})));
}

/// Opens the blob; any failure (wrong secret, tamper, other user/params) is
/// one [RecoveryCryptoException].
Future<Uint8List> unwrapMasterKey({
  required Uint8List blob,
  required RecoveryKeys keys,
  required Uint8List serverSecret,
  required String userId,
  required RecoveryKdfParams params,
}) async {
  try {
    final j = jsonDecode(utf8.decode(blob));
    if (j is! Map || j['v'] != recoveryFormatVersion || j['n'] is! String || j['ct'] is! String) {
      throw const RecoveryCryptoException('bad package');
    }
    final mk = await aesGcmOpen(
      key: await _wrapKey(keys.wrapPart, serverSecret),
      nonce: unb64(j['n'] as String),
      sealed: unb64(j['ct'] as String),
      aad: recoveryAad(userId, recoveryFormatVersion, params),
    );
    if (mk.length != 32) throw const RecoveryCryptoException('bad package');
    return mk;
  } on VaultCryptoException {
    throw const RecoveryCryptoException('cannot open');
  } on FormatException {
    throw const RecoveryCryptoException('bad package');
  }
}

// -------------------------------------------------------------- transport

enum RecoveryErrorKind {
  wrongPin, // 401 wrong_pin (PIN or object: never says which)
  locked, // 429 locked
  notFound, // 404 no_recovery
  proofRejected, // 403 bad_proof / 400 proof_required
  offline,
  revoked,
  unauthorized,
  rateLimited,
  server,
  rejected,
}

class RecoveryTransportException implements Exception {
  const RecoveryTransportException(this.kind, {this.fails, this.retryAfter, this.permanent = false, this.status});
  final RecoveryErrorKind kind;
  final int? fails, status;

  /// Seconds the server asked us to wait (null/zero = none).
  final Duration? retryAfter;

  /// Locked until the owner unlocks it from the server PC.
  final bool permanent;
  @override
  String toString() => 'RecoveryTransportException(${kind.name})';
}

class RecoveryUpload {
  RecoveryUpload({required this.salt, required this.params, required this.authToken, required this.blob, required this.secret, required this.proof});
  final Uint8List salt, authToken, blob, secret, proof;
  final Map<String, Object?> params;
}

class RecoveryPackage {
  RecoveryPackage({required this.salt, required this.params, required this.blob, required this.secret, required this.version});
  final Uint8List salt, blob, secret;
  final Map<String, Object?> params;
  final int version;
}

class RecoveryRemoteStatus {
  const RecoveryRemoteStatus({
    required this.exists,
    this.version = 0,
    this.lockedUntil,
    this.fails = 0,
    this.retryAfter,
    this.permanent = false,
    this.salt,
    this.params,
  });

  /// Public Argon2 salt and cost of the stored package. The new phone needs
  /// them BEFORE it can compute the authToken, so the server must return them
  /// from GET /api/vault/recovery/status (they are not secret).
  final Uint8List? salt;
  final Map<String, Object?>? params;
  final bool exists, permanent;
  final int version, fails;
  final String? lockedUntil;
  final Duration? retryAfter;
}

/// The wire for the recovery package; the HTTP class below is the only place
/// with paths and field names.
abstract class RecoveryTransport {
  Future<int> putRecovery(RecoveryUpload u);
  Future<RecoveryPackage> unlock(Uint8List authToken);
  Future<RecoveryRemoteStatus> recoveryStatus();
  Future<void> deleteRecovery(Uint8List proof);
}

class HttpRecoveryTransport implements RecoveryTransport {
  HttpRecoveryTransport({required this.baseUrl, required this.headers, http.Client? client, this.timeout = const Duration(seconds: 30)})
    : _client = client ?? http.Client();
  final String baseUrl;
  final Future<Map<String, String>> Function() headers;
  final http.Client _client;
  final Duration timeout;

  Uri _u(String p) => Uri.parse('$baseUrl$p');

  RecoveryTransportException _fail(http.Response r) {
    Map<String, dynamic> j = const {};
    try {
      final d = jsonDecode(r.body);
      if (d is Map<String, dynamic>) j = d;
    } catch (_) {}
    final code = (j['error'] is String ? j['error'] as String : '').toLowerCase();
    final secs = (j['retry_after'] as num?)?.toInt() ?? int.tryParse(r.headers['retry-after'] ?? '');
    final after = secs == null || secs <= 0 ? null : Duration(seconds: secs);
    final fails = (j['fails'] as num?)?.toInt();
    final perm = j['permanent'] == true;
    final s = r.statusCode;
    if (s == 401) {
      if (code == 'device_revoked') return RecoveryTransportException(RecoveryErrorKind.revoked, status: s);
      if (code == 'wrong_pin') return RecoveryTransportException(RecoveryErrorKind.wrongPin, fails: fails, retryAfter: after, permanent: perm, status: s);
      return RecoveryTransportException(RecoveryErrorKind.unauthorized, status: s);
    }
    if (s == 429 && code == 'locked') return RecoveryTransportException(RecoveryErrorKind.locked, fails: fails, retryAfter: after, permanent: perm, status: s);
    if (s == 429) return RecoveryTransportException(RecoveryErrorKind.rateLimited, retryAfter: after, status: s);
    if (s == 404) return RecoveryTransportException(RecoveryErrorKind.notFound, status: s);
    if (s == 403 || code == 'proof_required' || code == 'bad_proof') return RecoveryTransportException(RecoveryErrorKind.proofRejected, status: s);
    if (s >= 500) return RecoveryTransportException(RecoveryErrorKind.server, status: s);
    return RecoveryTransportException(RecoveryErrorKind.rejected, status: s);
  }

  Future<http.Response> _send(String method, String path, {Object? body}) async {
    try {
      final h = {...await headers(), if (body != null) 'Content-Type': 'application/json'};
      final req = http.Request(method, _u(path))..headers.addAll(h);
      if (body != null) req.body = jsonEncode(body);
      final r = await http.Response.fromStream(await _client.send(req).timeout(timeout));
      if (r.statusCode < 200 || r.statusCode > 299) throw _fail(r);
      return r;
    } on RecoveryTransportException {
      rethrow;
    } on TimeoutException {
      throw const RecoveryTransportException(RecoveryErrorKind.offline);
    } on http.ClientException {
      throw const RecoveryTransportException(RecoveryErrorKind.offline);
    }
  }

  Map<String, dynamic> _obj(http.Response r) {
    try {
      final d = jsonDecode(r.body);
      if (d is Map<String, dynamic>) return d;
    } catch (_) {}
    throw const RecoveryTransportException(RecoveryErrorKind.server);
  }

  @override
  Future<int> putRecovery(RecoveryUpload u) async {
    final r = await _send('PUT', '/api/vault/recovery', body: {
      'salt': b64(u.salt),
      'params': u.params,
      'authToken': b64(u.authToken),
      'blob': b64(u.blob),
      'secret': b64(u.secret),
      'proof': b64(u.proof),
    });
    return (_obj(r)['version'] as num?)?.toInt() ?? 0;
  }

  @override
  Future<RecoveryPackage> unlock(Uint8List authToken) async {
    final j = _obj(await _send('POST', '/api/vault/recovery/unlock', body: {'authToken': b64(authToken)}));
    try {
      return RecoveryPackage(
        salt: unb64(j['salt'] as String),
        params: Map<String, Object?>.from(j['params'] as Map),
        blob: unb64(j['blob'] as String),
        secret: unb64(j['secret'] as String),
        version: (j['version'] as num).toInt(),
      );
    } on VaultCryptoException {
      throw const RecoveryTransportException(RecoveryErrorKind.server);
    } on TypeError {
      throw const RecoveryTransportException(RecoveryErrorKind.server);
    }
  }

  @override
  Future<RecoveryRemoteStatus> recoveryStatus() async {
    final j = _obj(await _send('GET', '/api/vault/recovery/status'));
    try {
      return _status(j);
    } on VaultCryptoException {
      throw const RecoveryTransportException(RecoveryErrorKind.server);
    }
  }

  RecoveryRemoteStatus _status(Map<String, dynamic> j) {
    final secs = (j['retry_after'] as num?)?.toInt();
    return RecoveryRemoteStatus(
      exists: j['exists'] == true,
      version: (j['version'] as num?)?.toInt() ?? 0,
      lockedUntil: j['locked_until'] as String?,
      fails: (j['fails'] as num?)?.toInt() ?? 0,
      retryAfter: secs == null || secs <= 0 ? null : Duration(seconds: secs),
      permanent: j['permanent'] == true,
      salt: j['salt'] is String ? unb64(j['salt'] as String) : null,
      params: j['params'] is Map ? Map<String, Object?>.from(j['params'] as Map) : null,
    );
  }

  @override
  Future<void> deleteRecovery(Uint8List proof) async {
    await _send('DELETE', '/api/vault/recovery', body: {'proof': b64(proof)});
  }
}

// ---------------------------------------------------------------- service

enum RecoveryFailure {
  badPin, // not six digits
  unknownObject, // word not in the list (checked locally, nothing sent)
  noKey, // this phone has no master key to protect
  wrongSecret, // PIN and/or object wrong (never says which)
  locked, // wait: see lock
  noPackage, // the server holds no recovery package
  proofRejected, // another package exists and this key does not own it
  offline,
  revoked,
  unauthorized,
  rateLimited,
  server,
  corrupt, // package did not open although the server accepted the token
}

/// Lockout as the UI shows it.
class RecoveryLock {
  const RecoveryLock({this.until, this.needsOwner = false});
  final DateTime? until;

  /// Permanent lock: only the owner can unlock it from the server PC.
  final bool needsOwner;
  Duration remaining(DateTime now) {
    final u = until;
    if (u == null || !u.isAfter(now)) return Duration.zero;
    return u.difference(now);
  }

  bool activeAt(DateTime now) => needsOwner || remaining(now) > Duration.zero;
}

/// The server's escalating ladder, mirrored only to say "N tries left before
/// a wait" in the UI. The server is the authority.
int triesBeforeNextLock(int fails) {
  for (final step in const [5, 7, 9, 12, 20]) {
    if (fails < step) return step - fails;
  }
  return 0;
}

class RecoveryResult<T> {
  const RecoveryResult.ok([this.value]) : failure = null, fails = null, lock = null;
  const RecoveryResult.failed(this.failure, {this.fails, this.lock}) : value = null;
  final T? value;
  final RecoveryFailure? failure;

  /// Failed guesses so far (wrongSecret / locked).
  final int? fails;
  final RecoveryLock? lock;
  bool get ok => failure == null;
}

class RestoreWithPin {
  const RestoreWithPin({this.restore, this.recovery});
  final RestoreResult? restore;
  final RecoveryResult<void>? recovery;
  bool get ok => restore != null && restore!.ok;
}

String _verifierSlot(String userId) => 'recovery_verifier_$userId';

class RecoveryService {
  RecoveryService({
    required this.userId,
    required this.transport,
    required this.storage,
    required this.objects,
    this.keyManager,
    RecoveryKdf? kdf,
    this.params = RecoveryKdfParams.standard,
    VaultRandom? random,
    Clock? clock,
  }) : kdf = kdf ?? const Argon2idKdf(),
       _random = random ?? VaultRandom(),
       _now = clock ?? systemClock;

  final String userId;
  final RecoveryTransport transport;

  /// Holds the local verifier (the same Keystore-wrapped store as the key).
  final KeyStorage storage;
  final ObjectList objects;

  /// Needed for [setup]/[change]/[remove] (reads the master key). Not needed
  /// on a new phone.
  final KeyManager? keyManager;
  final RecoveryKdf kdf;
  final RecoveryKdfParams params;
  final VaultRandom _random;
  final Clock _now;

  RecoveryFailure? _checkInput(String pin, String object) {
    if (!isValidPin(pin)) return RecoveryFailure.badPin;
    if (objects.find(object) == null) return RecoveryFailure.unknownObject;
    return null;
  }

  RecoveryResult<T> _map<T>(RecoveryTransportException e) {
    RecoveryLock? lock;
    if (e.permanent) {
      lock = const RecoveryLock(needsOwner: true);
    } else if (e.retryAfter != null) {
      lock = RecoveryLock(until: _now().add(e.retryAfter!));
    }
    return switch (e.kind) {
      RecoveryErrorKind.wrongPin => RecoveryResult.failed(RecoveryFailure.wrongSecret, fails: e.fails, lock: lock),
      RecoveryErrorKind.locked => RecoveryResult.failed(RecoveryFailure.locked, fails: e.fails, lock: lock ?? const RecoveryLock()),
      RecoveryErrorKind.notFound => RecoveryResult.failed(RecoveryFailure.noPackage),
      RecoveryErrorKind.proofRejected => RecoveryResult.failed(RecoveryFailure.proofRejected),
      RecoveryErrorKind.offline => RecoveryResult.failed(RecoveryFailure.offline),
      RecoveryErrorKind.revoked => RecoveryResult.failed(RecoveryFailure.revoked),
      RecoveryErrorKind.unauthorized => RecoveryResult.failed(RecoveryFailure.unauthorized),
      RecoveryErrorKind.rateLimited => RecoveryResult.failed(RecoveryFailure.rateLimited, lock: lock),
      _ => RecoveryResult.failed(RecoveryFailure.server),
    };
  }

  /// Server-side state (exists, lock countdown) for the settings/restore UI.
  Future<RecoveryResult<RecoveryRemoteStatus>> status() async {
    try {
      return RecoveryResult.ok(await transport.recoveryStatus());
    } on RecoveryTransportException catch (e) {
      return _map(e);
    }
  }

  /// First PIN + object: wraps the master key held on this phone, uploads the
  /// package (with a fresh server secret) and stores the local verifier.
  Future<RecoveryResult<void>> setup({required String pin, required String object}) async {
    final bad = _checkInput(pin, object);
    if (bad != null) return RecoveryResult.failed(bad);
    final mk = await keyManager?.masterKeyBytes(userId);
    if (mk == null) return const RecoveryResult.failed(RecoveryFailure.noKey);

    final salt = _random.bytes(16);
    final secret = _random.bytes(32);
    final keys = await deriveRecoveryKeys(kdf, pin: pin, word: object, salt: salt, params: params);
    final blob = await wrapMasterKey(
      masterKey: mk,
      keys: keys,
      serverSecret: secret,
      userId: userId,
      params: params,
      nonce: _random.bytes(12),
    );
    try {
      await transport.putRecovery(
        RecoveryUpload(salt: salt, params: params.toJson(), authToken: keys.authToken, blob: blob, secret: secret, proof: await recoveryProof(mk)),
      );
    } on RecoveryTransportException catch (e) {
      return _map(e);
    }
    await _storeVerifier(pin, object);
    return const RecoveryResult.ok();
  }

  /// Change PIN / object from a phone that holds the key: same as [setup]
  /// (new salt, new S, replace proof); nothing is re-encrypted.
  Future<RecoveryResult<void>> change({required String newPin, required String newObject}) => setup(pin: newPin, object: newObject);

  /// New phone: PIN + object -> master key bytes (32). Wrong PIN and wrong
  /// object give the same [RecoveryFailure.wrongSecret].
  Future<RecoveryResult<Uint8List>> unlockOnNewPhone({required String pin, required String object}) async {
    final bad = _checkInput(pin, object);
    if (bad != null) return RecoveryResult.failed(bad);
    try {
      final pkgSalt = await _saltFor();
      final keys = await deriveRecoveryKeys(kdf, pin: pin, word: object, salt: pkgSalt.salt, params: pkgSalt.params);
      final pkg = await transport.unlock(keys.authToken);
      final p = RecoveryKdfParams.fromJson(pkg.params);
      var k = keys;
      if (!_sameBytes(pkg.salt, pkgSalt.salt) || p.canonical() != pkgSalt.params.canonical()) {
        // The package changed between the two calls: derive again.
        k = await deriveRecoveryKeys(kdf, pin: pin, word: object, salt: pkg.salt, params: p);
      }
      try {
        final mk = await unwrapMasterKey(blob: pkg.blob, keys: k, serverSecret: pkg.secret, userId: userId, params: p);
        return RecoveryResult.ok(mk);
      } on RecoveryCryptoException {
        return const RecoveryResult.failed(RecoveryFailure.corrupt);
      }
    } on RecoveryTransportException catch (e) {
      return _map(e);
    } on RecoveryCryptoException {
      return const RecoveryResult.failed(RecoveryFailure.corrupt);
    }
  }

  /// Salt + params of the stored package (public values).
  Future<({Uint8List salt, RecoveryKdfParams params})> _saltFor() async {
    final info = await transport.recoveryStatus();
    if (!info.exists) throw const RecoveryTransportException(RecoveryErrorKind.notFound);
    if (info.salt == null || info.params == null) throw const RecoveryTransportException(RecoveryErrorKind.server);
    return (salt: info.salt!, params: RecoveryKdfParams.fromJson(info.params));
  }

  /// New phone, whole path: PIN + object -> key -> the existing restore (the
  /// key-check item still decides, then the full pull runs).
  Future<RestoreWithPin> restoreOnNewPhone({
    required String pin,
    required String object,
    required VaultRestore restore,
    required Bip39 bip39,
    void Function(RestoreProgress p)? onProgress,
    bool includeMedia = true,
  }) async {
    final r = await unlockOnNewPhone(pin: pin, object: object);
    if (!r.ok) return RestoreWithPin(recovery: RecoveryResult.failed(r.failure!, fails: r.fails, lock: r.lock));
    final words = bip39.encode(r.value!);
    final res = await restore.run(words, onProgress: onProgress, includeMedia: includeMedia);
    if (res.ok) {
      // This phone can now also re-wrap later; keep a local verifier for practice.
      await _storeVerifier(pin, object);
    }
    return RestoreWithPin(restore: res);
  }

  /// Removes the package from the server (needs the key) and the verifier.
  Future<RecoveryResult<void>> remove() async {
    final mk = await keyManager?.masterKeyBytes(userId);
    if (mk == null) return const RecoveryResult.failed(RecoveryFailure.noKey);
    try {
      await transport.deleteRecovery(await recoveryProof(mk));
    } on RecoveryTransportException catch (e) {
      return _map(e);
    }
    await storage.delete(_verifierSlot(userId));
    return const RecoveryResult.ok();
  }

  // ---- local verifier (practice; never touches the server) ----

  Future<void> _storeVerifier(String pin, String object) async {
    final salt = _random.bytes(16);
    final hash = await kdf.derive(Uint8List.fromList(utf8.encode('verify|${pin.trim()}|${normalizeObjectWord(object)}')), salt, params);
    await storage.write(
      _verifierSlot(userId),
      Uint8List.fromList(utf8.encode(jsonEncode({'v': 1, 's': b64(salt), 'p': params.toJson(), 'h': b64(hash)}))),
    );
  }

  Future<bool> hasLocalVerifier() async => await storage.read(_verifierSlot(userId)) != null;

  /// True when PIN + object match what was set on this phone. No network.
  /// Bad input is simply false.
  Future<bool> checkLocal({required String pin, required String object}) async {
    if (_checkInput(pin, object) != null) return false;
    final raw = await storage.read(_verifierSlot(userId));
    if (raw == null) return false;
    try {
      final j = jsonDecode(utf8.decode(raw)) as Map;
      final p = RecoveryKdfParams.fromJson(j['p']);
      final h = await kdf.derive(Uint8List.fromList(utf8.encode('verify|${pin.trim()}|${normalizeObjectWord(object)}')), unb64(j['s'] as String), p);
      return constantTimeEquals(h, unb64(j['h'] as String));
    } catch (_) {
      return false;
    }
  }

  /// Forget the verifier (after "set a new PIN" is abandoned, sign-out ...).
  Future<void> clearLocal() => storage.delete(_verifierSlot(userId));
}

bool _sameBytes(List<int> a, List<int> b) => constantTimeEquals(a, b);

// --------------------------------------------------------------- practice

class PracticeState {
  const PracticeState({this.successes = 0, this.nextDueMs, this.snoozedUntilMs, this.wrongStreak = 0, this.lastSuccessMs});
  final int successes, wrongStreak;
  final int? nextDueMs, snoozedUntilMs, lastSuccessMs;

  Map<String, Object?> toJson() => {
    's': successes,
    'w': wrongStreak,
    'd': nextDueMs,
    'z': snoozedUntilMs,
    'l': lastSuccessMs,
  };
  static PracticeState fromJson(Map j) => PracticeState(
    successes: (j['s'] as num?)?.toInt() ?? 0,
    wrongStreak: (j['w'] as num?)?.toInt() ?? 0,
    nextDueMs: (j['d'] as num?)?.toInt(),
    snoozedUntilMs: (j['z'] as num?)?.toInt(),
    lastSuccessMs: (j['l'] as num?)?.toInt(),
  );
}

/// Counters only: no PIN, no object, no key. Safe for the app preferences.
abstract class PracticeStore {
  Future<PracticeState?> read(String userId);
  Future<void> write(String userId, PracticeState s);
  Future<void> delete(String userId);
}

class MemoryPracticeStore implements PracticeStore {
  final Map<String, PracticeState> data = {};
  @override
  Future<PracticeState?> read(String userId) async => data[userId];
  @override
  Future<void> write(String userId, PracticeState s) async => data[userId] = s;
  @override
  Future<void> delete(String userId) async => data.remove(userId);
}

enum PracticeOutcome {
  success,
  wrong,

  /// Third wrong try in a row: offer "Set a new PIN and object" (the old
  /// values are never shown).
  wrongOfferReset,
  invalidInput,
  notSetUp,
}

/// When to ask the user to practise, and checking the answer locally.
/// Weekly for the first [weeklyCount] successful practices, then monthly;
/// "Not now" snoozes a day; 3 wrong tries in a row offer a reset.
class PinPractice {
  PinPractice({
    required this.userId,
    required this.service,
    required this.store,
    Clock? clock,
    this.weeklyCount = 4,
    this.maxWrong = 3,
    this.firstDue = const Duration(days: 7),
    this.weekly = const Duration(days: 7),
    this.monthly = const Duration(days: 30),
    this.snooze = const Duration(days: 1),
  }) : _now = clock ?? systemClock;

  final String userId;
  final RecoveryService service;
  final PracticeStore store;
  final Clock _now;
  final int weeklyCount, maxWrong;
  final Duration firstDue, weekly, monthly, snooze;

  int _ms(DateTime d) => d.millisecondsSinceEpoch;

  Future<PracticeState> state() async => await store.read(userId) ?? const PracticeState();

  /// Call once after a PIN + object was set (setup or change): the schedule
  /// restarts at weekly.
  Future<void> started() async {
    await store.write(userId, PracticeState(nextDueMs: _ms(_now().add(firstDue))));
  }

  Future<void> stop() => store.delete(userId);

  Future<DateTime?> dueAt() async {
    final s = await state();
    if (s.nextDueMs == null) return null;
    final due = s.nextDueMs!;
    final z = s.snoozedUntilMs ?? 0;
    return DateTime.fromMillisecondsSinceEpoch(due > z ? due : z, isUtc: true);
  }

  Future<bool> isDue() async {
    final d = await dueAt();
    return d != null && !_now().isBefore(d);
  }

  /// "Not now": hide the card for a day.
  Future<void> snoozeOneDay() async {
    final s = await state();
    await store.write(
      userId,
      PracticeState(
        successes: s.successes,
        nextDueMs: s.nextDueMs,
        snoozedUntilMs: _ms(_now().add(snooze)),
        wrongStreak: s.wrongStreak,
        lastSuccessMs: s.lastSuccessMs,
      ),
    );
  }

  /// True after [maxWrong] wrong tries in a row until a success or a reset.
  Future<bool> offerReset() async => (await state()).wrongStreak >= maxWrong;

  Future<PracticeOutcome> attempt({required String pin, required String object}) async {
    final s = await state();
    if (s.nextDueMs == null && !await service.hasLocalVerifier()) return PracticeOutcome.notSetUp;
    if (!isValidPin(pin) || service.objects.find(object) == null) return PracticeOutcome.invalidInput;
    final ok = await service.checkLocal(pin: pin, object: object);
    final now = _now();
    if (ok) {
      final n = s.successes + 1;
      final next = n < weeklyCount ? weekly : monthly;
      await store.write(userId, PracticeState(successes: n, nextDueMs: _ms(now.add(next)), lastSuccessMs: _ms(now)));
      return PracticeOutcome.success;
    }
    final w = s.wrongStreak + 1;
    await store.write(
      userId,
      PracticeState(successes: s.successes, nextDueMs: s.nextDueMs, snoozedUntilMs: s.snoozedUntilMs, wrongStreak: w, lastSuccessMs: s.lastSuccessMs),
    );
    return w >= maxWrong ? PracticeOutcome.wrongOfferReset : PracticeOutcome.wrong;
  }
}

/// Debug helper for tests/benchmarks.
int randomPinForTests(Random r) => 100000 + r.nextInt(900000);
