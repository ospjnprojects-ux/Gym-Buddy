// 0.8.1 yoga data layer: models, migration, kind on Routine/Workout, DB v10,
// dictionary, terms/settings, sounds service and WAV assets.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/db.dart';
import 'package:gymbuddy/presets/yoga_poses.dart';
import 'package:gymbuddy/timeline/item_count.dart';
import 'package:gymbuddy/workout_model.dart';
import 'package:gymbuddy/yoga_runner.dart';
import 'package:gymbuddy/yoga_sounds.dart';
import 'package:gymbuddy/yoga_terms.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Map<String, dynamic> _j(Object o) => jsonDecode(jsonEncode(o)) as Map<String, dynamic>;

YogaBlock _b() => YogaBlock(
  poses: [
    YogaPose(
      key: 'bhujangasana',
      names: {'sa': 'भुजङ्गासन', 'te': 'భుజంగాసనం', 'en': 'Cobra pose'},
      holdS: 30,
      description: 'd',
    ),
    YogaPose.custom('My pose', holdS: 15),
  ],
  sets: 3,
  transitionS: 7,
);

double _log10(double x) => x <= 0 ? -200 : math.log(x) / math.ln10;

void main() {
  group('YogaBlock / YogaPose JSON', () {
    test('round trip with results and unknown keys', () {
      final b = _b()
        ..recordHold(0, 0, 30)
        ..extra['future'] = 1;
      b.poses.first.extra['x'] = 2;
      final j = _j(b.toJson());
      expect((j['sets'], j['transition_s']), (3, 7));
      expect((j['poses'] as List).first['key'], 'bhujangasana');
      expect(((j['poses'] as List).first['names'] as Map).keys, ['sa', 'te', 'en']);
      expect(j['results'], [
        [30, null],
        [null, null],
        [null, null],
      ]);
      final back = YogaBlock.fromJson(j);
      expect(back, b);
      expect(back.toJson(), b.toJson());
      expect(back.extra['future'], 1);
      expect(back.poses.first.extra['x'], 2);
    });

    test('clamps and cleaning', () {
      final b = YogaBlock.fromJson({
        'poses': [
          {
            'key': ' ',
            'names': {'en': ' Tree ', 'sa': 5, 'zz': 'x'},
            'hold_s': 0,
          },
          {'names': 'junk', 'hold_s': 99999999},
          'junk',
          {'hold_s': 'x'},
        ],
        'sets': 1000,
        'transition_s': -3,
        'results': [
          [1, -4, 'a', 3.6, 9, 9],
          'junk',
        ],
      });
      expect(b.poses.length, 3);
      expect(b.poses[0].key, isNull);
      expect(b.poses[0].names, {'sa': '', 'te': '', 'en': 'Tree'});
      expect((b.poses[0].holdS, b.poses[1].holdS, b.poses[2].holdS), (1, maxHoldS, defaultHoldS));
      expect((b.sets, b.transitionS), (maxYogaSets, 0));
      // Shape-checked: sets rows x poses columns, junk -> null.
      expect(b.results!.length, maxYogaSets);
      expect(b.results![0], [1, null, null]);
      expect(b.results![1], [null, null, null]);
      expect(YogaBlock.fromJson('junk').isEmpty, isTrue);
      expect(YogaBlock.fromJson(null).sets, 1);
      expect(YogaBlock.fromJson({'poses': 5}).poses, isEmpty);
    });

    test('editing helpers keep results aligned', () {
      final b = _b()
        ..recordHold(0, 0, 11)
        ..recordHold(0, 1, 22);
      b.movePose(0, 1);
      expect(b.results![0], [22, 11]);
      b.removePoseAt(0);
      expect(b.results![0], [11]);
      b.addPose(YogaPose.custom('Z'));
      expect(b.results![0], [11, null]);
      expect(b.addSet(), isTrue);
      expect((b.sets, b.results!.length), (4, 4));
      b.resetResults();
      expect(b.results, isNull);
      expect(b.freshCopy().results, isNull);
    });

    test('derived values', () {
      final b = _b();
      expect((b.poseCount, b.plannedSetS, b.plannedTotalS, b.nextSet, b.allDone), (2, 45, 3 * (45 + 14), 0, false));
      for (var s = 0; s < 3; s++) {
        b.recordHold(s, 0, 30);
        b.recordHold(s, 1, 15);
      }
      expect((b.allDone, b.nextSet, b.totalHeldS, b.posesDone), (true, null, 135, 6));
      b.recordHold(1, 1, 0);
      expect(b.holdSeconds.length, 5); // a zero hold is not a hold
      expect(YogaBlock().nextSet, isNull);
      expect(YogaBlock().allDone, isFalse);
    });
  });

  group('0.7.0 migration', () {
    test('legacy pose with a name, flow with rounds_done, timed', () {
      final p = YogaBlock.fromJson(
        {
          'kind': 'pose',
          'sets': [
            {'target_s': 40, 'actual_s': 41},
            {'target_s': 50},
          ],
          'sides': 'left_right',
        },
        name: 'Tadasana',
      );
      expect(p.poses.single.names['en'], 'Tadasana');
      expect((p.poses.single.holdS, p.sets), (40, 2));
      expect(p.results, [
        [41],
        [null],
      ]);
      final f = YogaBlock.fromJson({
        'kind': 'flow',
        'rounds': 2,
        'rounds_done': 2,
        'poses': [
          {'name': 'A', 'target_s': 3, 'actual_s': 3},
          {'name': 'B', 'target_s': 4, 'actual_s': 2},
        ],
      });
      expect(f.sets, 2);
      expect(f.results, [
        [3, 2],
        [3, 2],
      ]);
      expect(f.transitionS, defaultTransitionS);
      final timed = YogaBlock.fromJson(
        null,
        legacyTimed: {
          'sets': [
            {'target_s': 20},
          ],
        },
        name: 'Plank',
      );
      expect((timed.poses.single.names['en'], timed.poses.single.holdS, timed.sets), ('Plank', 20, 1));
      // Rewritten in the new shape.
      expect(_j(f.toJson()).containsKey('rounds'), isFalse);
      expect(YogaBlock.fromJson(_j(f.toJson())), f);
    });

    test('empty legacy shapes do not crash', () {
      expect(YogaBlock.fromJson({'kind': 'flow'}).sets, 1);
      expect(YogaBlock.fromJson({'kind': 'pose', 'sets': []}, name: 'X').poses.single.holdS, 60);
      expect(YogaBlock.fromJson({'kind': 'flow', 'rounds': 'x', 'poses': 'y'}).poses, isEmpty);
    });
  });

  group('kind and the top-level block on Routine / Workout', () {
    test('defaults to gym; yoga sessions carry the block', () {
      final g = Routine(name: 'Push');
      expect((g.kind, g.yoga, g.toJson()['kind']), ('gym', null, 'gym'));
      expect(g.toJson().containsKey('yoga'), isFalse);
      final y = Routine(name: 'Morning', kind: kindYoga, yoga: _b());
      final j = _j(y.toJson());
      expect((j['kind'], (j['yoga'] as Map)['sets']), ('yoga', 3));
      expect(Routine.fromJson(j).yoga, _b());
      expect(Routine.fromRow(y.toRow()).yoga, _b()); // JSON text column
      expect(Routine.fromJson({...j, 'kind': 'weird'}).kind, 'gym');
      expect(Routine.fromJson({...j, 'kind': 'weird'}).yoga, isNull);
      expect(Routine(kind: kindYoga).yoga!.isEmpty, isTrue);
      expect(Routine.fromJson({'id': 'a', 'updated_at': 'x', 'kind': 'yoga'}).yoga, isNotNull);
    });

    test('workout JSON / row; planning copies kind and a fresh block', () {
      final r = Routine(name: 'Morning', kind: kindYoga, yoga: _b()..recordHold(0, 0, 5));
      final w = Workout.plan(routine: r, now: DateTime(2026, 10, 7));
      expect((w.kind, w.isYogaSession, w.yoga!.results, w.yoga!.sets), ('yoga', true, null, 3));
      expect(r.yoga!.results, isNotNull); // the session itself is untouched
      w.yoga!.recordHold(0, 0, 9);
      expect(Workout.fromJson(_j(w.toJson())).yoga, w.yoga);
      expect(Workout.fromRow(w.toRow()).yoga, w.yoga);
      expect(w.toRow()['yoga'], isA<String>());
      expect(Workout.fromRow(w.toRow()).toJson(), w.toJson());
      final gym = Workout.plan(now: DateTime(2026, 10, 7));
      expect((gym.kind, gym.yoga, gym.toRow()['yoga']), ('gym', null, null));
      expect(Workout.plan(kind: kindYoga, now: DateTime(2026, 10, 7)).yoga, isNotNull);
      final past = pastSession(
        name: 'x',
        date: DateTime(2026, 10, 7),
        startMinute: 480,
        endMinute: 520,
        session: r,
      );
      expect((past.kind, past.yoga!.results), ('yoga', null));
    });

    test('holds of a yoga workout: top-level block plus yoga items', () {
      final w = Workout.plan(kind: kindYoga, now: DateTime(2026, 10, 7))
        ..yoga = (_b()..recordHold(0, 0, 30))
        ..exercises = [Exercise(name: 'Item', type: typeYoga, yoga: _b()..recordHold(1, 1, 12))];
      expect(w.holdSeconds, [30, 12]);
      expect(w.yogaBlocks.length, 2);
      expect(w.recordItems.length, 2);
    });

    test('item counts: sessions and blocks count their poses', () {
      final item = Exercise(name: 'Y', type: typeYoga, yoga: _b());
      expect(itemCount([Exercise(name: 'Row'), item]), 3);
      expect(countCaption([item]), 'poses');
      expect(countCaption([Exercise(name: 'Row'), item]), 'items');
      expect(sessionCount(Routine(kind: kindYoga, yoga: _b())), (count: 2, caption: 'poses'));
      final w = Workout.plan(kind: kindYoga, now: DateTime(2026, 10, 7))..yoga = _b();
      expect(workoutCount(w), (count: 2, caption: 'poses'));
      expect(countLabelOf(workoutCount(w)), '2 poses');
    });
  });

  group('database v10', () {
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

    String tmp(String n) => '${Directory.systemTemp.createTempSync('gb81_').path}${Platform.pathSeparator}$n.db';
    Future<Set<String>> cols(Database db, String t) async => {
      for (final c in await db.rawQuery('PRAGMA table_info($t)')) c['name'] as String,
    };

    test('is version 10; fresh database has the columns', () async {
      expect(dbVersion, 17); // v17 food review, v16 gem ledger, v14 vault tables, v12 reminder tables, v13 variants
      final file = tmp('fresh');
      final db = await openGymDb(file);
      expect(await cols(db, 'workouts'), containsAll({'kind', 'yoga'}));
      expect(await cols(db, 'routines'), containsAll({'kind', 'yoga'}));
      final r = Routine(name: 'Morning', kind: kindYoga, yoga: _b());
      await db.insert('routines', {...r.toRow(), 'user_id': ''});
      expect(Routine.fromRow((await db.query('routines')).single).yoga, _b());
      await db.close();
      await File(file).delete();
    });

    test('v9 -> v10 keeps rows, adds columns, old yoga JSON still reads', () async {
      final file = tmp('v9');
      var db = await openGymDb(file);
      final old = jsonEncode([
        {
          'id': 'e',
          'name': 'Surya',
          'type': 'yoga',
          'yoga': {
            'kind': 'flow',
            'rounds': 2,
            'poses': [
              {'name': 'A', 'target_s': 5},
            ],
          },
        },
      ]);
      await db.insert('workouts', {
        'id': 'w1',
        'date': '2026-10-01',
        'day': 'Thursday',
        'status': 'done',
        'start_at': '2026-10-01T10:00:00Z',
        'end_at': '2026-10-01T11:00:00Z',
        'exercises': old,
        'updated_at': '2026-10-01T11:00:00Z',
      });
      // Turn it into a v9 database: no new columns, user_version 9.
      for (final t in ['workouts', 'routines']) {
        await db.execute('ALTER TABLE $t DROP COLUMN kind');
        await db.execute('ALTER TABLE $t DROP COLUMN yoga');
      }
      await db.execute('PRAGMA user_version = 9');
      await db.close();
      db = await openGymDb(file);
      expect(await db.getVersion(), dbVersion);
      expect(await cols(db, 'workouts'), containsAll({'kind', 'yoga'}));
      expect(await cols(db, 'routines'), containsAll({'kind', 'yoga'}));
      final w = Workout.fromRow((await db.query('workouts')).single);
      expect((w.kind, w.yoga), ('gym', null));
      expect(w.exercises.single.yoga.sets, 2);
      expect(w.exercises.single.yoga.poses.single.names['en'], 'A');
      await db.close();
      await File(file).delete();
    });

    test('v8 -> v10 and v2 -> v10 jumps work', () async {
      final file = tmp('v8');
      final v8 = await openDatabase(
        file,
        version: 8,
        onCreate: (db, _) async {
          await db.execute('''CREATE TABLE routines(user_id TEXT NOT NULL DEFAULT '', id TEXT NOT NULL,
          name TEXT NOT NULL DEFAULT '', description TEXT NOT NULL DEFAULT '', color TEXT, icon TEXT,
          estimated_min INTEGER, exercises TEXT NOT NULL DEFAULT '[]', updated_at TEXT NOT NULL,
          deleted INTEGER NOT NULL DEFAULT 0, dirty INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(user_id, id))''');
          await db.execute('''CREATE TABLE workouts(user_id TEXT NOT NULL DEFAULT '', id TEXT NOT NULL,
          name TEXT NOT NULL DEFAULT '', routine_id TEXT, date TEXT NOT NULL, day TEXT NOT NULL,
          status TEXT NOT NULL DEFAULT '', start_at TEXT, end_at TEXT, start_lat REAL, start_lon REAL,
          end_lat REAL, end_lon REAL, exercises TEXT NOT NULL DEFAULT '[]', estimated_min INTEGER,
          gym_id TEXT, gym_name TEXT, gym_lat REAL, gym_lon REAL, at_gym INTEGER NOT NULL DEFAULT 0,
          manual INTEGER NOT NULL DEFAULT 0, extra TEXT NOT NULL DEFAULT '{}', checkin TEXT,
          description TEXT NOT NULL DEFAULT '', color TEXT, icon TEXT, updated_at TEXT NOT NULL,
          deleted INTEGER NOT NULL DEFAULT 0, dirty INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(user_id, id))''');
          await db.insert('routines', {'id': 'r', 'name': 'Old', 'updated_at': '2026-01-01T00:00:00Z'});
        },
      );
      await v8.close();
      final db = await openGymDb(file);
      expect(await cols(db, 'routines'), containsAll({'kind', 'yoga'}));
      expect((await db.query('routines')).single['kind'], 'gym');
      expect(await cols(db, 'machines'), isNotEmpty);
      await db.close();
      await File(file).delete();

      final f2 = tmp('v2');
      final v2 = await openDatabase(
        f2,
        version: 2,
        onCreate: (db, _) async {
          await db.execute('''CREATE TABLE notes(id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '',
          body TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL,
          deleted INTEGER NOT NULL DEFAULT 0, dirty INTEGER NOT NULL DEFAULT 1)''');
          await db.execute('''CREATE TABLE workouts(id TEXT PRIMARY KEY, date TEXT NOT NULL,
          day TEXT NOT NULL, start_at TEXT NOT NULL, end_at TEXT, start_lat REAL, start_lon REAL,
          end_lat REAL, end_lon REAL, exercises TEXT NOT NULL DEFAULT '[]',
          updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, dirty INTEGER NOT NULL DEFAULT 1)''');
          await db.insert('workouts', {
            'id': 'w',
            'date': '2026-01-02',
            'day': 'Friday',
            'start_at': '2026-01-02T10:00:00Z',
            'exercises': jsonEncode([
              {
                'id': 'e',
                'name': 'Plank',
                'type': 'timed',
                'timed': {
                  'sets': [
                    {'target_s': 60},
                  ],
                },
              },
            ]),
            'updated_at': '2026-01-02T11:00:00Z',
          });
        },
      );
      await v2.close();
      final d2 = await openGymDb(f2);
      expect(await d2.getVersion(), dbVersion);
      expect(await cols(d2, 'workouts'), containsAll({'kind', 'yoga'}));
      final w = Workout.fromRow((await d2.query('workouts')).single);
      expect(w.exercises.single.yoga.poses.single.holdS, 60);
      await d2.close();
      await File(f2).delete();
    });
  });

  group('pose dictionary and review doc', () {
    test('each pose has three scripts, unique key, reviewed = false', () {
      expect(yogaPoses.length, inInclusiveRange(38, 50));
      expect(yogaPoses.map((p) => p.key).toSet().length, yogaPoses.length);
      final devanagari = RegExp(r'^[ऀ-ॿ ]+$');
      final telugu = RegExp(r'^[ఀ-౿ 0-9]+$');
      for (final p in yogaPoses) {
        expect(p.reviewed, isFalse, reason: p.key);
        expect(devanagari.hasMatch(p.sa), isTrue, reason: '${p.key} sa=${p.sa}');
        expect(telugu.hasMatch(p.te), isTrue, reason: '${p.key} te=${p.te}');
        expect(p.en, isNotEmpty);
        expect(p.descEn.length, greaterThan(20), reason: p.key);
        expect(p.holdS, inInclusiveRange(5, 300));
        expect(poseDefByKey(p.key), same(p));
      }
      for (final k in [
        'savasana', 'tadasana', 'vrksasana', 'bhujangasana', 'ardha_chakrasana', 'pada_hastasana',
        'adho_mukha_svanasana', 'balasana', 'trikonasana', 'virabhadrasana_1', 'virabhadrasana_2',
        'phalakasana', 'setu_bandhasana', 'paschimottanasana', 'naukasana', 'padmasana',
        'ardha_matsyendrasana', 'utkatasana', 'ustrasana', 'dhanurasana', 'halasana', 'sarvangasana',
      ]) {
        expect(poseDefByKey(k), isNotNull, reason: k);
      }
      expect(poseDefByKey('bhujangasana')!.sa, 'भुजङ्गासन');
      expect(poseDefByKey('bhujangasana')!.te, 'భుజంగాసనం');
      expect(poseDefByKey('bhujangasana')!.en, 'Cobra pose');
      expect(poseDefByKey('nope'), isNull);
      expect(poseDefByKey(null), isNull);
    });

    test('no preset flows or sessions ship', () {
      expect(File('lib/presets/yoga_presets.dart').existsSync(), isFalse);
      expect(File('lib/yoga.dart').existsSync(), isFalse);
    });

    test('search across scripts, diacritics and keys', () {
      expect(searchYogaPoses('').length, yogaPoses.length);
      expect(searchYogaPoses('Bhujangasana').first.key, 'bhujangasana');
      expect(searchYogaPoses('bhujaṅgāsana').first.key, 'bhujangasana');
      expect(searchYogaPoses('cobra').first.key, 'bhujangasana');
      expect(searchYogaPoses('భుజంగాసనం').first.key, 'bhujangasana');
      expect(searchYogaPoses('भुजङ्ग').first.key, 'bhujangasana');
      expect(searchYogaPoses('warrior').length, 3);
      expect(searchYogaPoses('plank').first.key, 'phalakasana');
      expect(searchYogaPoses('zzzz'), isEmpty);
    });

    test('docs/YOGA_NAMES_REVIEW.md lists every pose in the table', () {
      final f = File('../docs/YOGA_NAMES_REVIEW.md');
      expect(f.existsSync(), isTrue);
      final doc = f.readAsStringSync();
      for (final p in yogaPoses) {
        expect(doc, contains('| `${p.key}` | ${p.sa} | ${p.te} | ${p.en} | ${p.translit} |'), reason: p.key);
      }
    });

    test('toPose copies names and hold', () {
      final y = poseDefByKey('savasana')!.toPose(holdS: 99);
      expect((y.key, y.holdS, y.names['en']), ('savasana', 99, 'Corpse pose'));
      y.names['en'] = 'x';
      expect(poseDefByKey('savasana')!.en, 'Corpse pose');
    });
  });

  group('language, terms, settings', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      FakeYogaSettings.reset();
    });

    test('terms', () {
      expect([YogaTerms.en.set, YogaTerms.en.pose, YogaTerms.en.time], ['Set', 'Pose', 'Time']);
      expect([YogaTerms.sa.set, YogaTerms.sa.pose, YogaTerms.sa.time], ['सेट', 'आसन', 'समय']);
      expect([YogaTerms.te.set, YogaTerms.te.pose, YogaTerms.te.time], ['సెట్', 'ఆసనం', 'సమయం']);
      expect(YogaTerms.of(YogaLanguage.te), same(YogaTerms.te));
      expect(yogaBlockSummary(_b(), YogaLanguage.en), '3 sets · 2 poses');
      expect(yogaBlockSummary(_b(), YogaLanguage.sa), '3 सेट · 2 आसन');
      expect(YogaLanguage.values.map((l) => l.code), ['sa', 'te', 'en']);
      expect(YogaLanguage.parse('te'), YogaLanguage.te);
      expect(YogaLanguage.parse('xx'), YogaLanguage.sa);
      expect(YogaLanguage.parse(null), YogaLanguage.sa);
    });

    test('poseName fallback: requested script, then en, then any', () {
      final full = poseDefByKey('bhujangasana')!.toPose();
      expect(poseName(full, YogaLanguage.sa), 'भुजङ्गासन');
      expect(poseName(full, YogaLanguage.te), 'భుజంగాసనం');
      expect(poseName(full, YogaLanguage.en), 'Cobra pose');
      final enOnly = YogaPose.custom('Mine');
      expect([for (final l in YogaLanguage.values) poseName(enOnly, l)], ['Mine', 'Mine', 'Mine']);
      final teOnly = YogaPose.custom('నా', lang: 'te');
      expect(poseName(teOnly, YogaLanguage.en), 'నా');
      expect(poseName(teOnly, YogaLanguage.sa), 'నా');
      final saTe = YogaPose(names: {'sa': 'क', 'te': 'క'});
      expect(poseName(saTe, YogaLanguage.en), 'क'); // no en: sa before te
      expect(poseName(saTe, YogaLanguage.te), 'క');
      expect(poseName(YogaPose(names: {}), YogaLanguage.sa), '');
      expect(poseName(YogaPose(names: {'en': '  '}), YogaLanguage.en), '');
    });

    Future<void> storeContract(YogaSettingsStore s) async {
      expect(await s.language(), YogaLanguage.sa); // default
      expect(await s.volume(), defaultYogaVolume);
      expect(await s.muted(), isFalse);
      await s.setLanguage(YogaLanguage.te);
      await s.setVolume(2);
      await s.setMuted(true);
      expect(await s.language(), YogaLanguage.te);
      expect(await s.volume(), 1.0);
      expect(await s.muted(), isTrue);
      await s.setVolume(-1);
      expect(await s.volume(), 0.0);
    }

    test('fake store contract and per-user separation', () async {
      await storeContract(FakeYogaSettings(uid: 'a'));
      expect(await FakeYogaSettings(uid: 'b').language(), YogaLanguage.sa);
      expect(await FakeYogaSettings(uid: 'a').language(), YogaLanguage.te);
    });

    test('shared_preferences store contract and per-user separation', () async {
      await storeContract(PrefsYogaSettings(uid: 'a'));
      expect(await PrefsYogaSettings(uid: 'b').language(), YogaLanguage.sa);
      expect(await PrefsYogaSettings(uid: 'b').muted(), isFalse);
      expect(await PrefsYogaSettings(uid: 'a').language(), YogaLanguage.te);
    });

    test('YogaPrefs holder persists through the store', () async {
      YogaPrefs.store = FakeYogaSettings(uid: 'holder');
      await YogaPrefs.setLanguage(YogaLanguage.en);
      YogaPrefs.language.value = YogaLanguage.sa;
      await YogaPrefs.load();
      expect(YogaPrefs.language.value, YogaLanguage.en);
      YogaPrefs.store = PrefsYogaSettings();
      YogaPrefs.language.value = YogaLanguage.sa;
    });
  });

  group('sounds service', () {
    final t0 = DateTime(2026, 10, 7, 7);
    YogaEvent ev(YogaEventType t, double ageS) =>
        YogaEvent(t, 0, 0, t0.subtract(Duration(milliseconds: (ageS * 1000).round())));

    test('cueFor: drum for a hold end, bell wins, stale events are silent', () {
      expect(cueFor([ev(YogaEventType.holdEnded, 0.2)], t0), YogaCue.drum);
      expect(cueFor([ev(YogaEventType.setEnded, 0.2)], t0), YogaCue.bell);
      expect(cueFor([ev(YogaEventType.holdEnded, 0.1), ev(YogaEventType.setEnded, 0.1)], t0), YogaCue.bell);
      expect(cueFor([ev(YogaEventType.holdEnded, 120)], t0), isNull);
      expect(cueFor([ev(YogaEventType.finished, 0)], t0), isNull);
      expect(cueFor(const [], t0), isNull);
      expect(cueFor([ev(YogaEventType.holdEnded, 4)], t0, maxAge: const Duration(seconds: 5)), YogaCue.drum);
    });

    test('playCues with the fake; coming back from background plays nothing old', () async {
      final fake = FakeYogaSounds();
      DateTime s(int n) => t0.add(Duration(seconds: n));
      final r = YogaRunner(YogaBlock(poses: [YogaPose.custom('A', holdS: 10)], sets: 1), startAt: t0);
      expect(await playCues(fake, r.tick(s(10)), s(10)), YogaCue.drum);
      expect(await playCues(fake, r.tick(s(15)), s(15)), YogaCue.bell);
      final r2 = YogaRunner(YogaBlock(poses: [YogaPose.custom('A', holdS: 10)], sets: 1), startAt: t0);
      final late = t0.add(const Duration(minutes: 30));
      expect(await playCues(fake, r2.tick(late), late), isNull);
      expect(fake.played, [YogaCue.drum, YogaCue.bell]);
    });

    test('effective volume honours mute and clamps', () {
      expect(yogaEffectiveVolume(muted: true, volume: 0.8), 0);
      expect(yogaEffectiveVolume(muted: false, volume: 0.8), 0.8);
      expect(yogaEffectiveVolume(muted: false, volume: 5), 1);
      expect(yogaEffectiveVolume(muted: false, volume: double.nan), defaultYogaVolume);
    });

    test('assets are registered in pubspec', () {
      final y = File('pubspec.yaml').readAsStringSync();
      expect(y, contains('assets/sounds/yoga_drum.wav'));
      expect(y, contains('assets/sounds/yoga_bell.wav'));
      expect('assets/$yogaDrumAsset', 'assets/sounds/yoga_drum.wav');
      expect('assets/$yogaBellAsset', 'assets/sounds/yoga_bell.wav');
    });
  });

  group('generated WAV assets', () {
    ({int rate, int ch, int bits, List<double> s}) read(String path) {
      final bytes = File(path).readAsBytesSync();
      final d = ByteData.sublistView(Uint8List.fromList(bytes));
      expect(String.fromCharCodes(bytes.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(bytes.sublist(8, 12)), 'WAVE');
      final ch = d.getUint16(22, Endian.little);
      final rate = d.getUint32(24, Endian.little);
      final bits = d.getUint16(34, Endian.little);
      expect(String.fromCharCodes(bytes.sublist(36, 40)), 'data');
      final n = d.getUint32(40, Endian.little) ~/ 2;
      return (
        rate: rate,
        ch: ch,
        bits: bits,
        s: [for (var i = 0; i < n; i++) d.getInt16(44 + i * 2, Endian.little) / 32768.0],
      );
    }

    double peakOf(List<double> s) => s.map((x) => x.abs()).reduce(math.max);
    double peakDb(List<double> s) => 20 * _log10(peakOf(s));

    /// Largest jump between neighbouring samples (a click detector).
    double maxStep(List<double> s) {
      var m = 0.0;
      for (var i = 1; i < s.length; i++) {
        m = math.max(m, (s[i] - s[i - 1]).abs());
      }
      return m;
    }

    test('drum: soft low beat, quick decay, peak <= -14 dBFS, soft attack, clean edges', () {
      final w = read('assets/sounds/yoga_drum.wav');
      expect((w.rate, w.ch, w.bits), (44100, 1, 16));
      expect(w.s.length / w.rate, inInclusiveRange(0.3, 1.5));
      expect(peakDb(w.s), lessThanOrEqualTo(-14.0));
      expect(peakDb(w.s), greaterThan(-24.0)); // audible
      expect(w.s.first.abs(), lessThan(1e-4));
      expect(w.s.last.abs(), lessThan(1e-4));
      final peak = peakOf(w.s);
      // Attack >= 8 ms: the first 8 ms stay well below the peak.
      final first8 = peakOf(w.s.take((0.008 * w.rate).round()).toList());
      expect(first8, lessThan(0.95 * peak));
      final peakAt = w.s.indexWhere((x) => x.abs() == peak);
      expect(peakAt / w.rate, greaterThanOrEqualTo(0.008));
      expect(maxStep(w.s), lessThan(0.1)); // no hard edges
      // Quick natural decay: the last third is near silent.
      expect(peakOf(w.s.skip(w.s.length * 2 ~/ 3).toList()), lessThan(0.05 * peak));
    });

    test('bell: ~5 s, slow decay, soft attack, fade-out, peak <= -16 dBFS', () {
      final w = read('assets/sounds/yoga_bell.wav');
      expect((w.rate, w.ch, w.bits), (44100, 1, 16));
      expect(w.s.length / w.rate, inInclusiveRange(4.5, 5.5));
      expect(peakDb(w.s), lessThanOrEqualTo(-16.0));
      expect(peakDb(w.s), greaterThan(-26.0));
      expect(w.s.first.abs(), lessThan(1e-4));
      expect(w.s.last.abs(), lessThan(1e-4));
      expect(maxStep(w.s), lessThan(0.05));
      double rms(int from, int to) {
        var a = 0.0;
        for (var i = from; i < to; i++) {
          a += w.s[i] * w.s[i];
        }
        return math.sqrt(a / (to - from));
      }

      final sec = w.rate;
      // Slow decay: still ringing at 2 s, quieter by 4 s, near silent at the end.
      expect(rms(2 * sec, 3 * sec), greaterThan(0.05 * rms(0, sec)));
      expect(rms(4 * sec, 5 * sec - 1000), lessThan(rms(0, sec)));
      expect(rms(w.s.length - 2000, w.s.length), lessThan(0.01));
      // Soft attack: the first 20 ms is quiet compared with the peak.
      expect(peakOf(w.s.take((0.02 * w.rate).round()).toList()), lessThan(0.5 * peakOf(w.s)));
    });

    test('generator script exists and is pure Python', () {
      final f = File('../scripts/make_yoga_sounds.py');
      expect(f.existsSync(), isTrue);
      final src = f.readAsStringSync();
      expect(src, contains('yoga_drum.wav'));
      expect(src, isNot(contains('import numpy')));
    });
  });
}
