/// ADD FOOD (ADDENDUM G1-B item 3): a sheet with the search field focused and
/// the keyboard up, over recent foods, Menu items (ingredients, dishes),
/// logged foods and scanned products. The scanner icon sits INSIDE the search
/// field. Every result is one tap straight to the portion step; 'Add a new
/// food' (the form) is the LAST option, after the list.
library;

import 'package:flutter/material.dart';

import '../food_model.dart';
import '../label_ui/product_image.dart' show ProductImages, productThumb;
import '../menu/menu_catalog.dart';
import 'portion.dart';

/// What the sheet shows: the recent foods (newest first, distinct names) and
/// the Menu (null when it could not be loaded).
class AddFoodData {
  const AddFoodData({this.recents = const [], this.menu});
  final List<FoodEntry> recents;
  final MenuData? menu;

  /// Newest entry by lower-case name (for "eat it again" values).
  Map<String, FoodEntry> get latestByName => {
    for (final e in recents.reversed) e.name.trim().toLowerCase(): e,
  };

  OffProduct? productFor(String? barcode) {
    if (barcode == null || menu == null) return null;
    for (final i in menu!.items) {
      if (i.kind == MenuKind.product && i.key == barcode && i.payload is OffProduct) return i.payload as OffProduct;
    }
    return null;
  }
}

/// The phone's real sources (diary + Menu catalog). Never throws.
Future<AddFoodData> loadAddFoodData() async {
  List<FoodEntry> recents = const [];
  MenuData? menu;
  try {
    recents = await FoodDb.instance.recent(limit: 200);
  } catch (_) {}
  try {
    menu = await MenuCatalog().load();
  } catch (_) {}
  return AddFoodData(recents: recents, menu: menu);
}

/// What the user picked.
sealed class AddPick {
  const AddPick();
}

class AddPickChoice extends AddPick {
  const AddPickChoice(this.choice);
  final FoodChoice choice;
}

class AddPickScan extends AddPick {
  const AddPickScan();
}

class AddPickNew extends AddPick {
  const AddPickNew(this.name);
  final String name;
}

/// A recent diary entry as something to eat: the saved product when it has
/// one (fresh per-100 values), else the entry itself.
FoodChoice choiceForRecent(FoodEntry e, AddFoodData d) {
  final p = d.productFor(e.barcode);
  if (p != null && p.hasNutrition) return FoodChoice.product(p);
  return FoodChoice.entry(e);
}

/// A Menu item as something to eat. Products use their per-100 values; a
/// food logged before uses its last entry; otherwise only the amount is noted.
FoodChoice choiceForMenuItem(MenuItem i, Map<String, FoodEntry> latestByName) {
  final p = i.payload;
  if (p is OffProduct) return FoodChoice.product(p);
  for (final n in [i.nameEn, i.nameTe, i.transliteration]) {
    final e = latestByName[n.trim().toLowerCase()];
    if (n.trim().isNotEmpty && e != null) return FoodChoice.entry(e);
  }
  return FoodChoice.named(i.nameEn, kindLabel: i.kind.label);
}

/// Opens the sheet. [load] replaces the real sources (tests); product
/// pictures are then only looked up through [preload] when given.
Future<AddPick?> showAddFoodSheet(
  BuildContext context, {
  Future<AddFoodData> Function()? load,
  Future<void> Function(Iterable<String?>)? preload,
}) => showModalBottomSheet<AddPick>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  useSafeArea: true,
  builder: (_) => AddFoodSheet(load: load ?? loadAddFoodData, preload: load == null ? ProductImages.preload : preload),
);

class AddFoodSheet extends StatefulWidget {
  const AddFoodSheet({super.key, required this.load, this.preload});
  final Future<AddFoodData> Function() load;

  /// Resolves product pictures into the thumbnail cache (null = none).
  final Future<void> Function(Iterable<String?>)? preload;

  @override
  State<AddFoodSheet> createState() => _AddFoodSheetState();
}

/// One row of the list.
typedef _Row = ({String key, String title, String? sub, String? barcode, IconData icon, FoodChoice Function() choice});

class _AddFoodSheetState extends State<AddFoodSheet> {
  final _q = TextEditingController();
  AddFoodData? _d;

