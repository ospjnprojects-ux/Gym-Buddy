// Shared fakes for the food_* tests (ADDENDUM Q1): the small fixture
// reference, a scripted transport and a facade wired to memory stores.
import 'dart:io';

import 'package:gymbuddy/food/food_facade.dart';
import 'package:gymbuddy/food/review_sender.dart';
import 'package:gymbuddy/food/review_store.dart';
import 'package:gymbuddy/gems/gem_store.dart';

const fixturePath = 'test/fixtures/food_ingredients_small.json';

Future<String> readFixture([String path = fixturePath]) => File(path).readAsString();

Future<IngredientRepo> fixtureRepo() async => IngredientRepo.parse(await readFixture());

/// A transport that answers from a script: each call takes the next result
/// (the last one repeats) and records the posted batches.
class FakeTransport implements ReviewTransport {
  FakeTransport([List<ReviewPostResult>? script]) : script = script ?? [const ReviewPostResult(status: 200)];
  final List<ReviewPostResult> script;
  final batches = <List<Map<String, Object?>>>[];
  // Client ids the "server" already stored (idempotence like the real one).
  final known = <String>{};

  @override
  Future<ReviewPostResult> post(List<Map<String, Object?>> answers) async {
    batches.add(answers);
    final i = batches.length - 1;
    final r = script[i < script.length ? i : script.length - 1];
    if (!r.ok) return r;
    var stored = 0, dups = 0;
    for (final a in answers) {
      known.add(a['client_id']! as String) ? stored++ : dups++;
    }
    return ReviewPostResult(status: 200, stored: stored, duplicates: dups);
  }
}

/// Everything in memory, a movable clock.
class FoodRig {
  FoodRig({FakeTransport? transport, DateTime? start, ReviewStore? store, int batchSize = 50}) {
    now = start ?? DateTime.utc(2026, 11, 2, 10);
    this.transport = transport ?? FakeTransport();
    this.store = store ?? MemoryReviewStore();
    gemStore = MemoryGemStore();
    gems = Gems(store: gemStore, clock: () => now, context: () async => throw StateError('unused'));
    sender = ReviewSender(store: this.store, transport: this.transport, clock: () => now, batchSize: batchSize);
    food = FoodKnowledge(
      loadRepo: fixtureRepo,
      store: this.store,
      sender: sender,
      gems: gems,
      clock: () => now,
    );
  }
  late DateTime now;
  late final FakeTransport transport;
  late final ReviewStore store;
  late final MemoryGemStore gemStore;
  late final Gems gems;
  late final ReviewSender sender;
  late final FoodKnowledge food;
}
