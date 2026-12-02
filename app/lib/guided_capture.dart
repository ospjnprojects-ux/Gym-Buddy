import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'food_model.dart';
import 'guided_flow.dart';
import 'label_ui/label_session.dart';
import 'label_ui/label_values.dart' show applyConfirmation;
import 'label_ui/product_image.dart';
import 'media_view.dart' show takeCameraPhoto;
import 'native/native_label.dart' show CutoutStatus;
import 'off_api.dart';
import 'product_store.dart';
import 'h_chips.dart';
import 'steppers.dart' show StepperRow, typeNumber;

/// Result of the guided capture: [entry] to log (or the draft for the manual
/// form when [manual]); both null/false = product kept without an entry.
typedef GuidedResult = ({FoodEntry? entry, bool manual});

/// Guided label capture after a barcode scan (ADDENDUM J-1). [labelsOnly]
/// = "Add label photos" on an existing entry (photo steps only). Returns
/// null when cancelled. Asks for sharing consent the first time there is
/// something to share.
Future<GuidedResult?> runGuidedCapture(
  BuildContext context,
  String barcode, {
  required String date,
  bool labelsOnly = false,
}) async {
  final ask = await ProductPrefs.askPhotos();
  if (!context.mounted) return null;
  final r = await showModalBottomSheet<(GuidedResult, bool)>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    enableDrag: false,
    isDismissible: false,
    builder: (_) =>
        GuidedCaptureSheet(barcode: barcode, date: date, askPhotos: ask, labelsOnly: labelsOnly),
  );
  if (r == null) return null;
  if (r.$2 && context.mounted && consentNeedsDialog(await ProductPrefs.consent())) {
    if (context.mounted) await askShareConsent(context);
  }
  return r.$1;
}

const consentText =
    'Help build your server\'s product database? Gym Buddy can share, for the '
    'products you scan:\n'
    '- the barcode, nutrition values and ingredients\n'
    '- the label and product photos. Photos may still contain metadata such as '
    'location and time, because the app does not remove it.\n\n'
    'NOT shared: your diary, amounts, meals, times or your name.\n\n'
    'Your server only counts how many products and photos each user added; it '
    'does not record which products. Nothing is uploaded without your OK, and '
    'everything works locally either way. You can change this in Settings.';

/// Allow / Not now / Never. Returns the stored choice.
Future<ShareConsent> askShareConsent(BuildContext context) async {
  final c = await showDialog<ShareConsent>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      title: const Text('Share product data?'),
      content: const SingleChildScrollView(child: Text(consentText)),
      actions: [
        TextButton(
          key: const ValueKey('consent-never'),
          onPressed: () => Navigator.pop(ctx, ShareConsent.never),
          child: const Text('Never'),
        ),
        TextButton(
          key: const ValueKey('consent-later'),
          onPressed: () => Navigator.pop(ctx, ShareConsent.notNow),
          child: const Text('Not now'),
        ),
        FilledButton(
          key: const ValueKey('consent-allow'),
          onPressed: () => Navigator.pop(ctx, ShareConsent.allowed),
          child: const Text('Allow'),
        ),
      ],
    ),
  );
  final v = c ?? ShareConsent.notNow;
  await ProductPrefs.setConsent(v).catchError((_) {});
  return v;
}

const _nutrientLabels = {
  'kcal': 'kcal',
  'protein': 'Protein g',
  'carbs': 'Carbs g',
  'fat': 'Fat g',
  'sugars': 'Sugars g',
  'fiber': 'Fiber g',
  'salt': 'Salt g',
  'sat_fat': 'Sat. fat g',
};

class GuidedCaptureSheet extends StatefulWidget {
  const GuidedCaptureSheet({
    super.key,
    required this.barcode,
    required this.date,
    this.askPhotos = true,
    this.labelsOnly = false,
    this.lookup = ProductStore.lookup,
  });
  final String barcode, date;
  final bool askPhotos, labelsOnly;
  final Future<ChainResult> Function(String) lookup;

  @override
  State<GuidedCaptureSheet> createState() => _GuidedCaptureSheetState();
}

class _GuidedCaptureSheetState extends State<GuidedCaptureSheet> {
  late final GuidedFlow f = GuidedFlow(
    product: OffProduct(barcode: widget.barcode, source: productSourceUser),
    askPhotos: widget.askPhotos,
    labelsOnly: widget.labelsOnly,
  );
  ChainResult? _found;
  bool _looking = true, _busy = false;
  String? _error;

