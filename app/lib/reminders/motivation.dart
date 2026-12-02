/// Duolingo-style motivation messages (0.13.3, ADDENDUM R2): the message
/// bank (assets/reminders/messages.json), the content rules, the settings of
/// Reminders > Motivation, the bright notification themes and the
/// non-repeating, seeded pick. Pure Dart: no Flutter, no clock, no I/O
/// except the small history stores at the end (shared_preferences).
library;

import 'dart:convert';
import 'dart:math' as math;

import 'package:shared_preferences/shared_preferences.dart';

// ------------------------------------------------------------------ tones

/// The voice of one message.
enum MotivationTone {
  /// Dramatic, playful, mock-guilt (the default, Duolingo-like).
  cheeky,

  /// Kind and short.
  gentle,

  /// A quote: an original line or a public-domain classic (with source).
  quote;

  static MotivationTone? parse(Object? v) {
    for (final t in values) {
      if (t.name == v) return t;
    }
    return null;
  }
}

/// The user's choice in Reminders > Motivation.
enum MotivationStyle {
  cheeky('Cheeky', 'Playful drama, a little mock guilt'),
  gentle('Gentle', 'Kind and short'),
  quotes('Quotes only', 'Original lines and public-domain classics');

  const MotivationStyle(this.label, this.hint);
  final String label, hint;

  static MotivationStyle parse(Object? v) {
    for (final s in values) {
      if (s.name == v) return s;
    }
    return MotivationStyle.cheeky;
  }

  /// Tones picked first for [category]. The morning message mixes quotes in
  /// for every style; "Quotes only" uses quotes where a category has them
  /// and gentle wording where facts are needed (streak, comeback).
  List<MotivationTone> tonesFor(String category) => switch (this) {
    cheeky => category == catMorningQuote ? const [MotivationTone.cheeky, MotivationTone.quote] : const [MotivationTone.cheeky],
    gentle => category == catMorningQuote ? const [MotivationTone.gentle, MotivationTone.quote] : const [MotivationTone.gentle],
    quotes => category == catMorningQuote ? const [MotivationTone.quote] : const [MotivationTone.quote, MotivationTone.gentle],
  };
}

// ------------------------------------------------------------- categories

const catMorningQuote = 'morning_quote',
    catNoWorkout = 'no_workout_afternoon',
    catStreakRisk = 'streak_at_risk_evening',
    catComeback1 = 'comeback_1day',
    catComeback2 = 'comeback_2days',
    catComeback3 = 'comeback_3plus',
    catMilestone = 'streak_milestone',
    catWeighIn = 'weigh_in',
    catPhoto = 'photo',
    catRestDay = 'rest_day_positive',
    catWeekend = 'weekend_push',
    catGems = 'gems_hint',
    catWelcomeBack = 'welcome_back';

/// Every category of the bank, in display order, with a plain name.
const motivationCategories = <String, String>{
  catMorningQuote: 'Morning message',
  catNoWorkout: 'No workout yet (afternoon)',
  catStreakRisk: 'Streak at risk (evening)',
  catComeback1: 'Comeback after 1 day',
  catComeback2: 'Comeback after 2 days',
  catComeback3: 'Comeback after 3+ days',
  catMilestone: 'Streak milestone',
  catWeighIn: 'Weigh-in',
  catPhoto: 'Progress photo',
  catRestDay: 'Rest day',
  catWeekend: 'Weekend push',
  catGems: 'Gems',
  catWelcomeBack: 'Welcome back',
};

/// Streak lengths that get one celebration right after the session.
const streakMilestones = [3, 7, 14, 30, 50, 100];

/// Escalation for consecutive missed streak days: 1, 2, 3-6, then 7+
/// (a calm welcome back). Capped; any workout resets the count.
String comebackCategory(int missedDays) {
  if (missedDays <= 1) return catComeback1;
  if (missedDays == 2) return catComeback2;
  if (missedDays < 7) return catComeback3;
  return catWelcomeBack;
}

/// How many message ids are remembered (never reused within them).
const recentMessageLimit = 14;

// ----------------------------------------------------------- placeholders

/// The only placeholders a message may use.
const motivationPlaceholders = {'streak', 'gems', 'days', 'minutes', 'time'};

final _ph = RegExp(r'\{([a-z_]+)\}');

/// Placeholder names used in [text].
Set<String> placeholdersIn(String text) => {for (final m in _ph.allMatches(text)) m.group(1)!};

/// [text] with every known placeholder from [values] filled in.
String fillPlaceholders(String text, Map<String, String> values) =>
    text.replaceAllMapped(_ph, (m) => values[m.group(1)] ?? m.group(0)!);

// ---------------------------------------------------------------- themes

