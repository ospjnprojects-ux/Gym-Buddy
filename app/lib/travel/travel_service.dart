/// TravelService (ADDENDUM V): the one place the app asks "how long to the
/// gym?". It enforces the rules around the providers:
///  - provider "fixed" never touches the network;
///  - a real provider is called only with the user's explicit opt-in
///    ([TravelSettings.consent]), a stored API key and a known start point;
///  - at most [TravelCallBudget.maxPerDay] SCHEDULED calls a day (plus
///    on-demand calls from the app);
///  - any failure (401, quota, timeout, bad answer ...) falls back to the
///    learned minutes, else the fixed minutes, and says why.
library;

import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../gym.dart' show LatLon;
import '../reminders/time_math.dart';
import 'travel_models.dart';
import 'travel_providers.dart';

// -------------------------------------------------------------------- keys

/// Where the user's API keys live: flutter_secure_storage in the app.
abstract class ApiKeyStore {
  Future<String?> read(String uid, TravelProviderId provider);
  Future<void> write(String uid, TravelProviderId provider, String key);
  Future<void> delete(String uid, TravelProviderId provider);
}

class MemoryApiKeyStore implements ApiKeyStore {
  final Map<String, String> keys = {};
  String _k(String uid, TravelProviderId p) => '$uid/${p.name}';

  @override
  Future<String?> read(String uid, TravelProviderId p) async => keys[_k(uid, p)];

  @override
  Future<void> write(String uid, TravelProviderId p, String key) async => keys[_k(uid, p)] = key;

  @override
  Future<void> delete(String uid, TravelProviderId p) async => keys.remove(_k(uid, p));
}

/// flutter_secure_storage ("travel_key_UID_provider"). Never logs the key.
class SecureApiKeyStore implements ApiKeyStore {
  SecureApiKeyStore([FlutterSecureStorage? storage]) : _s = storage ?? const FlutterSecureStorage();
  final FlutterSecureStorage _s;

  static String name(String uid, TravelProviderId p) => 'travel_key_${uid}_${p.name}';

  @override
  Future<String?> read(String uid, TravelProviderId p) async {
    try {
      final v = await _s.read(key: name(uid, p)).timeout(const Duration(seconds: 5));
      return v == null || v.trim().isEmpty ? null : v.trim();
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write(String uid, TravelProviderId p, String key) =>
      _s.write(key: name(uid, p), value: key.trim());

  @override
  Future<void> delete(String uid, TravelProviderId p) => _s.delete(key: name(uid, p));
}

// ------------------------------------------------------------------ budget

/// Counters of one day.
class CallCounts {
  const CallCounts(this.day, this.scheduled, this.onDemand);
  final String day;
  final int scheduled, onDemand;
}

abstract class CallBudgetStore {
  Future<CallCounts?> load(String uid);
  Future<void> save(String uid, CallCounts counts);
}

class MemoryCallBudgetStore implements CallBudgetStore {
  final Map<String, CallCounts> byUser = {};

  @override
  Future<CallCounts?> load(String uid) async => byUser[uid];

  @override
  Future<void> save(String uid, CallCounts c) async => byUser[uid] = c;
}

class PrefsCallBudgetStore implements CallBudgetStore {
  static String key(String uid) => 'travel_budget_$uid';

  @override
  Future<CallCounts?> load(String uid) async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(key(uid));
      final j = raw == null ? null : jsonDecode(raw);
      if (j is Map && j['day'] is String) {
        return CallCounts(j['day'] as String, (j['scheduled'] as num?)?.toInt() ?? 0, (j['on_demand'] as num?)?.toInt() ?? 0);
      }
    } catch (_) {}
    return null;
  }

  @override
  Future<void> save(String uid, CallCounts c) async => (await SharedPreferences.getInstance()).setString(
    key(uid),
    jsonEncode({'day': c.day, 'scheduled': c.scheduled, 'on_demand': c.onDemand}),
  );
}

/// Call-budget limiter: [maxPerDay] scheduled provider calls a day, plus
/// on-demand calls (the user tapped "test" or opened the Timeline) up to the
/// safety cap [maxOnDemandPerDay].
class TravelCallBudget {
  TravelCallBudget(this.store, {this.maxPerDay = 3, this.maxOnDemandPerDay = 50});

  final CallBudgetStore store;
  final int maxPerDay, maxOnDemandPerDay;

  Future<CallCounts> _today(String uid, DateTime now) async {
    final day = localDay(now);
    final c = await store.load(uid);
    return c != null && c.day == day ? c : CallCounts(day, 0, 0);
  }

  Future<CallCounts> counts(String uid, DateTime now) => _today(uid, now);

