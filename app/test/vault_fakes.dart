// Shared fakes for the backup UI tests (0.13.0): a VaultHolder on a private
// database with the in-memory transport, key storage and native side.
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/db.dart';
import 'package:gymbuddy/vault/bip39.dart';
import 'package:gymbuddy/vault/crypto.dart';
import 'package:gymbuddy/vault/recovery.dart';
import 'package:gymbuddy/vault/transport.dart';
import 'package:gymbuddy/vault_ui/vault_holder.dart';
import 'package:gymbuddy/vault_ui/vault_native.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'recovery_fakes.dart';

const uiMarker = 'QUOKKA-READABLE-7319';

Bip39? _bip;
Bip39 testBip() => _bip ??= Bip39.fromText(File('assets/vault/bip39_english.txt').readAsStringSync());

/// A fixed, valid 24-word phrase (32 bytes of 0x2a) so goldens are stable.
List<String> fixedWords() => testBip().encode(List.filled(32, 42));

/// A different valid phrase (wrong key for [fixedWords]' vault).
List<String> otherWords() => testBip().encode(List.filled(32, 7));

ObjectList? _objects;

/// The real 703 objects, read from the asset file.
ObjectList testObjects() => _objects ??= ObjectList.fromJson(File('assets/vault/objects.json').readAsStringSync());

class HolderRig {
  HolderRig(this.holder, this.db, this.server, this.native, this.delays, this.recovery, this.kdf, this.practice);
  final VaultHolder holder;
  final Database db;
  final FakeVaultTransport server;
  final FakeVaultNative native;
  final List<Duration> delays;

  /// PIN + object recovery (0.13.1): the fake server, the fast test KDF and
  /// the practice counters of this phone.
  final FakeRecoveryServer recovery;
  final FastTestKdf kdf;
  final MemoryPracticeStore practice;

  Future<void> seed({String user = 'u1'}) async {
    await db.insert('workouts', {
      'user_id': user, 'id': 'w1', 'name': 'Push day $uiMarker', 'date': '2026-10-20', 'day': 'Tue',
      'updated_at': '2026-10-20T10:00:00Z', 'dirty': 1,
    });
    await db.insert('workouts', {
      'user_id': user, 'id': 'w2', 'name': 'Legs', 'date': '2026-10-21', 'day': 'Wed',
      'updated_at': '2026-10-21T10:00:00Z', 'dirty': 1,
    });
    await db.insert('notes', {
      'user_id': user, 'id': 'n1', 'title': 'Shoulder', 'body': 'Easy on the press $uiMarker',
      'updated_at': '2026-10-05T10:00:00Z', 'deleted': 0, 'dirty': 1,
    });
    await db.insert('routines', {'user_id': user, 'id': 'r1', 'name': 'Upper body', 'updated_at': '2026-10-01T10:00:00Z'});
  }

  /// Stores the fixed key and turns backup on (as the wizard does).
  Future<void> enable({bool media = false}) async {
    final s = (await holder.sync())!;
    await s.keyManager.storeFromPhrase(s.userId, fixedWords());
    await s.enable(media: media);
  }
}

var _n = 0;
Directory? _tmp;

/// [clock] fixes the activity-log times; [seedRandom] the nonces.
Future<HolderRig> makeRig({
  String user = 'u1',
  FakeVaultTransport? server,
  DateTime Function()? clock,
  int seedRandom = 5,
  Duration notifyAfter = const Duration(seconds: 5),
  FakeRecoveryServer? recovery,
  Future<Duration> Function()? kdfBenchmark,
}) async {
  databaseFactory = databaseFactoryFfi;
  _tmp ??= Directory.systemTemp.createTempSync('gb_vault_ui_');
  final db = await openGymDb('${_tmp!.path}${Platform.pathSeparator}h${_n++}.db');
  final t = server ?? FakeVaultTransport(host: 'gym.example.net');
  final native = FakeVaultNative();
  final delays = <Duration>[];
  Scope.uid = user;
  final rec = recovery ?? FakeRecoveryServer(clock ?? () => DateTime.now().toUtc());
  final kdf = FastTestKdf();
  final practice = MemoryPracticeStore();
  final h = VaultHolder(
    transport: () => t,
    database: () async => db,
    native: native,
    bip39: () async => testBip(),
    random: VaultRandom(Random(seedRandom)),
    delay: (d) async => delays.add(d),
    clock: clock,
    notifyAfter: notifyAfter,
    recoveryTransport: () => rec,
    objects: () async => testObjects(),
    kdf: kdf,
    recoveryParams: tinyParams,
    practiceStore: practice,
    kdfBenchmark: kdfBenchmark ?? () async => const Duration(milliseconds: 1400),
  );
  VaultHolder.current = h;
  return HolderRig(h, db, t, native, delays, rec, kdf, practice);
}

/// Taps [pin] on the custom number pad.
Future<void> typePin(WidgetTester t, String pin) async {
  for (final d in pin.split('')) {
    await t.tap(find.byKey(ValueKey('pin-key-$d')));
    await t.pump();
  }
}

/// The object word shown on the object card.
String shownObject(WidgetTester t) => t.widget<Text>(find.byKey(const ValueKey('object-word'))).data!;

/// A valid object that is not [word] (for a wrong try).
String otherObject(String word) => testObjects().objects.firstWhere((o) => o.word != word).word;

/// Goes through "Choose your PIN" (+ practice) of the setup wizard, from the
/// PIN step to the Turn on step. Returns the object word.
Future<String> chooseAndPractise(WidgetTester t, String pin) async {
  final word = shownObject(t);
  await typePin(t, pin);
  await typePin(t, pin);
  expect(find.byKey(const ValueKey('recovery-warning')), findsOneWidget);
  await t.tap(find.byKey(const ValueKey('pin-done-next')));
  await t.pump();
  await typePin(t, pin);
  await t.enterText(find.byKey(const ValueKey('object-field')), word);
  await t.pump();
  await t.tap(find.byKey(const ValueKey('entry-submit')));
  await t.pump();
  await t.pump();
  await t.pump();
  expect(find.byKey(const ValueKey('practice-success')), findsOneWidget);
  await t.tap(find.byKey(const ValueKey('setup-next')));
  await t.pump();
  return word;
}

/// A transport whose putItems waits for [gate] (to watch the "sending" state).
class GatedTransport extends FakeVaultTransport {
  GatedTransport() : super(host: 'gym.example.net');
  Completer<void> gate = Completer<void>();
  final entered = Completer<void>();

  @override
  Future<PutResult> putItems(List<VaultBlob> list) async {
    if (!entered.isCompleted) entered.complete();
    await gate.future;
    return super.putItems(list);
  }
}
