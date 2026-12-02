/// Settings > MENU (ADDENDUM F2): every food item the app knows, searchable in
/// English and Telugu, filtered by MENU GROUP (data, not code; everything is
/// 'Unsorted' until the owner decides the grouping).
///
/// Layout (thumb zone): the list fills the screen; the group chips (one
/// sideways row, the shared HChips helper) and the search field sit at the
/// BOTTOM, above the keyboard. Each row: English name, Telugu name (+
/// transliteration), where it comes from, and its group as a button that
/// opens the group picker. Tapping a row opens its facts (ingredients: the
/// existing FactDetailScreen). No haptics here (taps are silent).
library;

import 'dart:io';

import 'package:flutter/material.dart';

import '../food_flow/food_flow.dart' show choiceForMenuItem, showPortionSheet;
import '../food_model.dart' show FoodDb, FoodEntry, ymd;
import '../food_ui/facts_screen.dart' show FactDetailScreen;
import '../food_ui/food_ui_common.dart';
import '../h_chips.dart';
import 'menu_catalog.dart';
import 'menu_item_screen.dart';

class MenuScreen extends StatefulWidget {
  const MenuScreen({super.key, this.catalog, this.recents});

  /// Tests pass a catalog on fakes; the app uses the phone's real sources.
  final MenuCatalog? catalog;

  /// G1-B: the diary's recent foods (last amounts for the eat sheet);
  /// default the phone's diary.
  final Future<List<FoodEntry>> Function()? recents;

  @override
  State<MenuScreen> createState() => _MenuScreenState();
}

class _MenuScreenState extends State<MenuScreen> {
  late final MenuCatalog _catalog = widget.catalog ?? MenuCatalog();
  final _search = TextEditingController();
  MenuData? _data;
  String? _group;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final d = await _catalog.load();
    if (mounted) setState(() => _data = d);
  }

  Future<void> _pickGroup(MenuItem item) async {
    final d = _data;
    if (d == null) return;
    final next = await showMenuGroupSheet(context, data: d, item: item);
    if (next == null || !mounted) return;
    final groupId = next.isEmpty ? null : next; // '' = back to the default
    await _catalog.setGroup(item.id, groupId);
    if (mounted) setState(() => _data = _data?.withChoice(item.id, groupId));
  }

  /// G1-B: the same eat sheet as Diet > + (portion step), logged for today.
  Future<void> _eat(MenuItem item) async {
    var latest = <String, FoodEntry>{};
    try {
      final l = await (widget.recents ?? () => FoodDb.instance.recent(limit: 200))();
      latest = {for (final e in l.reversed) e.name.trim().toLowerCase(): e};
    } catch (_) {}
    if (!mounted) return;
    final e = await showPortionSheet(context, choiceForMenuItem(item, latest), date: ymd(DateTime.now()));
    if (e == null) return;
    try {
      await FoodDb.instance.save(e);
    } catch (_) {}
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${e.name} added to today')));
    }
  }

  Future<void> _open(MenuItem item) async {
    final d = _data;
    if (d == null) return;
    final p = item.payload;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => item.kind == MenuKind.ingredient && p is Ingredient
            ? FactDetailScreen(ingredient: p)
            : MenuItemFactsScreen(item: item, data: d, catalog: _catalog),
      ),
    );
    // The facts page may have changed the group: read the choices again.
    if (mounted && item.kind != MenuKind.ingredient) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final d = _data;
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Menu')),
      body: d == null
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                Expanded(child: _list(d)),
                // Thumb zone: filters and search at the bottom.
                Material(
                  color: cs.surfaceContainer,
                  child: SafeArea(
                    top: false,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(height: 8),
                        SizedBox(height: 48, child: _chips(d)),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                          child: TextField(
                            key: const ValueKey('menu-search'),
                            controller: _search,
                            onChanged: (_) => setState(() {}),
                            textInputAction: TextInputAction.search,
                            decoration: InputDecoration(
                              prefixIcon: const Icon(Icons.search),
                              hintText: 'Search: dosa, దోసె or dose',
                              isDense: true,
                              border: const OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(28))),
                              suffixIcon: _search.text.isEmpty
                                  ? null
                                  : IconButton(
                                      key: const ValueKey('menu-search-clear'),
                                      tooltip: 'Clear',
                                      onPressed: () => setState(_search.clear),
                                      icon: const Icon(Icons.close),
                                    ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _chips(MenuData d) {
    final found = d.search(_search.text);
    final counts = d.counts(found);
    return HChips(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      children: [
        ChoiceChip(
          key: const ValueKey('menu-chip-all'),
          label: _ChipLabel(en: 'All', count: found.length),
          selected: _group == null,
          onSelected: (_) => setState(() => _group = null),
        ),
        for (final g in d.groups)
          ChoiceChip(
            key: ValueKey('menu-chip-${g.id}'),
            label: _ChipLabel(en: g.nameEn, te: g.nameTe, count: counts[g.id] ?? 0),
            selected: _group == g.id,
            onSelected: (_) => setState(() => _group = _group == g.id ? null : g.id),
          ),
      ],
    );
  }

  Widget _list(MenuData d) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final items = d.search(_search.text, groupId: _group);
    final group = _group == null ? null : d.groupById(_group!);
    final kinds = d.kindCounts();
    final head = <Widget>[
      for (final p in d.problems)
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
          child: Row(
            children: [
              Icon(Icons.info_outline, size: 18, color: cs.error),
              const SizedBox(width: 6),
              Expanded(child: Text(p, style: t.bodySmall?.copyWith(color: cs.error))),
            ],
          ),
        ),
      Padding(
        key: const ValueKey('menu-summary'),
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 6),
        child: Text(
          [
            '${d.items.length} foods',
            '${kinds[MenuKind.ingredient]} ingredients',
            '${kinds[MenuKind.dish]} dishes to define',
            '${kinds[MenuKind.logged]} logged',
            '${kinds[MenuKind.product]} products',
          ].join(' · '),
          style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant),
        ),
      ),
    ];
    if (items.isEmpty) {
      final msg = _search.text.trim().isNotEmpty
          ? 'No food matches. Try English, Telugu or the transliteration.'
          : group != null
          ? 'Nothing in ${group.nameEn} yet. Tap the group on any food to move it here.'
          : 'No foods yet.';
      return ListView(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
        children: [
          ...head,
          Padding(
            key: const ValueKey('menu-empty'),
            padding: const EdgeInsets.all(32),
            child: Text(msg, textAlign: TextAlign.center, style: t.bodyLarge),
          ),
        ],
      );
    }
    return ListView.builder(
      key: const ValueKey('menu-list'),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
      itemCount: items.length + head.length,
      itemBuilder: (context, n) {
        if (n < head.length) return head[n];
        final it = items[n - head.length];
        return MenuRow(
          item: it,
          group: d.groupOf(it),
          onTap: () => _open(it),
          onGroup: () => _pickGroup(it),
          onEat: () => _eat(it),
        );
      },
    );
  }
}

