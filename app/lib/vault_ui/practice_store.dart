// Where the practice counters live (SharedPreferences). Counters only: no
// PIN, no object, no key (lib/vault itself never touches prefs).
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../vault/recovery.dart';

class PrefsPracticeStore implements PracticeStore {
  String _k(String u) => 'vault_practice_$u';
  @override
  Future<PracticeState?> read(String userId) async {
    final raw = (await SharedPreferences.getInstance()).getString(_k(userId));
    if (raw == null) return null;
    try {
      return PracticeState.fromJson(jsonDecode(raw) as Map);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write(String userId, PracticeState s) async =>
      (await SharedPreferences.getInstance()).setString(_k(userId), jsonEncode(s.toJson()));

  @override
  Future<void> delete(String userId) async => (await SharedPreferences.getInstance()).remove(_k(userId));
}
