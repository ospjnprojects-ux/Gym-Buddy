import 'package:geolocator/geolocator.dart';

/// Best-effort GPS fix. Never throws; returns null when location services are
/// off, permission is denied, or no fix arrives in time.
Future<({double lat, double lon})?> currentFix() async {
  try {
    if (!await Geolocator.isLocationServiceEnabled()) return null;
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
    if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
      return null;
    }
    Position? pos;
    try {
      pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 20),
        ),
      );
    } catch (_) {
      pos = await Geolocator.getLastKnownPosition();
    }
    return pos == null ? null : (lat: pos.latitude, lon: pos.longitude);
  } catch (_) {
    return null;
  }
}