class _ChipLabel extends StatelessWidget {
  const _ChipLabel({required this.en, this.te = '', required this.count});
  final String en, te;
  final int count;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(en),
        if (te.isNotEmpty) ...[const SizedBox(width: 6), TeluguText(te, size: 13, weight: FontWeight.w500)],
        const SizedBox(width: 6),
        Text('$count', style: TextStyle(fontWeight: FontWeight.w700, color: cs.primary)),
      ],
    );
  }
}

IconData menuKindIcon(MenuKind k) => switch (k) {
  MenuKind.ingredient => Icons.eco_outlined,
  MenuKind.dish => Icons.ramen_dining_outlined,
  MenuKind.logged => Icons.history,
  MenuKind.product => Icons.qr_code_2,
};

/// A 48 x 48 picture of the item: the product photo when there is one, else
/// the icon of its source.
class MenuThumb extends StatelessWidget {
  const MenuThumb(this.item, {super.key, this.size = 48});
  final MenuItem item;
  final double size;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final icon = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: cs.secondaryContainer, borderRadius: BorderRadius.circular(12)),
      child: Icon(menuKindIcon(item.kind), color: cs.onSecondaryContainer, size: size * 0.5),
    );
    final path = item.photoPath;
    if (path == null) return icon;
    final px = (size * MediaQuery.devicePixelRatioOf(context)).round();
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Image.file(
        File(path),
        key: ValueKey('menu-photo-${item.key}'),
        width: size,
        height: size,
        cacheWidth: px,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => icon,
      ),
    );
  }
}

