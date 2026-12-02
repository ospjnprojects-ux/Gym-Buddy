/// Data classes of the reminders (ADDENDUM V): settings, events, the sent-log
/// and the stores behind them. Everything is LOCAL ONLY (no sync category).
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart' show ConflictAlgorithm;
import 'package:uuid/uuid.dart';

import '../db.dart';
import 'motivation.dart';
import 'time_math.dart';

// ------------------------------------------------------------------ types

enum ReminderType {
  /// Get ready: bag, water ... (default 45 min before the expected time).
  prepare('prepare', 'reminders', 60),

  /// Leave now to be there on time; includes the ETA when known.
  timeToGo('time_to_go', 'reminders', 90),

  /// Arrived at the gym with no workout started.
  atGym('at_gym', 'reminders', 80),

  /// Weigh-in.
  weighIn('weigh_in', 'measurements', 55),

  /// Evening "still missing today" nudge (0.12.3, ADDENDUM Y): weight,
  /// a meal, a workout. Below weigh-in, above the photo.
  dailyLog('daily_log', 'reminders', 54),

  /// Weekly progress photo.
  photo('photo', 'measurements', 53),

  /// The weekly goal is at risk.
  goal('goal', 'goals', 40),

  /// The streak is at risk.
  streakRisk('streak_risk', 'goals', 50),

  // 0.13.3 (ADDENDUM R2) motivation family, channel 'nudges'.

  /// The morning message (a quote, or a positive rest-day line).
  morningQuote('morning_quote', 'nudges', 30),

  /// Afternoon "no workout yet" when one is expected today.
  workoutNudge('workout_nudge', 'nudges', 46),

  /// After 1, 2, 3+ missed streak days, at the usual time.
  comeback('comeback', 'nudges', 48),

  /// Evening "your N-day streak is not saved yet".
  streakNudge('streak_nudge', 'nudges', 52),

  /// Right after the session that reaches 3/7/14/30/50/100 days.
  milestone('milestone', 'nudges', 95);

  const ReminderType(this.wire, this.channel, this.priority);

  /// Stable name used in JSON, the log and notification payloads.
  final String wire;

  /// Android notification channel: reminders | measurements | goals.
  final String channel;

  /// Higher wins when the daily cap is exceeded.
  final int priority;

  /// A nudge to go and train (suppressed on rest days, after a workout ...).
  bool get isWorkoutNudge =>
      this != weighIn && this != photo && this != dailyLog && this != morningQuote && this != milestone;

  /// The 0.13.3 motivation family (own channel, own daily cap).
  bool get isMotivation =>
      this == morningQuote || this == workoutNudge || this == comeback || this == streakNudge || this == milestone;

  /// The spec's five categories: prepare, timeToGo, atGym, measurements, goal.
  String get category => switch (this) {
    weighIn || photo => 'measurements',
    streakRisk => 'goal',
    dailyLog => 'daily_log',
    morningQuote || workoutNudge || comeback || streakNudge || milestone => 'motivation',
    _ => wire,
  };

  static ReminderType? parse(Object? v) {
    for (final t in values) {
      if (t.wire == v) return t;
    }
    return null;
  }
}

/// One notification to show (or to schedule).
class ReminderEvent {
  const ReminderEvent({
    required this.key,
    required this.type,
    required this.at,
    required this.title,
    required this.body,
    this.payload = const {},
    this.snoozed = false,
  });

  /// Dedupe key: the same key is never sent twice ("prepare:2026-10-12:1140").
  final String key;
  final ReminderType type;

  /// Local time it is due.
  final DateTime at;
  final String title, body;

  /// Extra data for the app / notification actions (checklist, leave_by ...).
  final Map<String, Object?> payload;

  /// True for the re-delivery of a snoozed reminder.
  final bool snoozed;

  String get channel => type.channel;

  /// "YYYY-MM-DD" (local) of [at].
  String get day => localDay(at);

  /// Stable positive notification id derived from [key].
  int get notificationId {
    var h = 0x811c9dc5;
    for (final c in key.codeUnits) {
      h = ((h ^ c) * 0x01000193) & 0x7fffffff;
    }
    return h;
  }

  ReminderEvent copyWith({String? key, DateTime? at, bool? snoozed}) => ReminderEvent(
    key: key ?? this.key,
    type: type,
    at: at ?? this.at,
    title: title,
    body: body,
    payload: payload,
    snoozed: snoozed ?? this.snoozed,
  );

