// ADDENDUM Q1 food data layer: models, the offline asset loader, search,
// the review store (memory + sqflite), the v17 migration and the vault list.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/db.dart';
import 'package:gymbuddy/food/food_models.dart';
import 'package:gymbuddy/food/ingredient_repo.dart';
import 'package:gymbuddy/food/review_store.dart';
import 'package:gymbuddy/vault/item_codec.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'food_fakes.dart';

ReviewAnswer _a(String id, String ing, Verdict v, DateTime at, {String field = reviewFieldName, String? sug}) =>
    ReviewAnswer(clientId: id, ingredientId: ing, field: field, verdict: v, at: at, suggestion: sug);

void main() {
  group('models and loader', () {
    test('parses the fixture: skips bad rows, normalises origin and flags', () async {
      final repo = await fixtureRepo();
      expect(repo.length, 12);
      final mango = repo.byId('mango')!;
      expect(mango.nameTe, 'మామిడి');
      expect(mango.transliteration, 'mamidi');
      expect(mango.origin, Origin.native);
      expect(mango.hasIfct, isTrue);
      expect(mango.uncertain, isFalse);
      expect(repo.byId('papaya')!.uncertain, isTrue);
      expect(repo.byId('wheat')!.origin, Origin.unsure); // 'na' / 'N tradition'
      expect(repo.byId('salt')!.hasTelugu, isFalse);
      expect(repo.byId('ragi')!.verified, isTrue);
      expect(repo.byId('mango')!.verified, isFalse);
      expect(repo.groups, ['fruits', 'vegetables (kura)', 'cereals & millets', 'others']);
    });

    test('accepts a plain list, drops duplicates, never throws on junk', () {
      final r = IngredientRepo.parse('[{"id":"a","name_en":"A"},{"id":"a","name_en":"B"},5,{"id":"c"}]');
      expect([for (final i in r.all) i.nameEn], ['A']);
      expect(IngredientRepo.parse('not json').isEmpty, isTrue);
      expect(IngredientRepo.parse('{"x":1}').isEmpty, isTrue);
      // Weak confidence means uncertain when the flag is missing.
      expect(IngredientRepo.parse('[{"id":"a","name_en":"A","confidence":"draft"}]').all.single.uncertain, isTrue);
    });

    test('load() reads through the injected reader (offline) and survives a missing asset', () async {
      String? asked;
      final r = await IngredientRepo.load(read: (p) async {
        asked = p;
        return readFixture();
      });
      expect(asked, foodAssetPath);
      expect(r.length, 12);
      expect((await IngredientRepo.load(read: (_) async => throw Exception('missing'))).isEmpty, isTrue);
    });

    test('the real bundled asset (when present) loads and every id is unique', () async {
      final f = File('assets/food/ingredients.json');
      if (!f.existsSync()) return;
      final repo = IngredientRepo.parse(await f.readAsString());
      expect(repo.length, greaterThan(100));
      expect(repo.all.where((i) => i.hasTelugu).length, greaterThan(100));
      expect(repo.groups, isNotEmpty);
    });

    test('search: English, Telugu, transliteration, alias, group filter, prefix first', () async {
      final repo = await fixtureRepo();
      expect(repo.search('mango').map((i) => i.id), ['mango']);
      expect(repo.search('మామిడి').map((i) => i.id), ['mango']);
      expect(repo.search('VANKAYA').map((i) => i.id), ['brinjal']);
      expect(repo.search('eggplant').map((i) => i.id), ['brinjal']);
      expect(repo.search('', group: 'cereals & millets').map((i) => i.id), ['rice', 'wheat', 'ragi']);
      expect(repo.search('a', group: 'fruits').map((i) => i.id).first, 'banana'); // its transliteration 'arati' starts with a
      expect(repo.search('zzz'), isEmpty);
    });

    test('answers: wire form, row round trip, text cleaning', () {
      final at = DateTime.utc(2026, 11, 2, 9, 30);
      final a = _a('c1', 'mango', Verdict.wrong, at, sug: 'మామిడిపండు');
      expect(a.toWire(), {
        'client_id': 'c1',
        'item_id': 'mango',
        'field': 'name_te',
        'verdict': 'wrong',
        'suggestion': 'మామిడిపండు',
        'at': '2026-11-02T09:30:00.000Z',
      });
      final back = ReviewAnswer.tryRow(a.toRow('u', updatedAt: at))!;
      expect((back.clientId, back.verdict, back.suggestion, back.sent), ('c1', Verdict.wrong, 'మామిడిపండు', false));
      expect(a.markSent(at).sent, isTrue);
      expect(ReviewAnswer.tryRow({'id': 'x'}), isNull);
      expect(cleanText('  ', 5), isNull);
      expect(cleanText(' abcdefgh ', 5), 'abcde');
    });
  });

  group('review store (memory)', () {
    test('add, undo last, unsent queue, mark sent, counts', () async {
      final s = MemoryReviewStore();
      final t = DateTime.utc(2026, 11, 2, 10);
      await s.add(_a('1', 'mango', Verdict.correct, t), t);
      await s.add(_a('2', 'rice', Verdict.wrong, t.add(const Duration(minutes: 1))), t);
      await s.add(_a('3', 'okra', Verdict.unsure, t.add(const Duration(minutes: 2))), t);
      await s.add(_a('3', 'okra', Verdict.unsure, t), t); // same client id: ignored
      expect((await s.unsent()).map((a) => a.clientId), ['1', '2', '3']);
      expect((await s.undoLast(t))!.clientId, '3');
      await s.markSent(['1'], t);
      final all = await s.all();
      expect(all.map((a) => a.clientId), ['1', '2']);
      final c = countAnswers(all);
      expect((c.total, c.unsent, c.correct, c.wrong, c.unsure, c.ingredientsChecked), (2, 1, 1, 1, 0, 2));
      expect((await s.unsent()).map((a) => a.clientId), ['2']);
      expect(await MemoryReviewStore().undoLast(t), isNull);
    });

    test('a later "not sure" after "correct" un-settles the ingredient', () {
      final t = DateTime.utc(2026, 11, 2);
      final c = countAnswers([_a('1', 'mango', Verdict.correct, t), _a('2', 'mango', Verdict.unsure, t)]);
      expect(c.ingredientsChecked, 0);
      // fact answers do not count as a name check
      expect(countAnswers([_a('1', 'mango', Verdict.correct, t, field: reviewFieldFact)]).ingredientsChecked, 0);
    });
  });

  group('database', () {
    late Directory dir;
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      dir = Directory.systemTemp.createTempSync('gb_food_');
    });
    tearDownAll(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    String file(String n) => '${dir.path}${Platform.pathSeparator}$n.db';

    test('v17: fresh DB has food_review (local table); a v16 DB gets it and keeps its rows', () async {
      expect(dbVersion, 17);
      expect(localTables, contains('food_review'));
      expect(syncedTables, isNot(contains('food_review')));
      final fresh = await openGymDb(file('fresh'));
      expect(await fresh.getVersion(), 17);
      expect(await fresh.query('food_review'), isEmpty);
      await fresh.close();

      final path = file('v16');
      var db = await openGymDb(path);
      await db.insert('notes', Note(id: 'n1', title: 'kept', updatedAt: nowUtc()).toRow()..['user_id'] = 'u');
      await db.execute('DROP TABLE food_review');
      await db.execute('PRAGMA user_version = 16');
      await db.close();
      db = await openGymDb(path);
      expect(await db.getVersion(), 17);
      expect((await db.query('notes')).single['title'], 'kept');
      final cols = {for (final r in await db.rawQuery('PRAGMA table_info(food_review)')) r['name']};
      expect(
        cols,
        containsAll(['user_id', 'id', 'ingredient_id', 'field', 'verdict', 'suggestion', 'note', 'at', 'sent_at', 'updated_at', 'deleted']),
      );
      await db.close();
    });

    test('the vault backs the table up (id/updated_at/deleted columns exist)', () {
      final t = tableForName('food_review')!;
      expect(t.idColumn, 'id');
      expect(t.hasDeleted, isTrue);
      expect(t.category, VaultCategory.food);
      expect(tableForType(t.type), same(t));
    });

    test('DbReviewStore: per user, oldest first, undo hides, sent marks bump updated_at', () async {
      final db = await openGymDb(file('store'));
      final s = DbReviewStore(db: () async => db);
      final old = Scope.uid;
      addTearDown(() => Scope.uid = old);
      Scope.uid = 'u1';
      final t = DateTime.utc(2026, 11, 2, 10);
      await s.add(_a('a', 'mango', Verdict.correct, t), t);
      await s.add(_a('b', 'rice', Verdict.wrong, t.add(const Duration(minutes: 1)), sug: 'బియ్యము'), t);
      await s.add(_a('b', 'rice', Verdict.wrong, t), t); // duplicate client id
      expect((await s.all()).map((a) => a.clientId), ['a', 'b']);
      expect((await s.all()).last.suggestion, 'బియ్యము');

      final sentAt = t.add(const Duration(hours: 1));
      await s.markSent(['a'], sentAt);
      expect((await s.unsent()).map((a) => a.clientId), ['b']);
      final row = (await db.query('food_review', where: "id = 'a'")).single;
      expect(row['sent_at'], sentAt.toIso8601String());
      expect(row['updated_at'], sentAt.toIso8601String()); // the vault sees the change

      final undone = await s.undoLast(sentAt);
      expect(undone!.clientId, 'b');
      expect((await s.all()).map((a) => a.clientId), ['a']);
      expect((await db.query('food_review', where: "id = 'b'")).single['deleted'], 1);
      expect(await s.unsent(), isEmpty);

      Scope.uid = 'u2'; // another account starts empty
      expect(await s.all(), isEmpty);
      expect(await s.undoLast(t), isNull);
      await db.close();
    });
  });
}
