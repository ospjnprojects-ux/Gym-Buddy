// Where the master key lives on the phone. The real implementation (0.13.0
// Kotlin phase) wraps the bytes with a non-exportable Android Keystore key
// through a MethodChannel; this file only defines the contract and a fake.
import 'dart:typed_data';

abstract class KeyStorage {
  /// The stored bytes of [slot], or null when nothing is stored.
  Future<Uint8List?> read(String slot);

  /// Stores (replaces) [bytes] under [slot], protected at rest.
  Future<void> write(String slot, Uint8List bytes);

  Future<void> delete(String slot);
}

/// Test double: bytes in memory only, with an inspection hook for audit tests.
class MemoryKeyStorage implements KeyStorage {
  final Map<String, Uint8List> _slots = {};
  int writes = 0;

  @override
  Future<Uint8List?> read(String slot) async {
    final v = _slots[slot];
    return v == null ? null : Uint8List.fromList(v);
  }

  @override
  Future<void> write(String slot, Uint8List bytes) async {
    writes++;
    _slots[slot] = Uint8List.fromList(bytes);
  }

  @override
  Future<void> delete(String slot) async => _slots.remove(slot);

  /// Test only.
  Map<String, Uint8List> get snapshot => {for (final e in _slots.entries) e.key: Uint8List.fromList(e.value)};
}