  Map<String, dynamic> toJson() => {
    'key': key,
    'id': notificationId,
    'type': type.wire,
    'channel': channel,
    'at': at.toUtc().toIso8601String(),
    'at_local': at.toLocal().toIso8601String(),
    'title': title,
    'body': body,
    'payload': payload,
    if (snoozed) 'snoozed': true,
  };

  static ReminderEvent? fromJson(Object? j) {
    if (j is! Map) return null;
    final t = ReminderType.parse(j['type']);
    final at = parseIso(j['at'] as String?);
    if (t == null || at == null || j['key'] is! String) return null;
    return ReminderEvent(
      key: j['key'] as String,
      type: t,
      at: at.toLocal(),
      title: j['title'] as String? ?? '',
      body: j['body'] as String? ?? '',
      payload: j['payload'] is Map ? Map<String, Object?>.from(j['payload'] as Map) : const {},
      snoozed: j['snoozed'] == true,
    );
  }

  @override
  String toString() => 'ReminderEvent($key @ ${hhmm(at)})';
}

// --------------------------------------------------------------- settings

enum WeighInFrequency { off, daily, weekly }

/// All user settings of the reminders. Defaults (0.12.3, ADDENDUM Y): ON,
/// with a daily 07:30 weigh-in and the 20:30 "still missing today" nudge;
/// the weekly photo and gym presence stay opt-in.
///
/// [explicit] is true once the user saved the reminder settings from the
/// app (0.12.3+). Settings stored without it come from an older version in
/// which "off" was the default: [ReminderSettings.fromJson] then moves the
/// master switch and the weigh-in to the new defaults (see [migrateLegacy]).
class ReminderSettings {
  const ReminderSettings({
    this.enabled = true,
    this.prepareEnabled = true,
    this.prepareLeadMin = 45,
    this.checklist = defaultChecklist,
    this.timeToGoEnabled = true,
    this.leaveBufferMin = 5,
    this.atGymEnabled = true,
    this.weighIn = WeighInFrequency.daily,
    this.weighInMinutes = 7 * 60 + 30,
    this.weighInWeekday = DateTime.monday,
    this.photoEnabled = false,
    this.photoWeekday = DateTime.sunday,
    this.photoMinutes = 9 * 60,
    this.goalEnabled = true,
    this.goalMinutes = 18 * 60,
    this.streakEnabled = true,
    this.streakMinutes = 20 * 60,
    this.quietStartMin = 22 * 60,
    this.quietEndMin = 7 * 60,
    this.maxPerDay = 3,
    this.snoozeMin = 30,
    this.differMin = 20,
    this.minLearnedSamples = 3,
    this.onTimeMin = 10,
    this.closeMin = 30,
    this.presenceEnabled = false,
    this.dailyLogEnabled = true,
    this.dailyLogMinutes = 20 * 60 + 30,
    this.motivation = const MotivationSettings(),
    this.explicit = false,
  });

  static const defaultChecklist = ['Water bottle', 'Gym bag', 'Headphones', 'Pre-workout meal'];

  /// Master switch.
  final bool enabled;
  final bool prepareEnabled;

  /// Minutes before the expected time.
  final int prepareLeadMin;
  final List<String> checklist;
  final bool timeToGoEnabled;

  /// Minutes before "leave by" that the nudge fires.
  final int leaveBufferMin;
  final bool atGymEnabled;

  final WeighInFrequency weighIn;
  final int weighInMinutes;

  /// For weekly weigh-ins (1 = Monday .. 7 = Sunday).
  final int weighInWeekday;
  final bool photoEnabled;
  final int photoWeekday, photoMinutes;

  final bool goalEnabled;
  final int goalMinutes;
  final bool streakEnabled;
  final int streakMinutes;

  /// Quiet hours (minutes since midnight); start > end wraps midnight.
  /// start == end disables quiet hours.
  final int quietStartMin, quietEndMin;
  final int maxPerDay;
  final int snoozeMin;

  /// Target and learned times differing by more than this send both reminders.
  final int differMin;

  /// A learned time needs this many workouts before reminders use it.
  final int minLearnedSamples;

  /// Score band tolerances (minutes).
  final int onTimeMin, closeMin;

  /// Presence (geofence) opt-in: at-gym detection and arrival times.
  final bool presenceEnabled;

  /// The evening "still missing today" nudge and its time.
  final bool dailyLogEnabled;
  final int dailyLogMinutes;

  /// Reminders > Motivation (0.13.3, ADDENDUM R2). Settings stored before
  /// 0.13.3 have no 'motivation' key and take its defaults (on).
  final MotivationSettings motivation;

  /// Saved by the user (0.12.3+): a deliberate off stays off.
  final bool explicit;

