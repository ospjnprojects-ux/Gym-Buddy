// Products tab (CONTRACT ADDENDUM J "Desktop GUI"): the shared, anonymous product database.
// Stats strip, search, table (thumbnail, name, brand, barcode, kcal/100 g) and a detail panel with
// three photo slots (enlarge / replace / delete), editable fields (PUT) and delete product.
// ADDENDUM F2: with a server login it also shows the server's label reading (labels_view.dart): the job queue
// under the stats, label warnings in the table, and a "Label reading" view in the detail panel. On another
// server only the label reading is available (/control has no product list or photos).
part of 'ui.dart';

/// Asks for a photo file. Returns its bytes, or null when cancelled. Replaceable in tests.
Future<List<int>?> Function() pickPhotoFile = () async {
  const group = XTypeGroup(label: 'Photos (JPEG, PNG, WebP)', extensions: ['jpg', 'jpeg', 'png', 'webp']);
  final f = await openFile(acceptedTypeGroups: const [group]);
  if (f == null) return null;
  if (await f.length() > maxProductPhotoBytes) {
    throw const ApiException('That photo is too big. Use a photo under 8 MB.');
  }
  return f.readAsBytes();
};

String _kcalText(double? v) => v == null ? '-' : v.toStringAsFixed(v == v.roundToDouble() ? 0 : 1);

String _numText(double? v) {
  if (v == null) return '';
  if (v == v.roundToDouble()) return v.toStringAsFixed(0);
  return v.toStringAsFixed(2).replaceAll(RegExp(r'0+$'), '');
}

class ProductsTab extends StatefulWidget {
  final ServerController controller;
  const ProductsTab({super.key, required this.controller});
  @override
  State<ProductsTab> createState() => _ProductsTabState();
}

class _ProductsTabState extends State<ProductsTab> with LabelsPolling {
  final _search = TextEditingController();
  Timer? _debounce;

  @override
  LabelsController? get pollingLabels => labelsFor(widget.controller);

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _onSearch(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () => widget.controller.searchProducts(v));
    setState(() {}); // clear button visibility
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final notReady = _notReady(c);
    if (notReady != null) return notReady;
    final labels = labelsFor(c);
    if (c.remote && labels != null) return RemoteLabelsView(labels: labels, serverLabel: c.login?.serverLabel ?? 'that server');
    if (c.remote) {
      return const EmptyState(
        key: Key('products-remote'),
        icon: Icons.qr_code_scanner,
        title: "Only on the server's PC",
        message: "The shared product database is edited in the panel on the server's own PC.",
      );
    }
    final scheme = Theme.of(context).colorScheme;
    if (c.productsError != null && c.productList.isEmpty) {
      return _ErrorPane(what: 'products', message: c.productsError!, onRetry: c.loadProducts);
    }
    if (!c.productsLoaded) return const Center(child: CircularProgressIndicator());
    final noProductsAtAll = (c.productStats?.products ?? c.productList.length) == 0 && c.productQuery.isEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _StatsStrip(stats: c.productStats),
        if (labels != null) LabelQueueStrip(labels: labels),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  key: const Key('product-search'),
                  controller: _search,
                  onChanged: _onSearch,
                  onSubmitted: (v) {
                    _debounce?.cancel();
                    c.searchProducts(v);
                  },
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: const Icon(Icons.search),
                    hintText: 'Search by barcode, name or brand',
                    border: const OutlineInputBorder(),
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear search',
                            icon: const Icon(Icons.close),
                            onPressed: () {
                              _search.clear();
                              _onSearch('');
                            },
                          ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: 'Refresh',
                onPressed: c.productsLoading ? null : c.loadProducts,
                icon: c.productsLoading
                    ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.refresh),
              ),
            ],
          ),
        ),
        if (c.productsError != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Text(c.productsError!, style: TextStyle(color: scheme.error)),
          ),
        Divider(height: 1, color: scheme.outlineVariant),
        Expanded(
          child: noProductsAtAll && c.productList.isEmpty
              ? const EmptyState(
                  icon: Icons.inventory_2_outlined,
                  title: 'No products yet',
                  message:
                      'When someone scans a barcode in the Gym Buddy app and agrees to share it, the product '
                      'and its label photos appear here. The server does not record who added which product.',
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: _ProductTable(controller: c)),
                    if (c.selectedBarcode != null) ...[
                      VerticalDivider(width: 1, color: scheme.outlineVariant),
                      SizedBox(
                        width: 440,
                        child: ProductDetail(key: ValueKey(c.selectedBarcode), controller: c),
                      ),
                    ],
                  ],
                ),
        ),
      ],
    );
  }
}