/// The bright notification backgrounds. Colours are ARGB; white text on
/// both gradient stops keeps a contrast of at least 4.5:1 (checked by a
/// test, mirrored in android res/values/nudge_colors.xml).
enum NudgeTheme {
  brand(0xFF5B3FD9, 0xFF3B5BDB, 0xFF6A58FA),
  pink(0xFFC2185B, 0xFFAD1457, 0xFFE91E63),
  orange(0xFFC2410C, 0xFFB45309, 0xFFF97316),
  green(0xFF15803D, 0xFF0F766E, 0xFF22C55E),
  sunrise(0xFFBE185D, 0xFFC2410C, 0xFFFB923C);

  const NudgeTheme(this.start, this.end, this.accent);

  /// Gradient (top-left to bottom-right) and the accent / small-icon colour.
  final int start, end, accent;

  static NudgeTheme parse(Object? v) {
    for (final t in values) {
      if (t.name == v) return t;
    }
    return NudgeTheme.brand;
  }
}

/// WCAG relative luminance of an ARGB colour.
double relativeLuminance(int argb) {
  double ch(int v) {
    final c = v / 255.0;
    return c <= 0.03928 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
  }

  return 0.2126 * ch((argb >> 16) & 0xFF) + 0.7152 * ch((argb >> 8) & 0xFF) + 0.0722 * ch(argb & 0xFF);
}

/// WCAG contrast ratio of two colours (>= 1).
double contrastRatio(int a, int b) {
  final la = relativeLuminance(a), lb = relativeLuminance(b);
  final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

// --------------------------------------------------------------- messages

class MotivationMessage {
  const MotivationMessage({
    required this.id,
    required this.category,
    required this.tone,
    required this.title,
    required this.body,
    this.emoji = '',
    this.theme = NudgeTheme.brand,
    this.cta = '',
    this.source,
  });

  final String id, category;
  final MotivationTone tone;
  final String title, body, emoji, cta;
  final NudgeTheme theme;

  /// Where a classic quote comes from (author, work, public-domain
  /// translation); null for GymBuddy's own lines.
  final String? source;

  bool get isClassic => source != null;

  /// Placeholders of the title and the body.
  Set<String> get placeholders => {...placeholdersIn(title), ...placeholdersIn(body)};

  static MotivationMessage? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = j['id'], cat = j['category'], title = j['title'], body = j['body'];
    final tone = MotivationTone.parse(j['tone']);
    if (id is! String || cat is! String || title is! String || body is! String || tone == null) return null;
    return MotivationMessage(
      id: id,
      category: cat,
      tone: tone,
      title: title,
      body: body,
      emoji: j['emoji'] as String? ?? '',
      theme: NudgeTheme.parse(j['theme']),
      cta: j['cta'] as String? ?? '',
      source: j['source'] as String?,
    );
  }

  @override
  String toString() => 'MotivationMessage($id)';
}

/// The parsed bank. [loaded] holds the app's copy once the asset was read
/// (see motivation_asset.dart); tests build their own with [MessageBank.parse].
class MessageBank {
  MessageBank(List<MotivationMessage> messages, {this.version = 0})
    : messages = List.unmodifiable(messages),
      _byCat = {
        for (final c in {for (final m in messages) m.category}) c: [for (final m in messages) if (m.category == c) m],
      };

  final List<MotivationMessage> messages;
  final int version;
  final Map<String, List<MotivationMessage>> _byCat;

  static MessageBank? loaded;

  /// Tests: forget the loaded bank.
  static void resetForTests() => loaded = null;

  factory MessageBank.parse(String json) {
    final j = jsonDecode(json);
    final list = j is Map ? j['messages'] : j;
    return MessageBank(
      [for (final x in (list is List ? list : const [])) ?MotivationMessage.fromJson(x)],
      version: j is Map && j['version'] is int ? j['version'] as int : 0,
    );
  }

  List<MotivationMessage> inCategory(String category) => _byCat[category] ?? const [];

  MotivationMessage? byId(String id) {
    for (final m in messages) {
      if (m.id == id) return m;
    }
    return null;
  }

  /// Messages per category (Message library).
  Map<String, int> get counts => {for (final e in _byCat.entries) e.key: e.value.length};
}

// --------------------------------------------------------------- picking

/// A small deterministic PRNG (mulberry32): the same seed gives the same
/// sequence on every platform, so tests can pin a pick.
class SeededRandom {
  SeededRandom(int seed) : _s = seed & 0xFFFFFFFF;
  int _s;

  int nextInt(int max) {
    _s = (_s + 0x6D2B79F5) & 0xFFFFFFFF;
    var t = _s;
    t = _imul(t ^ (t >> 15), t | 1);
    t ^= (t + _imul(t ^ (t >> 7), t | 61)) & 0xFFFFFFFF;
    final r = (t ^ (t >> 14)) & 0xFFFFFFFF;
    return r % max;
  }

