import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'food_model.dart';
import 'guided_capture.dart';
import 'label_ui/barcode_check.dart';
import 'h_chips.dart';
import 'steppers.dart' show StepperRow, typeNumber;

/// Add ([initial] null) or edit a diet entry. Returns the entry or null.
/// [scan] opens the barcode scanner right away. G1-B: [name] prefills the
/// food name ('Add a new food' with the search text); [template] prefills a
/// new entry (the guided capture's draft when it ended in the form).
Future<FoodEntry?> showFoodSheet(
  BuildContext context, {
  FoodEntry? initial,
  required String date,
  bool scan = false,
  String? name,
  FoodEntry? template,
}) => showModalBottomSheet<FoodEntry>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  useSafeArea: true,
  builder: (_) => _FoodSheet(initial: initial, date: date, scan: scan, name: name, template: template),
);

class _FoodSheet extends StatefulWidget {
  const _FoodSheet({this.initial, required this.date, this.scan = false, this.name, this.template});
  final FoodEntry? initial;
  final String date;
  final bool scan;
  final String? name;
  final FoodEntry? template;

  @override
  State<_FoodSheet> createState() => _FoodSheetState();
}

class _FoodSheetState extends State<_FoodSheet> {
  late final FoodEntry e = widget.initial?.copy() ?? _fresh();
  late final _name = TextEditingController(text: e.name);
  late final _qty = TextEditingController(text: e.quantity ?? '');
  late final _p = TextEditingController(text: _n(e.proteinG));
  late final _c = TextEditingController(text: _n(e.carbsG));
  late final _f = TextEditingController(text: _n(e.fatG));
  List<FoodEntry> _frequent = [];
  String? _info;

  FoodEntry _fresh() {
    final now = DateTime.now();
    return FoodEntry.now(at: now, date: widget.date);
  }

  static String _n(double? v) => v == null ? '' : fmtNum(v);
  static double? _parse(String s) => double.tryParse(s.trim().replaceAll(',', '.'));

  @override
  void initState() {
    super.initState();
    FoodDb.instance.frequent().then((l) {
      if (mounted) setState(() => _frequent = l);
    }, onError: (_) {});
    if (widget.scan) WidgetsBinding.instance.addPostFrameCallback((_) => _scan());
    final t = widget.template;
    if (widget.initial == null && t != null) {
      _fill(t);
      e.meal = t.meal;
    } else if (widget.initial == null && (widget.name ?? '').trim().isNotEmpty) {
      _name.text = widget.name!.trim();
    }
  }

  @override
  void dispose() {
    for (final c in [_name, _qty, _p, _c, _f]) {
      c.dispose();
    }
    super.dispose();
  }

  void _useTemplate(FoodEntry t) => setState(() => _fill(t));

  void _fill(FoodEntry t) {
    _name.text = t.name;
    _qty.text = t.quantity ?? '';
    e
      ..calories = t.calories
      ..barcode = t.barcode
      ..source = t.source;
    _p.text = _n(t.proteinG);
    _c.text = _n(t.carbsG);
    _f.text = _n(t.fatG);
  }

  Future<void> _scan() async {
    final code = await Navigator.of(
      context,
    ).push<String>(MaterialPageRoute(builder: (_) => const BarcodeScannerPage()));
    if (code == null || !mounted) return;
    // Guided capture (ADDENDUM J): lookup, label photos, confirm.
    final r = await runGuidedCapture(context, code, date: widget.date);
    if (r == null || !mounted) return;
    final x = r.entry;
    if (x != null && !r.manual) {
      Navigator.pop(context, x);
      return;
    }
    setState(() {
      // the user may have picked the number printed on the label (F2)
      e.barcode = x?.barcode ?? code;
      if (x != null) {
        _useTemplate(x);
        e.meal = x.meal;
      }
      _info = r.manual
          ? 'Product info and photos saved on this phone - finish the entry here.'
          : 'Product saved without a diary entry.';
    });
  }

  /// "Add label photos" for an entry that has a barcode.
  Future<void> _labels() async {
    final r = await runGuidedCapture(context, e.barcode!, date: widget.date, labelsOnly: true);
    if (r != null && mounted) setState(() => _info = 'Label photos saved on this phone.');
  }

