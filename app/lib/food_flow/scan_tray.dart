/// SCAN TRAY (ADDENDUM G1-B item 1): scanning a KNOWN product opens this
/// tray: photo, name, per-100 and per-pack numbers, allergens; Eat (portion
/// chips, custom slider with live kcal/macros, meal, Log); Edit and
/// Crosscheck at the top. It never opens the edit form by itself. An unknown
/// product (or one without calories) closes the tray with [TrayUnknown] so
/// the guided capture runs as before.
library;

import 'package:flutter/material.dart';

import '../food_model.dart';
import '../guided_capture.dart' show GuidedResult, runGuidedCapture;
import '../label_ui/label_store.dart';
import '../label_ui/product_image.dart';
import '../off_api.dart' show OffApi;
import '../product_store.dart';
import 'crosscheck.dart';
import 'portion.dart';
import 'portion_memory.dart';
import 'portion_step.dart';

/// How the tray ended.
sealed class TrayResult {
  const TrayResult();
}

/// The user logged a portion.
class TrayLogged extends TrayResult {
  const TrayLogged(this.entry);
  final FoodEntry entry;
}

/// Not known (or no calories): run the guided capture.
class TrayUnknown extends TrayResult {
  const TrayUnknown();
}

/// Edit (guided capture) ended in the manual form with this draft.
class TrayManual extends TrayResult {
  const TrayManual(this.draft);
  final FoodEntry? draft;
}

/// Allergens of a product: the label reading's "Contains ..." list, else
/// the "Contains: ..." sentence of the ingredients text.
List<String> allergensOf(OffProduct p, LabelRecord? rec) {
  final read = rec?.read['allergens'];
  if (read is List && read.isNotEmpty) return [for (final a in read) '$a'];
  final m = RegExp(r'\bcontains\s*:?\s*([^.;\n]+)', caseSensitive: false).firstMatch(p.ingredientsText);
  if (m == null) return const [];
  return [
    for (final a in m.group(1)!.split(RegExp(r',|\band\b')))
      if (a.trim().isNotEmpty) a.trim(),
  ];
}

/// Opens the tray for [barcode]. [lookup], [labels], [edit], [crosscheck]
/// and [memory] replace the real sources (tests).
Future<TrayResult?> showScanTray(
  BuildContext context,
  String barcode, {
  required String date,
  Future<ChainResult> Function(String)? lookup,
  Future<LabelRecord?> Function(String)? labels,
  Future<GuidedResult?> Function(BuildContext, String)? edit,
  Future<bool> Function(BuildContext, OffProduct)? crosscheck,
  PortionMemory? memory,
}) async {
  final mem = memory ?? PortionMemory.instance;
  final r = await showModalBottomSheet<TrayResult>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (_) => ScanTray(
      barcode: barcode,
      date: date,
      lookup: lookup ?? ProductStore.lookup,
      labels: labels ?? LabelStore.load,
      edit: edit ?? (c, b) => runGuidedCapture(c, b, date: date),
      crosscheck: crosscheck ?? (c, p) => showCrosscheck(c, p),
      memory: mem,
    ),
  );
  if (r case TrayLogged(:final entry) when entry.portion != null) {
    await mem.remember(FoodChoice.entry(entry).memoryKey, entry.portion!);
  }
  return r;
}

class ScanTray extends StatefulWidget {
  const ScanTray({
    super.key,
    required this.barcode,
    required this.date,
    required this.lookup,
    required this.labels,
    required this.edit,
    required this.crosscheck,
    required this.memory,
  });
  final String barcode, date;
  final Future<ChainResult> Function(String) lookup;
  final Future<LabelRecord?> Function(String) labels;
  final Future<GuidedResult?> Function(BuildContext, String) edit;
  final Future<bool> Function(BuildContext, OffProduct) crosscheck;
  final PortionMemory memory;

  @override
  State<ScanTray> createState() => _ScanTrayState();
}

