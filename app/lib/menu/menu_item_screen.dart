/// Settings > MENU (ADDENDUM F2): the facts of a menu item that is NOT an
/// ingredient (ingredients open the existing FactDetailScreen): a dish to
/// define, a food logged in Diet, or a scanned product (with its photo).
/// Same look as the ingredient fact card; the menu group and a 'Change group'
/// button sit at the bottom (thumb zone). Read-only otherwise.
library;

import 'dart:io';

import 'package:flutter/material.dart';

import '../food_model.dart' show OffProduct, fmtNum, sourceOff;
import '../food_ui/facts_screen.dart' show FactDetailScreen;
import '../food_ui/food_ui_common.dart';
import 'menu_catalog.dart';
import 'menu_screen.dart' show MenuThumb, menuKindIcon, showMenuGroupSheet;

class MenuItemFactsScreen extends StatefulWidget {
  const MenuItemFactsScreen({super.key, required this.item, required this.data, required this.catalog});
  final MenuItem item;
  final MenuData data;
  final MenuCatalog catalog;

  @override
  State<MenuItemFactsScreen> createState() => _MenuItemFactsScreenState();
}

class _MenuItemFactsScreenState extends State<MenuItemFactsScreen> {
  late MenuData _data = widget.data;

  Future<void> _changeGroup() async {
    final next = await showMenuGroupSheet(context, data: _data, item: widget.item);
    if (next == null || !mounted) return;
    final groupId = next.isEmpty ? null : next;
    await widget.catalog.setGroup(widget.item.id, groupId);
    if (mounted) setState(() => _data = _data.withChoice(widget.item.id, groupId));
  }