  void _save() {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _info = 'Give the food a name');
      return;
    }
    final q = _qty.text.trim();
    e
      ..name = name
      ..quantity = q.isEmpty ? null : q
      ..proteinG = _parse(_p.text)
      ..carbsG = _parse(_c.text)
      ..fatG = _parse(_f.text);
    // G1-B: a typed change of the amount or the calories makes the picked
    // portion (grams, portion, sugars/fibre/salt/sat. fat) no longer true.
    final i = widget.initial;
    if (i != null && (i.quantity != e.quantity || i.calories != e.calories)) {
      e
        ..grams = null
        ..portion = null
        ..sugarsG = null
        ..fiberG = null
        ..saltG = null
        ..satFatG = null;
    }
    Navigator.pop(context, e);
  }

  Widget _macro(String label, TextEditingController c) => Expanded(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: TextField(
        controller: c,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
        decoration: InputDecoration(labelText: label, suffixText: 'g', border: const OutlineInputBorder()),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final isNew = widget.initial == null;
    final q = _name.text.trim().toLowerCase();
    final chips = _frequent.where((f) => q.isEmpty || f.name.toLowerCase().contains(q)).take(10);
    void kcal(double v) => setState(() => e.calories = v.clamp(0, 20000).roundToDouble());
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: Text(isNew ? 'Add food' : 'Edit food', style: t.titleLarge)),
                Text(
                  '${fmtNum(e.calories, 0)} kcal',
                  key: const ValueKey('food-kcal'),
                  style: t.headlineSmall?.copyWith(fontWeight: FontWeight.bold),
                ),
              ],
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              key: const ValueKey('food-scan'),
              style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              onPressed: _scan,
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('Scan barcode'),
            ),
            if (!isNew && e.barcode != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: OutlinedButton.icon(
                  key: const ValueKey('food-labels'),
                  style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                  onPressed: _labels,
                  icon: const Icon(Icons.add_a_photo_outlined),
                  label: const Text('Add label photos'),
                ),
              ),
            if (_info != null)
              Padding(padding: const EdgeInsets.only(top: 6), child: Text(_info!, style: t.bodySmall)),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('food-name'),
              controller: _name,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Food', border: OutlineInputBorder()),
              onChanged: (_) => setState(() {}),
            ),
            if (chips.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: HChips(
                  children: [
                    for (final f in chips)
                      ActionChip(
                        label: Text('${f.name}  ${fmtNum(f.calories, 0)}'),
                        onPressed: () => _useTemplate(f),
                      ),
                  ],
                ),
              ),
            const SizedBox(height: 12),
            TextField(
              controller: _qty,
              decoration: const InputDecoration(
                labelText: 'Amount (optional, e.g. 1 bowl, 150 g)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            StepperRow(
              label: 'kcal',
              value: fmtNum(e.calories, 0),
              onDec: () => kcal(e.calories - 10),
              onInc: () => kcal(e.calories + 10),
              onTap: () async {
                final v = await typeNumber(context, 'Calories (kcal)', e.calories.round());
                if (mounted) kcal((v ?? 0).toDouble());
              },
            ),
            HChips(
              children: [
                for (final d in [50, 100, 250])
                  ActionChip(label: Text('+$d'), onPressed: () => kcal(e.calories + d)),
              ],
            ),
            const SizedBox(height: 8),
            HChips(
              children: [
                for (final m in meals)
                  ChoiceChip(
                    label: Text(mealLabels[m]!),
                    selected: e.meal == m,
                    onSelected: (_) => setState(() => e.meal = m),
                  ),
              ],
            ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('Macros (optional)'),
              initiallyExpanded: e.proteinG != null || e.carbsG != null || e.fatG != null,
              children: [
                Row(children: [_macro('Protein', _p), _macro('Carbs', _c), _macro('Fat', _f)]),
                const SizedBox(height: 8),
              ],
            ),
            const SizedBox(height: 8),
            FilledButton(
              key: const ValueKey('food-save'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
              onPressed: _save,
              child: const Text('Save', style: TextStyle(fontSize: 18)),
            ),
          ],
        ),
      ),
    );
  }
}

/// Camera view reading EAN/UPC product barcodes; pops with the code once
/// the same GS1-valid number was read twice (F1.0: a single stray read once
/// turned an EAN-13 into a different, also valid, UPC-A).
class BarcodeScannerPage extends StatefulWidget {
  const BarcodeScannerPage({super.key});

  @override
  State<BarcodeScannerPage> createState() => _BarcodeScannerPageState();
}

class _BarcodeScannerPageState extends State<BarcodeScannerPage> {
  final _controller = MobileScannerController(
    formats: const [BarcodeFormat.ean13, BarcodeFormat.ean8, BarcodeFormat.upcA, BarcodeFormat.upcE],
    // repeated reads are needed for the two-read vote below
    detectionSpeed: DetectionSpeed.normal,
    detectionTimeoutMs: 200,
  );
  final _vote = ScanVote();
  bool _done = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture c) {
    if (_done) return;
    for (final b in c.barcodes) {
      final v = b.rawValue?.trim();
      final ok = v == null ? null : _vote.add(v);
      if (ok != null) {
        _done = true; // silent (haptics policy): the sheet closing is the feedback
        Navigator.of(context).pop(ok);
        return;
      }
    }
  }

  Widget _error(BuildContext context, MobileScannerException e) => ColoredBox(
    color: Colors.black,
    child: Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          e.errorCode == MobileScannerErrorCode.permissionDenied
              ? 'Camera access was denied. Allow Camera for Gym Buddy in the phone settings '
                    'to scan barcodes, or enter the food manually.'
              : 'The camera could not be started. Enter the food manually instead.',
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.white, fontSize: 16),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    appBar: AppBar(title: const Text('Scan barcode')),
    body: Stack(
      fit: StackFit.expand,
      children: [
        MobileScanner(controller: _controller, onDetect: _onDetect, errorBuilder: _error),
        IgnorePointer(
          child: Center(
            child: Container(
              width: 280,
              height: 160,
              decoration: BoxDecoration(
                border: Border.all(color: Colors.white, width: 3),
                borderRadius: BorderRadius.circular(16),
              ),
            ),
          ),
        ),
      ],
    ),
    bottomNavigationBar: SafeArea(
      minimum: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      child: FilledButton(
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Enter manually'),
      ),
    ),
  );
}
