/// "Check what was read" (ADDENDUM F2): the label photo with the recognised
/// text highlighted, and every value as an editable field beside it.
/// Suspicious values are amber with a plain reason; unreadable fields are
/// empty (never guessed); the values the user confirms are the truth.
/// Portrait: photo on top, fields below, buttons in the thumb zone.
/// Landscape / tablet: photo left, fields right.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../label_read/label_read.dart';
import '../native/native_label.dart';
import 'label_values.dart';

/// One photo the values were read from.
class ReviewPhoto {
  const ReviewPhoto({required this.file, required this.ocr});
  final File file;
  final OcrResult ocr;
}

/// Opens the review page; null = the user skipped it (nothing changes).
Future<LabelConfirmation?> showLabelReview(
  BuildContext context, {
  required LabelDraft draft,
  required List<ReviewPhoto> photos,
  required String scannedBarcode,
}) => Navigator.of(context).push<LabelConfirmation>(
  MaterialPageRoute(
    builder: (_) => LabelReviewScreen(draft: draft, photos: photos, scannedBarcode: scannedBarcode),
  ),
);

Color warnColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark ? const Color(0xFFFFC857) : const Color(0xFFA15C00);

class LabelReviewScreen extends StatefulWidget {
  const LabelReviewScreen({
    super.key,
    required this.draft,
    required this.photos,
    required this.scannedBarcode,
  });
  final LabelDraft draft;
  final List<ReviewPhoto> photos;
  final String scannedBarcode;

  @override
  State<LabelReviewScreen> createState() => _LabelReviewScreenState();
}

/// Which part of the label is selected (for the highlight).
sealed class _Sel {
  const _Sel();
}

class _SelField extends _Sel {
  const _SelField(this.n);
  final Nutrient n;
}

class _SelIngredients extends _Sel {
  const _SelIngredients();
}

class _LabelReviewScreenState extends State<LabelReviewScreen> {
  late final Map<Nutrient, TextEditingController> _c = {
    for (final f in widget.draft.fields)
      f.spec.nutrient: TextEditingController(text: f.value == null ? '' : fmtValue(f.value!)),
  };
  late final _serving = TextEditingController(
    text: widget.draft.servingG == null ? '' : fmtValue(widget.draft.servingG!),
  );
  late final _ingredients = TextEditingController(text: widget.draft.ingredientsText);

  /// G1-B: the pack's net quantity (only shown when the label printed one).
  late final _pack = TextEditingController(
    text: widget.draft.netQuantity == null ? '' : fmtValue(widget.draft.netQuantity!.amount),
  );
  late final Map<Nutrient, FocusNode> _focus = {
    for (final f in widget.draft.fields) f.spec.nutrient: FocusNode(),
  };
  final _ingFocus = FocusNode();
  _Sel? _sel;
  int _photo = 0;
  String? _barcodeChoice;
  Set<Nutrient> _live = {};

  /// A photo with only the ingredients starts with the nutrition rows folded.
  late bool _showNutrition = widget.draft.hasNutrition;

  /// Zoom of the photo panel: selecting a value zooms onto where it was read.
  final _zoom = TransformationController();
  Size _panel = Size.zero;

  @override
  void initState() {
    super.initState();
    for (final e in _focus.entries) {
      e.value.addListener(() {
        if (e.value.hasFocus) _select(_SelField(e.key));
      });
    }
    _ingFocus.addListener(() {
      if (_ingFocus.hasFocus) _select(const _SelIngredients());
    });
    _live = liveCheckFailures(_values());
  }

  @override
  void dispose() {
    for (final c in [..._c.values, _serving, _ingredients, _pack]) {
      c.dispose();
    }
    for (final f in [..._focus.values, _ingFocus]) {
      f.dispose();
    }
    _zoom.dispose();
    super.dispose();
  }

  Map<Nutrient, double?> _values() => {for (final e in _c.entries) e.key: parseValue(e.value.text)};

  /// Boxes and photo of the selection.
  (List<OcrBox>, int?) _selBoxes() => switch (_sel) {
    _SelField(:final n) => (widget.draft.field(n).read?.sources ?? const [], widget.draft.field(n).read?.photo),
    _SelIngredients() => (
      widget.draft.reading.ingredientsText.sources,
      widget.draft.reading.ingredientsText.photo,
    ),
    null => (const [], null),
  };

  void _select(_Sel s) {
    setState(() {
      _sel = s;
      final (_, photo) = _selBoxes();
      if (photo != null && photo < widget.photos.length) _photo = photo;
    });
    _zoomToSelection();
  }

