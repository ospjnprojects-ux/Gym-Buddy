/// CROSSCHECK (ADDENDUM G1-B item 2): for a known product, the label photo
/// zoomed onto the EXACT boxes a value was read from, highlighted, with the
/// text the phone read there, the parsed value and what is saved now; one tap
/// 'This is right' or 'Type the real value'. The answer is stored as the
/// user-confirmed value (LabelStore), put on the product, and counted in the
/// D2-B label corrections (sent only with product-sharing consent).
/// The photo is read again on the phone (ML Kit, offline): the earlier
/// reading's boxes are not kept on disk.
library;

import 'package:flutter/material.dart';

import '../diagnostics/label_corrections.dart' show recordLabelCorrection;
import '../food_model.dart';
import '../h_chips.dart';
import '../label_read/label_read.dart';
import '../label_ui/label_review.dart' show OcrHighlightPainter, ReviewPhoto, warnColor, zoomOnto;
import '../label_ui/label_store.dart';
import '../label_ui/label_values.dart';
import '../label_ui/net_quantity.dart';
import '../native/native_label.dart';
import '../product_store.dart';
import 'number_dialog.dart';

/// The product's label read again, ready to cross-check.
class CrosscheckData {
  CrosscheckData({required this.draft, required this.photos, required this.names});
  final LabelDraft draft;
  final List<ReviewPhoto> photos;
  final List<String> names;
}

/// Label photos of [p] (nutrition first), distinct, at most two.
List<String> labelPhotoNames(OffProduct p) => <String>{
  for (final r in const ['nutrition', 'ingredients'])
    if (p.photos[r] != null && p.photos[r]!.isNotEmpty) p.photos[r]!,
}.take(2).toList();

/// Reads [p]'s label photos on the phone; null when there is no label photo
/// or nothing could be read. Never throws; stores nothing.
Future<CrosscheckData?> readForCrosscheck(OffProduct p, {NativeLabel? native}) async {
  final photos = <ReviewPhoto>[];
  final readings = <LabelReading>[];
  final names = <String>[];
  for (final name in labelPhotoNames(p)) {
    try {
      final file = await ProductStore.file(name);
      if (!file.existsSync()) continue;
      final ocr = await (native ?? NativeLabel.current).recognize(file.path);
      if (ocr.isEmpty) continue;
      photos.add(ReviewPhoto(file: file, ocr: ocr));
      readings.add(readLabel(ocr.boxes));
      names.add(name);
    } catch (_) {}
  }
  if (readings.isEmpty) return null;
  final reading = readings.length == 1 ? readings.first : mergeReadings(readings[0], readings[1]);
  NetQuantity? net;
  for (final ph in photos) {
    net ??= netQuantityFromBoxes(ph.ocr.boxes);
  }
  return CrosscheckData(draft: draftFrom(reading, product: p, net: net), photos: photos, names: names);
}

/// Saves the product after a crosscheck change (the share queue sends it at
/// the next sync, only with consent).
Future<void> saveCrosscheckedProduct(OffProduct p) => FoodDb.instance.putProduct(p);

/// Opens the crosscheck page; true when the product's values changed.
Future<bool> showCrosscheck(
  BuildContext context,
  OffProduct product, {
  Future<CrosscheckData?> Function(OffProduct)? load,
  Future<void> Function(OffProduct)? save,
}) async =>
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => CrosscheckScreen(product: product, load: load, save: save)),
    ) ??
    false;

class CrosscheckScreen extends StatefulWidget {
  const CrosscheckScreen({super.key, required this.product, this.load, this.save});
  final OffProduct product;
  final Future<CrosscheckData?> Function(OffProduct)? load;
  final Future<void> Function(OffProduct)? save;

  @override
  State<CrosscheckScreen> createState() => _CrosscheckScreenState();
}

class _CrosscheckScreenState extends State<CrosscheckScreen> {
  CrosscheckData? _data;
  bool _loading = true, _changed = false, _busy = false;
  int _sel = 0;
  final _done = <String, double?>{};
  final _zoom = TransformationController();
  Size _panel = Size.zero;
  (int, Size)? _applied;

