// Shared harness of the food_ui_* tests (ADDENDUM Q1 UI): a FoodKnowledge
// on memory stores with a PRELOADED repo (no file I/O inside fake async), a
// movable clock and an app wrapper (light/dark, reduced motion).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:gymbuddy/food/food_facade.dart';
import 'package:gymbuddy/food/review_sender.dart';
import 'package:gymbuddy/food/review_store.dart';
import 'package:gymbuddy/gems/gem_store.dart';

import 'food_fakes.dart';
import 'today_fakes.dart' show goldenTheme;

/// The real bundled asset (184 ingredients) - for goldens.
IngredientRepo realRepo() => IngredientRepo.parse(File('assets/food/ingredients.json').readAsStringSync());

/// The small fixture (13 rows, 12 valid) - for flow tests.
IngredientRepo smallRepo() => IngredientRepo.parse(File(fixturePath).readAsStringSync());

class UiRig {
  UiRig(IngredientRepo repo, {FakeTransport? transport, DateTime? start}) {
    now = start ?? DateTime(2026, 11, 2, 10);
    this.transport = transport ?? FakeTransport();
    store = MemoryReviewStore();
    gems = Gems(store: MemoryGemStore(), clock: () => now, context: () async => throw StateError('unused'));
    sender = ReviewSender(store: store, transport: this.transport, clock: () => now);
    food = FoodKnowledge(loadRepo: () async => repo, store: store, sender: sender, gems: gems, clock: () => now);
  }
  late DateTime now;
  late final FakeTransport transport;
  late final MemoryReviewStore store;
  late final Gems gems;
  late final ReviewSender sender;
  late final FoodKnowledge food;
}

const shotKey = ValueKey('shot');

Widget uiApp(Widget home, {Brightness brightness = Brightness.light, bool still = true}) => RepaintBoundary(
  key: shotKey,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: goldenTheme(Brightness.light),
    darkTheme: goldenTheme(Brightness.dark),
    themeMode: brightness == Brightness.dark ? ThemeMode.dark : ThemeMode.light,
    builder: (c, child) => MediaQuery(data: MediaQuery.of(c).copyWith(disableAnimations: still), child: child!),
    home: home,
  ),
);
