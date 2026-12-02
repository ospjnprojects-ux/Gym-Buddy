/// The ONLY way a photo reaches the phone gallery: the user taps 'Save to
/// gallery' on one photo (ADDENDUM M). Android 10+ MediaStore insert through
/// a tiny MethodChannel (MainActivity.kt); no storage permission is requested.
/// The app never calls this by itself.
library;

import 'package:flutter/services.dart';

import 'checkin_model.dart';
import 'media_store.dart';

/// Outcome shown to the user as a message.
typedef GalleryResult = ({bool ok, String message});

class GallerySaver {
  static const channel = MethodChannel('gymbuddy/gallery');

  /// Copies the private file of [m] into Pictures/GymBuddy. Never throws.
  static Future<GalleryResult> savePhoto(MediaRef m) async {
    if (m.kind != kindPhoto) return (ok: false, message: 'Only photos can be saved to the gallery');
    final f = await MediaStore.instance.local(m);
    if (f == null) return (ok: false, message: 'This photo is not on this phone');
    final d = m.created.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    final name =
        'GymBuddy_${d.year}${two(d.month)}${two(d.day)}_${two(d.hour)}${two(d.minute)}${two(d.second)}.jpg';
    try {
      await channel.invokeMethod<String>('saveImage', {'path': f.path, 'name': name});
      return (ok: true, message: 'Saved a copy to your gallery (Pictures/GymBuddy)');
    } on PlatformException catch (e) {
      return (ok: false, message: 'Could not save to the gallery: ${e.message ?? e.code}');
    } on MissingPluginException {
      return (ok: false, message: 'Saving to the gallery is not available on this device');
    } catch (e) {
      return (ok: false, message: 'Could not save to the gallery: $e');
    }
  }
}
