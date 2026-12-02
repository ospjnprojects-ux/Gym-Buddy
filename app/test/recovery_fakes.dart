// Fake recovery server (ADDENDUM Z2) + a fast test KDF. The fake follows the
// real server's contract: stores only SHA-256(authToken), releases S for the
// right token, escalating lockout, proof to replace.
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:gymbuddy/vault/crypto.dart';
import 'package:gymbuddy/vault/recovery.dart';

/// Stand-in for Argon2id in the fast tests: HKDF(secret, salt) to 64 bytes.
/// (The independent Python KAT in recovery_test mirrors it.)
class FastTestKdf implements RecoveryKdf {
  int calls = 0;
  @override
  Future<Uint8List> derive(Uint8List secret, Uint8List salt, RecoveryKdfParams params) {
    calls++;
    return hkdfSha256(ikm: secret, salt: salt, info: utf8.encode('test-kdf'), length: 64);
  }
}

const tinyParams = RecoveryKdfParams(memoryKiB: 8, iterations: 1);

class FakeRecoveryServer implements RecoveryTransport {
  FakeRecoveryServer(this.now);
  DateTime Function() now;

  // stored state
  Uint8List? authHash, salt, blob, secret, proofHash;
  Map<String, Object?>? params;
  int version = 0, fails = 0;
  DateTime? lockedUntil;
  bool permanent = false;

  /// Everything a network observer / the server disk would see.
  final List<Uint8List> wire = [];
  final List<String> calls = [];
  RecoveryTransportException? failNext;

  void adminUnlock() {
    fails = 0;
    lockedUntil = null;
    permanent = false;
  }

  Uint8List _h(List<int> b) => Uint8List.fromList(c.sha256.convert(b).bytes);

  void _in() {
    final f = failNext;
    if (f != null) {
      failNext = null;
      throw f;
    }
  }

  @override
  Future<int> putRecovery(RecoveryUpload u) async {
    calls.add('put');
    wire.addAll([u.salt, u.authToken, u.blob, u.secret, u.proof, utf8.encode(jsonEncode(u.params))].map(Uint8List.fromList));
    _in();
    if (authHash != null && !constantTimeEquals(proofHash!, _h(u.proof))) {
      throw const RecoveryTransportException(RecoveryErrorKind.proofRejected, status: 403);
    }
    authHash = _h(u.authToken);
    salt = u.salt;
    blob = u.blob;
    secret = u.secret;
    params = u.params;
    proofHash ??= _h(u.proof);
    fails = 0;
    lockedUntil = null;
    permanent = false;
    return ++version;
  }

  @override
  Future<RecoveryPackage> unlock(Uint8List authToken) async {
    calls.add('unlock');
    wire.add(authToken);
    _in();
    if (authHash == null) throw const RecoveryTransportException(RecoveryErrorKind.notFound, status: 404);
    final t = now();
    if (permanent) throw RecoveryTransportException(RecoveryErrorKind.locked, fails: fails, permanent: true, status: 429);
    if (lockedUntil != null && t.isBefore(lockedUntil!)) {
      throw RecoveryTransportException(RecoveryErrorKind.locked, fails: fails, retryAfter: lockedUntil!.difference(t), status: 429);
    }
    if (!constantTimeEquals(authHash!, _h(authToken))) {
      fails++;
      const ladder = {5: 60, 7: 600, 9: 3600, 12: 86400};
      Duration? wait;
      if (fails >= 20) {
        permanent = true;
      } else if (ladder.containsKey(fails)) {
        wait = Duration(seconds: ladder[fails]!);
        lockedUntil = t.add(wait);
      }
      throw RecoveryTransportException(RecoveryErrorKind.wrongPin, fails: fails, retryAfter: wait, permanent: permanent, status: 401);
    }
    fails = 0;
    return RecoveryPackage(salt: salt!, params: params!, blob: blob!, secret: secret!, version: version);
  }

  @override
  Future<RecoveryRemoteStatus> recoveryStatus() async {
    calls.add('status');
    _in();
    return RecoveryRemoteStatus(exists: authHash != null, version: version, fails: fails, permanent: permanent, salt: salt, params: params);
  }

  @override
  Future<void> deleteRecovery(Uint8List proof) async {
    calls.add('delete');
    _in();
    if (authHash == null) throw const RecoveryTransportException(RecoveryErrorKind.notFound, status: 404);
    if (!constantTimeEquals(proofHash!, _h(proof))) {
      throw const RecoveryTransportException(RecoveryErrorKind.proofRejected, status: 403);
    }
    authHash = salt = blob = secret = proofHash = params = null;
  }
}