class _StatsStrip extends StatelessWidget {
  final ProductStats? stats;
  const _StatsStrip({required this.stats});

  @override
  Widget build(BuildContext context) {
    final s = stats;
    final scheme = Theme.of(context).colorScheme, text = Theme.of(context).textTheme;
    Widget tile(String key, IconData icon, int? n, String label) => Expanded(
      child: Container(
        key: Key('stat-$key'),
        margin: const EdgeInsets.symmetric(horizontal: 4),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Row(
          children: [
            Icon(icon, size: 22, color: scheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(n == null ? '-' : '$n', style: text.titleLarge),
                  Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodySmall),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
      child: Row(
        children: [
          tile('products', Icons.inventory_2_outlined, s?.products, 'products'),
          tile('nutrition', Icons.local_dining_outlined, s?.withNutrition, 'with nutrition values'),
          tile('ingredients', Icons.list_alt_outlined, s?.withIngredients, 'with ingredients'),
          tile('photos', Icons.photo_library_outlined, s?.photos, 'label photos'),
        ],
      ),
    );
  }
}

class _ProductTable extends StatelessWidget {
  final ServerController controller;
  const _ProductTable({required this.controller});

  @override
  Widget build(BuildContext context) {
    final c = controller, scheme = Theme.of(context).colorScheme, text = Theme.of(context).textTheme;
    if (c.productList.isEmpty) {
      return EmptyState(
        icon: Icons.search_off,
        title: c.productQuery.isEmpty ? 'No products on this page' : 'Nothing matches "${c.productQuery}"',
        message: c.productQuery.isEmpty
            ? 'Go back to the first page.'
            : 'Try part of the name, the brand, or the barcode digits.',
      );
    }
    final from = c.productOffset + 1, to = c.productOffset + c.productList.length;
    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= 620;
        final head = text.labelLarge?.copyWith(color: scheme.onSurfaceVariant);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
              child: Row(
                children: [
                  const SizedBox(width: 56),
                  Expanded(flex: 3, child: Text(wide ? 'Name' : 'Name / brand', style: head)),
                  if (wide) Expanded(flex: 2, child: Text('Brand', style: head)),
                  SizedBox(width: 150, child: Text('Barcode', style: head)),
                  SizedBox(
                    width: 84,
                    child: Text('kcal/100 g', textAlign: TextAlign.right, style: head),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: scheme.outlineVariant),
            Expanded(
              child: ListView.builder(
                itemCount: c.productList.length,
                itemBuilder: (_, i) {
                  final p = c.productList[i];
                  final selected = p.barcode == c.selectedBarcode;
                  return Material(
                    color: selected ? scheme.secondaryContainer : Colors.transparent,
                    child: InkWell(
                      key: Key('product-${p.barcode}'),
                      onTap: () => c.selectProduct(selected ? null : p.barcode),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                        child: Row(
                          children: [
                            _ProductThumb(controller: c, product: p),
                            const SizedBox(width: 12),
                            Expanded(
                              flex: 3,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    p.name.isEmpty ? 'Unnamed product' : p.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: p.name.isEmpty
                                        ? TextStyle(fontStyle: FontStyle.italic, color: scheme.outline)
                                        : null,
                                  ),
                                  if (!wide && p.brand.isNotEmpty)
                                    Text(p.brand, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodySmall),
                                ],
                              ),
                            ),
                            if (wide)
                              Expanded(flex: 2, child: Text(p.brand, maxLines: 1, overflow: TextOverflow.ellipsis)),
                            SizedBox(
                              width: 150,
                              child: Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      p.barcode,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
                                    ),
                                  ),
                                  if (labelsFor(c) case final l?) _LabelFlag(labels: l, barcode: p.barcode),
                                ],
                              ),
                            ),
                            SizedBox(width: 84, child: Text(_kcalText(p.kcal), textAlign: TextAlign.right)),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            Divider(height: 1, color: scheme.outlineVariant),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      c.productTotal == null ? 'Showing $from-$to' : 'Showing $from-$to of ${c.productTotal}',
                      style: text.bodySmall,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Previous page',
                    onPressed: c.productOffset > 0 ? () => c.productPage(-1) : null,
                    icon: const Icon(Icons.chevron_left),
                  ),
                  IconButton(
                    tooltip: 'Next page',
                    onPressed: c.hasNextProductPage ? () => c.productPage(1) : null,
                    icon: const Icon(Icons.chevron_right),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ProductThumb extends StatelessWidget {
  final ServerController controller;
  final ProductInfo product;
  const _ProductThumb({required this.controller, required this.product});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final role = product.hasPhoto('product')
        ? 'product'
        : productPhotoRoles.firstWhere(product.hasPhoto, orElse: () => '');
    final placeholder = Container(
      color: scheme.surfaceContainerHighest,
      alignment: Alignment.center,
      child: Icon(Icons.image_not_supported_outlined, size: 20, color: scheme.outline),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: SizedBox(
        width: 44,
        height: 44,
        child: role.isEmpty
            ? Tooltip(message: 'No photo yet', child: placeholder)
            : Image(
                image: ResizeImage.resizeIfNeeded(
                  88,
                  null,
                  panelImageProvider(
                    '${controller.api.productPhotoUrl(product.barcode, role)}?v=${controller.photoRev}',
                    controller.api.authHeaders,
                  ),
                ),
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => placeholder,
              ),
      ),
    );
  }
}

/// A small sign beside the barcode: the label shows another barcode, a label job is waiting/running, or the
/// last label job failed (from the label queue; nothing extra is fetched per row).
class _LabelFlag extends StatelessWidget {
  final LabelsController labels;
  final String barcode;
  const _LabelFlag({required this.labels, required this.barcode});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: labels,
    builder: (context, _) {
      final s = labels.status;
      if (s == null) return const SizedBox.shrink();
      final scheme = Theme.of(context).colorScheme;
      final active = s.activeFor(barcode);
      final failed = s.recent.where((j) => j.barcode == barcode).firstOrNull?.failed ?? false;
      final (IconData? icon, Color? color, String tip) = switch (true) {
        _ when s.barcodeMismatch.contains(barcode) => (
          Icons.warning_amber_rounded,
          labelToneColors(context, LabelTone.warn).fg,
          'The label shows a different barcode (see Label reading)',
        ),
        _ when active.isNotEmpty => (
          Icons.hourglass_top,
          scheme.primary,
          active.first.state == 'running' ? 'A label job is running now' : 'A label job is waiting in the queue',
        ),
        _ when failed => (Icons.error_outline, scheme.error, 'The last label job failed (see Label reading)'),
        _ => (null, null, ''),
      };
      if (icon == null) return const SizedBox.shrink();
      return Padding(
        key: Key('label-flag-$barcode'),
        padding: const EdgeInsets.only(left: 4),
        child: Tooltip(message: tip, child: Icon(icon, size: 16, color: color)),
      );
    },
  );
}

// ================================================================ detail
class ProductDetail extends StatefulWidget {
  final ServerController controller;
  const ProductDetail({super.key, required this.controller});
  @override
  State<ProductDetail> createState() => _ProductDetailState();
}

class _ProductDetailState extends State<ProductDetail> {
  final _name = TextEditingController(), _brand = TextEditingController(), _qty = TextEditingController();
  final _serving = TextEditingController(), _ingredients = TextEditingController();
  final _nutr = {for (final k in productNutrientKeys) k: TextEditingController()};
  ProductInfo? _loaded; // what the fields were filled from
  bool _saving = false, _filling = false;
  String? _formError;

  ServerController get c => widget.controller;

  Iterable<TextEditingController> get _all => [_name, _brand, _qty, _serving, _ingredients, ..._nutr.values];

  @override
  void initState() {
    super.initState();
    for (final t in _all) {
      t.addListener(_changed);
    }
    _fill(c.selectedProduct);
  }

  @override
  void dispose() {
    for (final t in _all) {
      t.dispose();
    }
    super.dispose();
  }

  void _changed() {
    if (mounted && !_filling) setState(() {});
  }

  void _fill(ProductInfo? p) {
    _loaded = p;
    if (p == null) return;
    _filling = true;
    _name.text = p.name;
    _brand.text = p.brand;
    _qty.text = p.quantity;
    _serving.text = _numText(p.servingSizeG);
    _ingredients.text = p.ingredientsText;
    for (final k in productNutrientKeys) {
      _nutr[k]!.text = _numText(p.nutrients[k]);
    }
    _filling = false;
    _formError = null;
  }

  /// Parses the form; returns the edited product or sets [_formError].
  ProductInfo? _edited() {
    final base = _loaded;
    if (base == null) return null;
    double? parse(TextEditingController t, String label) {
      final s = t.text.trim().replaceAll(',', '.');
      if (s.isEmpty) return null;
      final v = double.tryParse(s);
      if (v == null || !v.isFinite) throw ApiException('$label must be a number (or empty if unknown).');
      return v;
    }

    try {
      return base.copyWith(
        name: _name.text.trim(),
        brand: _brand.text.trim(),
        quantity: _qty.text.trim(),
        servingSizeG: () => parse(_serving, 'Serving size'),
        nutrients: {for (final k in productNutrientKeys) k: parse(_nutr[k]!, nutrientLabel(k))},
        ingredientsText: _ingredients.text.trim(),
      );
    } on ApiException catch (e) {
      _formError = e.message;
      return null;
    }
  }

  bool get _dirty {
    final p = _loaded;
    if (p == null) return false;
    String n(double? v) => _numText(v);
    String t(TextEditingController x) => x.text.trim();
    return t(_name) != p.name ||
        t(_brand) != p.brand ||
        t(_qty) != p.quantity ||
        t(_serving).replaceAll(',', '.') != n(p.servingSizeG) ||
        t(_ingredients) != p.ingredientsText ||
        productNutrientKeys.any((k) => t(_nutr[k]!).replaceAll(',', '.') != n(p.nutrients[k]));
  }

  Future<void> _save() async {
    setState(() => _formError = null);
    final e = _edited();
    if (e == null) {
      setState(() {});
      return;
    }
    final problem = validateProduct(e);
    if (problem != null) {
      setState(() => _formError = problem);
      return;
    }
    setState(() => _saving = true);
    try {
      final msg = await c.saveProduct(e);
      if (!mounted) return;
      setState(() => _fill(c.selectedProduct ?? e));
      _snack(context, msg);
    } on ApiException catch (err) {
      if (mounted) setState(() => _formError = err.message);
    } catch (err) {
      if (mounted) setState(() => _formError = 'Something went wrong: $err');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _delete(ProductInfo p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this product?'),
        content: Text(
          '${p.name.isEmpty ? 'Barcode ${p.barcode}' : p.name} and its ${p.photoCount} photo(s) will be removed '
          'from the shared product database. Phones keep their own saved copy. This cannot be undone.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            key: const Key('confirm-delete-product'),
            style: FilledButton.styleFrom(backgroundColor: _red, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete product'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) await _run(context, () => c.deleteProduct(p));
  }

  @override
  Widget build(BuildContext context) {
    final p = c.selectedProduct;
    final scheme = Theme.of(context).colorScheme, text = Theme.of(context).textTheme;
    // Fresh data arrived (detail load) and the user hasn't typed anything: show it.
    if (p != null && !identical(p, _loaded) && (_loaded == null || !_dirty)) _fill(p);
    if (p == null) {
      if (c.productError != null) {
        return _ErrorPane(what: 'this product', message: c.productError!, onRetry: c.loadSelectedProduct);
      }
      return const Center(child: CircularProgressIndicator());
    }
    final dirty = _dirty;
    final labels = labelsFor(c);
    Widget field(TextEditingController t, String label, {String? key, int lines = 1, bool number = false}) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextField(
        key: key == null ? null : Key('field-$key'),
        controller: t,
        minLines: lines,
        maxLines: lines == 1 ? 1 : 8,
        keyboardType: number ? const TextInputType.numberWithOptions(decimal: true) : null,
        decoration: InputDecoration(
          labelText: label,
          isDense: true,
          border: const OutlineInputBorder(),
          hintText: number ? 'unknown' : null,
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 6, 4),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      p.name.isEmpty ? 'Unnamed product' : p.name,
                      style: text.titleLarge,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Row(
                      children: [
                        SelectableText('Barcode ${p.barcode}', style: text.bodySmall),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            switch (p.source) {
                              'openfoodfacts' => '· from Open Food Facts',
                              'user' => '· added from a phone',
                              _ => '',
                            },
                            overflow: TextOverflow.ellipsis,
                            style: text.bodySmall?.copyWith(color: scheme.outline),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (c.productLoading)
                const Padding(
                  padding: EdgeInsets.all(8),
                  child: SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                ),
              IconButton(
                tooltip: 'Close details',
                onPressed: () => c.selectProduct(null),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
        ),
        if (c.productError != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(c.productError!, style: TextStyle(color: scheme.error)),
          ),
        if (labels != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
            child: SegmentedButton<bool>(
              key: const Key('detail-view'),
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: false, icon: Icon(Icons.edit_note), label: Text('Product', key: Key('detail-view-product'))),
                ButtonSegment(
                  value: true,
                  icon: Icon(Icons.document_scanner_outlined),
                  label: Text('Label reading', key: Key('detail-view-label')),
                ),
              ],
              selected: {labels.detailShowsLabel},
              onSelectionChanged: (v) => setState(() => labels.detailShowsLabel = v.first),
            ),
          ),
        Expanded(
          child: labels != null && labels.detailShowsLabel
              ? LabelReadingPanel(labels: labels, barcode: p.barcode)
              : ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            children: [
              Text('Label photos', style: text.titleSmall),
              const SizedBox(height: 6),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final r in productPhotoRoles) ...[
                    if (r != productPhotoRoles.first) const SizedBox(width: 8),
                    Expanded(
                      child: ProductPhotoSlot(controller: c, product: p, role: r),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 16),
              Text('Details', style: text.titleSmall),
              const SizedBox(height: 8),
              field(_name, 'Name', key: 'name'),
              field(_brand, 'Brand', key: 'brand'),
              Row(
                children: [
                  Expanded(child: field(_qty, 'Package size (e.g. 500 g)', key: 'quantity')),
                  const SizedBox(width: 10),
                  Expanded(child: field(_serving, 'Serving size (g)', key: 'serving', number: true)),
                ],
              ),
              Text('Nutrition per 100 g', style: text.titleSmall),
              const SizedBox(height: 8),
              for (var i = 0; i < productNutrientKeys.length; i += 2)
                Row(
                  children: [
                    for (final k in productNutrientKeys.skip(i).take(2)) ...[
                      if (k != productNutrientKeys[i]) const SizedBox(width: 10),
                      Expanded(child: field(_nutr[k]!, nutrientLabel(k), key: k, number: true)),
                    ],
                  ],
                ),
              field(_ingredients, 'Ingredients', key: 'ingredients', lines: 3),
              if (_formError != null)
                Padding(
                  key: const Key('product-form-error'),
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(_formError!, style: TextStyle(color: scheme.error)),
                ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    key: const Key('save-product'),
                    onPressed: dirty && !_saving ? _save : null,
                    icon: _saving
                        ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.save_outlined),
                    label: Text(_saving ? 'Saving...' : 'Save changes'),
                  ),
                  if (dirty)
                    TextButton(onPressed: () => setState(() => _fill(_loaded)), child: const Text('Undo changes')),
                ],
              ),
              const Divider(height: 32),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  key: const Key('delete-product'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: scheme.error,
                    side: BorderSide(color: scheme.error),
                  ),
                  onPressed: () => _delete(p),
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('Delete product'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class ProductPhotoSlot extends StatefulWidget {
  final ServerController controller;
  final ProductInfo product;
  final String role;
  const ProductPhotoSlot({super.key, required this.controller, required this.product, required this.role});
  @override
  State<ProductPhotoSlot> createState() => _ProductPhotoSlotState();
}

class _ProductPhotoSlotState extends State<ProductPhotoSlot> {
  bool _busy = false;

  ServerController get c => widget.controller;
  String get _url => '${c.api.productPhotoUrl(widget.product.barcode, widget.role)}?v=${c.photoRev}';

  Future<void> _replace() async {
    setState(() => _busy = true);
    try {
      final bytes = await pickPhotoFile();
      if (bytes == null || !mounted) return;
      await _run(context, () => c.replaceProductPhoto(widget.product, widget.role, bytes));
    } on ApiException catch (e) {
      if (mounted) _snack(context, e.message);
    } catch (_) {
      if (mounted) _snack(context, "Couldn't read that file.");
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete() async {
    final label = photoRoleLabel(widget.role);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete the $label photo?'),
        content: const Text('The slot becomes empty, so the next phone that has this photo can fill it again.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            key: const Key('confirm-delete-photo'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete photo'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    await _run(context, () => c.deleteProductPhoto(widget.product, widget.role));
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final has = widget.product.hasPhoto(widget.role), role = widget.role;
    final scheme = Theme.of(context).colorScheme, text = Theme.of(context).textTheme;
    final empty = Container(
      color: scheme.surfaceContainerHighest,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(6),
      child: Text(
        'No photo yet',
        textAlign: TextAlign.center,
        style: text.bodySmall?.copyWith(color: scheme.outline),
      ),
    );
    return Column(
      key: Key('slot-$role'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(photoRoleLabel(role), style: text.labelMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: SizedBox(
            height: 110,
            child: !has
                ? empty
                : Tooltip(
                    message: 'Click to view full size',
                    child: InkWell(
                      key: Key('photo-$role'),
                      onTap: () => showNetworkImageDialog(
                        context,
                        url: _url,
                        headers: c.api.authHeaders,
                        caption: '${photoRoleLabel(role)} · barcode ${widget.product.barcode} · scroll to zoom',
                      ),
                      child: Image(
                        image: ResizeImage.resizeIfNeeded(300, null, panelImageProvider(_url, c.api.authHeaders)),
                        fit: BoxFit.cover,
                        errorBuilder: (ctx, _, _) => PhotoThumb._broken(ctx, "Couldn't load this photo."),
                        loadingBuilder: (_, child, pr) => pr == null
                            ? child
                            : const Center(
                                child: SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2)),
                              ),
                      ),
                    ),
                  ),
          ),
        ),
        const SizedBox(height: 2),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (_busy)
              const Padding(
                padding: EdgeInsets.all(12),
                child: SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)),
              )
            else ...[
              IconButton(
                key: Key('replace-$role'),
                tooltip: has ? 'Replace photo' : 'Add photo',
                onPressed: _replace,
                icon: Icon(has ? Icons.upload_file : Icons.add_photo_alternate_outlined),
              ),
              if (has)
                IconButton(
                  key: Key('delete-photo-$role'),
                  tooltip: 'Delete photo',
                  onPressed: _delete,
                  icon: const Icon(Icons.delete_outline),
                ),
            ],
          ],
        ),
      ],
    );
  }
}

/// Full-size photo with zoom (the admin key goes in the request headers).
Future<void> showNetworkImageDialog(
  BuildContext context, {
  required String url,
  required Map<String, String> headers,
  String caption = '',
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) {
      final size = MediaQuery.sizeOf(ctx);
      return Dialog(
        insetPadding: const EdgeInsets.all(24),
        child: SizedBox(
          width: size.width * 0.85,
          height: size.height * 0.85,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
                child: Row(
                  children: [
                    Expanded(child: Text(caption, style: Theme.of(ctx).textTheme.bodySmall)),
                    IconButton(tooltip: 'Close', onPressed: () => Navigator.pop(ctx), icon: const Icon(Icons.close)),
                  ],
                ),
              ),
              Expanded(
                child: InteractiveViewer(
                  maxScale: 6,
                  child: Center(
                    child: Image(
                      image: panelImageProvider(url, headers),
                      fit: BoxFit.contain,
                      errorBuilder: (_, _, _) => const Padding(
                        padding: EdgeInsets.all(24),
                        child: Text(
                          "Couldn't load this photo. It may have been deleted, or the server is stopped.",
                          textAlign: TextAlign.center,
                        ),
                      ),
                      loadingBuilder: (_, child, pr) =>
                          pr == null ? child : const Center(child: CircularProgressIndicator()),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}