  /// Takes one scheduled call; false when today's budget is used up.
  Future<bool> tryConsumeScheduled(String uid, DateTime now) async {
    final c = await _today(uid, now);
    if (c.scheduled >= maxPerDay) return false;
    await store.save(uid, CallCounts(c.day, c.scheduled + 1, c.onDemand));
    return true;
  }

  /// Takes one on-demand call; false only past the safety cap.
  Future<bool> tryConsumeOnDemand(String uid, DateTime now) async {
    final c = await _today(uid, now);
    if (c.onDemand >= maxOnDemandPerDay) return false;
    await store.save(uid, CallCounts(c.day, c.scheduled, c.onDemand + 1));
    return true;
  }

  Future<int> scheduledLeft(String uid, DateTime now) async =>
      maxPerDay - (await _today(uid, now)).scheduled;
}

// ----------------------------------------------------------------- service

class TravelService {
  TravelService({
    required this.uid,
    required this.settingsStore,
    required this.keys,
    required this.budget,
    this.client,
    DateTime Function()? clock,
    this.timeout = travelTimeout,
  }) : clock = clock ?? DateTime.now;

  /// The signed-in profile (settings, key and budget are per user).
  final String Function() uid;
  final TravelSettingsStore settingsStore;
  final ApiKeyStore keys;
  final TravelCallBudget budget;

  /// Injected HTTP client (tests); null = a short-lived real client per call.
  final http.Client? client;
  final DateTime Function() clock;
  final Duration timeout;

  ({String day, String provider, TravelMode mode, TravelEstimate estimate, DateTime at})? _cache;

  Future<TravelSettings> settings() => settingsStore.load(uid());

  /// The number to use when a provider cannot answer: the smoothed past
  /// answers, else the fixed minutes.
  TravelEstimate fallbackFor(TravelSettings s, [TravelFailure? why]) {
    final learned = s.learnedMinutes;
    return TravelEstimate(
      minutes: learned ?? s.fixedMinutes,
      trafficAware: false,
      source: learned != null ? 'learned' : 'fixed',
      fallback: why != null,
      failure: why,
    );
  }

  /// When [cachedToday] was fetched (null = no answer yet today).
  DateTime? get cachedAt {
    final c = _cache;
    return c != null && c.day == localDay(clock()) ? c.at : null;
  }

  /// Today's last provider answer without calling anything (null = none).
  TravelEstimate? cachedToday() {
    final c = _cache;
    return c != null && c.day == localDay(clock()) ? c.estimate : null;
  }

  /// How long from [from] to [to] when leaving at [departAt]. [onDemand] is
  /// true for calls the user asked for (not counted against the 3 a day).
  /// Never throws.
  Future<TravelEstimate> estimate({
    LatLon? from,
    required LatLon to,
    DateTime? departAt,
    bool onDemand = false,
    TravelMode? mode,
  }) async {
    final id = uid();
    final s = await settingsStore.load(id);
    final m = mode ?? s.mode;
    final now = clock();
    if (s.provider == TravelProviderId.fixed) {
      return TravelEstimate(minutes: s.fixedMinutes, trafficAware: false, source: 'fixed');
    }
    if (!s.consent) return fallbackFor(s, TravelFailure.noConsent);
    if (from == null) return fallbackFor(s, TravelFailure.noOrigin);
    final key = await keys.read(id, s.provider);
    if (key == null || key.trim().isEmpty) return fallbackFor(s, TravelFailure.noKey);
    final allowed = onDemand
        ? await budget.tryConsumeOnDemand(id, now)
        : await budget.tryConsumeScheduled(id, now);
    if (!allowed) {
      final c = _cache;
      if (c != null && c.day == localDay(now) && c.provider == s.provider.name && c.mode == m) {
        return c.estimate;
      }
      return fallbackFor(s, TravelFailure.budget);
    }
    final provider = buildTravelProvider(
      s.provider,
      key: key.trim(),
      client: client,
      clock: clock,
      timeout: timeout,
    );
    try {
      final e = await provider.estimate(from: from, to: to, mode: m, departAt: departAt ?? now);
      _cache = (day: localDay(now), provider: s.provider.name, mode: m, estimate: e, at: now);
      final old = s.learnedMinutes;
      final smoothed = old == null ? e.minutes : ((old * 2 + e.minutes) / 3).round();
      await settingsStore.save(id, s.copyWith(learnedMinutes: smoothed));
      return e;
    } on TravelException catch (e) {
      return fallbackFor(s, e.failure);
    } catch (_) {
      return fallbackFor(s, TravelFailure.badResponse);
    }
  }
}