  bool inQuiet(int minute) {
    if (quietStartMin == quietEndMin) return false;
    return quietStartMin > quietEndMin
        ? (minute >= quietStartMin || minute < quietEndMin)
        : (minute >= quietStartMin && minute < quietEndMin);
  }

  ReminderSettings copyWith({
    bool? enabled,
    bool? prepareEnabled,
    int? prepareLeadMin,
    List<String>? checklist,
    bool? timeToGoEnabled,
    int? leaveBufferMin,
    bool? atGymEnabled,
    WeighInFrequency? weighIn,
    int? weighInMinutes,
    int? weighInWeekday,
    bool? photoEnabled,
    int? photoWeekday,
    int? photoMinutes,
    bool? goalEnabled,
    int? goalMinutes,
    bool? streakEnabled,
    int? streakMinutes,
    int? quietStartMin,
    int? quietEndMin,
    int? maxPerDay,
    int? snoozeMin,
    int? differMin,
    int? minLearnedSamples,
    int? onTimeMin,
    int? closeMin,
    bool? presenceEnabled,
    bool? dailyLogEnabled,
    int? dailyLogMinutes,
    MotivationSettings? motivation,
    bool? explicit,
  }) => ReminderSettings(
    enabled: enabled ?? this.enabled,
    prepareEnabled: prepareEnabled ?? this.prepareEnabled,
    prepareLeadMin: prepareLeadMin ?? this.prepareLeadMin,
    checklist: checklist ?? this.checklist,
    timeToGoEnabled: timeToGoEnabled ?? this.timeToGoEnabled,
    leaveBufferMin: leaveBufferMin ?? this.leaveBufferMin,
    atGymEnabled: atGymEnabled ?? this.atGymEnabled,
    weighIn: weighIn ?? this.weighIn,
    weighInMinutes: weighInMinutes ?? this.weighInMinutes,
    weighInWeekday: weighInWeekday ?? this.weighInWeekday,
    photoEnabled: photoEnabled ?? this.photoEnabled,
    photoWeekday: photoWeekday ?? this.photoWeekday,
    photoMinutes: photoMinutes ?? this.photoMinutes,
    goalEnabled: goalEnabled ?? this.goalEnabled,
    goalMinutes: goalMinutes ?? this.goalMinutes,
    streakEnabled: streakEnabled ?? this.streakEnabled,
    streakMinutes: streakMinutes ?? this.streakMinutes,
    quietStartMin: quietStartMin ?? this.quietStartMin,
    quietEndMin: quietEndMin ?? this.quietEndMin,
    maxPerDay: maxPerDay ?? this.maxPerDay,
    snoozeMin: snoozeMin ?? this.snoozeMin,
    differMin: differMin ?? this.differMin,
    minLearnedSamples: minLearnedSamples ?? this.minLearnedSamples,
    onTimeMin: onTimeMin ?? this.onTimeMin,
    closeMin: closeMin ?? this.closeMin,
    presenceEnabled: presenceEnabled ?? this.presenceEnabled,
    dailyLogEnabled: dailyLogEnabled ?? this.dailyLogEnabled,
    dailyLogMinutes: dailyLogMinutes ?? this.dailyLogMinutes,
    motivation: motivation ?? this.motivation,
    explicit: explicit ?? this.explicit,
  );

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'prepare_enabled': prepareEnabled,
    'prepare_lead_min': prepareLeadMin,
    'checklist': checklist,
    'time_to_go_enabled': timeToGoEnabled,
    'leave_buffer_min': leaveBufferMin,
    'at_gym_enabled': atGymEnabled,
    'weigh_in': weighIn.name,
    'weigh_in_minutes': weighInMinutes,
    'weigh_in_weekday': weighInWeekday,
    'photo_enabled': photoEnabled,
    'photo_weekday': photoWeekday,
    'photo_minutes': photoMinutes,
    'goal_enabled': goalEnabled,
    'goal_minutes': goalMinutes,
    'streak_enabled': streakEnabled,
    'streak_minutes': streakMinutes,
    'quiet_start_min': quietStartMin,
    'quiet_end_min': quietEndMin,
    'max_per_day': maxPerDay,
    'snooze_min': snoozeMin,
    'differ_min': differMin,
    'min_learned_samples': minLearnedSamples,
    'on_time_min': onTimeMin,
    'close_min': closeMin,
    'presence_enabled': presenceEnabled,
    'daily_log_enabled': dailyLogEnabled,
    'daily_log_minutes': dailyLogMinutes,
    'motivation': motivation.toJson(),
    'explicit': explicit,
  };

  /// Lenient: junk falls back to the defaults, numbers are clamped.
  /// Settings without the `explicit` flag (stored by 0.11 / 0.12.2, when
  /// reminders defaulted to off) get the new defaults ([migrateLegacy]).
  factory ReminderSettings.fromJson(Object? j) {
    if (j is! Map) return const ReminderSettings();
    final s = ReminderSettings._parse(j);
    return j['explicit'] == true ? s : s.migrateLegacy();
  }

  /// The 0.12.3 default migration of settings the user never saved with
  /// this version: the master switch goes on and an "off" weigh-in becomes
  /// daily (both were the old defaults, so they cannot be told apart from a
  /// choice); everything else the user set is kept. Not marked [explicit].
  ReminderSettings migrateLegacy() => copyWith(
    enabled: true,
    weighIn: weighIn == WeighInFrequency.off ? WeighInFrequency.daily : weighIn,
  );

  factory ReminderSettings._parse(Map j) {
    const d = ReminderSettings();
    int n(String k, int def, int lo, int hi) {
      final v = j[k];
      return v is num && v.isFinite ? v.round().clamp(lo, hi) : def;
    }

    bool b(String k, bool def) => j[k] is bool ? j[k] as bool : def;
    final cl = j['checklist'];
    return ReminderSettings(
      enabled: b('enabled', d.enabled),
      prepareEnabled: b('prepare_enabled', d.prepareEnabled),
      prepareLeadMin: n('prepare_lead_min', d.prepareLeadMin, 5, 360),
      checklist: cl is List
          ? [
              for (final x in cl)
                if (x is String && x.trim().isNotEmpty) x.trim(),
            ]
          : d.checklist,
      timeToGoEnabled: b('time_to_go_enabled', d.timeToGoEnabled),
      leaveBufferMin: n('leave_buffer_min', d.leaveBufferMin, 0, 60),
      atGymEnabled: b('at_gym_enabled', d.atGymEnabled),
      weighIn: WeighInFrequency.values.firstWhere(
        (e) => e.name == j['weigh_in'],
        orElse: () => d.weighIn,
      ),
      weighInMinutes: n('weigh_in_minutes', d.weighInMinutes, 0, 1439),
      weighInWeekday: n('weigh_in_weekday', d.weighInWeekday, 1, 7),
      photoEnabled: b('photo_enabled', d.photoEnabled),
      photoWeekday: n('photo_weekday', d.photoWeekday, 1, 7),
      photoMinutes: n('photo_minutes', d.photoMinutes, 0, 1439),
      goalEnabled: b('goal_enabled', d.goalEnabled),
      goalMinutes: n('goal_minutes', d.goalMinutes, 0, 1439),
      streakEnabled: b('streak_enabled', d.streakEnabled),
      streakMinutes: n('streak_minutes', d.streakMinutes, 0, 1439),
      quietStartMin: n('quiet_start_min', d.quietStartMin, 0, 1439),
      quietEndMin: n('quiet_end_min', d.quietEndMin, 0, 1439),
      maxPerDay: n('max_per_day', d.maxPerDay, 1, 10),
      snoozeMin: n('snooze_min', d.snoozeMin, 1, 240),
      differMin: n('differ_min', d.differMin, 0, 240),
      minLearnedSamples: n('min_learned_samples', d.minLearnedSamples, 1, 20),
      onTimeMin: n('on_time_min', d.onTimeMin, 0, 120),
      closeMin: n('close_min', d.closeMin, 1, 240),
      presenceEnabled: b('presence_enabled', d.presenceEnabled),
      dailyLogEnabled: b('daily_log_enabled', d.dailyLogEnabled),
      dailyLogMinutes: n('daily_log_minutes', d.dailyLogMinutes, 0, 1439),
      motivation: MotivationSettings.fromJson(j['motivation']),
      explicit: j['explicit'] == true,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ReminderSettings && jsonEncode(other.toJson()) == jsonEncode(toJson());

  @override
  int get hashCode => jsonEncode(toJson()).hashCode;
}

abstract class ReminderSettingsStore {
  Future<ReminderSettings> load(String uid);
  Future<void> save(String uid, ReminderSettings settings);
}

class MemoryReminderSettingsStore implements ReminderSettingsStore {
  final Map<String, ReminderSettings> byUser = {};

  @override
  Future<ReminderSettings> load(String uid) async => byUser[uid] ?? const ReminderSettings();

  @override
  Future<void> save(String uid, ReminderSettings s) async => byUser[uid] = s;
}

/// shared_preferences: "reminder_settings_UID" (JSON).
class PrefsReminderSettingsStore implements ReminderSettingsStore {
  static String key(String uid) => 'reminder_settings_$uid';

  @override
  Future<ReminderSettings> load(String uid) async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(key(uid));
      return raw == null ? const ReminderSettings() : ReminderSettings.fromJson(jsonDecode(raw));
    } catch (_) {
      return const ReminderSettings();
    }
  }

  @override
  Future<void> save(String uid, ReminderSettings s) async =>
      (await SharedPreferences.getInstance()).setString(key(uid), jsonEncode(s.toJson()));
}

