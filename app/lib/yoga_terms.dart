/// Yoga language and terms (ADDENDUM P). Yoga text has three scripts:
/// sa Devanagari Sanskrit (DEFAULT), te Telugu, en English. Everything
/// outside yoga keeps the app's default language.
library;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'db.dart' show Scope;
import 'yoga_block.dart';

enum YogaLanguage {
  sa('sa', 'संस्कृतम्', 'Sanskrit'),
  te('te', 'తెలుగు', 'Telugu'),
  en('en', 'English', 'English');

  const YogaLanguage(this.code, this.nativeName, this.englishName);
  final String code, nativeName, englishName;

  /// The default for yoga.
  static const defaultLanguage = YogaLanguage.sa;

  static YogaLanguage parse(Object? v) {
    for (final l in values) {
      if (l.code == v) return l;
    }
    return defaultLanguage;
  }
}

/// The labels of the yoga screens: Set / Pose / Time.
class YogaTerms {
  const YogaTerms._(this.set, this.pose, this.time, this.sets, this.poses);

  final String set, pose, time;

  /// Plurals / counted captions ("5 poses", "3 sets").
  final String sets, poses;

  static const en = YogaTerms._('Set', 'Pose', 'Time', 'sets', 'poses');
  static const sa = YogaTerms._('सेट', 'आसन', 'समय', 'सेट', 'आसन');
  static const te = YogaTerms._('సెట్', 'ఆసనం', 'సమయం', 'సెట్లు', 'ఆసనాలు');

  static YogaTerms of(YogaLanguage l) => switch (l) {
    YogaLanguage.sa => sa,
    YogaLanguage.te => te,
    YogaLanguage.en => en,
  };

  /// "5 poses", "3 sets" in the language's own captions.
  String posesLabel(int n) => '$n $poses';
  String setsLabel(int n) => '$n $sets';
}

/// A pose's name in [lang]; falls back to English, then any other script
/// (sa, te); empty when the pose has no name at all.
String poseName(YogaPose p, YogaLanguage lang) {
  for (final k in [lang.code, 'en', 'sa', 'te']) {
    final n = p.names[k]?.trim() ?? '';
    if (n.isNotEmpty) return n;
  }
  return '';
}

/// "3 सेट · 5 आसन" style one-liner for a block, in [lang]'s terms.
String yogaBlockSummary(YogaBlock b, YogaLanguage lang) {
  final t = YogaTerms.of(lang);
  return '${t.setsLabel(b.sets)} · ${t.posesLabel(b.poseCount)}';
}

/// Per-user yoga settings: language, sounds volume (0..1) and mute.
abstract class YogaSettingsStore {
  Future<YogaLanguage> language();
  Future<void> setLanguage(YogaLanguage l);
  Future<double> volume();
  Future<void> setVolume(double v);
  Future<bool> muted();
  Future<void> setMuted(bool v);
}

const defaultYogaVolume = 0.7;
double clampVolume(double v) => v.isNaN ? defaultYogaVolume : v.clamp(0.0, 1.0);

/// shared_preferences, keys scoped by the signed-in user ([Scope.uid] unless
/// [uid] is given).
class PrefsYogaSettings implements YogaSettingsStore {
  PrefsYogaSettings({this.uid});
  final String? uid;
  String get _u => uid ?? Scope.uid;

  String get kLang => 'yoga_lang:$_u';
  String get kVolume => 'yoga_volume:$_u';
  String get kMuted => 'yoga_muted:$_u';

  Future<SharedPreferences> get _p => SharedPreferences.getInstance();

  @override
  Future<YogaLanguage> language() async {
    try {
      return YogaLanguage.parse((await _p).getString(kLang));
    } catch (_) {
      return YogaLanguage.defaultLanguage;
    }
  }

  @override
  Future<void> setLanguage(YogaLanguage l) async {
    try {
      await (await _p).setString(kLang, l.code);
    } catch (_) {}
  }

  @override
  Future<double> volume() async {
    try {
      return clampVolume((await _p).getDouble(kVolume) ?? defaultYogaVolume);
    } catch (_) {
      return defaultYogaVolume;
    }
  }

  @override
  Future<void> setVolume(double v) async {
    try {
      await (await _p).setDouble(kVolume, clampVolume(v));
    } catch (_) {}
  }

  @override
  Future<bool> muted() async {
    try {
      return (await _p).getBool(kMuted) ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> setMuted(bool v) async {
    try {
      await (await _p).setBool(kMuted, v);
    } catch (_) {}
  }
}

/// In-memory store for tests (one map per user id).
class FakeYogaSettings implements YogaSettingsStore {
  FakeYogaSettings({this.uid = ''});
  String uid;
  static final Map<String, Map<String, Object>> _all = {};
  Map<String, Object> get _m => _all.putIfAbsent(uid, () => {});

  /// Forgets everything (test setUp).
  static void reset() => _all.clear();

  @override
  Future<YogaLanguage> language() async => YogaLanguage.parse(_m['lang']);
  @override
  Future<void> setLanguage(YogaLanguage l) async => _m['lang'] = l.code;
  @override
  Future<double> volume() async => clampVolume((_m['volume'] as double?) ?? defaultYogaVolume);
  @override
  Future<void> setVolume(double v) async => _m['volume'] = clampVolume(v);
  @override
  Future<bool> muted() async => (_m['muted'] as bool?) ?? false;
  @override
  Future<void> setMuted(bool v) async => _m['muted'] = v;
}

/// App-wide holder the screens listen to (language bar and Settings share
/// it). Load once after sign-in; changes persist through [store].
class YogaPrefs {
  YogaPrefs._();
  static YogaSettingsStore store = PrefsYogaSettings();
  static final ValueNotifier<YogaLanguage> language = ValueNotifier(YogaLanguage.defaultLanguage);

  static Future<void> load() async => language.value = await store.language();

  static Future<void> setLanguage(YogaLanguage l) async {
    language.value = l;
    await store.setLanguage(l);
  }
}