  static int _imul(int a, int b) => (a * b) & 0xFFFFFFFF;
}

/// Stable 31-bit hash of a string (FNV-1a).
int stableHash(String s) {
  var h = 0x811c9dc5;
  for (final c in s.codeUnits) {
    h = ((h ^ c) * 0x01000193) & 0x7fffffff;
  }
  return h;
}

/// Days since 1970-01-01 of a local "YYYY-MM-DD".
int dayNumber(String day) {
  final d = DateTime.tryParse(day);
  if (d == null) return 0;
  return DateTime.utc(d.year, d.month, d.day).millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;
}

/// Picks one message of [category] for [style]:
///  - only messages whose placeholders are all in [values];
///  - the style's tones first, then any tone of the category;
///  - never one of the [recent] ids (the last [recentMessageLimit] sends)
///    while another is left, else the least recently used one;
///  - deterministic: a seeded shuffle of the pool ([seed] + category),
///    indexed by [day] (days since 1970), so the same event keeps its text
///    across refreshes and consecutive days walk through the pool.
/// Null when the category has no usable message.
MotivationMessage? pickMessage(
  MessageBank bank,
  String category, {
  required MotivationStyle style,
  List<String> recent = const [],
  int seed = 0,
  int day = 0,
  Map<String, String> values = const {},
}) {
  final all = [
    for (final m in bank.inCategory(category))
      if (m.placeholders.every(values.containsKey)) m,
  ]..sort((a, b) => a.id.compareTo(b.id));
  if (all.isEmpty) return null;
  final tones = style.tonesFor(category);
  final preferred = [
    for (final m in all)
      if (tones.contains(m.tone)) m,
  ];
  final used = recent.toSet();
  for (final pool in [preferred, all]) {
    final fresh = [
      for (final m in pool)
        if (!used.contains(m.id)) m,
    ];
    if (fresh.isEmpty) continue;
    final order = _shuffled(fresh, seed ^ stableHash(category));
    return order[day.abs() % order.length];
  }
  // Everything was used lately: the least recently used one.
  final pool = preferred.isEmpty ? all : preferred;
  MotivationMessage? best;
  var bestAt = 1 << 30;
  for (final m in pool) {
    final i = recent.lastIndexOf(m.id);
    if (i < bestAt) {
      bestAt = i;
      best = m;
    }
  }
  return best;
}

List<T> _shuffled<T>(List<T> items, int seed) {
  final out = [...items];
  final r = SeededRandom(seed);
  for (var i = out.length - 1; i > 0; i--) {
    final j = r.nextInt(i + 1);
    final t = out[i];
    out[i] = out[j];
    out[j] = t;
  }
  return out;
}

/// What the rules need from the motivation side (plain data).
class MotivationContext {
  const MotivationContext({required this.bank, this.recent = const [], this.gems, this.seed = 0});
  final MessageBank bank;

  /// The last sent message ids, oldest first.
  final List<String> recent;

  /// The gem balance (null = unknown: no gem lines, no {gems} messages).
  final int? gems;

  /// Per-user seed of the pick (tests pin it).
  final int seed;
}

// --------------------------------------------------------------- settings

/// Reminders > Motivation. ON for new installs and for existing installs
/// that never saved it; a deliberate off (saved) stays off. The master
/// switch of the reminders still rules over everything here.
class MotivationSettings {
  const MotivationSettings({
    this.enabled = true,
    this.style = MotivationStyle.cheeky,
    this.morningEnabled = true,
    this.morningMinutes = 8 * 60 + 30,
    this.nudgeEnabled = true,
    this.nudgeMinutes = 16 * 60 + 30,
    this.streakEnabled = true,
    this.streakMinutes = 19 * 60 + 30,
    this.comebackEnabled = true,
    this.milestoneEnabled = true,
    this.gemsEnabled = true,
    this.maxPerDay = 4,
  });

  final bool enabled;
  final MotivationStyle style;
  final bool morningEnabled;
  final int morningMinutes;

  /// Afternoon "no workout yet" (only when one is expected today).
  final bool nudgeEnabled;
  final int nudgeMinutes;

  /// Evening "streak at risk" (streak >= 1, today not counted yet).
  final bool streakEnabled;
  final int streakMinutes;

  /// After 1, 2, 3+ missed streak days, at the usual gym time.
  final bool comebackEnabled;

  /// One celebration right after the session that reaches 3/7/14/30/50/100.
  final bool milestoneEnabled;

  /// Mention health gems (balance, "+10 for today's session").
  final bool gemsEnabled;

  /// The daily cap of ALL reminders when motivation is on (the classic
  /// reminders alone keep their own cap, default 3).
  final int maxPerDay;

