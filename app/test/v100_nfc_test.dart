// 0.10.0 NFC service layer (ADDENDUM T, phase 1): UID rules, availability,
// pairing, router outcomes, check-in -> current location, at_gym by check-in
// window, DB migration, cold-start queueing until unlock. Everything uses the
// fake service; no clocks or fixed sleeps (polling helpers only).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/db.dart';
import 'package:gymbuddy/gym.dart';
import 'package:gymbuddy/haptics.dart';
import 'package:gymbuddy/machine.dart';
import 'package:gymbuddy/nfc_router.dart';
import 'package:gymbuddy/nfc_service.dart';
import 'package:gymbuddy/nfc_store.dart';
import 'package:gymbuddy/sync_permissions.dart';
import 'package:gymbuddy/workout_model.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Polls (real time) until [done], failing after [timeout].
Future<void> until(bool Function() done, {Duration timeout = const Duration(seconds: 20)}) async {
  final start = DateTime.now();
  while (!done()) {
    if (DateTime.now().difference(start) > timeout) fail('condition not reached in $timeout');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

class _Rec extends Haptics {
  _Rec() : super(driver: (_) async {});
  final events = <HapticEvent>[];
  @override
  bool fire(HapticEvent e) {
    events.add(e);
    return super.fire(e);
  }
}

const uidA = '04a1b2c3d4e5f6', uidB = '04ffeeddccbbaa', uidC = '0102030405060708';

Future<Machine> _machine(String name, {String? loc}) async {
  final m = Machine(name: name, locationId: loc);
  await MachineDb.instance.save(m);
  return m;
}

Future<Gym> _gym(String name, {String kind = gymKindGym}) async {
  final g = Gym(name: name, lat: 12.9, lon: 77.6, kind: kind);
  await GymDb.instance.save(g);
  return g;
}

Workout _started(DateTime start, {Gym? gym}) {
  final w = Workout.plan(now: start, name: 'Push')..begin(start);
  if (gym != null) w.setGym(gym);
  return w;
}

void main() {
  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    SharedPreferences.setMockInitialValues({});
    await databaseFactory.deleteDatabase('${await getDatabasesPath()}/gymbuddy.db');
  });

  var n = 0;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    Scope.uid = 'nfc-u${n++}'; // a fresh user per test = empty tables
  });

  group('uid rules', () {
    test('normalised to lowercase hex without separators', () {
      expect(normalizeUid('04:A1:B2:C3'), '04a1b2c3');
      expect(normalizeUid(' 04-a1 b2c3 '), '04a1b2c3');
      expect(normalizeUid(uidA), uidA);
    });
    test('implausible ids are rejected', () {
      for (final bad in ['', 'zz', '0', '04a', '04a1b', 'not a tag', '04:a1:zz:00']) {
        expect(normalizeUid(bad), isNull, reason: bad);
      }
      expect(normalizeUid(null), isNull);
    });
    test('short form shows the last four bytes', () {
      expect(shortUid('04a1b2c3d4e5f6'), '...c3d4e5f6');
      expect(shortUid('04a1b2c3'), '04a1b2c3');
    });
  });

  group('service and availability', () {
    test('all three states are reported', () async {
      final f = FakeNfcService();
      for (final s in NfcAvailability.values) {
        f.state = s;
        expect(await f.availability(), s);
      }
    });

    test('readOnce refuses when NFC is off or missing', () async {
      final f = FakeNfcService(state: NfcAvailability.supported);
      await expectLater(f.readOnce(), throwsA(isA<NfcUnavailable>()));
      f.state = NfcAvailability.unavailable;
      await expectLater(
        f.readOnce(),
        throwsA(isA<NfcUnavailable>().having((e) => e.availability, 'availability', NfcAvailability.unavailable)),
      );
    });

    test('readOnce returns the next tapped uid, then stops listening', () async {
      final f = FakeNfcService();
      final future = f.readOnce();
      await until(() => f.listeners == 1); // reader mode on while waiting
      expect(f.tap('04:A1:B2:C3'), isTrue);
      expect(await future, '04a1b2c3');
      await until(() => f.listeners == 0); // and off again
    });

    test('readOnce times out with NfcTimeout', () async {
      final f = FakeNfcService();
      await expectLater(f.readOnce(timeout: const Duration(milliseconds: 30)), throwsA(isA<NfcTimeout>()));
      await until(() => f.listeners == 0);
    });

    test('a tap nobody listens to is lost; the foreground stream needs a listener', () async {
      final f = FakeNfcService();
      expect(f.tap(uidA), isFalse);
      final got = <String>[];
      final sub = f.tags.listen(got.add);
      expect(f.tap(uidA), isTrue);
      expect(f.tap('garbage'), isFalse);
      await until(() => got.length == 1);
      await sub.cancel();
      expect(f.listeners, 0);
      f.state = NfcAvailability.supported; // NFC switched off: nothing is read
      final sub2 = f.tags.listen(got.add);
      expect(f.tap(uidB), isFalse);
      await sub2.cancel();
    });

    test('the cold-start tag is handed out exactly once', () async {
      final f = FakeNfcService(coldStartTag: '04:A1:B2:C3');
      expect(await f.takeColdStartTag(), '04a1b2c3');
      expect(await f.takeColdStartTag(), isNull);
    });

    test('NFC has no sync category (local only)', () {
      expect(syncCategories.where((c) => c.contains('nfc')), isEmpty);
    });
  });

  group('pairing rules', () {
    test('a new tag pairs; the same pairing again changes nothing', () async {
      final m = await _machine('Leg press');
      final r = await NfcTagDb.instance.pair(uidA.toUpperCase(), kind: nfcKindMachine, targetId: m.id);
      expect(r.status, PairStatus.paired);
      expect(r.tag.uid, uidA);
      expect((await NfcTagDb.instance.find(uidA))!.targetId, m.id);
      final again = await NfcTagDb.instance.pair(uidA, kind: nfcKindMachine, targetId: m.id);
      expect(again.status, PairStatus.alreadyHere);
      expect(again.changed, isFalse);
      expect(await NfcTagDb.instance.all(), hasLength(1));
    });

    test('many tags per machine and per location, one target per tag', () async {
      final m = await _machine('Row');
      final g = await _gym('Iron');
      await NfcTagDb.instance.pair(uidA, kind: nfcKindMachine, targetId: m.id);
      await NfcTagDb.instance.pair(uidB, kind: nfcKindMachine, targetId: m.id);
      await NfcTagDb.instance.pair(uidC, kind: nfcKindLocation, targetId: g.id);
      expect((await NfcTagDb.instance.forTarget(nfcKindMachine, m.id)).map((t) => t.uid).toSet(), {uidA, uidB});
      expect(await NfcTagDb.instance.countFor(nfcKindLocation, g.id), 1);
      expect(await NfcTagDb.instance.machineCounts(), {m.id: 2});
    });

    test('a tag of another target is NOT moved without asking', () async {
      final a = await _machine('A'), b = await _machine('B');
      await NfcTagDb.instance.pair(uidA, kind: nfcKindMachine, targetId: a.id);
      final r = await NfcTagDb.instance.pair(uidA, kind: nfcKindMachine, targetId: b.id);
      expect(r.status, PairStatus.needsMove);
      expect(r.previous!.targetId, a.id);
      expect((await NfcTagDb.instance.find(uidA))!.targetId, a.id); // untouched
      final moved = await NfcTagDb.instance.move(uidA, kind: nfcKindMachine, targetId: b.id);
      expect(moved.status, PairStatus.moved);
      expect(moved.previous!.targetId, a.id);
      expect((await NfcTagDb.instance.find(uidA))!.targetId, b.id);
      expect(await NfcTagDb.instance.forTarget(nfcKindMachine, a.id), isEmpty);
      expect(await NfcTagDb.instance.all(), hasLength(1)); // still one row
    });

    test('a tag can move from a machine to a location', () async {
      final m = await _machine('A');
      final g = await _gym('Iron');
      await NfcTagDb.instance.pair(uidA, kind: nfcKindMachine, targetId: m.id, label: 'left');
      final r = await NfcTagDb.instance.move(uidA, kind: nfcKindLocation, targetId: g.id);
      expect(r.tag.kind, nfcKindLocation);
      expect(r.tag.label, 'left'); // the label survives a move
    });

    test('unpair removes one tag, unpairTarget all of a target', () async {
      final m = await _machine('A');
      await NfcTagDb.instance.pair(uidA, kind: nfcKindMachine, targetId: m.id);
      await NfcTagDb.instance.pair(uidB, kind: nfcKindMachine, targetId: m.id);
      expect(await NfcTagDb.instance.unpair(uidA), isTrue);
      expect(await NfcTagDb.instance.unpair(uidA), isFalse);
      expect(await NfcTagDb.instance.unpairTarget(nfcKindMachine, m.id), 1);
      expect(await NfcTagDb.instance.all(), isEmpty);
    });

    test('bad input is refused', () async {
      expect(() => NfcTagDb.instance.pair('xyz', kind: nfcKindMachine, targetId: 'm'), throwsArgumentError);
      expect(() => NfcTagDb.instance.pair(uidA, kind: 'gym', targetId: 'm'), throwsArgumentError);
      expect(() => NfcTagDb.instance.pair(uidA, kind: nfcKindMachine, targetId: ''), throwsArgumentError);
      expect(await NfcTagDb.instance.find('xyz'), isNull);
    });

    test('tags are per user', () async {
      final m = await _machine('A');
      await NfcTagDb.instance.pair(uidA, kind: nfcKindMachine, targetId: m.id);
      Scope.uid = 'someone-else';
      expect(await NfcTagDb.instance.find(uidA), isNull);
      final other = await _machine('Other');
      expect((await NfcTagDb.instance.pair(uidA, kind: nfcKindMachine, targetId: other.id)).status, PairStatus.paired);
    });
  });

  group('router', () {
    late _Rec rec;
    late Haptics old;
    setUp(() {
      rec = _Rec();
      old = Haptics.debugReplace(rec);
    });
    tearDown(() => Haptics.debugReplace(old));

    test('machine, location and unknown outcomes', () async {
      final m = await _machine('Leg press');
      final g = await _gym('Iron');
      await NfcTagDb.instance.pair(uidA, kind: nfcKindMachine, targetId: m.id);
      await NfcTagDb.instance.pair(uidB, kind: nfcKindLocation, targetId: g.id);

      final a = await NfcRouter.handle('04:A1:B2:C3:D4:E5:F6');
      expect(a, isA<MachineScanned>());
      expect((a as MachineScanned).machine.id, m.id);
      expect(a.uid, uidA);

      final b = await NfcRouter.handle(uidB);
      expect(b, isA<LocationScanned>());
      expect((b as LocationScanned).location.id, g.id);

      final c = await NfcRouter.handle(uidC);
      expect(c, isA<UnknownTag>());
      expect((c as UnknownTag).stale, isNull);
      // switch on the sealed type: this must be exhaustive
      String label(NfcResult r) => switch (r) {
        MachineScanned() => 'machine',
        LocationScanned() => 'location',
        UnknownTag() => 'unknown',
      };
      expect([label(a), label(b), label(c)], ['machine', 'location', 'unknown']);
    });

    test('a deleted machine or location makes the tag unknown (stale pairing kept)', () async {
      final m = await _machine('Gone');
      final g = await _gym('Gone gym');
      await NfcTagDb.instance.pair(uidA, kind: nfcKindMachine, targetId: m.id);
      await NfcTagDb.instance.pair(uidB, kind: nfcKindLocation, targetId: g.id);
      await MachineDb.instance.softDelete(m);
      await GymDb.instance.softDelete(g);
      final a = await NfcRouter.handle(uidA) as UnknownTag;
      final b = await NfcRouter.handle(uidB) as UnknownTag;
      expect(a.stale!.targetId, m.id);
      expect(b.stale!.targetId, g.id);
    });

    test('a malformed id is unknown and silent; every read ticks nfcRead once', () async {
      expect(await NfcRouter.handle('nope'), isA<UnknownTag>());
      expect(rec.events, isEmpty);
      await NfcRouter.handle(uidC);
      expect(rec.events, [HapticEvent.nfcRead]);
      expect(Haptics.allowList[HapticEvent.nfcRead], HapticStrength.medium);
    });
  });

  group('check-in and current location', () {
    test('a check-in is stored and becomes the current location', () async {
      final g = await _gym('Iron');
      var now = DateTime.utc(2026, 10, 8, 9);
      CurrentLocation.clock = () => now;
      expect(CurrentLocation.locationId, isNull);
      final c = await CurrentLocation.checkIn(g.id);
      expect(c.via, checkinViaNfc);
      expect(CurrentLocation.locationId, g.id);
      expect(CurrentLocation.active!.since, now);
      expect((await NfcCheckinDb.instance.latest())!.locationId, g.id);
      // still there just before 6 h, gone at 6 h
      now = now.add(const Duration(hours: 5, minutes: 59));
      expect(CurrentLocation.locationId, g.id);
      now = now.add(const Duration(minutes: 1));
      expect(CurrentLocation.locationId, isNull);
      expect(CurrentLocation.state.value, isNull);
      expect(await NfcCheckinDb.instance.all(), hasLength(1)); // history stays
    });

    test('the user can clear it, and it survives a restart until then', () async {
      final g = await _gym('Iron');
      CurrentLocation.clock = () => DateTime.utc(2026, 10, 8, 9);
      await CurrentLocation.checkIn(g.id, via: checkinViaManual);
      CurrentLocation.state.value = null; // app restarted
      await CurrentLocation.restore();
      expect(CurrentLocation.locationId, g.id);
      await CurrentLocation.clear();
      expect(CurrentLocation.locationId, isNull);
      await CurrentLocation.restore();
      expect(CurrentLocation.locationId, isNull);
    });

    test('an expired stored check-in is not restored', () async {
      final g = await _gym('Iron');
      CurrentLocation.clock = () => DateTime.utc(2026, 10, 8, 9);
      await CurrentLocation.checkIn(g.id);
      CurrentLocation.state.value = null;
      CurrentLocation.clock = () => DateTime.utc(2026, 10, 8, 16);
      await CurrentLocation.restore();
      expect(CurrentLocation.locationId, isNull);
    });

    test('a newer check-in replaces the current location', () async {
      final a = await _gym('A'), b = await _gym('B');
      CurrentLocation.clock = () => DateTime.utc(2026, 10, 8, 9);
      await CurrentLocation.checkIn(a.id);
      CurrentLocation.clock = () => DateTime.utc(2026, 10, 8, 10);
      await CurrentLocation.checkIn(b.id);
      expect(CurrentLocation.locationId, b.id);
      expect((await NfcCheckinDb.instance.all()).map((c) => c.locationId), [b.id, a.id]); // newest first
    });
  });

  group('at_gym by check-in (90 minute window)', () {
    final t0 = DateTime.utc(2026, 10, 8, 9);
    final gym = Gym(id: 'g-iron', name: 'Iron', lat: 12.9, lon: 77.6);
    NfcCheckin at(Duration d, {String loc = 'g-iron'}) => NfcCheckin(locationId: loc, at: t0.add(d));

    bool verified(Duration startAfterCheckin, {Gym? chosen, List<NfcCheckin>? cs}) {
      final w = _started(t0.add(startAfterCheckin), gym: chosen ?? gym);
      expect(w.atGym, isFalse); // GPS did not run
      w.applyNfcCheckins(cs ?? [at(Duration.zero)], [gym]);
      return w.atGym;
    }

    test('start 0 and 90 minutes after the check-in count; 91 does not', () {
      expect(verified(Duration.zero), isTrue);
      expect(verified(const Duration(minutes: 45)), isTrue);
      expect(verified(const Duration(minutes: 90)), isTrue);
      expect(verified(const Duration(minutes: 91)), isFalse);
    });

    test('a start BEFORE the check-in does not count', () {
      expect(verified(const Duration(minutes: -1)), isFalse);
    });

    test('only a check-in at the workout location counts', () {
      expect(verified(Duration.zero, cs: [at(Duration.zero, loc: 'other')]), isFalse);
      final other = Gym(id: 'g-other', name: 'Other', lat: 0, lon: 0);
      expect(verified(Duration.zero, chosen: other), isFalse);
    });

    test('the latest of several check-ins decides', () {
      final cs = [at(Duration.zero), at(const Duration(minutes: 200))];
      expect(verified(const Duration(minutes: 250), cs: cs), isTrue);
      expect(verified(const Duration(minutes: 150), cs: cs), isFalse); // 150 after the first, before the second
    });

    test('a Home check-in never verifies a gym visit', () {
      final home = Gym.home();
      final w = _started(t0, gym: home);
      w.applyNfcCheckins([NfcCheckin(locationId: home.id, at: t0)], [home]);
      expect(w.atGym, isFalse);
    });

    test('no chosen location: any check-in in the window verifies and fills the gym', () {
      final w = _started(t0.add(const Duration(minutes: 10)));
      expect(w.gymId, isNull);
      expect(w.applyNfcCheckins([at(Duration.zero)], [gym]), isTrue);
      expect((w.atGym, w.gymId, w.gymName), (true, 'g-iron', 'Iron'));
    });

    test('it only ever turns at_gym ON', () {
      final w = _started(t0.add(const Duration(minutes: 500)), gym: gym)..atGym = true;
      expect(w.applyNfcCheckins([at(Duration.zero)], [gym]), isFalse);
      expect(w.atGym, isTrue);
    });

    test('a planned workout (no start yet) and bad timestamps never match', () {
      final planned = Workout.plan(now: t0)..setGym(gym);
      expect(planned.applyNfcCheckins([at(Duration.zero)], [gym]), isFalse);
      expect(matchingCheckin('garbage', [at(Duration.zero)]), isNull);
      expect(matchingCheckin(null, [at(Duration.zero)]), isNull);
    });

    test('applyStartFix keeps the GPS rule and adds the check-in rule', () {
      final far = Gym(id: 'g-far', name: 'Far', lat: 40, lon: 40);
      // GPS fix far from every gym, but a check-in verifies it.
      final w = _started(t0.add(const Duration(minutes: 5)), gym: gym);
      w.applyStartFix(10, 10, [far, gym], checkins: [at(Duration.zero)]);
      expect(w.atGym, isTrue);
      // The same fix without a check-in is not at the gym.
      final w2 = _started(t0.add(const Duration(minutes: 5)), gym: gym);
      w2.applyStartFix(10, 10, [far, gym]);
      expect(w2.atGym, isFalse);
      // GPS inside the radius still counts without any check-in.
      final w3 = _started(t0, gym: gym);
      w3.applyStartFix(12.9, 77.6, [gym]);
      expect(w3.atGym, isTrue);
    });

    test('applyNfcAtGym reads the stored check-ins', () async {
      final g = await _gym('Iron');
      final start = DateTime.now().toUtc();
      await NfcCheckinDb.instance.record(g.id, at: start.subtract(const Duration(minutes: 30)));
      await NfcCheckinDb.instance.record('elsewhere', at: start.subtract(const Duration(minutes: 5)));
      final w = _started(start, gym: g);
      expect(await applyNfcAtGym(w), isTrue);
      expect(w.atGym, isTrue);
      final late = _started(start.add(const Duration(hours: 3)), gym: g);
      expect(await applyNfcAtGym(late), isFalse);
      expect(await applyNfcAtGym(Workout.plan()), isFalse); // not started
    });
  });

  group('migration', () {
    String tmp(String name) =>
        '${Directory.systemTemp.createTempSync('gb_nfc_').path}${Platform.pathSeparator}$name.db';

    Future<Set<String>> cols(Database db, String t) async => {
      for (final r in await db.rawQuery('PRAGMA table_info($t)')) r['name'] as String,
    };

    test('the schema is v11 with the two NFC tables', () async {
      expect(dbVersion, 17);
      final db = await openGymDb(tmp('fresh'));
      expect(await db.getVersion(), dbVersion);
      expect(await cols(db, 'nfc_tags'), containsAll({'uid', 'kind', 'target_id', 'label', 'created_at', 'updated_at', 'user_id'}));
      expect(await cols(db, 'nfc_checkins'), containsAll({'id', 'user_id', 'location_id', 'at', 'via'}));
      expect(syncedTables, isNot(contains('nfc_tags')));
      expect(syncedTables, isNot(contains('nfc_checkins')));
      await db.close();
    });

    test('v10 -> v11 keeps the data and adds the tables', () async {
      final file = tmp('v10');
      final db = await openGymDb(file);
      await db.insert('notes', Note(id: 'n1', title: 'kept', updatedAt: nowUtc()).toRow()..['user_id'] = 'u');
      await db.execute('DROP TABLE nfc_tags');
      await db.execute('DROP TABLE nfc_checkins');
      await db.execute('PRAGMA user_version = 10');
      await db.close();
      final up = await openGymDb(file);
      expect(await up.getVersion(), dbVersion);
      expect((await up.query('notes')).single['title'], 'kept');
      await up.insert('nfc_tags', {
        'user_id': 'u', 'uid': uidA, 'kind': 'machine', 'target_id': 'm',
        'created_at': nowUtc(), 'updated_at': nowUtc(),
      });
      await up.insert('nfc_checkins', {'user_id': 'u', 'id': 'c1', 'location_id': 'g', 'at': nowUtc()});
      expect(await up.query('nfc_tags'), hasLength(1));
      // A tag id is unique per user.
      await expectLater(
        up.insert('nfc_tags', {
          'user_id': 'u', 'uid': uidA, 'kind': 'location', 'target_id': 'g',
          'created_at': nowUtc(), 'updated_at': nowUtc(),
        }),
        throwsA(anything),
      );
      await up.close();
    });

    test('a jump from v1 still reaches v11', () async {
      for (final v in [1]) {
        final file = tmp('jump$v');
        final old = await openDatabase(
          file,
          version: v,
          onCreate: (db, _) => db.execute('''CREATE TABLE notes(id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '',
            body TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL,
            deleted INTEGER NOT NULL DEFAULT 0, dirty INTEGER NOT NULL DEFAULT 1)'''),
        );
        if (v == 1) {
          await old.insert('notes', {'id': 'n1', 'title': 'old', 'updated_at': '2026-01-01T00:00:00Z'});
        }
        await old.close();
        final db = await openGymDb(file);
        expect(await db.getVersion(), dbVersion, reason: 'from v$v');
        expect(await cols(db, 'nfc_tags'), isNotEmpty, reason: 'from v$v');
        expect(await cols(db, 'nfc_checkins'), isNotEmpty, reason: 'from v$v');
        if (v == 1) expect((await db.query('notes')).single['title'], 'old');
        await db.close();
      }
    });
  });

  group('intake: cold start and warm tags wait for unlock', () {
    test('a cold-start tag is queued until unlock, then routed once', () async {
      final m = await _machine('Leg press');
      await NfcTagDb.instance.pair(uidA, kind: nfcKindMachine, targetId: m.id);
      final fake = FakeNfcService(coldStartTag: uidA);
      final intake = NfcIntake(service: fake);
      final seen = <NfcResult>[];
      await intake.attach((r) => seen.add(r));
      await intake.start();
      expect(intake.pending, [uidA]);
      expect(seen, isEmpty); // locked: nothing handled yet
      await intake.unlock();
      expect(seen, hasLength(1));
      expect(seen.single, isA<MachineScanned>());
      expect(intake.pending, isEmpty);
      await intake.unlock();
      expect(seen, hasLength(1)); // not delivered twice
      await intake.dispose();
    });

    test('unlock without a handler keeps the tag until one attaches', () async {
      final fake = FakeNfcService(coldStartTag: uidC);
      final intake = NfcIntake(service: fake);
      await intake.start();
      await intake.unlock();
      expect(intake.pending, [uidC]);
      final seen = <NfcResult>[];
      await intake.attach((r) => seen.add(r));
      expect(seen.single, isA<UnknownTag>());
      expect(intake.pending, isEmpty);
      await intake.dispose();
    });

    test('warm tags while locked queue in order; after unlock they flow straight through', () async {
      final fake = FakeNfcService();
      final intake = NfcIntake(service: fake);
      final seen = <String>[];
      await intake.attach((r) => seen.add(r.uid));
      await intake.start();
      expect(fake.launchTap(uidA), isTrue);
      expect(fake.launchTap(uidA), isTrue); // a repeat collapses
      expect(fake.launchTap(uidB), isTrue);
      await until(() => intake.pending.length == 2);
      expect(intake.pending, [uidA, uidB]);
      expect(seen, isEmpty);
      await intake.unlock();
      expect(seen, [uidA, uidB]);
      fake.launchTap(uidC);
      await until(() => seen.length == 3);
      expect(seen.last, uidC);
      intake.lock(); // signed out: queue again
      fake.launchTap(uidA);
      await until(() => intake.pending.isNotEmpty);
      expect(seen, hasLength(3));
      await intake.dispose();
    });

    test('the foreground reader goes through the same gate', () async {
      final fake = FakeNfcService();
      final intake = NfcIntake(service: fake);
      final seen = <String>[];
      await intake.attach((r) => seen.add(r.uid));
      final sub = fake.tags.listen(intake.submit);
      fake.tap(uidB);
      await until(() => intake.pending.isNotEmpty);
      await intake.unlock();
      expect(seen, [uidB]);
      await sub.cancel();
      await intake.dispose();
    });

    test('the queue is capped and a failing handler does not stop the rest', () async {
      final intake = NfcIntake(service: FakeNfcService());
      for (var i = 0; i < 8; i++) {
        await intake.submit('0a0b0c0$i');
      }
      expect(intake.pending, hasLength(NfcIntake.maxQueue));
      expect(intake.pending.last, '0a0b0c07');
      var calls = 0;
      await intake.attach((r) {
        calls++;
        if (calls == 1) throw StateError('boom');
      });
      await intake.unlock();
      expect(calls, NfcIntake.maxQueue);
      await intake.dispose();
    });
  });
}