/// The menu group as a button (opens the picker).
class MenuGroupButton extends StatelessWidget {
  const MenuGroupButton({super.key, required this.group, required this.onTap});
  final MenuGroup group;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final unsorted = group.isUnsorted;
    return Semantics(
      button: true,
      label: 'Group ${group.nameEn}. Change group',
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
          child: Center(
            widthFactor: 1,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              constraints: const BoxConstraints(maxWidth: 104),
              decoration: BoxDecoration(
                color: unsorted ? null : cs.secondaryContainer,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: unsorted ? cs.outline : cs.secondaryContainer),
              ),
              child: Text(
                group.nameEn,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: unsorted ? cs.onSurfaceVariant : cs.onSecondaryContainer,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One food in the menu list.
class MenuRow extends StatelessWidget {
  const MenuRow({
    super.key,
    required this.item,
    required this.group,
    required this.onTap,
    required this.onGroup,
    this.onEat,
  });
  final MenuItem item;
  final MenuGroup group;
  final VoidCallback onTap, onGroup;

  /// G1-B: opens the eat (portion) sheet; null = no button.
  final VoidCallback? onEat;

  @override
  Widget build(BuildContext context) {
    final i = item;
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final teluguOnly = i.hasTelugu && i.nameTe == i.nameEn;
    final from = [
      i.kind.label,
      if (i.loggedCount > 0 && i.kind != MenuKind.logged) 'logged ${i.loggedCount}x',
      if (i.kind == MenuKind.logged) '${i.loggedCount}x',
      if (i.refGroup.isNotEmpty && i.kind == MenuKind.ingredient) i.refGroup,
    ].join(' · ');
    return Card(
      key: ValueKey('menu-item-${i.id}'),
      margin: const EdgeInsets.symmetric(vertical: 4),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 72),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
            child: Row(
              children: [
                MenuThumb(i),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (!teluguOnly)
                        Text(
                          i.nameEn,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                        ),
                      if (i.hasTelugu)
                        // One paragraph, so a Telugu word is never split in
                        // half: the line breaks only between words.
                        Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: i.nameTe,
                                style: TextStyle(
                                  fontSize: 20,
                                  height: teluguLineHeight,
                                  fontWeight: FontWeight.w600,
                                  color: cs.primary,
                                  locale: const Locale('te', 'IN'),
                                ),
                              ),
                              if (i.transliteration.isNotEmpty)
                                TextSpan(
                                  text: '  ${i.transliteration}',
                                  style: t.bodyMedium?.copyWith(fontStyle: FontStyle.italic, color: cs.onSurfaceVariant),
                                ),
                            ],
                          ),
                          key: ValueKey('menu-te-${i.id}'),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        )
                      else
                        Text('Telugu name not known yet', style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              from,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                            ),
                          ),
                          if (i.draft) ...[const SizedBox(width: 6), const DraftBadge(text: 'draft')],
                        ],
                      ),
                    ],
                  ),
                ),
                MenuGroupButton(key: ValueKey('menu-group-${i.id}'), group: group, onTap: onGroup),
                if (onEat != null)
                  IconButton(
                    key: ValueKey('menu-eat-${i.id}'),
                    tooltip: 'Eat this',
                    onPressed: onEat,
                    icon: const Icon(Icons.add_circle_outline),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The group picker (a bottom sheet: thumb zone). Returns the picked group id,
/// '' for 'Back to the default', or null when dismissed.
Future<String?> showMenuGroupSheet(BuildContext context, {required MenuData data, required MenuItem item}) {
  final current = data.groupOf(item);
  final mine = data.isUserChoice(item);
  final counts = data.counts();
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) {
      final t = Theme.of(context).textTheme;
      final cs = Theme.of(context).colorScheme;
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
          child: ListView(
            key: const ValueKey('menu-group-sheet'),
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text('Group for ${item.nameEn}', style: t.titleLarge),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  'Your choice is kept on this phone and wins over the shipped list.',
                  style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                ),
              ),
              for (final g in data.groups)
                ListTile(
                  key: ValueKey('menu-pick-${g.id}'),
                  minTileHeight: 56,
                  selected: g.id == current.id,
                  leading: Icon(g.id == current.id ? Icons.radio_button_checked : Icons.radio_button_unchecked),
                  title: Text(g.nameEn),
                  subtitle: g.nameTe.isEmpty ? null : TeluguText(g.nameTe, size: 15, weight: FontWeight.w500),
                  trailing: Text('${counts[g.id] ?? 0}', style: t.titleSmall),
                  onTap: () => Navigator.of(context).pop(g.id),
                ),
              if (mine)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: OutlinedButton.icon(
                    key: const ValueKey('menu-pick-default'),
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                    onPressed: () => Navigator.of(context).pop(''),
                    icon: const Icon(Icons.undo),
                    label: const Text('Back to the default group'),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}