  /// Zooms the photo onto the selected boxes (or back out when none).
  void _zoomToSelection() {
    if (widget.photos.isEmpty || _panel.isEmpty) return;
    final ph = widget.photos[_photo.clamp(0, widget.photos.length - 1)];
    final (boxes, boxPhoto) = _selBoxes();
    final w = ph.ocr.width.toDouble(), h = ph.ocr.height.toDouble();
    if (boxes.isEmpty || (boxPhoto != null && boxPhoto != _photo) || w <= 0 || h <= 0) {
      _zoom.value = Matrix4.identity();
      return;
    }
    _zoom.value = zoomOnto(boxes, imageW: w, imageH: h, panel: _panel);
  }

  void _confirm() {
    final values = _values();
    Navigator.of(context).pop(
      LabelConfirmation(
        values: values,
        servingG: parseValue(_serving.text),
        servingUnit: widget.draft.servingUnit,
        ingredientsText: _ingredients.text.trim(),
        barcodeChoice: _barcodeChoice,
        corrections: correctionsOf(widget.draft, values),
        packG: widget.draft.netQuantity == null ? null : parseValue(_pack.text),
        packUnit: widget.draft.netQuantity?.unit,
      ),
    );
  }

  // ------------------------------------------------------------- photo panel

  Widget _photoPanel() {
    if (widget.photos.isEmpty) return const SizedBox.shrink();
    final ph = widget.photos[_photo.clamp(0, widget.photos.length - 1)];
    final (boxes, boxPhoto) = _selBoxes();
    final shown = boxPhoto == null || boxPhoto == _photo ? boxes : const <OcrBox>[];
    final scheme = Theme.of(context).colorScheme;
    final w = ph.ocr.width > 0 ? ph.ocr.width.toDouble() : 3.0;
    final h = ph.ocr.height > 0 ? ph.ocr.height.toDouble() : 4.0;
    return Stack(
      children: [
        Positioned.fill(
          child: ColoredBox(
            color: scheme.surfaceContainerHighest,
            child: LayoutBuilder(
              builder: (context, c) {
                _panel = c.biggest;
                return InteractiveViewer(
                  transformationController: _zoom,
                  maxScale: 6,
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
                        key: const ValueKey('label-highlight'),
                        painter: OcrHighlightPainter(
                          all: ph.ocr.boxes,
                          selected: shown,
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
          ),
        ),
        if (widget.photos.length > 1)
          Positioned(
            right: 8,
            top: 8,
            child: SegmentedButton<int>(
              key: const ValueKey('label-photo-switch'),
              showSelectedIcon: false,
              segments: [
                for (var i = 0; i < widget.photos.length; i++)
                  ButtonSegment(value: i, label: Text('Photo ${i + 1}')),
              ],
              selected: {_photo},
              onSelectionChanged: (s) {
                setState(() => _photo = s.first);
                _zoomToSelection();
              },
            ),
          ),
      ],
    );
  }

  // ------------------------------------------------------------ fields panel

  Widget _barcodeBanner(TextTheme t) {
    final printed = widget.draft.printedMismatch!;
    final scheme = Theme.of(context).colorScheme;
    final choice = _barcodeChoice ?? widget.scannedBarcode;
    return Card(
      key: const ValueKey('label-barcode-banner'),
      color: scheme.secondaryContainer,
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Which barcode is right?', style: t.titleSmall),
            const SizedBox(height: 4),
            Text(
              'The label shows $printed, but the scanner read ${widget.scannedBarcode}.',
              style: t.bodyMedium,
            ),
            RadioGroup<String>(
              groupValue: choice,
              onChanged: (v) => setState(() => _barcodeChoice = v),
              child: Column(
                children: [
                  RadioListTile<String>(
                    key: const ValueKey('barcode-keep'),
                    contentPadding: EdgeInsets.zero,
                    value: widget.scannedBarcode,
                    title: Text('Scanned: ${widget.scannedBarcode}'),
                  ),
                  RadioListTile<String>(
                    key: const ValueKey('barcode-label'),
                    contentPadding: EdgeInsets.zero,
                    value: printed,
                    title: Text('On the label: $printed'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _fieldRow(DraftField f, TextTheme t) {
    final n = f.spec.nutrient;
    final scheme = Theme.of(context).colorScheme;
    final reasons = fieldReasons(f);
    final liveFail = _live.contains(n) && parseValue(_c[n]!.text) != null;
    final suspect = fieldSuspect(f) || liveFail;
    final warn = warnColor(context);
    final selected = _sel is _SelField && (_sel as _SelField).n == n;
    final sug = f.read?.suggestion;
    final saved = f.saved;
    final now = parseValue(_c[n]!.text);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _select(_SelField(n)),
      child: _fieldBox(f, t, n, scheme, reasons, liveFail, suspect, warn, selected, sug, saved, now),
    );
  }

  Widget _fieldBox(
    DraftField f,
    TextTheme t,
    Nutrient n,
    ColorScheme scheme,
    List<String> reasons,
    bool liveFail,
    bool suspect,
    Color warn,
    bool selected,
    double? sug,
    double? saved,
    double? now,
  ) {
    return Container(
      key: ValueKey('label-field-${n.key}'),
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: selected ? scheme.primaryContainer.withValues(alpha: 0.5) : null,
        border: Border.all(color: suspect ? warn : scheme.outlineVariant, width: suspect ? 1.6 : 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (suspect)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Icon(Icons.warning_amber_rounded, size: 20, color: warn, semanticLabel: 'Check this value'),
                ),
              Expanded(child: Text(f.spec.label, style: t.titleSmall)),
              SizedBox(
                width: 128,
                child: TextField(
                  key: ValueKey('label-input-${n.key}'),
                  controller: _c[n],
                  focusNode: _focus[n],
                  textAlign: TextAlign.end,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                  onChanged: (_) => setState(() => _live = liveCheckFailures(_values())),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: 'not read',
                    suffixText: f.spec.unit,
                    border: const OutlineInputBorder(),
                  ),
                ),
              ),
            ],
          ),
          for (final r in reasons)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(r, style: t.bodySmall?.copyWith(color: suspect ? warn : scheme.onSurfaceVariant)),
            ),
          if (liveFail && reasons.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('Does not add up with the other values', style: t.bodySmall?.copyWith(color: warn)),
            ),
          if (sug != null && now != sug)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: ValueKey('label-suggest-${n.key}'),
                onPressed: () => setState(() {
                  _c[n]!.text = fmtValue(sug);
                  _live = liveCheckFailures(_values());
                }),
                child: Text('Use ${fmtValue(sug)}'),
              ),
            ),
          if (saved != null && saved != now)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                'Saved before: ${fmtValue(saved)} ${f.spec.unit}${now == null ? ' (kept if left empty)' : ''}',
                style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
        ],
      ),
    );
  }

  Widget _fields() {
    final t = Theme.of(context).textTheme;
    final d = widget.draft;
    final scheme = Theme.of(context).colorScheme;
    final unit = d.reading.nutrition.per100Unit ?? 'g';
    final anySuspect = d.fields.any(fieldSuspect) || _live.isNotEmpty;
    return ListView(
      key: const ValueKey('label-fields'),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      children: [
        if (d.printedMismatch != null) _barcodeBanner(t),
        Text(
          anySuspect
              ? 'Check the amber values against the photo. Tap a value to see where it was read.'
              : 'Compare with the photo and fix anything that is wrong. Tap a value to see where it was read.',
          style: t.bodyMedium,
        ),
        const SizedBox(height: 12),
        Text('Per 100 $unit', style: t.titleMedium),
        const SizedBox(height: 8),
        if (_showNutrition)
          for (final f in d.fields) _fieldRow(f, t)
        else
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('label-show-nutrition'),
              onPressed: () => setState(() => _showNutrition = true),
              icon: const Icon(Icons.expand_more),
              label: const Text('No nutrition table on this photo - show the fields'),
            ),
          ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(child: Text('Serving size', style: t.titleSmall)),
            SizedBox(
              width: 128,
              child: TextField(
                key: const ValueKey('label-input-serving'),
                controller: _serving,
                textAlign: TextAlign.end,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'not read',
                  suffixText: d.servingUnit ?? 'g',
                  border: const OutlineInputBorder(),
                ),
              ),
            ),
          ],
        ),
        if (d.netQuantity != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              children: [
                Expanded(child: Text('Pack size (net quantity)', style: t.titleSmall)),
                SizedBox(
                  width: 128,
                  child: TextField(
                    key: const ValueKey('label-input-pack'),
                    controller: _pack,
                    textAlign: TextAlign.end,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: 'not read',
                      suffixText: d.netQuantity!.unit,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
              ],
            ),
          ),
        if (d.perPack != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text('About ${fmtValue(d.perPack!)} servings per pack', style: t.bodySmall),
          ),
        const SizedBox(height: 16),
        Text('Ingredients', style: t.titleMedium),
        const SizedBox(height: 8),
        TextField(
          key: const ValueKey('label-input-ingredients'),
          controller: _ingredients,
          focusNode: _ingFocus,
          minLines: 3,
          maxLines: 8,
          decoration: const InputDecoration(hintText: 'not read', border: OutlineInputBorder()),
        ),
        if (d.reading.allergens.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text('Contains: ${d.reading.allergens.join(', ')}', style: t.bodyMedium),
          ),
        if (d.reading.mayContain.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text('May contain: ${d.reading.mayContain.join(', ')}', style: t.bodySmall),
          ),
        if (d.reading.additives.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              'Additives: ${d.reading.additives.join(', ')}',
              style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        const SizedBox(height: 12),
        Text(
          'Read on this phone. What you confirm here is saved on this phone as the right values.',
          style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }

  Widget _buttons() {
    const h = Size.fromHeight(52);
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButton(
              key: const ValueKey('label-skip'),
              style: OutlinedButton.styleFrom(minimumSize: h),
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Skip'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 2,
            child: FilledButton(
              key: const ValueKey('label-confirm'),
              style: FilledButton.styleFrom(minimumSize: h),
              onPressed: _confirm,
              child: const Text('Use these values', style: TextStyle(fontSize: 17)),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Check what was read')),
      body: LayoutBuilder(
        builder: (context, c) {
          if (c.maxWidth >= 700) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(flex: 5, child: _photoPanel()),
                Expanded(flex: 6, child: _fields()),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(height: (c.maxHeight * 0.36).clamp(160.0, 340.0), child: _photoPanel()),
              Expanded(child: _fields()),
            ],
          );
        },
      ),
      bottomNavigationBar: _buttons(),
    );
  }
}

/// The panel transform that puts [boxes] (photo pixels) in the middle of a
/// [panel]-sized view of the photo (fitted with BoxFit.contain), zoomed so
/// the region fills about half the panel (1x..4x).
Matrix4 zoomOnto(List<OcrBox> boxes, {required double imageW, required double imageH, required Size panel}) {
  var l = double.infinity, t = double.infinity, r = -double.infinity, b = -double.infinity;
  for (final x in boxes) {
    final bb = x.bounds;
    l = l < bb[0] ? l : bb[0];
    t = t < bb[1] ? t : bb[1];
    r = r > bb[2] ? r : bb[2];
    b = b > bb[3] ? b : bb[3];
  }
  final fit = (panel.width / imageW) < (panel.height / imageH) ? panel.width / imageW : panel.height / imageH;
  final dx = (panel.width - imageW * fit) / 2, dy = (panel.height - imageH * fit) / 2;
  final cx = dx + (l + r) / 2 * fit, cy = dy + (t + b) / 2 * fit;
  final bw = (r - l) * fit, bh = (b - t) * fit;
  var z = 0.55 * panel.width / (bw <= 1 ? 1 : bw);
  final zh = 0.45 * panel.height / (bh <= 1 ? 1 : bh);
  if (zh < z) z = zh;
  z = z.clamp(1.0, 4.0);
  // keep the zoomed photo covering the panel where possible
  var tx = panel.width / 2 - cx * z, ty = panel.height / 2 - cy * z;
  tx = tx.clamp(panel.width - panel.width * z, 0.0);
  ty = ty.clamp(panel.height - panel.height * z, 0.0);
  return Matrix4.identity()
    ..translateByDouble(tx, ty, 0, 1)
    ..scaleByDouble(z, z, 1, 1);
}

/// Recognised text boxes over the photo: every box faint, the selected
/// field's boxes strong. Box coordinates are photo pixels.
class OcrHighlightPainter extends CustomPainter {
  OcrHighlightPainter({
    required this.all,
    required this.selected,
    required this.imageW,
    required this.imageH,
    required this.faint,
    required this.strong,
  });
  final List<OcrBox> all, selected;
  final double imageW, imageH;
  final Color faint, strong;

  Path _path(OcrBox b, double sx, double sy) {
    final c = b.corners;
    return Path()
      ..moveTo(c[0].x * sx, c[0].y * sy)
      ..lineTo(c[1].x * sx, c[1].y * sy)
      ..lineTo(c[2].x * sx, c[2].y * sy)
      ..lineTo(c[3].x * sx, c[3].y * sy)
      ..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / imageW, sy = size.height / imageH;
    final thin = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = faint.withValues(alpha: 0.22);
    for (final b in all) {
      canvas.drawPath(_path(b, sx, sy), thin);
    }
    final fill = Paint()..color = strong.withValues(alpha: 0.16);
    final edge = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = strong;
    for (final b in selected) {
      final p = _path(b, sx, sy);
      canvas.drawPath(p, fill);
      canvas.drawPath(p, edge);
    }
  }

  @override
  bool shouldRepaint(OcrHighlightPainter o) =>
      o.all != all || o.selected != selected || o.imageW != imageW || o.imageH != imageH || o.strong != strong;
}
