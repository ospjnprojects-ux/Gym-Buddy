import 'food_model.dart';

/// Steps of the guided label capture (ADDENDUM J-1).
enum CaptureStep { lookup, nutrition, ingredients, product, confirm }

/// How the flow ended: [saved] = diary entry, [productOnly] = product data
/// kept without an entry, [manual] = continue in the manual form (data
/// kept), [cancelled] = everything new is discarded.
enum FlowEnd { open, saved, productOnly, manual, cancelled }

const _roles = {
  CaptureStep.nutrition: 'nutrition',
  CaptureStep.ingredients: 'ingredients',
  CaptureStep.product: 'product',
};

/// Pure state machine behind the guided capture sheet (no Flutter). Every
/// step allows Enter manually, Skip, Back (not on the first step) and Cancel.
/// Photo values are file names; methods return files the caller must delete.
class GuidedFlow {
  GuidedFlow({required this.product, bool askPhotos = true, this.labelsOnly = false})
    : steps = labelsOnly
          ? const [CaptureStep.nutrition, CaptureStep.ingredients, CaptureStep.product]
          : askPhotos
          ? CaptureStep.values
          : const [CaptureStep.lookup, CaptureStep.confirm];

  /// Working product (lookup result, edited in place). Its [OffProduct.photos]
  /// are the SAVED photos until [result] applies the new ones.
  OffProduct product;
  final bool labelsOnly;
  final List<CaptureStep> steps;
  final newPhotos = <String, String>{};
  int index = 0;
  FlowEnd end = FlowEnd.open;

  /// Text/nutrients typed by the user.
  bool edited = false;

  /// The ingredients were read from another label photo (ADDENDUM F2: one
  /// photo often holds both the nutrition table and the ingredients), so the
  /// ingredients step does not need its own photo.
  bool ingredientsFromLabel = false;

  CaptureStep get step => steps[index];
  String? get role => _roles[step];
  bool get isOpen => end == FlowEnd.open;
  bool get isLast => index == steps.length - 1;
  bool get canBack => isOpen && index > 0;
  bool get cancelNeedsConfirm => newPhotos.isNotEmpty;
  bool get changed => edited || newPhotos.isNotEmpty;

  String? savedPhoto(String role) => product.photos[role];

  /// Photo shown for [role]: the new one, else the saved one.
  String? photoFor(String role) => newPhotos[role] ?? product.photos[role];

  /// Saved photo exists and nothing new yet: offer "Use saved photo" / "Retake".
  bool get offerSaved => role != null && newPhotos[role] == null && savedPhoto(role!) != null;

  /// The primary button takes a photo (nothing to show or reuse on this step).
  bool get needsPhoto =>
      role != null &&
      !offerSaved &&
      photoFor(role!) == null &&
      !(step == CaptureStep.ingredients && ingredientsFromLabel);

  /// Label photos (nutrition, ingredients) to read, distinct files, in order.
  List<String> get labelPhotos => <String>{
    for (final r in const ['nutrition', 'ingredients'])
      if (photoFor(r) != null) photoFor(r)!,
  }.toList();

  /// Replaces the working product (the user picked the number printed on
  /// the label over the scanned one); photos and edits are kept.
  void rebarcode(String code) {
    if (code == product.barcode) return;
    final p = OffProduct.fromCache({...product.toJson(), 'barcode': code})
      ..photos.addAll(product.photos)
      ..shareState = product.shareState;
    product = p;
    edited = true;
  }

  void _advance() {
    if (!isOpen) return;
    if (isLast) {
      end = step == CaptureStep.confirm ? FlowEnd.saved : FlowEnd.productOnly;
    } else {
      index++;
    }
  }

  /// Primary button (Next / Use saved photo / Save / Done).
  void next() => _advance();

  /// Skip this step: drops a photo taken on it (saved photos stay). On the
  /// confirm step: keep the product, log nothing.
  List<String> skip() {
    if (!isOpen) return const [];
    final r = role;
    final dropped = r == null ? null : newPhotos.remove(r);
    if (step == CaptureStep.confirm) {
      end = FlowEnd.productOnly;
    } else {
      _advance();
    }
    return [?dropped];
  }

  void back() {
    if (canBack) index--;
  }

  void manual() {
    if (isOpen) end = FlowEnd.manual;
  }

  /// Discards the whole flow; returns every new photo file.
  List<String> cancel() {
    if (!isOpen) return const [];
    end = FlowEnd.cancelled;
    final l = newPhotos.values.toList();
    newPhotos.clear();
    return l;
  }

  /// A photo for the current step; returns the replaced new file (if any).
  /// Photo-only steps advance by themselves; the ingredients step waits for
  /// the optional text.
  String? takePhoto(String file) {
    final r = role;
    if (!isOpen || r == null) return null;
    final old = newPhotos[r];
    newPhotos[r] = file;
    if (step != CaptureStep.ingredients) _advance();
    return old;
  }

  /// The product with the chosen photos (new ones replace saved ones).
  OffProduct result() => product..photos.addAll(newPhotos);
}
