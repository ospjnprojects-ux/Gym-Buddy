/// Clean product photo (ADDENDUM F1 design 3 / F2): the product cut out of
/// the photo, with a soft contact shadow and a gentle glow, saved as WebP
/// with alpha NEXT TO the original (`<photo stem>_clean.webp`; the original is
/// kept). Made on the phone when ML Kit subject segmentation is available;
/// otherwise the original is shown with a soft vignette and the user may
/// retry. Never blocks the scan flow, never asks twice by itself.
library;

import 'dart:io';

import 'package:flutter/material.dart';

import '../food_model.dart';
import '../native/native_label.dart';
import '../product_store.dart';
import 'barcode_check.dart';
import 'label_store.dart';

/// `abc_product_123.jpg` -> `abc_product_123_clean.webp`.
String cleanNameFor(String photoName) => cleanPhotoName(photoName);

/// What to show for a product.
class ProductPicture {
  const ProductPicture(this.file, {required this.clean});
  final File file;

  /// true = the transparent cut-out; false = the original photo (vignette).
  final bool clean;
}

class ProductImages {
  /// barcode -> picture, filled by [preload] / [pictureFor]; [cutout] updates it.
  static final _cache = <String, ProductPicture?>{};

  /// Bumped whenever a picture changes (lists listen to redraw).
  static final changes = ValueNotifier<int>(0);

  /// Cut-outs running now (by source photo name).
  static final _running = <String, Future<CutoutStatus>>{};

  @visibleForTesting
  static void resetForTests() {
    _cache.clear();
    _running.clear();
  }

  /// Synchronous lookup for list rows (null = no picture known yet).
  static ProductPicture? cached(String? barcode) => barcode == null ? null : _cache[barcode];

  /// The picture for [prod]: its clean cut-out when the file exists, else the
  /// original product photo, else null.
  static Future<ProductPicture?> pictureForProduct(OffProduct? prod) => pictureForPhoto(prod?.photos['product']);

  /// The picture made from the product photo [photo] (clean when it exists).
  static Future<ProductPicture?> pictureForPhoto(String? photo) async {
    if (photo == null) return null;
    try {
      final clean = await ProductStore.file(cleanNameFor(photo));
      if (clean.existsSync()) return ProductPicture(clean, clean: true);
      final orig = await ProductStore.file(photo);
      if (orig.existsSync()) return ProductPicture(orig, clean: false);
    } catch (_) {}
    return null;
  }

  static Future<ProductPicture?> pictureFor(String barcode) async {
    OffProduct? prod;
    for (final b in [barcode, ...barcodeAliases(barcode)]) {
      try {
        prod = await FoodDb.instance.cachedProduct(b);
      } catch (_) {}
      if (prod != null) break;
    }
    final pic = await pictureForProduct(prod);
    _cache[barcode] = pic;
    return pic;
  }

  /// Resolves the pictures of [barcodes] (diet list) into the cache.
  static Future<void> preload(Iterable<String?> barcodes) async {
    for (final b in {...barcodes.whereType<String>()}) {
      if (_cache.containsKey(b)) continue;
      await pictureFor(b);
    }
  }

  /// Drops the cached picture of [barcode] (and its other spelling); lists redraw.
  static void invalidate(String barcode) {
    _cache.remove(barcode);
    for (final a in barcodeAliases(barcode)) {
      _cache.remove(a);
    }
    changes.value++;
  }

  /// Makes the clean picture for [photoName] (a product photo of [barcode]).
  /// [urgent] = the user tapped Retry (ask Play services for the model now).
  /// The original is never modified. If the photo was discarded meanwhile,
  /// the cut-out is deleted again.
  static Future<CutoutStatus> cutout(String barcode, String photoName, {bool urgent = false}) {
    final running = _running[photoName];
    if (running != null) return running;
    // a block body: `=> _running.remove(..)` would return this very future and
    // whenComplete would wait for itself forever
    final f = _cutout(barcode, photoName, urgent).whenComplete(() {
      _running.remove(photoName);
    });
    _running[photoName] = f;
    return f;
  }

  static Future<CutoutStatus> _cutout(String barcode, String photoName, bool urgent) async {
    final native = NativeLabel.current;
    CutoutStatus s;
    try {
      if (urgent) await native.requestSegmenter(urgent: true);
      final src = await ProductStore.file(photoName);
      final dst = await ProductStore.file(cleanNameFor(photoName));
      if (!src.existsSync()) return CutoutStatus.failed;
      s = await native.cutout(src.path, dst.path);
      if (s == CutoutStatus.ok && !src.existsSync()) {
        // the photo was discarded (Cancel / Retake) while this ran
        try {
          if (dst.existsSync()) await dst.delete();
        } catch (_) {}
        return CutoutStatus.failed;
      }
      if (s == CutoutStatus.unavailable && !urgent) {
        // let Play services fetch the model when the phone is idle (quiet, once per attempt)
        await native.requestSegmenter();
      }
    } catch (_) {
      s = CutoutStatus.failed;
    }
    await LabelStore.saveCutoutState(barcode, photoName, s.name);
    invalidate(barcode);
    return s;
  }
}

/// The product picture: the clean cut-out on a soft circle of the surface
/// colour, or the original photo with a soft vignette.
class ProductPictureView extends StatelessWidget {
  const ProductPictureView({super.key, required this.picture, this.size = 160, this.cacheWidth});
  final ProductPicture picture;
  final double size;
  final int? cacheWidth;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final img = Image.file(
      picture.file,
      width: size,
      height: size,
      fit: picture.clean ? BoxFit.contain : BoxFit.cover,
      cacheWidth: cacheWidth ?? (size * 3).round(),
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => SizedBox(
        width: size,
        height: size,
        child: Icon(Icons.inventory_2_outlined, color: scheme.onSurfaceVariant),
      ),
    );
    if (picture.clean) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(
            colors: [scheme.surfaceContainerHighest, scheme.surfaceContainerLow],
          ),
        ),
        child: img,
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.18),
      child: ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (r) => const RadialGradient(
          radius: 0.75,
          colors: [Colors.white, Colors.white, Color(0x55FFFFFF)],
          stops: [0, 0.6, 1],
        ).createShader(r),
        child: img,
      ),
    );
  }
}

/// Small picture for a food list row; null when the product has none.
Widget? productThumb(String? barcode, {double size = 44}) {
  final pic = ProductImages.cached(barcode);
  if (pic == null) return null;
  return ProductPictureView(key: ValueKey('product-thumb-$barcode'), picture: pic, size: size);
}
