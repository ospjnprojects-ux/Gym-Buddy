/// Settings > MENU (ADDENDUM F2): the models and the two data files.
///
/// GROUPS ARE DATA, NOT CODE: assets/food/menu_groups.json holds the groups
/// (id, English + Telugu name, sort order) and assets/food/menu_assignments.json
/// maps an item id to a group id. Both parsers NEVER throw: a missing or broken
/// file gives the built-in 'unsorted' group / no assignments, bad rows are
/// skipped, and 'unsorted' is always present. Pure Dart (no Flutter imports).
library;

import 'dart:convert';

const menuGroupsAsset = 'assets/food/menu_groups.json';
const menuAssignmentsAsset = 'assets/food/menu_assignments.json';

/// The group every item falls back to.
const unsortedGroupId = 'unsorted';

/// One menu group ('Solid', 'Liquid', ...).
class MenuGroup {
  const MenuGroup({required this.id, required this.nameEn, this.nameTe = '', this.transliteration = '', this.sort = 0});

  final String id, nameEn, nameTe, transliteration;
  final num sort;

  bool get isUnsorted => id == unsortedGroupId;

  static const unsorted = MenuGroup(
    id: unsortedGroupId,
    nameEn: 'Unsorted',
    nameTe: 'వర్గం లేనివి',
    transliteration: 'vargam lenivi',
  );

  @override
  String toString() => 'MenuGroup($id)';
}

String _s(Object? v) => v == null ? '' : '$v'.trim();

/// Group ids are compared in this form ("Junk food" -> "junk_food").
String normalizeGroupId(Object? raw) => _s(raw).toLowerCase().replaceAll(RegExp(r'[\s-]+'), '_');

/// Parses menu_groups.json: `{"groups": [...]}` or a bare list. Rows without
/// an id are skipped, the first of duplicate ids wins, a missing English name
/// falls back to the id, a missing/odd sort keeps the file order, and
/// 'unsorted' is added when the file lacks it. Sorted by `sort`, then file order.
List<MenuGroup> parseMenuGroups(String? text) {
  Object? j;
  try {
    j = text == null ? null : jsonDecode(text);
  } catch (_) {
    j = null;
  }
  if (j is Map) j = j['groups'];
  final rows = j is List ? j : const [];
  final out = <(int, MenuGroup)>[];
  final seen = <String>{};
  for (final (n, r) in rows.indexed) {
    if (r is! Map) continue;
    final id = normalizeGroupId(r['id']);
    if (id.isEmpty || !seen.add(id)) continue;
    final en = _s(r['name_en'] ?? r['name']);
    final sort = r['sort'];
    out.add((
      n,
      MenuGroup(
        id: id,
        nameEn: en.isEmpty ? id.replaceAll('_', ' ') : en,
        nameTe: _s(r['name_te']),
        transliteration: _s(r['te_transliteration']),
        sort: sort is num && sort.isFinite ? sort : 1e9 + n,
      ),
    ));
  }
  if (!seen.contains(unsortedGroupId)) out.add((-1, MenuGroup.unsorted));
  out.sort((a, b) {
    final c = a.$2.sort.compareTo(b.$2.sort);
    return c != 0 ? c : a.$1.compareTo(b.$1);
  });
  return [for (final e in out) e.$2];
}

/// Parses menu_assignments.json: `{"assignments": {itemId: groupId}}` or a
/// flat object. Keys starting with '_' and the 'version' key are notes, not
/// items; non-string values are skipped. Never throws.
Map<String, String> parseMenuAssignments(String? text) {
  Object? j;
  try {
    j = text == null ? null : jsonDecode(text);
  } catch (_) {
    return const {};
  }
  if (j is! Map) return const {};
  final m = j['assignments'] is Map ? j['assignments'] as Map : j;
  return {
    for (final e in m.entries)
      if (e.key is String && !(e.key as String).startsWith('_') && e.key != 'version' && e.key != 'assignments')
        if (_s(e.key).isNotEmpty && e.value is String && normalizeGroupId(e.value).isNotEmpty)
          _s(e.key): normalizeGroupId(e.value),
  };
}

/// Where a menu item comes from.
enum MenuKind {
  /// assets/food/ingredients.json
  ingredient,

  /// assets/food/dishes_to_define.json (recipes not defined yet: drafts)
  dish,

