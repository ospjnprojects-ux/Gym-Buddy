/// How this copy of the app reaches phones (Android build flavor).
///
/// - 'sideload' (default, `flutter build apk --release`): the APK the owner's
///   server hosts. It checks the server for newer builds and updates itself.
/// - 'play' (`flutter build appbundle --flavor play --release`): the Google
///   Play build. Google Play does not allow an app to update itself from
///   anywhere but Play, so this build never looks for, downloads or installs
///   an APK, and shows no update buttons or 'Update automatically' switch.
///   The native side matches (BuildConfig.SELF_UPDATE = false, no install
///   permission in the manifest).
///
/// Unknown or missing flavor (tests, `flutter run` without a flavor) behaves
/// like the sideload build, so nothing changes for the existing app.
library;

import 'package:flutter/services.dart' show appFlavor;

class Distribution {
  Distribution._();

  /// Tests set this to pretend a flavor; null = the real build flavor.
  static String? flavorOverride;

  static String? get flavor => flavorOverride ?? appFlavor;

  /// The Google Play build.
  static bool get isPlay => flavor == 'play';

  /// The app may check the server for APKs and install them itself.
  static bool get selfUpdate => !isPlay;

  /// Where a Play user updates the app.
  static const playStoreUrl = 'https://play.google.com/store/apps/details?id=com.gymbuddy.app';
}
