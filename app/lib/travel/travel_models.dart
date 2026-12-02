/// Travel time (ADDENDUM V): the provider interface, the estimate, the
/// failure kinds and the user's travel settings. COORDINATES LEAVE THE PHONE
/// ONLY TO THE CHOSEN PROVIDER, ONLY WITH EXPLICIT OPT-IN AND DISCLOSURE (see
/// [TravelSettings.consent] and `TravelService`).
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../gym.dart' show LatLon;

enum TravelMode {
  driving,
  walking,
  cycling;

  static TravelMode parse(Object? v) =>
      values.firstWhere((m) => m.name == v, orElse: () => TravelMode.driving);
}

/// Which backend estimates the trip.
enum TravelProviderId {
  fixed,
  mapbox,
  tomtom,
  google;

  static TravelProviderId parse(Object? v) =>
      values.firstWhere((p) => p.name == v, orElse: () => TravelProviderId.fixed);

  /// Providers that need a (bring-your-own) API key.
  bool get needsKey => this != fixed;

  String get label => switch (this) {
    fixed => 'Fixed minutes',
    mapbox => 'Mapbox',
    tomtom => 'TomTom',
    google => 'Google Routes',
  };
}

/// Why an estimate could not come from the provider.
enum TravelFailure {
  /// 401 / 403 / invalid key.
  unauthorized,

  /// 429 / quota exhausted.
  quota,
  timeout,
  network,

  /// 5xx.
  server,

  /// The answer could not be understood.
  badResponse,
  noRoute,
  badRequest,

  /// The service refused to call: no opt-in, no key, no start point or the
  /// daily call budget is used up.
  noConsent,
  noKey,
  noOrigin,
  budget,
}

class TravelException implements Exception {
  const TravelException(this.failure, [this.message = '']);
  final TravelFailure failure;
  final String message;

  @override
  String toString() => 'TravelException(${failure.name}${message.isEmpty ? '' : ': $message'})';
}

class TravelEstimate {
  const TravelEstimate({
    required this.minutes,
    required this.trafficAware,
    required this.source,
    this.fallback = false,
    this.failure,
  });

  /// Whole minutes, at least 1.
  final int minutes;

  /// True when the number includes live / predicted traffic.
  final bool trafficAware;

  /// 'fixed' | 'learned' | 'mapbox' | 'tomtom' | 'google'.
  final String source;

  /// True when a provider was wanted but a fallback number is used.
  final bool fallback;
  final TravelFailure? failure;

  Map<String, dynamic> toJson() => {
    'minutes': minutes,
    'traffic_aware': trafficAware,
    'source': source,
    if (fallback) 'fallback': true,
    if (failure != null) 'failure': failure!.name,
  };

  @override
  String toString() =>
      'TravelEstimate($minutes min, traffic=$trafficAware, $source${fallback ? ', fallback ${failure?.name}' : ''})';
}

/// Estimates a trip. Implementations throw [TravelException] on failure;
/// `TravelService` turns that into a fallback estimate.
abstract class TravelTimeProvider {
  TravelProviderId get id;

  Future<TravelEstimate> estimate({
    required LatLon from,
    required LatLon to,
    required TravelMode mode,
    required DateTime departAt,
  });
}

/// The user-set number of minutes (default 20); no network, no coordinates.
class FixedMinutes implements TravelTimeProvider {
  const FixedMinutes([this.minutes = 20, this.source = 'fixed']);
  final int minutes;
  final String source;

  @override
  TravelProviderId get id => TravelProviderId.fixed;

  @override
  Future<TravelEstimate> estimate({
    required LatLon from,
    required LatLon to,
    required TravelMode mode,
    required DateTime departAt,
  }) async => TravelEstimate(
    minutes: minutes < 1 ? 1 : minutes,
    trafficAware: false,
    source: source,
  );
}

/// The user's travel settings (local, per user).
class TravelSettings {
  const TravelSettings({
    this.provider = TravelProviderId.fixed,
    this.mode = TravelMode.driving,
    this.fixedMinutes = 20,
    this.consent = false,
    this.learnedMinutes,
  });

  final TravelProviderId provider;
  final TravelMode mode;

  /// Minutes used by [FixedMinutes] and as the last fallback (1..240).
  final int fixedMinutes;

  /// The user accepted the disclosure: coordinates may be sent to [provider].
  final bool consent;

  /// Smoothed result of past provider answers, used when a call fails.
  final int? learnedMinutes;

  TravelSettings copyWith({
    TravelProviderId? provider,
    TravelMode? mode,
    int? fixedMinutes,
    bool? consent,
    int? learnedMinutes,
  }) => TravelSettings(
    provider: provider ?? this.provider,
    mode: mode ?? this.mode,
    fixedMinutes: fixedMinutes ?? this.fixedMinutes,
    consent: consent ?? this.consent,
    learnedMinutes: learnedMinutes ?? this.learnedMinutes,
  );

  Map<String, dynamic> toJson() => {
    'provider': provider.name,
    'mode': mode.name,
    'fixed_minutes': fixedMinutes,
    'consent': consent,
    'learned_minutes': learnedMinutes,
  };

  factory TravelSettings.fromJson(Object? j) {
    if (j is! Map) return const TravelSettings();
    int? n(Object? v, int lo, int hi) => v is num && v.isFinite ? v.round().clamp(lo, hi) : null;
    return TravelSettings(
      provider: TravelProviderId.parse(j['provider']),
      mode: TravelMode.parse(j['mode']),
      fixedMinutes: n(j['fixed_minutes'], 1, 240) ?? 20,
      consent: j['consent'] == true,
      learnedMinutes: n(j['learned_minutes'], 1, 480),
    );
  }
}

abstract class TravelSettingsStore {
  Future<TravelSettings> load(String uid);
  Future<void> save(String uid, TravelSettings s);
}

class MemoryTravelSettingsStore implements TravelSettingsStore {
  final Map<String, TravelSettings> byUser = {};

  @override
  Future<TravelSettings> load(String uid) async => byUser[uid] ?? const TravelSettings();

  @override
  Future<void> save(String uid, TravelSettings s) async => byUser[uid] = s;
}

/// shared_preferences: "travel_settings_UID" (JSON). The API key is NOT here.
class PrefsTravelSettingsStore implements TravelSettingsStore {
  static String key(String uid) => 'travel_settings_$uid';

  @override
  Future<TravelSettings> load(String uid) async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(key(uid));
      return raw == null ? const TravelSettings() : TravelSettings.fromJson(jsonDecode(raw));
    } catch (_) {
      return const TravelSettings();
    }
  }

  @override
  Future<void> save(String uid, TravelSettings s) async =>
      (await SharedPreferences.getInstance()).setString(key(uid), jsonEncode(s.toJson()));
}