// -------------------------------------------------------------------- log

enum LogStatus {
  /// The notification was delivered.
  sent,

  /// The user tapped it or one of its actions (resets the ignored count).
  acted,

  /// Snoozed until [LogEntry.until].
  snoozed,

  /// "Skip today": the whole day is silenced ([LogEntry.key] is "skip:DAY").
  skipped;

  static LogStatus? parse(Object? v) {
    for (final s in values) {
      if (s.name == v) return s;
    }
    return null;
  }
}

class LogEntry {
  LogEntry({
    String? id,
    required this.key,
    this.type = '',
    required this.day,
    required DateTime at,
    required this.status,
    DateTime? until,
  }) : id = id ?? const Uuid().v4(),
       at = at.toUtc(),
       until = until?.toUtc();

  final String id;

  /// The event's dedupe key.
  final String key;

  /// [ReminderType.wire] or ''.
  final String type;

  /// Local "YYYY-MM-DD" the entry belongs to (the event's day).
  final String day;
  final DateTime at;
  final LogStatus status;
  final DateTime? until;

  Map<String, Object?> toRow() => {
    'id': id,
    'dedupe_key': key,
    'type': type,
    'day': day,
    'at': at.toIso8601String(),
    'status': status.name,
    'until_at': until?.toIso8601String(),
  };

