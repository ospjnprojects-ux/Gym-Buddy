// ADDENDUM C2 item 6: where the panel keeps its sign-in.
// The device token is stored ONLY encrypted with Windows DPAPI for the current Windows user
// (CryptProtectData through dart:ffi, no extra plugin): another Windows user, or the file copied to another
// PC, cannot read it. If DPAPI fails, nothing is written and the panel simply asks to sign in next time.
// Passwords are never stored. The server address history is a separate plain file with no secrets.
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'control_api.dart';

/// Where the panel keeps its own small files: %LOCALAPPDATA%\GymBuddy\ControlPanel (never the server's data folder).
String panelDataDir([Map<String, String>? env]) {
  final e = env ?? Platform.environment;
  final base = (e['LOCALAPPDATA'] ?? '').trim().isNotEmpty
      ? e['LOCALAPPDATA']!.trim()
      : '${e['USERPROFILE'] ?? Directory.systemTemp.path}\\AppData\\Local';
  return '$base\\GymBuddy\\ControlPanel';
}

enum ServerKind { thisPc, remote }

/// One signed-in panel. Everything in here is kept protected together; [token] is the secret part.
class StoredSession {
  final ServerKind kind;
  final String baseUrl, token, deviceId, operator, device;
  final ControlLevel level;
  const StoredSession({
    required this.kind,
    required this.baseUrl,
    required this.token,
    this.deviceId = '',
    this.operator = '',
    this.device = '',
    this.level = ControlLevel.watch,
  });

  Map<String, dynamic> toJson() => {
    'v': 1,
    'kind': kind == ServerKind.thisPc ? 'this_pc' : 'remote',
    'base_url': baseUrl,
    'token': token,
    'device_id': deviceId,
    'operator': operator,
    'device': device,
    'level': level.name,
  };

  static StoredSession? fromJson(Object? j) {
    if (j is! Map) return null;
    final token = '${j['token'] ?? ''}', url = '${j['base_url'] ?? ''}';
    if (token.isEmpty || url.isEmpty) return null;
    return StoredSession(
      kind: j['kind'] == 'this_pc' ? ServerKind.thisPc : ServerKind.remote,
      baseUrl: url,
      token: token,
      deviceId: '${j['device_id'] ?? ''}',
      operator: '${j['operator'] ?? ''}',
      device: '${j['device'] ?? ''}',
      level: parseLevel(j['level']) ?? ControlLevel.watch,
    );
  }

  StoredSession withLevel(ControlLevel l, {String? operator, String? device}) => StoredSession(
    kind: kind,
    baseUrl: baseUrl,
    token: token,
    deviceId: deviceId,
    operator: operator ?? this.operator,
    device: device ?? this.device,
    level: l,
  );

  /// Never prints the token.
  @override
  String toString() => 'StoredSession(${kind.name}, $baseUrl, $operator, ${level.name})';
}

abstract class SessionStore {
  Future<StoredSession?> load();

  /// false = it could not be stored protected (nothing was written; sign in again next time).
  Future<bool> save(StoredSession s);
  Future<void> clear();

  /// One plain sentence for the Access tab: how the sign-in is kept.
  String get description;
}

class MemorySessionStore implements SessionStore {
  StoredSession? stored;
  bool failSave;
  int saves = 0, clears = 0;
  MemorySessionStore({this.stored, this.failSave = false});
  @override
  Future<StoredSession?> load() async => stored;
  @override
  Future<bool> save(StoredSession s) async {
    saves++;
    if (failSave) return false;
    stored = s;
    return true;
  }

  @override
  Future<void> clear() async {
    clears++;
    stored = null;
  }

  @override
  String get description => 'Kept in memory only (test).';
}

// ------------------------------------------------------------------- DPAPI
final class _Blob extends Struct {
  @Uint32()
  external int cbData;
  external Pointer<Uint8> pbData;
}

typedef _CryptN =
    Int32 Function(Pointer<_Blob>, Pointer<Void>, Pointer<_Blob>, Pointer<Void>, Pointer<Void>, Uint32, Pointer<_Blob>);
typedef _CryptD = int Function(Pointer<_Blob>, Pointer<Void>, Pointer<_Blob>, Pointer<Void>, Pointer<Void>, int, Pointer<_Blob>);

/// Windows Data Protection API for the current user, through dart:ffi only (crypt32 + kernel32).
class Dpapi {
  static const _uiForbidden = 0x1; // CRYPTPROTECT_UI_FORBIDDEN: never show a prompt
  static const _lptr = 0x40; // LMEM_ZEROINIT (fixed memory)
  static final _entropy = utf8.encode('GymBuddy control panel session v1');

  static bool get available => Platform.isWindows;

  static final DynamicLibrary _crypt32 = DynamicLibrary.open('crypt32.dll');
  static final DynamicLibrary _kernel32 = DynamicLibrary.open('kernel32.dll');
  static final _protect = _crypt32.lookupFunction<_CryptN, _CryptD>('CryptProtectData');
  static final _unprotect = _crypt32.lookupFunction<_CryptN, _CryptD>('CryptUnprotectData');
  static final _localAlloc = _kernel32
      .lookupFunction<Pointer<Void> Function(Uint32, IntPtr), Pointer<Void> Function(int, int)>('LocalAlloc');
  static final _localFree = _kernel32
      .lookupFunction<Pointer<Void> Function(Pointer<Void>), Pointer<Void> Function(Pointer<Void>)>('LocalFree');

