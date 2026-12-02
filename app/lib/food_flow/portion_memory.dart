/// LAST PORTION PER FOOD (ADDENDUM G1-B "less typing"): the portion step
/// starts on what the user ate last time of this food. Local only (one
/// SharedPreferences JSON value, capped); a broken value reads as empty.
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../food_model.dart';

/// Where the memory lives (memory in tests).
abstract class PortionMemoryStore {
  Future<String?> read();
  Future<void> write(String v);
}

class PrefsPortionMemoryStore implements PortionMemoryStore {
  static const key = 'food_last_portion_v1';

  @override
  Future<String?> read() async => (await SharedPreferences.getInstance()).getString(key);

  @override
  Future<void> write(String v) async => (await SharedPreferences.getInstance()).setString(key, v);
}

class MemoryPortionStore implements PortionMemoryStore {
  String? value;

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String v) async => value = v;
}

class PortionMemory {
  PortionMemory({PortionMemoryStore? store, DateTime Function()? clock})
    : store = store ?? PrefsPortionMemoryStore(),
      clock = clock ?? DateTime.now;

  static PortionMemory instance = PortionMemory();
  static void resetForTests() => instance = PortionMemory(store: MemoryPortionStore());

  final PortionMemoryStore store;
  final DateTime Function() clock;

  /// Foods remembered at most (the oldest go first).
  static const cap = 300;

  Future<Map<String, Map<String, dynamic>>> _all() async {
    try {
      final raw = await store.read();
      final j = raw == null ? null : jsonDecode(raw);
      if (j is! Map) return {};
      return {
        for (final e in j.entries)
          if (e.value is Map) '${e.key}': Map<String, dynamic>.from(e.value as Map),
      };
    } catch (_) {
      return {};
    }
  }

  /// The last portion of the food with [key] (FoodChoice.memoryKey).
  Future<FoodPortion?> last(String key) async => FoodPortion.tryJson((await _all())[key]?['portion']);

  Future<void> remember(String key, FoodPortion p) async {
    try {
      final all = await _all();
      all[key] = {'portion': p.toJson(), 'at': clock().toUtc().toIso8601String()};
      if (all.length > cap) {
        final keys = all.keys.toList()..sort((a, b) => '${all[a]!['at']}'.compareTo('${all[b]!['at']}'));
        for (final k in keys.take(all.length - cap)) {
          all.remove(k);
        }
      }
      await store.write(jsonEncode(all));
    } catch (_) {}
  }
}