  /// ADDENDUM F2: reading the label on the phone / making the clean photo.
  bool _reading = false, _cutting = false;
  String? _readInfo;
  CutoutStatus? _cutState;
  ProductPicture? _picture;
  String _dir = '';
  final _name = TextEditingController(), _brand = TextEditingController();
  final _ingredients = TextEditingController();
  final _n = {for (final k in nutrientKeys) k: TextEditingController()};
  final _p = TextEditingController(), _c = TextEditingController(), _fat = TextEditingController();
  late final FoodEntry _entry = FoodEntry.now(date: widget.date);
  double _grams = 100, _count = 1;
  bool _servings = false;

  OffProduct get prod => f.product;

  @override
  void initState() {
    super.initState();
    ProductStore.dir().then((d) => mounted ? setState(() => _dir = d.path) : null, onError: (_) {});
    _load();
  }

  Future<void> _load() async {
    ChainResult? r;
    try {
      r = await widget.lookup(widget.barcode);
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _found = r;
      _looking = false;
      if (r?.product != null) f.product = r!.product!.copy();
      _name.text = prod.name;
      _brand.text = prod.brands;
      _ingredients.text = prod.ingredientsText;
      for (final k in nutrientKeys) {
        _n[k]!.text = prod.nutrient(k) == null ? '' : fmtNum(prod.nutrient(k)!);
      }
      _servings = prod.servingG != null;
      _grams = prod.servingG ?? 100;
      _recompute();
    });
    _refreshPicture();
  }

  /// Product picture of the working product (clean cut-out when made).
  Future<void> _refreshPicture() async {
    final pic = await ProductImages.pictureForPhoto(f.photoFor('product'));
    if (mounted) setState(() => _picture = pic);
  }

  /// Typed values from the product (after the label review changed it).
  void _fillFromProduct() {
    _ingredients.text = prod.ingredientsText;
    for (final k in nutrientKeys) {
      _n[k]!.text = prod.nutrient(k) == null ? '' : fmtNum(prod.nutrient(k)!, 2);
    }
    if (prod.servingG != null && !_servings) _grams = prod.servingG!;
  }

  /// Reads the label photo(s) on the phone and opens the review (F2). The
  /// confirmed values replace what was typed; skipping changes nothing.
  Future<void> _read(List<String> names, {String? fromRole}) async {
    if (_reading || names.isEmpty) return;
    _pull();
    setState(() {
      _reading = true;
      _readInfo = null;
    });
    final before = prod.barcode;
    final (outcome, _) = await readAndReview(
      context,
      names,
      barcode: before,
      product: prod.copy(),
      onConfirmed: (c, r) {
        if (!mounted) return;
        setState(() {
          if (applyConfirmation(prod, c)) {
            f.edited = true;
            prod.source = productSourceUser;
          }
          final code = c.barcodeChoice;
          if (code != null && code != prod.barcode) f.rebarcode(code);
          if (fromRole == 'nutrition' && r.draft.hasIngredients) f.ingredientsFromLabel = true;
          _fillFromProduct();
          _recompute();
        });
      },
    );
    if (!mounted) return;
    setState(() {
      _reading = false;
      _readInfo = switch (outcome) {
        ReadOutcome.nothingRead =>
          'No label text was found on the photo. Type the values instead, or retake the photo.',
        ReadOutcome.confirmed when prod.barcode != before => 'Saved under the barcode ${prod.barcode}.',
        _ => null,
      };
    });
    // The label's number was picked: fill still-empty fields from what is known about it.
    if (prod.barcode != before) {
      try {
        final r = await widget.lookup(prod.barcode);
        if (mounted && r.product != null) {
          setState(() {
            prod.fillFrom(r.product);
            _name.text = prod.name;
            _brand.text = prod.brands;
            _fillFromProduct();
          });
        }
      } catch (_) {}
    }
  }

  /// Starts the clean product photo; never blocks the flow.
  void _cutout(String name, {bool urgent = false}) {
    setState(() {
      _cutting = true;
      _cutState = null;
    });
    ProductImages.cutout(prod.barcode, name, urgent: urgent).then((s) async {
      if (!mounted) return;
      setState(() {
        _cutting = false;
        _cutState = s;
      });
      await _refreshPicture();
    });
  }

  @override
  void dispose() {
    for (final c in [_name, _brand, _ingredients, _p, _c, _fat, ..._n.values]) {
      c.dispose();
    }
    super.dispose();
  }

  static double? _parse(String s) {
    final v = double.tryParse(s.trim().replaceAll(',', '.'));
    return v == null || !v.isFinite || v < 0 ? null : v;
  }

  /// Typed text -> product (marks the flow edited when something changed).
  void _pull() {
    var changed = false;
    void set(String now, String old, void Function(String) w) {
      if (now.trim() != old) {
        w(now.trim());
        changed = true;
      }
    }

    set(_name.text, prod.name, (v) => prod.name = v);
    set(_brand.text, prod.brands, (v) => prod.brands = v);
    set(_ingredients.text, prod.ingredientsText, (v) => prod.ingredientsText = v);
    for (final k in nutrientKeys) {
      final v = _parse(_n[k]!.text);
      if (v != prod.nutrient(k)) {
        prod.setNutrient(k, v);
        changed = true;
      }
    }
    if (changed) {
      f.edited = true;
      prod.source = productSourceUser;
    }
  }

  double get grams => _servings ? (prod.servingG ?? 100) * _count : _grams;

  /// Portion -> calories/macros (editable afterwards).
  void _recompute() {
    final x = portionFor(prod, grams);
    if (prod.hasNutrition) _entry.calories = x.kcal;
    String s(double? v) => v == null ? '' : fmtNum(v);
    _p.text = s(x.protein);
    _c.text = s(x.carbs);
    _fat.text = s(x.fat);
  }

  FoodEntry _draft() {
    final fromOff = prod.source == sourceOff && !f.edited;
    return _entry
      ..name = prod.name.isEmpty ? 'Barcode ${prod.barcode}' : prod.title
      ..quantity = '${fmtNum(grams, 0)} g'
      ..proteinG = _parse(_p.text)
      ..carbsG = _parse(_c.text)
      ..fatG = _parse(_fat.text)
      ..barcode = prod.barcode
      ..source = fromOff ? sourceOff : sourceManual;
  }

  /// Ends the sheet once the flow has finished.
  Future<void> _finish() async {
    if (f.isOpen) return;
    if (f.end == FlowEnd.cancelled) {
      Navigator.pop(context);
      return;
    }
    // Something new for the server: user input/photos, or a fresh OFF product.
    final share = f.changed || _found?.origin == LookupOrigin.off;
    final p = f.result();
    try {
      await ProductStore.saveCaptured(p, share: share);
    } catch (_) {}
    ProductImages.invalidate(p.barcode);
    if (!mounted) return;
    final GuidedResult r = switch (f.end) {
      FlowEnd.saved => (entry: _draft(), manual: false),
      FlowEnd.manual => (entry: widget.labelsOnly ? null : _draft(), manual: true),
      _ => (entry: null, manual: false),
    };
    Navigator.pop(context, (r, share));
  }

  Future<void> _act(void Function() a) async {
    _pull();
    final before = f.step;
    setState(a);
    // Entering the confirm step: portion from the (maybe edited) per-100 g values.
    if (f.isOpen && f.step == CaptureStep.confirm && before != CaptureStep.confirm) {
      setState(_recompute);
    }
    await _finish();
  }

  Future<void> _cancel() async {
    if (f.cancelNeedsConfirm) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Discard the photos?'),
          content: const Text('The photos you took in this scan will be deleted.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep going')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Discard')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    await ProductStore.deletePhotos(f.cancel());
    await _finish();
  }

  Future<void> _photo() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final r = await takeCameraPhoto(fullMetadata: true, what: 'label photo');
    String? name;
    if (r.path != null) {
      try {
        name = await ProductStore.adoptPhoto(r.path!, widget.barcode, f.role!);
      } catch (e) {
        _error = 'Could not save the photo: $e';
      }
    }
    if (!mounted) return;
    _pull();
    final role = f.role;
    setState(() {
      _busy = false;
      _error ??= r.error;
      if (name != null) {
        final old = f.takePhoto(name);
        if (old != null) ProductStore.deletePhotos([old]);
        if (role == 'ingredients') f.ingredientsFromLabel = false;
      }
    });
    if (name != null && role == 'product') {
      _cutout(name);
      await _refreshPicture();
    }
    await _finish();
    if (name != null && mounted && f.isOpen && (role == 'nutrition' || role == 'ingredients')) {
      await _read([name], fromRole: role);
    }
  }

  // ---------------------------------------------------------------- views

  Widget _status(TextTheme t) {
    if (_looking) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: Column(
          children: [LinearProgressIndicator(), SizedBox(height: 8), Text('Looking up the barcode...')],
        ),
      );
    }
    final r = _found;
    final msg = switch ((r?.status, r?.origin)) {
      (OffStatus.found, LookupOrigin.cache) => 'Saved on this phone',
      (OffStatus.found, LookupOrigin.server) => 'Found in your server\'s product database',
      (OffStatus.found, _) => 'Found on Open Food Facts',
      (OffStatus.noNutrition, _) => 'Found, but without calories - type them from the label',
      (OffStatus.offline, _) => 'Offline - type what is on the label or take photos',
      _ => 'Barcode ${widget.barcode} is not known yet - type it or take photos',
    };
    return Text(msg, key: const ValueKey('guided-status'), style: t.titleMedium);
  }

  Widget _numField(String k) => SizedBox(
    width: 104,
    child: TextField(
      key: ValueKey('nutrient-$k'),
      controller: _n[k],
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
      decoration: InputDecoration(labelText: _nutrientLabels[k], isDense: true, border: const OutlineInputBorder()),
    ),
  );

  /// Product picture (clean cut-out, or the original with a vignette) with
  /// the clean-photo state and a quiet retry.
  List<Widget> _pictureBlock(TextTheme t) {
    final pic = _picture;
    if (pic == null) return const [];
    final name = f.photoFor('product');
    final retry = !pic.clean && name != null && !_cutting;
    return [
      Center(child: ProductPictureView(key: const ValueKey('guided-picture'), picture: pic, size: 140)),
      if (_cutting)
        const Padding(
          padding: EdgeInsets.only(top: 6),
          child: Text('Making a clean photo...', textAlign: TextAlign.center),
        ),
      if (retry) ...[
        if (_cutState == CutoutStatus.unavailable || _cutState == CutoutStatus.poor)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              _cutState == CutoutStatus.poor
                  ? 'The product could not be cut out cleanly; the original photo is kept.'
                  : 'A clean photo cannot be made on this phone yet; the original photo is kept.',
              key: const ValueKey('guided-cutout-note'),
              textAlign: TextAlign.center,
              style: t.bodySmall,
            ),
          ),
        Center(
          child: TextButton.icon(
            key: const ValueKey('guided-cutout-retry'),
            onPressed: () => _cutout(name, urgent: true),
            icon: const Icon(Icons.auto_fix_high_outlined),
            label: Text(_cutState == null ? 'Make a clean photo' : 'Try the clean photo again'),
          ),
        ),
      ],
      const SizedBox(height: 12),
    ];
  }

  List<Widget> _lookupView(TextTheme t) => [
    if (!_looking) ..._pictureBlock(t),
    _status(t),
    if (!_looking) ...[
      const SizedBox(height: 12),
      TextField(
        key: const ValueKey('guided-name'),
        controller: _name,
        textCapitalization: TextCapitalization.sentences,
        decoration: const InputDecoration(labelText: 'Product name', border: OutlineInputBorder()),
      ),
      const SizedBox(height: 8),
      TextField(
        controller: _brand,
        decoration: const InputDecoration(labelText: 'Brand', border: OutlineInputBorder()),
      ),
      const SizedBox(height: 12),
      Text('Per 100 g', style: t.titleSmall),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, children: [for (final k in nutrientKeys) _numField(k)]),
      if (_found?.origin == LookupOrigin.off)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(OffApi.attribution, style: t.bodySmall),
        ),
    ],
  ];

  Widget _thumb(String name) => ClipRRect(
    borderRadius: BorderRadius.circular(12),
    child: _dir.isEmpty
        ? const SizedBox(height: 160)
        : Image.file(
            File('$_dir${Platform.pathSeparator}$name'),
            height: 200,
            fit: BoxFit.contain,
            cacheWidth: 600,
            errorBuilder: (_, _, _) => const SizedBox(height: 80, child: Icon(Icons.broken_image)),
          ),
  );

  List<Widget> _photoView(TextTheme t) {
    final role = f.role!;
    final shown = f.photoFor(role);
    return [
      Text(
        switch (role) {
          'nutrition' => 'Photo of the NUTRITION TABLE',
          'ingredients' => 'Photo of the INGREDIENTS',
          _ => 'Photo of the PRODUCT',
        },
        key: const ValueKey('guided-step-title'),
        style: t.headlineSmall?.copyWith(fontWeight: FontWeight.bold),
      ),
      const SizedBox(height: 4),
      Text(
        f.offerSaved
            ? 'You already have a saved photo. Use it, or retake it.'
            : 'Fill the frame, avoid glare. Kept privately on this phone.',
        style: t.bodySmall,
      ),
      const SizedBox(height: 12),
      if (role == 'ingredients' && shown == null && f.ingredientsFromLabel)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            'The ingredients were read from the nutrition photo. Check them below, '
            'or take a separate photo.',
            key: const ValueKey('guided-ingredients-from-label'),
            style: t.bodyMedium,
          ),
        ),
      if (shown != null) _thumb(shown),
      OverflowBar(
        alignment: MainAxisAlignment.center,
        overflowAlignment: OverflowBarAlignment.center,
        children: [
          if (shown != null || (role == 'ingredients' && f.ingredientsFromLabel))
            TextButton.icon(
              key: const ValueKey('guided-retake'),
              onPressed: _busy || _reading ? null : _photo,
              icon: const Icon(Icons.photo_camera),
              label: Text(shown == null ? 'Take a separate photo' : 'Retake'),
            ),
          if (shown != null && role != 'product')
            TextButton.icon(
              key: const ValueKey('guided-read'),
              onPressed: _busy || _reading ? null : () => _read(f.labelPhotos, fromRole: role),
              icon: const Icon(Icons.document_scanner_outlined),
              label: const Text('Read the label'),
            ),
        ],
      ),
      if (role == 'product' && shown != null) ..._pictureBlock(t),
      if (role == 'ingredients') ...[
        const SizedBox(height: 8),
        TextField(
          key: const ValueKey('guided-ingredients'),
          controller: _ingredients,
          minLines: 2,
          maxLines: 6,
          decoration: const InputDecoration(
            labelText: 'Ingredients (optional: type or paste)',
            border: OutlineInputBorder(),
          ),
        ),
      ],
    ];
  }

  List<Widget> _confirmView(TextTheme t) {
    void kcal(double v) => setState(() => _entry.calories = v.clamp(0, 20000).roundToDouble());
    void setGrams(double g) => setState(() {
      _grams = g.clamp(1, 5000);
      _recompute();
    });
    void setCount(double c) => setState(() {
      _count = c.clamp(0.1, 50);
      _recompute();
    });
    Widget macro(String l, TextEditingController c) => Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: TextField(
          controller: c,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: l, suffixText: 'g', border: const OutlineInputBorder()),
        ),
      ),
    );
    return [
      ..._pictureBlock(t),
      Text(prod.name.isEmpty ? 'Barcode ${prod.barcode}' : prod.title, style: t.titleLarge),
      const SizedBox(height: 8),
      if (prod.servingG != null)
        SegmentedButton<bool>(
          segments: [
            const ButtonSegment(value: false, label: Text('Grams')),
            ButtonSegment(value: true, label: Text('Servings (${prod.servingSize ?? '${fmtNum(prod.servingG!)} g'})')),
          ],
          selected: {_servings},
          onSelectionChanged: (v) => setState(() {
            _servings = v.first;
            _recompute();
          }),
        ),
      if (_servings)
        StepperRow(
          label: 'Servings',
          value: fmtNum(_count),
          onDec: () => setCount(_count - 0.5),
          onInc: () => setCount(_count + 0.5),
          onTap: () async {
            final v = await typeNumber(context, 'Servings', _count, decimal: true);
            if (v != null && mounted) setCount(v.toDouble());
          },
        )
      else
        StepperRow(
          key: const ValueKey('guided-grams'),
          label: 'Grams',
          value: fmtNum(_grams, 0),
          onDec: () => setGrams(_grams - 10),
          onInc: () => setGrams(_grams + 10),
          onTap: () async {
            final v = await typeNumber(context, 'Grams', _grams.round());
            if (v != null && mounted) setGrams(v.toDouble());
          },
        ),
      StepperRow(
        label: 'kcal',
        value: fmtNum(_entry.calories, 0),
        onDec: () => kcal(_entry.calories - 10),
        onInc: () => kcal(_entry.calories + 10),
        onTap: () async {
          final v = await typeNumber(context, 'Calories (kcal)', _entry.calories.round());
          if (v != null && mounted) kcal(v.toDouble());
        },
      ),
      const SizedBox(height: 8),
      Row(children: [macro('Protein', _p), macro('Carbs', _c), macro('Fat', _fat)]),
      const SizedBox(height: 8),
      HChips(
        children: [
          for (final m in meals)
            ChoiceChip(
              label: Text(mealLabels[m]!),
              selected: _entry.meal == m,
              onSelected: (_) => setState(() => _entry.meal = m),
            ),
        ],
      ),
      Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Text('Skip = keep the product info, log nothing.', style: t.bodySmall),
      ),
    ];
  }

  String get _primaryLabel => switch (f.step) {
    CaptureStep.lookup => 'Next',
    CaptureStep.confirm => 'Save',
    _ when f.offerSaved => 'Use saved photo',
    _ when f.needsPhoto => 'Take photo',
    _ => f.isLast ? 'Done' : 'Next',
  };

  VoidCallback? get _primary {
    if (_looking || _busy || _reading) return null;
    if (f.needsPhoto) return _photo;
    return () => _act(f.next);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final body = switch (f.step) {
      CaptureStep.lookup => _lookupView(t),
      CaptureStep.confirm => _confirmView(t),
      _ => _photoView(t),
    };
    const h = Size.fromHeight(52);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _cancel();
      },
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  Expanded(
                    child: Text(widget.labelsOnly ? 'Add label photos' : 'Scanned product', style: t.titleLarge),
                  ),
                  for (var i = 0; i < f.steps.length; i++)
                    Container(
                      key: ValueKey('dot-$i'),
                      width: i == f.index ? 22 : 10,
                      height: 10,
                      margin: const EdgeInsets.only(left: 6),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(5),
                        color: i <= f.index
                            ? Theme.of(context).colorScheme.primary
                            : Theme.of(context).colorScheme.outlineVariant,
                      ),
                    ),
                ],
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
                children: [
                  ...body,
                  if (_busy) const Padding(padding: EdgeInsets.only(top: 8), child: LinearProgressIndicator()),
                  if (_reading)
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Column(
                        key: ValueKey('guided-reading'),
                        children: [LinearProgressIndicator(), SizedBox(height: 6), Text('Reading the label...')],
                      ),
                    ),
                  if (_readInfo != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(_readInfo!, key: const ValueKey('guided-read-info')),
                    ),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                    ),
                ],
              ),
            ),
            SafeArea(
              top: false,
              minimum: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextButton(
                          key: const ValueKey('guided-back'),
                          style: TextButton.styleFrom(minimumSize: h),
                          onPressed: f.canBack && !_busy ? () => _act(f.back) : null,
                          child: const Text('Back'),
                        ),
                      ),
                      Expanded(
                        child: TextButton(
                          key: const ValueKey('guided-skip'),
                          style: TextButton.styleFrom(minimumSize: h),
                          onPressed: _looking || _busy
                              ? null
                              : () => _act(() {
                                  ProductStore.deletePhotos(f.skip());
                                }),
                          child: const Text('Skip'),
                        ),
                      ),
                      Expanded(
                        flex: 2,
                        child: TextButton(
                          key: const ValueKey('guided-manual'),
                          style: TextButton.styleFrom(minimumSize: h),
                          onPressed: _looking || _busy ? null : () => _act(f.manual),
                          child: const Text('Enter manually'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          key: const ValueKey('guided-cancel'),
                          style: OutlinedButton.styleFrom(minimumSize: h),
                          onPressed: _busy ? null : _cancel,
                          child: const Text('Cancel'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: FilledButton(
                          key: const ValueKey('guided-primary'),
                          style: FilledButton.styleFrom(minimumSize: h),
                          onPressed: _primary,
                          child: Text(_primaryLabel, style: const TextStyle(fontSize: 17)),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
