/// Settings > MENU (ADDENDUM F2): the user's OWN group choices, stored on this
/// phone per user. They win over assets/food/menu_assignments.json.
///
/// Storage: one SharedPreferences string per user, JSON
/// `{"v": 1, "a": {itemId: groupId}}`. Safe migrations:
///  - no value              -> no choices;
///  - a bare map (v0 shape) -> read as the choices;
///  - a newer "v" we do not know -> its "a" map is still read, and the
///    value is NOT rewritten until the user changes something;
///  - broken JSON           -> no choices, and the broken text is kept under
///    `<key>_broken` before the next write replaces it (nothing is lost silently).
/// Never throws into the UI.
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../db.dart' show Scope;

abstract class MenuGroupStore {
  /// itemId -> groupId chosen by the user.
  Future<Map<String, String>> all();

  /// [groupId] null removes the choice (back to the file / Unsorted).
  Future<void> set(String itemId, String? groupId);
}

class MemoryMenuGroupStore implements MenuGroupStore {
  MemoryMenuGroupStore([Map<String, String>? initial]) : data = {...?initial};
  final Map<String, String> data;

  @override
  Future<Map<String, String>> all() async => Map.of(data);

  @override
  Future<void> set(String itemId, String? groupId) async {
    if (groupId == null) {
      data.remove(itemId);
    } else {
      data[itemId] = groupId;
    }
  }
}

const menuStoreVersion = 1;

/// Decodes a stored value (see the library doc). Pure, never throws.
({Map<String, String> choices, bool broken}) decodeMenuChoices(String? raw) {
  if (raw == null || raw.trim().isEmpty) return (choices: const {}, broken: false);
  Object? j;
  try {
    j = jsonDecode(raw);
  } catch (_) {
    return (choices: const {}, broken: true);
  }
  if (j is! Map) return (choices: const {}, broken: true);
  final m = j.containsKey('v') ? j['a'] : j;
  if (m is! Map) return (choices: const {}, broken: j.containsKey('v') && j['a'] != null);
  return (
    choices: {
      for (final e in m.entries)
        if (e.key is String && e.value is String && (e.key as String).isNotEmpty && (e.value as String).isNotEmpty)
          e.key as String: e.value as String,
    },
    broken: false,
  );
}

String encodeMenuChoices(Map<String, String> choices) => jsonEncode({'v': menuStoreVersion, 'a': choices});

class PrefsMenuGroupStore implements MenuGroupStore {
  static String key(String uid) => 'menu_groups_$uid';

  Future<SharedPreferences> get _p => SharedPreferences.getInstance();

  @override
  Future<Map<String, String>> all() async {
    try {
      return decodeMenuChoices((await _p).getString(key(Scope.uid))).choices;
    } catch (_) {
      return const {};
    }
  }

  @override
  Future<void> set(String itemId, String? groupId) async {
    try {
      final p = await _p;
      final k = key(Scope.uid);
      final raw = p.getString(k);
      final d = decodeMenuChoices(raw);
      if (d.broken && raw != null) await p.setString('${k}_broken', raw);
      final next = {...d.choices};
      if (groupId == null) {
        next.remove(itemId);
      } else {
        next[itemId] = groupId;
      }
      await p.setString(k, encodeMenuChoices(next));
    } catch (_) {}
  }
}
