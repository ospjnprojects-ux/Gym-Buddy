// Master key lifecycle: generate on the phone, show as 24 words, confirm with
// a quiz, store through [KeyStorage]. The key and the phrase are never logged,
// never put in prefs or the database.
import 'dart:typed_data';

import 'bip39.dart';
import 'crypto.dart';
import 'key_storage.dart';

String _slot(String userId) => 'vault_master_$userId';

/// A freshly generated key that is NOT stored yet: it lives in memory only
/// while the phrase screen and the quiz are shown.
class PendingKey {
  PendingKey._(this._mk, this.words);
  final Uint8List _mk;

  /// The 24 words to show once.
  final List<String> words;

  /// Picks [count] distinct random word positions (0-based, sorted) to re-enter.
  QuizChallenge quiz(VaultRandom random, {int count = 3}) {
    final picked = <int>{};
    while (picked.length < count) {
      picked.add(random.nextInt(words.length));
    }
    return QuizChallenge._(words, (picked.toList()..sort()));
  }
}

class QuizChallenge {
  QuizChallenge._(this._words, this.positions);
  final List<String> _words;

  /// 0-based positions to ask for ("word 4, word 11, word 19" in the UI).
  final List<int> positions;

  /// [answers] are in the same order as [positions]; case/space tolerant.
  bool check(List<String> answers) {
    if (answers.length != positions.length) return false;
    for (var i = 0; i < positions.length; i++) {
      if (answers[i].trim().toLowerCase() != _words[positions[i]]) return false;
    }
    return true;
  }
}

class KeyManager {
  KeyManager({required this.storage, required this.bip39, VaultRandom? random})
    : _random = random ?? VaultRandom();

  final KeyStorage storage;
  final Bip39 bip39;
  final VaultRandom _random;

  /// Step 1 of setup: 32 random bytes from the OS CSPRNG and their 24 words.
  PendingKey generate() {
    final mk = _random.bytes(32);
    return PendingKey._(mk, bip39.encode(mk));
  }

  /// Step 2, only after the quiz passed: store the key on the phone.
  Future<void> activate(String userId, PendingKey key) => storage.write(_slot(userId), key._mk);

  /// Restore: typed words -> key, stored. Throws [PhraseException] on typos.
  /// (Whether it is the RIGHT phrase for this account is decided by the
  /// key-check item, see restore.dart; call [forget] when that fails.)
  Future<void> storeFromPhrase(String userId, List<String> words) async =>
      storage.write(_slot(userId), bip39.decode(words));

  /// Decodes without storing (checksum test while the user types).
  Uint8List decodeOnly(List<String> words) => bip39.decode(words);

  /// The raw 32-byte master key, ONLY for wrapping it into the recovery
  /// package (recovery.dart). Never log it, never put it in prefs or the DB.
  Future<Uint8List?> masterKeyBytes(String userId) => storage.read(_slot(userId));

  Future<bool> hasKey(String userId) async => await storage.read(_slot(userId)) != null;

  /// The sub-keys, or null when this phone has no key for [userId].
  Future<VaultKeys?> load(String userId) async {
    final mk = await storage.read(_slot(userId));
    return mk == null ? null : VaultKeys.derive(mk);
  }

  /// The words again, for the optional "save as file / QR" export the user
  /// asked for. The UI must show a warning and keep it out of logs.
  Future<List<String>?> exportPhrase(String userId) async {
    final mk = await storage.read(_slot(userId));
    return mk == null ? null : bip39.encode(mk);
  }

  Future<void> forget(String userId) => storage.delete(_slot(userId));
}