  static Pointer<Uint8> _bytes(List<int> b) {
    final p = _localAlloc(_lptr, b.isEmpty ? 1 : b.length).cast<Uint8>();
    if (p == nullptr) throw StateError('out of memory');
    p.asTypedList(b.isEmpty ? 1 : b.length).setAll(0, b);
    return p;
  }

  static Pointer<_Blob> _blob(Pointer<Uint8> data, int n) {
    final p = _localAlloc(_lptr, sizeOf<_Blob>()).cast<_Blob>();
    if (p == nullptr) throw StateError('out of memory');
    p.ref
      ..cbData = n
      ..pbData = data;
    return p;
  }

  static Uint8List _run(_CryptD fn, List<int> input) {
    final inData = _bytes(input), entData = _bytes(_entropy);
    final inBlob = _blob(inData, input.length), entBlob = _blob(entData, _entropy.length);
    final outBlob = _blob(nullptr, 0);
    try {
      final ok = fn(inBlob, nullptr, entBlob, nullptr, nullptr, _uiForbidden, outBlob);
      if (ok == 0 || outBlob.ref.pbData == nullptr) throw StateError('DPAPI refused');
      final out = Uint8List.fromList(outBlob.ref.pbData.asTypedList(outBlob.ref.cbData));
      outBlob.ref.pbData.asTypedList(outBlob.ref.cbData).fillRange(0, outBlob.ref.cbData, 0);
      _localFree(outBlob.ref.pbData.cast());
      return out;
    } finally {
      inData.asTypedList(input.isEmpty ? 1 : input.length).fillRange(0, input.isEmpty ? 1 : input.length, 0);
      for (final p in [inData.cast<Void>(), entData.cast<Void>(), inBlob.cast<Void>(), entBlob.cast<Void>(), outBlob.cast<Void>()]) {
        _localFree(p);
      }
    }
  }

  static Uint8List protect(List<int> plain) => _run(_protect, plain);
  static Uint8List unprotect(List<int> sealed) => _run(_unprotect, sealed);
}

/// The real store: session.dat = DPAPI(current Windows user) of the session JSON.
class DpapiSessionStore implements SessionStore {
  final String path;
  DpapiSessionStore(this.path);
  factory DpapiSessionStore.standard() => DpapiSessionStore('${panelDataDir()}\\session.dat');

  @override
  String get description =>
      'The sign-in is kept encrypted for your Windows user only (Windows Data Protection) in $path. '
      'Your password is never stored. Sign out deletes it.';

  @override
  Future<StoredSession?> load() async {
    try {
      final f = File(path);
      if (!f.existsSync()) return null;
      final plain = Dpapi.unprotect(await f.readAsBytes());
      return StoredSession.fromJson(jsonDecode(utf8.decode(plain)));
    } catch (_) {
      return null; // unreadable (another user, another PC, damaged): sign in again
    }
  }

  @override
  Future<bool> save(StoredSession s) async {
    if (!Dpapi.available) return false;
    try {
      final sealed = Dpapi.protect(utf8.encode(jsonEncode(s.toJson())));
      final f = File(path);
      await f.parent.create(recursive: true);
      final tmp = File('$path.tmp');
      await tmp.writeAsBytes(sealed, flush: true);
      if (f.existsSync()) await f.delete();
      await tmp.rename(path);
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> clear() async {
    for (final p in [path, '$path.tmp']) {
      try {
        final f = File(p);
        if (f.existsSync()) await f.delete();
      } catch (_) {}
    }
  }
}

// ----------------------------------------------------------------- history
/// Server addresses used before (newest first). No secrets in here.
abstract class HistoryStore {
  Future<List<String>> load();
  Future<void> save(List<String> addresses);
}

class MemoryHistoryStore implements HistoryStore {
  List<String> items;
  MemoryHistoryStore([List<String>? items]) : items = [...?items];
  @override
  Future<List<String>> load() async => [...items];
  @override
  Future<void> save(List<String> addresses) async => items = [...addresses];
}

class FileHistoryStore implements HistoryStore {
  final String path;
  FileHistoryStore(this.path);
  factory FileHistoryStore.standard() => FileHistoryStore('${panelDataDir()}\\servers.json');

  @override
  Future<List<String>> load() async {
    try {
      final j = jsonDecode(await File(path).readAsString());
      final l = j is Map ? j['history'] : null;
      return l is List ? l.map((e) => '$e').where((e) => e.isNotEmpty).toList() : [];
    } catch (_) {
      return [];
    }
  }

  @override
  Future<void> save(List<String> addresses) async {
    try {
      await File(path).parent.create(recursive: true);
      await File(path).writeAsString(jsonEncode({'history': addresses}));
    } catch (_) {
      // history is a convenience only
    }
  }
}

/// Newest first, no duplicates, at most [max].
List<String> pushHistory(List<String> history, String address, {int max = 8}) =>
    [address, ...history.where((h) => h != address)].take(max).toList();