  static LogEntry? fromRow(Map<String, Object?> r) {
    final st = LogStatus.parse(r['status']);
    final at = parseIso(r['at'] as String?);
    if (st == null || at == null || r['dedupe_key'] is! String || r['day'] is! String) return null;
    return LogEntry(
      id: r['id'] as String,
      key: r['dedupe_key'] as String,
      type: r['type'] as String? ?? '',
      day: r['day'] as String,
      at: at,
      status: st,
      until: parseIso(r['until_at'] as String?),
    );
  }
}

/// How long log entries are kept.
const reminderLogRetention = Duration(days: 60);

abstract class ReminderLogStore {
  Future<void> add(LogEntry e);

  /// Entries whose day is >= [fromDay] ("YYYY-MM-DD"), oldest first.
  Future<List<LogEntry>> since(String fromDay);

  /// Deletes entries older than the retention; returns how many.
  Future<int> prune(DateTime now);

  Future<void> clear();
}

class MemoryReminderLogStore implements ReminderLogStore {
  final List<LogEntry> all = [];

  @override
  Future<void> add(LogEntry e) async => all.add(e);

  @override
  Future<List<LogEntry>> since(String fromDay) async => [
    for (final e in all..sort((a, b) => a.at.compareTo(b.at)))
      if (e.day.compareTo(fromDay) >= 0) e,
  ];

  @override
  Future<int> prune(DateTime now) async {
    final cut = localDay(now.subtract(reminderLogRetention));
    final n = all.length;
    all.removeWhere((e) => e.day.compareTo(cut) < 0);
    return n - all.length;
  }

  @override
  Future<void> clear() async => all.clear();
}

/// SQLite (`reminder_log`), scoped to [Scope.uid].
class DbReminderLogStore implements ReminderLogStore {
  @override
  Future<void> add(LogEntry e) async => (await NotesDb.instance.db).insert(
    'reminder_log',
    {...e.toRow(), 'user_id': Scope.uid},
    conflictAlgorithm: ConflictAlgorithm.replace,
  );

  @override
  Future<List<LogEntry>> since(String fromDay) async {
    final rows = await (await NotesDb.instance.db).query(
      'reminder_log',
      where: 'user_id = ? AND day >= ?',
      whereArgs: [Scope.uid, fromDay],
      orderBy: 'at ASC',
    );
    return [for (final r in rows) ?LogEntry.fromRow(r)];
  }

  @override
  Future<int> prune(DateTime now) async => (await NotesDb.instance.db).delete(
    'reminder_log',
    where: 'user_id = ? AND day < ?',
    whereArgs: [Scope.uid, localDay(now.subtract(reminderLogRetention))],
  );

  @override
  Future<void> clear() async => (await NotesDb.instance.db).delete(
    'reminder_log',
    where: 'user_id = ?',
    whereArgs: [Scope.uid],
  );
}
