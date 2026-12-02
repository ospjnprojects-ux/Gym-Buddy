// The Android half of the encrypted backup, seen from Dart: the 'gymbuddy/vault'
// MethodChannel (VaultKeys.kt). Tests replace [VaultNative.instance] with
// [FakeVaultNative]; nothing here holds key material longer than one call.
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../checkin_model.dart' show MediaRef;
import '../media_store.dart';
import '../vault/key_storage.dart';
import '../vault/vault_sync.dart';

const vaultChannel = MethodChannel('gymbuddy/vault');

/// Everything native the backup UI needs, behind one replaceable object.
abstract class VaultNative {
  static VaultNative instance = ChannelVaultNative();

  KeyStorage get keyStorage;
  VaultEnv get env;

  /// Blocks screenshots / screen recording / recents preview (FLAG_SECURE).
  Future<void> secureScreen(bool on);

  /// The low-priority ongoing "GymBuddy is backing up (encrypted)" notification.
  Future<void> backupNotification(bool show);

  /// The phone's model ("Pixel 8") for the Devices list.
  Future<String> deviceName();

  /// False on Android older than 6 (no AndroidKeyStore AES).
  Future<bool> keySupported();
}

class ChannelVaultNative implements VaultNative {
  @override
  final KeyStorage keyStorage = const AndroidKeyStorage();
  @override
  final VaultEnv env = const AndroidVaultEnv();

  @override
  Future<void> secureScreen(bool on) async {
    try {
      await vaultChannel.invokeMethod<void>('secureScreen', on);
    } on MissingPluginException {
      // desktop / tests: nothing to protect
    } on PlatformException {
      // best effort
    }
  }

  @override
  Future<void> backupNotification(bool show) async {
    try {
      await vaultChannel.invokeMethod<void>('backupNotification', show);
    } on MissingPluginException {
      // no notification off Android
    } on PlatformException {
      // notifications blocked: the in-app indicator still shows the send
    }
  }

  @override
  Future<String> deviceName() async {
    try {
      final n = await vaultChannel.invokeMethod<String>('deviceName');
      if (n != null && n.trim().isNotEmpty) return n.trim();
    } on MissingPluginException {
      // fall through
    } on PlatformException {
      // fall through
    }
    return Platform.isAndroid ? 'Android phone' : 'This device';
  }

  @override
  Future<bool> keySupported() async {
    try {
      return await vaultChannel.invokeMethod<bool>('keySupported') ?? false;
    } on MissingPluginException {
      return false;
    }
  }
}

/// The master key wrapped by a non-exportable AndroidKeyStore key (VaultKeys.kt).
/// Errors carry only the exception type, never bytes.
class AndroidKeyStorage implements KeyStorage {
  const AndroidKeyStorage();

  @override
  Future<Uint8List?> read(String slot) => vaultChannel.invokeMethod<Uint8List>('keyRead', {'slot': slot});

  @override
  Future<void> write(String slot, Uint8List bytes) =>
      vaultChannel.invokeMethod<void>('keyWrite', {'slot': slot, 'bytes': bytes});

  @override
  Future<void> delete(String slot) => vaultChannel.invokeMethod<void>('keyDelete', {'slot': slot});
}

class AndroidVaultEnv implements VaultEnv {
  const AndroidVaultEnv();

  Future<bool> _ask(String m) async {
    try {
      return await vaultChannel.invokeMethod<bool>(m) ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Unknown = not on Wi-Fi (media waits rather than using mobile data).
  @override
  Future<bool> onWifi() => _ask('onWifi');

  @override
  Future<bool> charging() => _ask('charging');
}

/// Test double: memory key storage, settable env, records the native calls.
class FakeVaultNative implements VaultNative {
  @override
  final MemoryKeyStorage keyStorage = MemoryKeyStorage();
  @override
  final FakeVaultEnv env = FakeVaultEnv();
  final List<String> calls = [];
  bool secure = false, notification = false, supported = true;
  String name = 'Pixel Test';

  @override
  Future<void> secureScreen(bool on) async {
    secure = on;
    calls.add('secure:$on');
  }

  @override
  Future<void> backupNotification(bool show) async {
    notification = show;
    calls.add('notification:$show');
  }

  @override
  Future<String> deviceName() async => name;

  @override
  Future<bool> keySupported() async => supported;
}

/// The phone's private media files (MediaStore) as the backup sees them.
class StoreMediaFiles implements VaultMediaFiles {
  const StoreMediaFiles();

  @override
  Future<List<LocalMedia>> list() async {
    final out = <LocalMedia>[];
    for (final r in await MediaStore.instance.rows()) {
      final row = MediaRow.fromRow(r);
      if (row.state == mediaDelete || row.state == mediaGone || row.state == mediaFailed) continue;
      final f = await MediaStore.instance.fileFor(row.ref);
      if (!f.existsSync()) continue;
      out.add(
        LocalMedia(
          id: row.ref.id,
          kind: row.ref.kind,
          mime: row.ref.mime,
          bytes: await f.length(),
          createdAt: row.ref.createdAt,
        ),
      );
    }
    return out;
  }

  @override
  Stream<List<int>> read(String id) async* {
    final row = await MediaStore.instance.row(id);
    if (row == null) throw const FileSystemException('media row missing');
    yield* (await MediaStore.instance.fileFor(row.ref)).openRead();
  }

  @override
  Future<void> write(LocalMedia meta, Stream<List<int>> plain) async {
    final ref = MediaRef(id: meta.id, kind: meta.kind, mime: meta.mime.isEmpty ? null : meta.mime, bytes: meta.bytes, createdAt: meta.createdAt.isEmpty ? null : meta.createdAt);
    final dst = await MediaStore.instance.fileFor(ref);
    final tmp = File('${dst.path}.part');
    final sink = tmp.openWrite();
    try {
      await sink.addStream(plain);
      await sink.close();
    } catch (_) {
      await sink.close().catchError((_) {});
      if (tmp.existsSync()) await tmp.delete();
      rethrow;
    }
    await tmp.rename(dst.path);
    if (await MediaStore.instance.row(meta.id) == null) {
      await MediaStore.instance.put(MediaRow(ref, state: mediaLocal).toRow());
    }
  }
}