  late final OffProduct _p = widget.product.copy();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _zoom.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    CrosscheckData? d;
    try {
      d = await (widget.load ?? readForCrosscheck)(_p);
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _data = d;
      _loading = false;
      final f = _fields;
      final firstSuspect = f.indexWhere(fieldSuspect);
      _sel = firstSuspect < 0 ? 0 : firstSuspect;
    });
  }

  /// Rows worth checking: read on the label, or saved on the product.
  List<DraftField> get _fields => [
    for (final f in _data?.draft.fields ?? const <DraftField>[])
      if ((f.read?.sources.isNotEmpty ?? false) || f.saved != null) f,
  ];

  DraftField? get _field => _fields.isEmpty ? null : _fields[_sel.clamp(0, _fields.length - 1)];

  int get _photoIndex {
    final i = _field?.read?.photo ?? 0;
    return i.clamp(0, (_data?.photos.length ?? 1) - 1);
  }

  void _select(int i) => setState(() => _sel = i);

  /// Stores [value] for the selected field (null = left empty).
  Future<void> _confirm(double? value) async {
    final f = _field, d = _data;
    if (f == null || d == null || _busy) return;
    setState(() => _busy = true);
    final key = f.spec.nutrient.key;
    await LabelStore.confirmField(_p.barcode, key, value, read: f.value);
    // the user's word is the truth: it goes onto the product
    final pk = f.spec.productKey;
    if (pk != null && value != null) {
      final nv = f.spec.nutrient == Nutrient.sodium ? saltFromSodiumMg(value) : value;
      if (_p.nutrient(pk) != nv) {
        _p
          ..setNutrient(pk, nv)
          ..source = productSourceUser
          ..shareState = sharePending;
        try {
          await (widget.save ?? saveCrosscheckedProduct)(_p);
        } catch (_) {}
        _changed = true;
      }
    }
    // D2-B accuracy data: what was read vs what the user confirmed (only
    // this field can differ); queued in the background, consent checked there.
    final values = {for (final x in d.draft.fields) x.spec.nutrient: x.value}..[f.spec.nutrient] = value;
    recordLabelCorrection(
      barcode: _p.barcode,
      draft: d.draft,
      photos: [for (final (i, ph) in d.photos.indexed) (d.names[i], ph.ocr)],
      confirmation: LabelConfirmation(
        values: values,
        servingG: d.draft.servingG,
        servingUnit: d.draft.servingUnit,
        ingredientsText: d.draft.ingredientsText,
        corrections: correctionsOf(d.draft, values),
      ),
      engine: labelEngine,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _done[key] = value;
      // on to the next field not checked yet
      final fs = _fields;
      for (var k = 1; k <= fs.length; k++) {
        final n = (_sel + k) % fs.length;
        if (!_done.containsKey(fs[n].spec.nutrient.key)) {
          _sel = n;
          break;
        }
      }
    });
  }

  Future<void> _type() async {
    final f = _field;
    if (f == null) return;
    final now = _done[f.spec.nutrient.key] ?? f.saved ?? f.value;
    final v = await askNumber(context, '${f.spec.label} per 100', now, suffix: f.spec.unit);
    if (!mounted || v == now) return;
    await _confirm(v);
  }

  void _applyZoom() {
    final d = _data, f = _field;
    if (d == null || d.photos.isEmpty || _panel.isEmpty) return;
    final key = (_sel, _panel);
    if (_applied == key) return;
    _applied = key;
    final ph = d.photos[_photoIndex];
    final boxes = f?.read?.sources ?? const <OcrBox>[];
    final w = ph.ocr.width.toDouble(), h = ph.ocr.height.toDouble();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _zoom.value = boxes.isEmpty || w <= 0 || h <= 0
          ? Matrix4.identity()
          : zoomOnto(boxes, imageW: w, imageH: h, panel: _panel);
    });
  }

  Widget _photo() {
    final d = _data!;
    if (d.photos.isEmpty) return const SizedBox.shrink();
    final ph = d.photos[_photoIndex];
    final f = _field;
    final scheme = Theme.of(context).colorScheme;
    final w = ph.ocr.width > 0 ? ph.ocr.width.toDouble() : 3.0;
    final h = ph.ocr.height > 0 ? ph.ocr.height.toDouble() : 4.0;
    return ColoredBox(
      color: scheme.surfaceContainerHighest,
      child: LayoutBuilder(
        builder: (context, c) {
          _panel = c.biggest;
          _applyZoom();
          return InteractiveViewer(
            key: const ValueKey('crosscheck-photo'),
            transformationController: _zoom,
            maxScale: 8,
            child: Center(
              child: AspectRatio(
                aspectRatio: w / h,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Image.file(
                      ph.file,
                      fit: BoxFit.fill,
                      cacheWidth: 1400,
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) => const Center(child: Icon(Icons.broken_image_outlined, size: 48)),
                    ),
                    CustomPaint(
                      key: const ValueKey('crosscheck-highlight'),
                      painter: OcrHighlightPainter(
                        all: ph.ocr.boxes,
                        selected: f?.read?.sources ?? const [],
                        imageW: w,
                        imageH: h,
                        faint: scheme.primary,
                        strong: warnColor(context),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _details() {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final fs = _fields;
    final f = _field!;
    final key = f.spec.nutrient.key;
    final unit = f.spec.unit;
    final ocrText = (f.read?.sources ?? const <OcrBox>[]).map((b) => b.text).join('  ');
    String val(double? v) => v == null ? 'not read' : '${fmtValue(v)} $unit';
    final reasons = fieldReasons(f);
    Widget row(String l, String v, {Key? k, TextStyle? style}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 128, child: Text(l, style: t.bodyMedium?.copyWith(color: cs.onSurfaceVariant))),
          Expanded(child: Text(v, key: k, style: style ?? t.bodyLarge)),
        ],
      ),
    );
    return ListView(
      key: const ValueKey('crosscheck-details'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      children: [
        HChips(
          children: [
            for (final (i, x) in fs.indexed)
              ChoiceChip(
                key: ValueKey('crosscheck-field-${x.spec.nutrient.key}'),
                avatar: _done.containsKey(x.spec.nutrient.key)
                    ? const Icon(Icons.check_circle, size: 18)
                    : (fieldSuspect(x) ? Icon(Icons.warning_amber_rounded, size: 18, color: warnColor(context)) : null),
                label: Text(x.spec.label),
                selected: i == _sel,
                onSelected: (_) => _select(i),
              ),
          ],
        ),
        const SizedBox(height: 12),
        Text('${f.spec.label} per 100 ${_data!.draft.reading.nutrition.per100Unit ?? 'g'}', style: t.titleLarge),
        const SizedBox(height: 6),
        row(
          'Read on the label',
          ocrText.isEmpty ? 'not found on the photo' : '"$ocrText"',
          k: const ValueKey('crosscheck-ocr'),
          style: t.bodyLarge?.copyWith(fontWeight: FontWeight.w600, fontStyle: FontStyle.italic),
        ),
        row('Parsed value', val(f.value), k: const ValueKey('crosscheck-parsed')),
        row('Saved now', f.saved == null ? 'nothing saved' : '${fmtValue(f.saved!)} $unit', k: const ValueKey('crosscheck-saved')),
        if (_done.containsKey(key))
          row('You confirmed', val(_done[key]), k: const ValueKey('crosscheck-confirmed'), style: t.bodyLarge?.copyWith(fontWeight: FontWeight.bold)),
        for (final r in reasons)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(r, style: t.bodySmall?.copyWith(color: fieldSuspect(f) ? warnColor(context) : cs.onSurfaceVariant)),
          ),
      ],
    );
  }

  Widget _buttons() {
    final f = _field;
    const h = Size.fromHeight(56);
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButton(
              key: const ValueKey('crosscheck-type'),
              style: OutlinedButton.styleFrom(minimumSize: h),
              onPressed: f == null || _busy ? null : _type,
              child: const Text('Type the real value', textAlign: TextAlign.center),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: FilledButton.icon(
              key: const ValueKey('crosscheck-right'),
              style: FilledButton.styleFrom(minimumSize: h),
              onPressed: f == null || f.value == null || _busy ? null : () => _confirm(f.value),
              icon: const Icon(Icons.check),
              label: const Text('This is right'),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    Widget body;
    if (_loading) {
      body = const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [CircularProgressIndicator(), SizedBox(height: 12), Text('Reading the label photo...')],
        ),
      );
    } else if (_data == null || _fields.isEmpty) {
      body = Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            labelPhotoNames(_p).isEmpty
                ? 'There is no label photo for this product yet. Use Edit to take one.'
                : 'Nothing could be read on the label photo. Use Edit to retake it.',
            key: const ValueKey('crosscheck-empty'),
            textAlign: TextAlign.center,
            style: t.titleMedium,
          ),
        ),
      );
    } else {
      body = LayoutBuilder(
        builder: (context, c) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(height: (c.maxHeight * 0.42).clamp(160.0, 380.0), child: _photo()),
            Expanded(child: _details()),
          ],
        ),
      );
    }
    return PopScope<bool>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_changed);
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Crosscheck')),
        body: body,
        bottomNavigationBar: !_loading && _field != null ? _buttons() : null,
      ),
    );
  }
}