  @override
  Widget build(BuildContext context) {
    final i = widget.item;
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final group = _data.groupOf(i);
    final teluguOnly = i.hasTelugu && i.nameTe == i.nameEn;

    Widget row(String label, String value, {bool draft = false, Key? key}) => Padding(
      key: key,
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 112,
            child: Text(label, style: t.bodyMedium?.copyWith(color: cs.onSurfaceVariant, fontWeight: FontWeight.w600)),
          ),
          Expanded(child: Text(value, style: t.bodyLarge)),
          if (draft) const Padding(padding: EdgeInsets.only(left: 6), child: DraftBadge()),
        ],
      ),
    );

    final p = i.payload;
    final details = <Widget>[
      row('Kind', i.kind.label),
      if (p is DishDraft) ..._dish(context, p, row),
      if (p is LoggedFood) ..._logged(p, row),
      if (p is OffProduct) ..._product(p, row),
      if (i.loggedCount > 0 && p is! LoggedFood) row('Logged', i.loggedCount == 1 ? 'once in Diet' : '${i.loggedCount} times in Diet'),
    ];

    return Scaffold(
      appBar: AppBar(title: Text(i.nameEn, maxLines: 1, overflow: TextOverflow.ellipsis)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        children: [
          Card(
            margin: EdgeInsets.zero,
            color: cs.primaryContainer,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
              child: Column(
                children: [
                  Row(
                    children: [
                      Icon(menuKindIcon(i.kind), color: cs.onPrimaryContainer),
                      const SizedBox(width: 6),
                      Text(i.kind.label, style: t.labelLarge?.copyWith(color: cs.onPrimaryContainer)),
                      const Spacer(),
                      if (i.draft) const DraftBadge(key: ValueKey('menu-facts-draft'), text: 'recipe: draft'),
                    ],
                  ),
                  if (i.photoPath != null) ...[
                    const SizedBox(height: 12),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(16),
                      child: Image.file(
                        File(i.photoPath!),
                        key: const ValueKey('menu-facts-photo'),
                        height: 180,
                        cacheHeight: (180 * MediaQuery.devicePixelRatioOf(context)).round(),
                        fit: BoxFit.contain,
                        errorBuilder: (_, _, _) => MenuThumb(i, size: 96),
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  if (i.hasTelugu)
                    TeluguText(i.nameTe, key: const ValueKey('menu-facts-telugu'), size: 44, align: TextAlign.center, color: cs.onPrimaryContainer)
                  else
                    Text('Telugu name not known yet', style: t.titleMedium?.copyWith(color: cs.onPrimaryContainer)),
                  if (i.transliteration.isNotEmpty)
                    Text(i.transliteration, style: TextStyle(fontSize: 20, fontStyle: FontStyle.italic, color: cs.onPrimaryContainer)),
                  if (!teluguOnly) ...[
                    const SizedBox(height: 8),
                    Text(
                      i.nameEn,
                      textAlign: TextAlign.center,
                      style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w700, color: cs.onPrimaryContainer),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          ...details,
          const Divider(height: 32),
          row('Menu group', group.nameTe.isEmpty ? group.nameEn : '${group.nameEn} (${group.nameTe})', key: const ValueKey('menu-facts-group')),
          const SizedBox(height: 8),
          FilledButton.tonalIcon(
            key: const ValueKey('menu-facts-change-group'),
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            onPressed: _changeGroup,
            icon: const Icon(Icons.folder_open_outlined),
            label: const Text('Change group'),
          ),
        ],
      ),
    );
  }

  List<Widget> _dish(BuildContext context, DishDraft d, Widget Function(String, String, {bool draft, Key? key}) row) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return [
      row('Recipe', 'Not defined yet', draft: true, key: const ValueKey('menu-facts-recipe')),
      if (d.description.isNotEmpty) row('About', d.description),
      if (d.status.isNotEmpty) row('Status', d.status),
      if (d.notes.isNotEmpty) row('Notes', d.notes),
      if (d.keyIngredientIds.isNotEmpty) ...[
        Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 4),
          child: Text('Key ingredients', style: t.titleSmall?.copyWith(color: cs.onSurfaceVariant)),
        ),
        for (final id in d.keyIngredientIds)
          Builder(
            builder: (context) {
              final ing = _data.ingredient(id);
              return ListTile(
                key: ValueKey('menu-facts-ing-$id'),
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                minTileHeight: 52,
                title: Text(ing?.nameEn ?? id),
                subtitle: ing == null || !ing.hasTelugu ? null : TeluguText(ing.nameTe, size: 16, weight: FontWeight.w500),
                trailing: ing == null ? null : const Icon(Icons.chevron_right),
                onTap: ing == null
                    ? null
                    : () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => FactDetailScreen(ingredient: ing))),
              );
            },
          ),
      ],
    ];
  }

  List<Widget> _logged(LoggedFood f, Widget Function(String, String, {bool draft, Key? key}) row) {
    String? macros() {
      final parts = [
        if (f.kcal != null && f.kcal! > 0) '${fmtNum(f.kcal!, 0)} kcal',
        if (f.proteinG != null) 'P ${fmtNum(f.proteinG!)} g',
        if (f.carbsG != null) 'C ${fmtNum(f.carbsG!)} g',
        if (f.fatG != null) 'F ${fmtNum(f.fatG!)} g',
      ];
      return parts.isEmpty ? null : parts.join(', ');
    }

    final m = macros();
    return [
      row('Logged', f.count == 1 ? 'once in Diet' : '${f.count} times in Diet', key: const ValueKey('menu-facts-logged')),
      if (f.lastDate.isNotEmpty) row('Last time', f.lastDate),
      if (f.lastQuantity != null) row('Amount', f.lastQuantity!),
      if (m != null) row('Last entry', '$m (as you typed it)'),
    ];
  }

  List<Widget> _product(OffProduct p, Widget Function(String, String, {bool draft, Key? key}) row) {
    String v(double? x, String unit) => x == null ? 'not known' : '${fmtNum(x)} $unit';
    final nutrition = [
      'Energy ${v(p.kcal100, 'kcal')}',
      'Protein ${v(p.protein100, 'g')}',
      'Carbs ${v(p.carbs100, 'g')}',
      'Fat ${v(p.fat100, 'g')}',
      if (p.more['sugars'] != null) 'Sugars ${v(p.more['sugars'], 'g')}',
      if (p.more['fiber'] != null) 'Fibre ${v(p.more['fiber'], 'g')}',
      if (p.more['salt'] != null) 'Salt ${v(p.more['salt'], 'g')}',
    ].join('\n');
    return [
      row('Barcode', p.barcode, key: const ValueKey('menu-facts-barcode')),
      if (p.brands.isNotEmpty) row('Brand', p.brands),
      if (p.quantity != null) row('Pack', p.quantity!),
      row('Per 100 g', nutrition),
      if (p.servingSize != null) row('Serving', p.servingSize!),
      if (p.ingredientsText.isNotEmpty) row('Ingredients', p.ingredientsText),
      row('Source', p.source == sourceOff ? 'Open Food Facts' : 'Typed or read on this phone'),
    ];
  }
}
