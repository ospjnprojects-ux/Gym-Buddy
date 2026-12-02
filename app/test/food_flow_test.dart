// ADDENDUM Q1 food flows through the facade: name checks, undo, the ruby
// awards (idempotent keys, daily caps), quiz payment, flags, and sending
// (manual, optional auto, batches, retry safety).
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/auth.dart';
import 'package:gymbuddy/food/food_facade.dart';
import 'package:gymbuddy/food/food_gems.dart';
import 'package:gymbuddy/food/review_sender.dart';
import 'package:gymbuddy/food/review_store.dart';
import 'package:gymbuddy/food/quiz_engine.dart';
import 'package:gymbuddy/gems/gem_engine.dart';
import 'package:gymbuddy/gems/gem_store.dart';
import 'package:gymbuddy/server_addresses.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'food_fakes.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('check names', () {
    test('queue: uncertain first, unchecked before "not sure"; progress follows answers', () async {
      final r = FoodRig();
      var q = await r.food.checkQueue();
      expect(q.total, 12);
      expect(q.done, 0);
      expect(q.cards.take(3).map((i) => i.id), ['papaya', 'okra', 'salt']); // uncertain, in file order
      expect(q.cards[3].uncertain, isFalse);
      final papaya = (await r.food.ingredient('papaya'))!;
      await r.food.check(papaya, Verdict.unsure);
      q = await r.food.checkQueue();
      expect(q.done, 0);
      expect(q.cards.last.id, 'papaya'); // revisit at the end
      await r.food.check(papaya, Verdict.correct);
      q = await r.food.checkQueue();
      expect((q.done, q.cards.length), (1, 11));
      expect(q.progress, closeTo(1 / 12, 1e-9));
    });

    test('saves at once with a uuid, keeps the suggestion only for "wrong", trims and cuts text', () async {
      final r = FoodRig();
      final mango = (await r.food.ingredient('mango'))!;
      final ok = await r.food.check(mango, Verdict.correct, suggestion: 'ignored', note: '  also aam  ');
      expect(ok.answer.suggestion, isNull);
      expect(ok.answer.note, 'also aam');
      expect(ok.answer.clientId, hasLength(36));
      final bad = await r.food.check(mango, Verdict.wrong, suggestion: '  మామిడి పండు ', note: 'x' * 900);
      expect(bad.answer.suggestion, 'మామిడి పండు');
      expect(bad.answer.note, hasLength(reviewMaxNote));
      expect(bad.answer.clientId, isNot(ok.answer.clientId));
      expect((await r.store.all()), hasLength(2));
      expect((await r.food.lastAnswerFor('mango'))!.verdict, Verdict.wrong);
      expect(await r.food.lastAnswerFor('rice'), isNull);
    });

    test('undo last hides the newest answer; counts follow; the ruby is not taken back', () async {
      final r = FoodRig();
      final mango = (await r.food.ingredient('mango'))!, rice = (await r.food.ingredient('rice'))!;
      await r.food.check(mango, Verdict.correct);
      await r.food.check(rice, Verdict.wrong, suggestion: 'బియ్యము');
      var c = await r.food.counts();
      expect((c.total, c.unsent, c.correct, c.wrong, c.ingredientsChecked), (2, 2, 1, 1, 2));
      expect((await r.food.undoLast())!.ingredientId, 'rice');
      c = await r.food.counts();
      expect((c.total, c.wrong, c.ingredientsChecked), (1, 0, 1));
      expect(gemBalance(await r.gemStore.entries()), 2); // nothing subtracted
      // checking rice again pays nothing more (same idempotent key)
      final again = await r.food.check(rice, Verdict.correct);
      expect(again.gems.earned, isFalse);
      expect(gemBalance(await r.gemStore.entries()), 2);
      expect((await r.food.undoLast())!.verdict, Verdict.correct);
      await r.food.undoLast();
      expect(await r.food.undoLast(), isNull);
    });

    test('changes notifier ticks on answer and undo', () async {
      final r = FoodRig();
      var n = 0;
      r.food.changes.addListener(() => n++);
      await r.food.check((await r.food.ingredient('mango'))!, Verdict.correct);
      await r.food.undoLast();
      expect(n, 2);
    });
  });

  group('rubies', () {
    test('+1 per name checked with the key foodcheck:<id>:name_te, once per ingredient', () async {
      final r = FoodRig();
      final mango = (await r.food.ingredient('mango'))!;
      final a = await r.food.check(mango, Verdict.correct);
      expect(a.gems.total, GemConfig.foodCheck);
      expect(a.gems.added.single.key, 'foodcheck:mango:name_te');
      expect(a.gems.added.single.reason, gemReasonFoodCheck);
      expect((await r.food.check(mango, Verdict.wrong)).gems.earned, isFalse);
      expect(r.gems.balance.value, 1);
      expect(foodCheckKey('x'), 'foodcheck:x:name_te');
    });

    test('daily cap of name checks, resuming the next day (those names still pay once)', () async {
      final r = FoodRig();
      final repo = await r.food.repo();
      var paid = 0;
      for (var i = 0; i < repo.length; i++) {
        // 12 items only: lower the bar by checking every one, then simulate the cap
        // with pre-existing ledger rows below.
        paid += (await r.food.check(repo.all[i], Verdict.correct)).gems.total;
      }
      expect(paid, 12);
      // Fill today up to the cap with other food_check rows, then one more pays nothing.
      final extra = [
        for (var i = 0; i < GemConfig.foodCheckMaxPerDay - 12; i++)
          GemAward('foodcheck:filler$i:name_te', 1, gemReasonFoodCheck),
      ];
      await r.gemStore.add(extra, r.now);
      expect((await r.food.gemsLeftToday()).checks, 0);
      final late = FoodGems(r.gems, clock: () => r.now);
      expect((await late.payCheck('new_one')).earned, isFalse);
      r.now = r.now.add(const Duration(days: 1));
      expect((await FoodGems(r.gems, clock: () => r.now).payCheck('new_one')).total, 1);
    });

    test('quiz: +2 per correct answer, key quiz:<qid>:<day>, same question pays once a day, again tomorrow', () async {
      final r = FoodRig();
      final round = await r.food.newRound(seed: 11);
      final q = round.current!;
      final wrong = await r.food.answerQuiz(round, (q.correctIndex + 1) % q.options.length);
      expect(wrong!.correct, isFalse);
      expect(wrong.gems.earned, isFalse);
      expect(wrong.question.correct.text, q.correct.text); // the right answer to show
      final q2 = round.current!;
      final ok = await r.food.answerQuiz(round, q2.correctIndex);
      expect(ok!.correct, isTrue);
      expect(ok.gems.total, GemConfig.foodQuiz);
      expect(ok.gems.added.single.key, 'quiz:${q2.id}:2026-11-02');
      expect(ok.gems.added.single.reason, gemReasonFoodQuiz);

      // the same question again (a new round) the same day: no second payment
      final again = roundOf(q2);
      expect((await r.food.answerQuiz(again, q2.correctIndex))!.gems.earned, isFalse);
      r.now = r.now.add(const Duration(days: 1));
      expect((await r.food.answerQuiz(roundOf(q2), q2.correctIndex))!.gems.total, 2);
    });

    test('quiz daily cap', () async {
      final r = FoodRig();
      final filler = [
        for (var i = 0; i < GemConfig.foodQuizMaxPerDay; i++) GemAward('quiz:f$i:2026-11-02', 2, gemReasonFoodQuiz),
      ];
      await r.gemStore.add(filler, r.now);
      final round = await r.food.newRound(seed: 3);
      final q = round.current!;
      expect((await r.food.answerQuiz(round, q.correctIndex))!.gems.earned, isFalse);
      expect((await r.food.gemsLeftToday()).quiz, 0);
    });

    test('a failing wallet never breaks answering', () async {
      final r = FoodRig();
      final food = FoodKnowledge(
        loadRepo: fixtureRepo,
        store: r.store,
        sender: r.sender,
        gems: Gems(store: _BrokenGems(), clock: () => r.now),
        clock: () => r.now,
      );
      final res = await food.check((await food.ingredient('mango'))!, Verdict.correct);
      expect(res.gems.earned, isFalse);
      expect(await food.counts().then((c) => c.total), 1);
    });
  });

  group('quiz flags', () {
    test('flagging a name question makes an unsure name_te answer; others make a fact answer; no ruby', () async {
      final r = FoodRig();
      final repo = await r.food.repo();
      final en = QuizEngine0(repo).enToTe('mango');
      await r.food.flag(en, note: 'we say mamidi pandu');
      final origin = QuizEngine0(repo).origin('tomato');
      await r.food.flag(origin);
      final all = await r.store.all();
      expect(all[0].field, reviewFieldName);
      expect(all[0].verdict, Verdict.unsure);
      expect(all[0].note, 'Flagged in quiz: en_to_te - we say mamidi pandu');
      expect(all[1].field, reviewFieldFact);
      expect(all[1].note, 'Flagged in quiz: origin');
      expect(await r.gemStore.entries(), isEmpty);
      // the flagged name returns in the check queue (not settled)
      final q = await r.food.checkQueue();
      expect(q.cards.map((i) => i.id), contains('mango'));
      expect(q.done, 0);
    });

    test('a name marked wrong is left out of the next quiz round', () async {
      final r = FoodRig();
      await r.food.check((await r.food.ingredient('mango'))!, Verdict.wrong, suggestion: 'x');
      for (var seed = 0; seed < 15; seed++) {
        expect((await r.food.newRound(seed: seed)).questions.any((q) => q.ingredientId == 'mango'), isFalse);
      }
    });
  });

  group('sending', () {
    test('manual by default: nothing is sent until send(); then all marked sent', () async {
      final r = FoodRig();
      expect(await r.food.autoSend(), isFalse);
      await r.food.check((await r.food.ingredient('mango'))!, Verdict.correct);
      await r.food.check((await r.food.ingredient('rice'))!, Verdict.wrong, suggestion: 'బియ్యము', note: 'also vari');
      expect(r.transport.batches, isEmpty);
      expect(await r.food.unsentCount(), 2);
      final o = await r.food.send();
      expect(o.ok, isTrue);
      expect((o.sent, o.stored, o.duplicates, o.remaining), (2, 2, 0, 0));
      expect(await r.food.unsentCount(), 0);
      final wire = r.transport.batches.single;
      expect(wire[1], containsPair('item_id', 'rice'));
      expect(wire[1], containsPair('suggestion', 'బియ్యము'));
      expect(wire[1].keys.toSet(), {'client_id', 'item_id', 'field', 'verdict', 'suggestion', 'note', 'at'});
      expect(wire[0].keys.toSet(), {'client_id', 'item_id', 'field', 'verdict', 'at'});
      final again = await r.food.send(); // nothing to send
      expect(again.nothingToSend, isTrue);
      expect(r.transport.batches, hasLength(1));
      expect(sendPrivacyNote, contains('nothing else'));
    });

    test('the auto switch is saved per user and sends after each answer', () async {
      final r = FoodRig();
      await r.food.setAutoSend(true);
      expect(await r.food.autoSend(), isTrue);
      final res = await r.food.check((await r.food.ingredient('mango'))!, Verdict.correct);
      expect(res.sendOutcome!.sent, 1);
      expect(r.transport.batches, hasLength(1));
      await r.food.setAutoSend(false);
      await r.food.check((await r.food.ingredient('rice'))!, Verdict.correct);
      expect(r.transport.batches, hasLength(1));
      expect(await r.food.unsentCount(), 1);
      expect(await r.food.sendIfAuto(), isNull);
    });

    test('failure keeps everything unsent; retrying is safe (server idempotent on client_id)', () async {
      final r = FoodRig(
        transport: FakeTransport([const ReviewPostResult(error: 'down'), const ReviewPostResult(status: 200)]),
      );
      await r.food.check((await r.food.ingredient('mango'))!, Verdict.correct);
      final bad = await r.food.send();
      expect(bad.ok, isFalse);
      expect((bad.sent, bad.remaining), (0, 1));
      expect(bad.error, 'down');
      final good = await r.food.send();
      expect((good.ok, good.sent, good.stored), (true, 1, 1));
      // The "sent" mark was lost (phone crashed): the same ids go again and are duplicates.
      final id = r.transport.batches.first.single['client_id'];
      expect(r.transport.known, {id});
      final again = await r.transport.post(r.transport.batches.first);
      expect((again.stored, again.duplicates), (0, 1));
    });

    test('sends in batches and stops at the first failing batch', () async {
      final r = FoodRig(
        batchSize: 2,
        transport: FakeTransport([
          const ReviewPostResult(status: 200),
          const ReviewPostResult(status: 200),
          const ReviewPostResult(error: 'down'),
        ]),
      );
      final repo = await r.food.repo();
      for (final i in repo.all.take(7)) {
        await r.food.check(i, Verdict.correct);
      }
      final o = await r.food.send();
      expect(r.transport.batches.map((b) => b.length), [2, 2, 2]);
      expect((o.sent, o.remaining, o.ok), (4, 3, false));
      r.transport.script
        ..clear()
        ..add(const ReviewPostResult(status: 200));
      final rest = await r.food.send();
      expect((rest.sent, rest.remaining, rest.ok), (3, 0, true));
    });

    test('a second send while one runs does nothing', () async {
      final r = FoodRig();
      await r.food.check((await r.food.ingredient('mango'))!, Verdict.correct);
      final a = r.food.send(), b = r.food.send();
      final ob = await b;
      expect(ob.busy, isTrue);
      expect((await a).sent, 1);
      expect(r.transport.batches, hasLength(1));
    });

    test('a store that fails never throws out of send()', () async {
      final r = FoodRig(store: _BrokenStore());
      final o = await r.sender.send();
      expect(o.ok, isFalse);
    });
  });

  group('HttpReviewTransport', () {
    setUp(() {
      ServerAddresses.resetForTests();
      ServerAddresses.store = MemoryAddressStore([const SavedAddress(AddressKind.lan, 'http://192.168.1.5:8000')]);
    });

    test('posts {answers:[...]} with the bearer token to /api/food/review; reads stored/duplicates', () async {
      Session.token = 'tok';
      late http.Request seen;
      final t = HttpReviewTransport(
        client: MockClient((req) async {
          seen = req;
          return http.Response(jsonEncode({'ok': true, 'stored': 2, 'duplicates': 1}), 200);
        }),
      );
      final r = await t.post([
        {'client_id': 'c1', 'item_id': 'mango', 'field': 'name_te', 'verdict': 'correct', 'at': 'x'},
      ]);
      expect((r.ok, r.stored, r.duplicates), (true, 2, 1));
      expect(seen.method, 'POST');
      expect(seen.url.toString(), 'http://192.168.1.5:8000/api/food/review');
      expect(seen.headers['Authorization'], 'Bearer tok');
      expect(seen.headers['Content-Type'], contains('application/json'));
      expect(seen.headers['X-GymBuddy-Build'], isNotNull); // the usual identification headers
      expect((jsonDecode(seen.body) as Map).keys, ['answers']);
      expect(((jsonDecode(seen.body) as Map)['answers'] as List).single['item_id'], 'mango');
    });

    test('no token: asks to sign in without a request; errors become plain words', () async {
      Session.token = null;
      var calls = 0;
      final t = HttpReviewTransport(client: MockClient((_) async {
        calls++;
        return http.Response('{}', 200);
      }));
      final none = await t.post(const []);
      expect((none.ok, none.status, calls), (false, 401, 0));

      Session.token = 'tok';
      for (final (code, part) in [(404, 'cannot take'), (426, 'Update'), (500, 'HTTP 500'), (401, 'sign in'), (429, 'later')]) {
        final r = await HttpReviewTransport(client: MockClient((_) async => http.Response('secret server text', code))).post(const []);
        expect(r.ok, isFalse, reason: '$code');
        expect(r.error!.toLowerCase(), contains(part.toLowerCase()), reason: '$code');
        expect(r.error, isNot(contains('secret')));
      }
    });

    test('a network failure is a plain, retryable error (never an exception)', () async {
      Session.token = 'tok';
      final r = await HttpReviewTransport(client: MockClient((_) async => throw const SocketException('down'))).post(const []);
      expect(r.ok, isFalse);
      expect(r.status, 0);
      expect(r.error, contains('saved on this phone'));
    });
  });
}

/// A one-question round (to replay a question).
QuizRound roundOf(QuizQuestion q) => QuizRound([q]);

/// Builds specific questions without a round.
class QuizEngine0 {
  QuizEngine0(this.repo);
  final IngredientRepo repo;
  QuizQuestion enToTe(String id) => QuizEngine(repo).questionFor(QuizKind.enToTe, repo.byId(id)!)!;
  QuizQuestion origin(String id) => QuizEngine(repo).questionFor(QuizKind.origin, repo.byId(id)!)!;
}

class _BrokenGems implements GemStore {
  @override
  Future<List<GemEntry>> entries() async => throw StateError('no db');
  @override
  Future<List<GemEntry>> add(Iterable<GemAward> awards, DateTime now) async => throw StateError('no db');
}

class _BrokenStore extends MemoryReviewStore {
  @override
  Future<List<ReviewAnswer>> unsent({int limit = 50}) async => throw StateError('no db');
}