class _ScanTrayState extends State<ScanTray> {
  OffProduct? _p;
  FoodChoice? _c;
  FoodPortion? _portion;
  ProductPicture? _pic;
  List<String> _allergens = const [];
  String _meal = mealForTime(foodFlowClock());
  bool _loading = true;
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({String? barcode}) async {
    final code = barcode ?? _p?.barcode ?? widget.barcode;
    ChainResult? r;
    try {
      r = await widget.lookup(code);
    } catch (_) {}
    if (!mounted) return;
    final p = r?.product;
    if (p == null || !p.hasNutrition) {
      Navigator.of(context).pop(const TrayUnknown());
      return;
    }
    final c = FoodChoice.product(p);
    FoodPortion? last;
    LabelRecord? rec;
    ProductPicture? pic;
    try {
      last = await widget.memory.last(c.memoryKey);
    } catch (_) {}
    try {
      rec = await widget.labels(p.barcode);
    } catch (_) {}
    try {
      pic = await ProductImages.pictureForProduct(p);
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _p = p;
      _c = c;
      _portion = defaultPortion(c, remembered: last);
      _allergens = allergensOf(p, rec);
      _pic = pic;
      _loading = false;
      _gen++; // a fresh picker for the new values
    });
  }

  Future<void> _edit() async {
    final p = _p;
    if (p == null) return;
    final r = await widget.edit(context, p.barcode);
    if (!mounted) return;
    if (r != null && r.manual) {
      Navigator.of(context).pop(TrayManual(r.entry));
      return;
    }
    if (r?.entry != null) {
      Navigator.of(context).pop(TrayLogged(r!.entry!));
      return;
    }
    ProductImages.invalidate(p.barcode);
    setState(() => _loading = true);
    await _load(barcode: r?.entry?.barcode ?? p.barcode);
  }

  Future<void> _crosscheck() async {
    final p = _p;
    if (p == null) return;
    final changed = await widget.crosscheck(context, p);
    if (changed && mounted) await _load();
  }

  Widget _table(TextTheme t, ColorScheme cs) {
    final c = _c!;
    final per = c.per100!;
    final pack = c.packG == null ? null : per.scale(c.packG! / 100);
    final u = c.unit;
    final rows = <(String, double?, double?, int, String)>[
      ('Energy', per.kcal, pack?.kcal, 0, 'kcal'),
      ('Protein', per.protein, pack?.protein, 1, 'g'),
      ('Carbs', per.carbs, pack?.carbs, 1, 'g'),
      ('  Sugars', per.sugars, pack?.sugars, 1, 'g'),
      ('Fibre', per.fiber, pack?.fiber, 1, 'g'),
      ('Fat', per.fat, pack?.fat, 1, 'g'),
      ('  Saturated', per.satFat, pack?.satFat, 1, 'g'),
      ('Salt', per.salt, pack?.salt, 2, 'g'),
    ];
    final head = t.labelLarge?.copyWith(color: cs.onSurfaceVariant);
    String v(double? x, int d, String unit) => x == null ? '-' : '${fmtNum(x, d)} $unit';
    return Table(
      key: const ValueKey('tray-table'),
      columnWidths: const {0: FlexColumnWidth(1.3), 1: FlexColumnWidth(), 2: FlexColumnWidth()},
      children: [
        TableRow(
          children: [
            const SizedBox.shrink(),
            Text('Per 100 $u', style: head, textAlign: TextAlign.end),
            Text(
              c.packG == null ? 'Pack' : 'Pack ${fmtNum(c.packG!, 0)} $u',
              key: const ValueKey('tray-pack-head'),
              style: head,
              textAlign: TextAlign.end,
            ),
          ],
        ),
        for (final (label, a, b, d, unit) in rows)
          if (a != null || label == 'Energy')
            TableRow(
              children: [
                Padding(padding: const EdgeInsets.symmetric(vertical: 3), child: Text(label, style: t.bodyMedium)),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Text(v(a, d, unit), textAlign: TextAlign.end, style: t.bodyMedium),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Text(
                    c.packG == null ? 'size?' : v(b, d, unit),
                    textAlign: TextAlign.end,
                    style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    if (_loading || _p == null) {
      return const SizedBox(
        height: 220,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [CircularProgressIndicator(), SizedBox(height: 12), Text('Looking up the barcode...')],
          ),
        ),
      );
    }
    final p = _p!, c = _c!;
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: SingleChildScrollView(
        key: const ValueKey('scan-tray'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            // Top buttons: Edit and Crosscheck (the form never opens by itself).
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    key: const ValueKey('tray-edit'),
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                    onPressed: _edit,
                    icon: const Icon(Icons.edit_outlined),
                    label: const Text('Edit'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    key: const ValueKey('tray-crosscheck'),
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                    onPressed: _crosscheck,
                    icon: const Icon(Icons.fact_check_outlined),
                    label: const Text('Crosscheck'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_pic != null)
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: ProductPictureView(key: const ValueKey('tray-picture'), picture: _pic!, size: 88),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: CircleAvatar(radius: 32, child: Icon(Icons.inventory_2_outlined, color: cs.primary)),
                  ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        p.name.isEmpty ? 'Barcode ${p.barcode}' : p.name,
                        key: const ValueKey('tray-name'),
                        style: t.titleLarge,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (p.brands.isNotEmpty) Text(p.brands, style: t.bodyMedium),
                      Text(p.barcode, style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            _table(t, cs),
            if (p.source == sourceOff)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(OffApi.attribution, style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
              ),
            if (_allergens.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'Contains: ${_allergens.join(', ')}',
                  key: const ValueKey('tray-allergens'),
                  style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            const Divider(height: 24),
            Text('Eat', style: t.titleMedium),
            const SizedBox(height: 8),
            PortionPicker(
              key: ValueKey('tray-portion-$_gen'),
              choice: c,
              initial: _portion!,
              onChanged: (x) => setState(() => _portion = x),
            ),
            const SizedBox(height: 8),
            MealChips(meal: _meal, onChanged: (m) => setState(() => _meal = m)),
            const SizedBox(height: 12),
            FilledButton.icon(
              key: const ValueKey('tray-log'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
              onPressed: () => Navigator.of(context).pop(TrayLogged(entryFor(c, _portion!, date: widget.date, meal: _meal))),
              icon: const Icon(Icons.check),
              label: Text('Log ${portionLabel(c, _portion!)}', maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ],
        ),
      ),
    );
  }
}