  MotivationSettings copyWith({
    bool? enabled,
    MotivationStyle? style,
    bool? morningEnabled,
    int? morningMinutes,
    bool? nudgeEnabled,
    int? nudgeMinutes,
    bool? streakEnabled,
    int? streakMinutes,
    bool? comebackEnabled,
    bool? milestoneEnabled,
    bool? gemsEnabled,
    int? maxPerDay,
  }) => MotivationSettings(
    enabled: enabled ?? this.enabled,
    style: style ?? this.style,
    morningEnabled: morningEnabled ?? this.morningEnabled,
    morningMinutes: morningMinutes ?? this.morningMinutes,
    nudgeEnabled: nudgeEnabled ?? this.nudgeEnabled,
    nudgeMinutes: nudgeMinutes ?? this.nudgeMinutes,
    streakEnabled: streakEnabled ?? this.streakEnabled,
    streakMinutes: streakMinutes ?? this.streakMinutes,
    comebackEnabled: comebackEnabled ?? this.comebackEnabled,
    milestoneEnabled: milestoneEnabled ?? this.milestoneEnabled,
    gemsEnabled: gemsEnabled ?? this.gemsEnabled,
    maxPerDay: maxPerDay ?? this.maxPerDay,
  );

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'style': style.name,
    'morning_enabled': morningEnabled,
    'morning_minutes': morningMinutes,
    'nudge_enabled': nudgeEnabled,
    'nudge_minutes': nudgeMinutes,
    'streak_enabled': streakEnabled,
    'streak_minutes': streakMinutes,
    'comeback_enabled': comebackEnabled,
    'milestone_enabled': milestoneEnabled,
    'gems_enabled': gemsEnabled,
    'max_per_day': maxPerDay,
  };

  /// Lenient: a missing key takes its default (existing installs), junk too.
  factory MotivationSettings.fromJson(Object? j) {
    const d = MotivationSettings();
    if (j is! Map) return d;
    int n(String k, int def, int lo, int hi) {
      final v = j[k];
      return v is num && v.isFinite ? v.round().clamp(lo, hi) : def;
    }

    bool b(String k, bool def) => j[k] is bool ? j[k] as bool : def;
    return MotivationSettings(
      enabled: b('enabled', d.enabled),
      style: MotivationStyle.parse(j['style']),
      morningEnabled: b('morning_enabled', d.morningEnabled),
      morningMinutes: n('morning_minutes', d.morningMinutes, 0, 1439),
      nudgeEnabled: b('nudge_enabled', d.nudgeEnabled),
      nudgeMinutes: n('nudge_minutes', d.nudgeMinutes, 0, 1439),
      streakEnabled: b('streak_enabled', d.streakEnabled),
      streakMinutes: n('streak_minutes', d.streakMinutes, 0, 1439),
      comebackEnabled: b('comeback_enabled', d.comebackEnabled),
      milestoneEnabled: b('milestone_enabled', d.milestoneEnabled),
      gemsEnabled: b('gems_enabled', d.gemsEnabled),
      maxPerDay: n('max_per_day', d.maxPerDay, 1, 10),
    );
  }

  @override
  bool operator ==(Object other) => other is MotivationSettings && jsonEncode(other.toJson()) == jsonEncode(toJson());

  @override
  int get hashCode => jsonEncode(toJson()).hashCode;
}

// ---------------------------------------------------------------- history

/// The last sent message ids (never reused within [recentMessageLimit]).
abstract class MotivationHistoryStore {
  /// Oldest first.
  Future<List<String>> recent(String uid);
  Future<void> add(String uid, String id);
}

class MemoryMotivationHistoryStore implements MotivationHistoryStore {
  final Map<String, List<String>> byUser = {};

  @override
  Future<List<String>> recent(String uid) async => List.of(byUser[uid] ?? const []);

  @override
  Future<void> add(String uid, String id) async {
    final l = byUser.putIfAbsent(uid, () => []);
    l.add(id);
    while (l.length > recentMessageLimit) {
      l.removeAt(0);
    }
  }
}

/// shared_preferences: "motivation_recent_UID" (string list).
class PrefsMotivationHistoryStore implements MotivationHistoryStore {
  static String key(String uid) => 'motivation_recent_$uid';

  @override
  Future<List<String>> recent(String uid) async {
    try {
      return (await SharedPreferences.getInstance()).getStringList(key(uid)) ?? const [];
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<void> add(String uid, String id) async {
    try {
      final p = await SharedPreferences.getInstance();
      final l = [...(p.getStringList(key(uid)) ?? const <String>[]), id];
      await p.setStringList(key(uid), l.length > recentMessageLimit ? l.sublist(l.length - recentMessageLimit) : l);
    } catch (_) {}
  }
}