  @override
  void initState() {
    super.initState();
    widget.load().then((d) async {
      try {
        await widget.preload?.call([
          ...d.recents.map((e) => e.barcode),
          for (final i in d.menu?.items ?? const <MenuItem>[])
            if (i.kind == MenuKind.product) i.key,
        ]);
      } catch (_) {}
      if (mounted) setState(() => _d = d);
    }, onError: (_) {
      if (mounted) setState(() => _d = const AddFoodData());
    });
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  static String _kcal(double v) => '${fmtNum(v, 0)} kcal';

  static IconData _icon(MenuKind k) => switch (k) {
    MenuKind.ingredient => Icons.eco_outlined,
    MenuKind.dish => Icons.ramen_dining_outlined,
    MenuKind.logged => Icons.history,
    MenuKind.product => Icons.inventory_2_outlined,
  };

  /// Recent rows first, then Menu items (products, logged foods, dishes,
  /// ingredients) not already shown as recent.
  List<(String, List<_Row>)> _sections(AddFoodData d) {
    final q = _q.text.trim().toLowerCase();
    final words = q.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    final latest = d.latestByName;
    final recentRows = <_Row>[];
    final shownNames = <String>{}, shownBarcodes = <String>{};
    final recents = q.isEmpty ? d.recents.take(8) : d.recents;
    for (final e in recents) {
      final name = e.name.trim();
      if (words.isNotEmpty && !words.every('${name.toLowerCase()} ${e.barcode ?? ''}'.contains)) continue;
      if (recentRows.length >= (q.isEmpty ? 8 : 5)) break;
      shownNames.add(name.toLowerCase());
      if (e.barcode != null) shownBarcodes.add(e.barcode!);
      recentRows.add((
        key: 'recent-${name.toLowerCase()}',
        title: name,
        sub: ['Recent', ?e.quantity, _kcal(e.calories)].join(' · '),
        barcode: e.barcode,
        icon: Icons.history,
        choice: () => choiceForRecent(e, d),
      ));
    }
    final menu = d.menu;
    final items = menu == null ? const <MenuItem>[] : (q.isEmpty ? menu.items : menu.search(q));
    int order(MenuItem i) => switch (i.kind) {
      MenuKind.product => 0,
      MenuKind.logged => 1,
      _ when i.loggedCount > 0 => 2,
      _ => 3,
    };
    final sorted = [for (final (n, i) in items.indexed) (n, i)]
      ..sort((a, b) {
        final c = order(a.$2).compareTo(order(b.$2));
        return c != 0 ? c : a.$1.compareTo(b.$1);
      });
    final menuRows = <_Row>[];
    for (final (_, i) in sorted) {
      if (i.kind == MenuKind.product ? shownBarcodes.contains(i.key) : shownNames.contains(i.nameEn.trim().toLowerCase())) {
        continue;
      }
      final p = i.payload;
      final sub = [
        i.kind.label,
        if (p is OffProduct && p.kcal100 != null) '${fmtNum(p.kcal100!, 0)} kcal / 100 ${p.packUnit == 'ml' ? 'ml' : 'g'}',
        if (i.hasTelugu && i.nameTe != i.nameEn) i.nameTe,
      ].join(' · ');
      menuRows.add((
        key: 'menu-${i.id}',
        title: i.nameEn,
        sub: sub,
        barcode: i.kind == MenuKind.product ? i.key : null,
        icon: _icon(i.kind),
        choice: () => choiceForMenuItem(i, latest),
      ));
    }
    return [
      if (recentRows.isNotEmpty) ('Recent', recentRows),
      if (menuRows.isNotEmpty) (q.isEmpty ? 'Menu' : 'Matches', menuRows),
    ];
  }

  Widget _tile(_Row r) => ListTile(
    key: ValueKey('add-${r.key}'),
    minTileHeight: 60,
    leading: productThumb(r.barcode) ?? CircleAvatar(child: Icon(r.icon)),
    title: Text(r.title, maxLines: 1, overflow: TextOverflow.ellipsis),
    subtitle: r.sub == null ? null : Text(r.sub!, maxLines: 1, overflow: TextOverflow.ellipsis),
    trailing: const Icon(Icons.chevron_right),
    onTap: () => Navigator.of(context).pop(AddPickChoice(r.choice())),
  );

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final d = _d;
    final sections = d == null ? const <(String, List<_Row>)>[] : _sections(d);
    final typed = _q.text.trim();
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: FractionallySizedBox(
        heightFactor: 0.94,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: TextField(
                key: const ValueKey('add-search'),
                controller: _q,
                autofocus: true,
                textCapitalization: TextCapitalization.sentences,
                textInputAction: TextInputAction.search,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  hintText: 'Search food, dish or product',
                  prefixIcon: const Icon(Icons.search),
                  border: const OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(28))),
                  suffixIcon: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (typed.isNotEmpty)
                        IconButton(
                          key: const ValueKey('add-clear'),
                          tooltip: 'Clear',
                          onPressed: () => setState(_q.clear),
                          icon: const Icon(Icons.close),
                        ),
                      IconButton(
                        key: const ValueKey('add-scan'),
                        tooltip: 'Scan barcode',
                        onPressed: () => Navigator.of(context).pop(const AddPickScan()),
                        icon: const Icon(Icons.qr_code_scanner),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Expanded(
              child: d == null
                  ? const Center(child: CircularProgressIndicator())
                  : ListView(
                      key: const ValueKey('add-list'),
                      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                      children: [
                        for (final (title, rows) in sections) ...[
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 8, 16, 2),
                            child: Text(title, style: t.titleSmall?.copyWith(color: cs.primary)),
                          ),
                          for (final r in rows) _tile(r),
                        ],
                        if (sections.isEmpty && typed.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                            child: Text('Nothing found for "$typed".', key: const ValueKey('add-none'), style: t.bodyLarge),
                          ),
                        const Divider(height: 24),
                        // The form is the LAST option, when nothing above fits.
                        ListTile(
                          key: const ValueKey('add-new'),
                          minTileHeight: 60,
                          leading: const CircleAvatar(child: Icon(Icons.edit_note)),
                          title: Text(typed.isEmpty ? 'Add a new food' : 'Add a new food: "$typed"'),
                          subtitle: const Text('Type the name and calories'),
                          onTap: () => Navigator.of(context).pop(AddPickNew(typed)),
                        ),
                        const SizedBox(height: 16),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