  /// a food the user logged / added in Diet (by name)
  logged,

  /// a scanned packaged product (barcode)
  product;

  String get label => switch (this) {
    ingredient => 'Ingredient',
    dish => 'Dish',
    logged => 'Logged food',
    product => 'Product',
  };

  /// Prefix of the item id ("ingredient:rice").
  String get prefix => switch (this) {
    ingredient => 'ingredient',
    dish => 'dish',
    logged => 'food',
    product => 'product',
  };
}

/// A dish of dishes_to_define.json (name only, or described by the owner).
class DishDraft {
  const DishDraft({
    required this.id,
    required this.nameEn,
    this.nameTe = '',
    this.transliteration = '',
    this.description = '',
    this.keyIngredientIds = const [],
    this.status = '',
    this.notes = '',
  });

  final String id, nameEn, nameTe, transliteration, description, status, notes;
  final List<String> keyIngredientIds;

  static DishDraft? tryJson(Object? r) {
    if (r is! Map) return null;
    final id = _s(r['id']), en = _s(r['name_en']);
    if (id.isEmpty || en.isEmpty) return null;
    return DishDraft(
      id: id,
      nameEn: en,
      nameTe: _s(r['name_te'] ?? r['name_te_draft']),
      transliteration: _s(r['te_transliteration']),
      description: _s(r['description']),
      keyIngredientIds: [
        if (r['key_ingredient_ids'] is List)
          for (final k in r['key_ingredient_ids'] as List)
            if (_s(k).isNotEmpty) _s(k),
      ],
      status: _s(r['status']),
      notes: _s(r['notes']),
    );
  }
}

/// Parses dishes_to_define.json (`{"items": [...]}` or a list). Never throws;
/// duplicate ids keep the first.
List<DishDraft> parseDishes(String? text) {
  Object? j;
  try {
    j = text == null ? null : jsonDecode(text);
  } catch (_) {
    return const [];
  }
  if (j is Map) j = j['items'] ?? j['dishes'];
  if (j is! List) return const [];
  final seen = <String>{};
  return [
    for (final r in j)
      if (DishDraft.tryJson(r) case final d? when seen.add(d.id)) d,
  ];
}

/// One row of the menu. [payload] is the source object (Ingredient,
/// DishDraft, LoggedFood, OffProduct) the facts page shows.
class MenuItem {
  const MenuItem({
    required this.kind,
    required this.key,
    required this.nameEn,
    this.nameTe = '',
    this.transliteration = '',
    this.aliases = const [],
    this.refGroup = '',
    this.draft = false,
    this.loggedCount = 0,
    this.photoPath,
    this.payload,
  });

  final MenuKind kind;

  /// The id inside its source ('rice', a barcode, a lower-case food name).
  final String key;
  final String nameEn, nameTe, transliteration;
  final List<String> aliases;

  /// The source's own group ('cereals & millets'), shown as a hint; the MENU
  /// group is resolved by the catalog.
  final String refGroup;

  /// A to-define dish (no recipe yet).
  final bool draft;

  /// How often the user logged it (0 = never).
  final int loggedCount;

  /// A product photo on this phone (absolute path), if any.
  final String? photoPath;
  final Object? payload;

  /// "ingredient:rice", "dish:pappu", "food:eggs", "product:8901234567890".
  String get id => '${kind.prefix}:$key';

  bool get hasTelugu => nameTe.trim().isNotEmpty;

  String get searchText => [nameEn, nameTe, transliteration, ...aliases, if (kind == MenuKind.product) key].join(' ').toLowerCase();

  MenuItem withLogged(int n) => MenuItem(
    kind: kind,
    key: key,
    nameEn: nameEn,
    nameTe: nameTe,
    transliteration: transliteration,
    aliases: aliases,
    refGroup: refGroup,
    draft: draft,
    loggedCount: loggedCount + n,
    photoPath: photoPath,
    payload: payload,
  );

  @override
  String toString() => 'MenuItem($id)';
}

/// A food the user logged in Diet, folded by name.
class LoggedFood {
  const LoggedFood({required this.name, required this.count, this.lastDate = '', this.lastQuantity, this.kcal, this.proteinG, this.carbsG, this.fatG, this.barcode});
  final String name, lastDate;
  final int count;
  final String? lastQuantity, barcode;
  final double? kcal, proteinG, carbsG, fatG;
}
