/// ReminderRules (ADDENDUM V): a pure, clock-injected engine that turns the
/// app state into ReminderEvents.
///
/// Types: PREPARE, TIME TO GO, AT THE GYM, MEASUREMENTS (weigh-in, weekly
/// photo), GOAL at risk, STREAK at risk and (0.12.3) the evening DAILY LOG
/// nudge that lists only what is still missing today. Honours the master switch, quiet
/// hours, the daily cap, rest / sick / travel marks, a workout already done
/// or running today, being at the gym, "skip today", snoozes, the sent-log
/// (dedupe) and the back-off after 3 ignored days. See README.md.
///
/// 0.13.3 (ADDENDUM R2): with a [MotivationContext] in the input and
/// Reminders > Motivation on, the motivation family joins: the morning
/// message (a positive rest-day line on excused days), the afternoon
/// workout nudge (or a comeback after missed streak days), the evening
/// streak nudge and the milestone celebration, with texts from the message
/// bank; weigh-in / photo then use bank texts too. All reminders together
/// are capped at [MotivationSettings.maxPerDay] (4), the classic ones alone
/// keep [ReminderSettings.maxPerDay] (3).
library;

import '../day_marks.dart';
import '../gems/gem_config.dart' show GemConfig, gemName;
import '../streaks.dart';
import '../workout_model.dart';
import 'gym_time_model.dart';
import 'motivation.dart';
import 'presence.dart';
import 'reminder_models.dart';
import 'target_times.dart';
import 'time_math.dart';

/// One expected gym time on a day.
class ExpectedSlot {
  const ExpectedSlot(this.minutes, this.source);

  /// Minutes since midnight.
  final int minutes;

  /// 'target' | 'learned'.
  final String source;

  @override
  String toString() => 'ExpectedSlot($minutes, $source)';
}

/// The next time the user is expected at the gym.
class NextExpected {
  const NextExpected({
    required this.at,
    required this.usedMinutes,
    required this.used,
    this.targetMinutes,
    this.learnedMinutes,
    this.slotCount = 1,
  });

  /// Local time of the next expected start.
  final DateTime at;
  final int usedMinutes;

  /// 'target' | 'learned': which of the two [usedMinutes] is.
  final String used;
  final int? targetMinutes, learnedMinutes;

  /// 2 when target and learned differ by more than the limit.
  final int slotCount;
}

/// Everything the engine reads. Plain data: no I/O happens in the engine.
class ReminderInput {
  ReminderInput({
    required this.now,
    required this.settings,
    this.targets = TargetTimes.none,
    GymTimeModel? learned,
    this.workouts = const [],
    this.marks = const [],
    this.streakRules = const StreakRules(),
    this.weeklyGoal = 3,
    this.presence,
    this.log = const [],
    this.gymName,
    this.gymNames = const {},
    this.travelMinutes = 20,
    this.travelTrafficAware = false,
    this.weighInDays = const {},
    this.photoDays = const {},
    this.mealDays = const {},
    this.plannedDays = const {},
    this.motivation,
  }) : learned = learned ?? GymTimeModel.fromWorkouts(workouts, now: now);

  final DateTime now;
  final ReminderSettings settings;
  final TargetTimes targets;
  final GymTimeModel learned;
  final Iterable<Workout> workouts;
  final Iterable<DayMark> marks;
  final StreakRules streakRules;
  final int weeklyGoal;

  /// Null = presence unknown / off.
  final PresenceModel? presence;

  /// Sent / snoozed / skipped entries of the last days.
  final List<LogEntry> log;

  /// The gym the user is expected at (for texts), and every gym by id.
  final String? gymName;
  final Map<String, String> gymNames;

  /// Minutes to travel to the gym and whether that includes live traffic.
  final int? travelMinutes;
  final bool travelTrafficAware;

  /// Local days ("YYYY-MM-DD") with a logged weight / progress photo.
  final Set<String> weighInDays, photoDays;

  /// Local days with a food-diary entry (the last few weeks are enough).
  final Set<String> mealDays;

  /// Local days with a planned (not started) workout.
  final Set<String> plannedDays;

  /// The message bank, recent picks and gem balance (0.13.3). Null = no
  /// motivation reminders at all (and the classic texts everywhere).
  final MotivationContext? motivation;
}

/// What the evening DAILY LOG nudge can ask for.
enum MissingItem {
  weight('your weight', 'open_checkin_weight'),
  meal('a meal', 'open_diet_add'),
  workout('a workout', 'open_today');

  const MissingItem(this.words, this.action);

  /// Text in the notification ("Not logged yet: your weight, a meal").
  final String words;

  /// The deep link when this is the first missing item.
  final String action;
}

/// "your weight", "your weight and a meal", "your weight, a meal and a workout".
String missingWords(List<MissingItem> m) {
  final w = [for (final x in m) x.words];
  if (w.length <= 1) return w.join();
  return '${w.sublist(0, w.length - 1).join(', ')} and ${w.last}';
}

/// The food diary counts as "in use" when something was logged this many
/// days back (so a user who never logs food is not asked for meals).
const foodDiaryActiveDays = 30;

/// What the Reminders page says about one reminder of today.
enum TodayState {
  /// Still to come (or due now).
  planned,

  /// Already delivered.
  sent,

  /// Nothing to send: the thing was done (weight logged, nothing missing ...).
  done,

  /// Would fire but is held back (quiet hours, daily limit, too late ...).
  held,
}

class TodayLine {
  const TodayLine(this.type, this.label, this.reason, this.state, {this.at});
  final ReminderType type;

  /// "Weigh-in", "Daily check" ...
  final String label;

  /// "no weight yet today", "sent", "weight logged" ...
  final String reason;
  final TodayState state;
  final DateTime? at;

  /// "Weigh-in 07:30 - no weight yet today".
  String get text => at == null ? '$label - $reason' : '$label ${hhmm(at!)} - $reason';

  @override
  String toString() => 'TodayLine($text, ${state.name})';
}

/// Plain names of the reminder types (Reminders page, breadcrumbs).
String reminderLabel(ReminderType t) => switch (t) {
  ReminderType.prepare => 'Get ready',
  ReminderType.timeToGo => 'Time to go',
  ReminderType.atGym => 'At the gym',
  ReminderType.weighIn => 'Weigh-in',
  ReminderType.photo => 'Progress photo',
  ReminderType.dailyLog => 'Daily check',
  ReminderType.goal => 'Weekly goal',
  ReminderType.streakRisk => 'Streak',
  ReminderType.morningQuote => 'Morning message',
  ReminderType.workoutNudge => 'Workout nudge',
  ReminderType.comeback => 'Comeback',
  ReminderType.streakNudge => 'Streak nudge',
  ReminderType.milestone => 'Milestone',
};

String prepareKey(String day, int slot) => 'prepare:$day:$slot';
String timeToGoKey(String day, int slot) => 'ttg:$day:$slot';
String atGymKey(String gymId, DateTime arrival) =>
    'atgym:$gymId:${arrival.toUtc().millisecondsSinceEpoch ~/ 1000}';
String weighInKey(String day) => 'weighin:$day';
String photoKey(String day) => 'photo:$day';
String goalKey(String day) => 'goal:$day';
String streakKey(String day) => 'streak:$day';
String skipKey(String day) => 'skip:$day';
String dailyLogKey(String day) => 'dailylog:$day';
String morningKey(String day) => 'mot:quote:$day';
String nudgeKey(String day) => 'mot:nudge:$day';
String comebackKey(String day) => 'mot:comeback:$day';
String streakNudgeKey(String day) => 'mot:streak:$day';
String milestoneKey(String day, int streak) => 'mot:milestone:$day:$streak';

/// The minutes a nudge suggests ("{minutes} minutes").
const nudgeSuggestedMinutes = 20;

/// How late a reminder may still be delivered (a woken-up worker can be
/// minutes late; an hour-old "leave now" is useless).
Duration staleAfter(ReminderType t) => switch (t) {
  ReminderType.prepare => const Duration(minutes: 60),
  ReminderType.timeToGo => const Duration(minutes: 30),
  ReminderType.atGym => const Duration(minutes: 30),
  // A weigh-in still helps later in the day (0.12.3: it must fire today when
  // the phone woke late or the app was opened after the time).
  ReminderType.weighIn => const Duration(hours: 12),
  ReminderType.photo => const Duration(hours: 3),
  ReminderType.dailyLog => const Duration(hours: 2),
  ReminderType.goal || ReminderType.streakRisk => const Duration(hours: 2),
  ReminderType.morningQuote => const Duration(hours: 3),
  ReminderType.workoutNudge || ReminderType.comeback || ReminderType.streakNudge => const Duration(hours: 2),
  ReminderType.milestone => const Duration(hours: 3),
};

const _snoozeStale = Duration(minutes: 60);

class ReminderRules {
  ReminderRules(this.input) : now = input.now.toLocal(), today = localDay(input.now);

  final ReminderInput input;
  final DateTime now;
  final String today;

  ReminderSettings get _s => input.settings;
  late final MarkIndex _marks = MarkIndex(input.marks);
  late final Set<String> _sentKeys = {
    for (final e in input.log)
      if (e.status == LogStatus.sent) e.key,
  };

  // ---------------------------------------------------------------- state

  bool _workoutOn(String day) => input.workouts.any(
    (w) => !w.deleted && (w.isDone || w.isRunning) && w.date == day,
  );

  /// A workout is done or running on [day].
  bool workoutDoneOrRunning(String day) => _workoutOn(day);

  bool get _atGymNow => _s.presenceEnabled && (input.presence?.atGymNow() ?? false);

  /// True when the user is at a gym right now (presence on and detected).
  bool get atGymNow => _atGymNow;

  /// Days with a counted back-off: consecutive most recent days (before
  /// today) that got reminders and were ignored (no tap, no snooze, no skip,
  /// no workout).
  int get ignoredDays {
    final sent = <String>{}, responded = <String>{};
    for (final e in input.log) {
      if (e.day.compareTo(today) >= 0) continue;
      if (e.status == LogStatus.sent) {
        sent.add(e.day);
      } else {
        responded.add(e.day);
      }
    }
    final days = sent.toList()..sort((a, b) => b.compareTo(a));
    var n = 0;
    for (final d in days) {
      if (responded.contains(d) || _workoutOn(d)) break;
      n++;
    }
    return n;
  }

  /// After 3 ignored days: at most 1 reminder a day, and none on the day
  /// after a day that had one.
  bool get backedOff => ignoredDays >= 3;

  // ------------------------------------------------------ expected times

  /// The expected gym times of [day]: the target of its weekday if set, else
  /// the learned time; both (earlier first) when they differ by more than
  /// [ReminderSettings.differMin].
  List<ExpectedSlot> slotsFor(DateTime day) {
    final t = input.targets.forDate(day);
    final lt = input.learned.learnedFor(day);
    final l = lt != null && lt.samples >= _s.minLearnedSamples ? lt.minutes : null;
    if (t != null && l != null) {
      if (circularDiff(t, l).abs() > _s.differMin) {
        final both = [ExpectedSlot(t, 'target'), ExpectedSlot(l, 'learned')]
          ..sort((a, b) => a.minutes.compareTo(b.minutes));
        return both;
      }
      return [ExpectedSlot(t, 'target')];
    }
    if (t != null) return [ExpectedSlot(t, 'target')];
    if (l != null) return [ExpectedSlot(l, 'learned')];
    return const [];
  }

  /// The next expected start from [now], looking [horizonDays] ahead: skips
  /// rest / sick / travel days and today when a workout is done. A start
  /// less than 30 minutes ago still counts as "now".
  NextExpected? nextExpected({int horizonDays = 8}) {
    for (var i = 0; i <= horizonDays; i++) {
      final day = addDays(now, i);
      final ds = localDay(day);
      if (_blockedDay(day, ds, ReminderType.prepare)) continue;
      for (final slot in slotsFor(day)) {
        final at = atMinute(day, slot.minutes);
        if (at.isBefore(now.subtract(const Duration(minutes: 30)))) continue;
        final lt = input.learned.learnedFor(day);
        return NextExpected(
          at: at,
          usedMinutes: slot.minutes,
          used: slot.source,
          targetMinutes: input.targets.forDate(day),
          learnedMinutes: lt?.minutes,
          slotCount: slotsFor(day).length,
        );
      }
    }
    return null;
  }

  // ------------------------------------------------------- suppression

  /// Why workout nudges (and, for [ReminderType.atGym], at-gym) are silenced
  /// on [day] ([ds] is its date string), or false.
  bool _blockedDay(DateTime day, String ds, ReminderType type) {
    final kind = _marks.kindOn(ds);
    if (kind == markRest || kind == markSick || kind == markTravel) return true;
    final isToday = ds == today;
    if (isToday && _workoutOn(ds)) return true;
    if (type != ReminderType.atGym) {
      if (isToday && _atGymNow) return true;
      // The unmarked weekly rest day: only when nothing says the user trains then.
      final wd = day.weekday;
      if (input.streakRules.weeklyRestWeekday == wd &&
          !input.targets.hasOwn(wd) &&
          input.learned.weekdayTable[wd] == null) {
        return true;
      }
    }
    return false;
  }

  // ------------------------------------------------------- daily log

  /// Weight logged today (any workout check-in with a body weight).
  bool get weightLoggedToday => input.weighInDays.contains(today);

  /// Done this week (Monday first) and how many should be done by the end
  /// of today to keep pace with the weekly goal (floor of goal * weekday / 7).
  ({int done, int pace}) get weekPace {
    final monday = addDays(now, -(now.weekday - 1));
    final week = {for (var i = 0; i < 7; i++) localDay(addDays(monday, i))};
    final done = input.workouts.where((w) => !w.deleted && w.isDone && week.contains(w.date)).length;
    return (done: done, pace: input.weeklyGoal * now.weekday ~/ 7);
  }

  bool get _plannedToday =>
      input.plannedDays.contains(today) ||
      input.workouts.any((w) => !w.deleted && w.isPlanned && w.date == today);

  bool get _foodDiaryInUse {
    final from = localDay(addDays(now, -foodDiaryActiveDays));
    return input.mealDays.any((d) => d.compareTo(from) >= 0 && d.compareTo(today) <= 0);
  }

  /// What the evening DAILY LOG nudge would list right now: the weight (only
  /// with a daily weigh-in), a meal (only when the food diary is in use) and
  /// a workout (only when one was planned today or the weekly goal is behind,
  /// never on a rest / sick / travel day or the free weekly rest day).
  List<MissingItem> missingToday() {
    final out = <MissingItem>[];
    if (_s.weighIn == WeighInFrequency.daily && !weightLoggedToday) out.add(MissingItem.weight);
    if (_foodDiaryInUse && !input.mealDays.contains(today)) out.add(MissingItem.meal);
    final kind = _marks.kindOn(today);
    final offDay = kind == markRest || kind == markSick || kind == markTravel;
    if (!offDay && !_workoutOn(today)) {
      final restDay = input.streakRules.weeklyRestWeekday == now.weekday;
      final p = weekPace;
      if (_plannedToday || (!restDay && p.done < p.pace)) out.add(MissingItem.workout);
    }
    return out;
  }

  // ------------------------------------------------------- candidates

  String get _place
 => (input.gymName ?? '').trim().isEmpty ? 'the gym' : input.gymName!.trim();

  List<ReminderEvent> _candidates(DateTime day) {
    final ds = localDay(day);
    final isToday = ds == today;
    final out = <ReminderEvent>[];

    // PREPARE and TIME TO GO, one pair per expected slot.
    for (final slot in slotsFor(day)) {
      if (_blockedDay(day, ds, ReminderType.prepare)) break;
      final expected = atMinute(day, slot.minutes);
      final place = _place;
      if (_s.prepareEnabled) {
        final list = _s.checklist;
        out.add(
          ReminderEvent(
            key: prepareKey(ds, slot.minutes),
            type: ReminderType.prepare,
            at: expected.subtract(Duration(minutes: _s.prepareLeadMin)),
            title: 'Get ready for the gym',
            body:
                'Gym at ${hhmm(expected)}. ${list.isEmpty ? 'Time to get ready.' : 'Checklist: ${list.join(', ')}.'}',
            payload: {
              'checklist': list,
              'expected_min': slot.minutes,
              'slot_source': slot.source,
              'place': place,
              'action': 'open_app',
            },
          ),
        );
      }
      if (_s.timeToGoEnabled) {
        final travel = input.travelMinutes;
        final leaveBy = expected.subtract(Duration(minutes: travel ?? 0));
        final String body;
        if (travel == null || travel <= 0) {
          body = 'Time to head to $place for ${hhmm(expected)}.';
        } else {
          body =
              'Leave by ${hhmm(leaveBy)} to be at $place by ${hhmm(expected)} '
              '(about $travel min${input.travelTrafficAware ? ' with traffic' : ''})';
        }
        out.add(
          ReminderEvent(
            key: timeToGoKey(ds, slot.minutes),
            type: ReminderType.timeToGo,
            at: leaveBy.subtract(Duration(minutes: _s.leaveBufferMin)),
            title: 'Time to go',
            body: body,
            payload: {
              'expected_min': slot.minutes,
              'slot_source': slot.source,
              'leave_by': leaveBy.toUtc().toIso8601String(),
              'travel_min': travel,
              'traffic_aware': input.travelTrafficAware,
              'place': place,
              'action': 'start_workout',
            },
          ),
        );
      }
    }

    // AT THE GYM (today only: it follows what presence detects).
    final presence = input.presence;
    if (isToday && _s.atGymEnabled && _s.presenceEnabled && presence != null) {
      final v = presence.current();
      if (v != null && localDay(v.arrival) == ds && !_blockedDay(day, ds, ReminderType.atGym)) {
        final name = input.gymNames[v.gymId]?.trim();
        final place = name == null || name.isEmpty ? 'the gym' : name;
        out.add(
          ReminderEvent(
            key: atGymKey(v.gymId, v.arrival),
            type: ReminderType.atGym,
            at: v.arrival.toLocal(),
            title: 'At the gym',
            body: 'You are at $place: start your workout?',
            payload: {'gym_id': v.gymId, 'place': place, 'action': 'start_workout'},
          ),
        );
      }
    }

    // MEASUREMENTS.
    if (_s.weighIn == WeighInFrequency.daily ||
        (_s.weighIn == WeighInFrequency.weekly && day.weekday == _s.weighInWeekday)) {
      if (!input.weighInDays.contains(ds)) {
        out.add(
          _withBank(
            ReminderEvent(
              key: weighInKey(ds),
              type: ReminderType.weighIn,
              at: atMinute(day, _s.weighInMinutes),
              title: 'Weigh-in',
              body: 'Time to log your weight.',
              payload: const {'action': 'open_checkin_weight'},
            ),
            catWeighIn,
            ds,
          ),
        );
      }
    }
    if (_s.photoEnabled && day.weekday == _s.photoWeekday) {
      final monday = addDays(day, -(day.weekday - 1));
      final week = {for (var i = 0; i < 7; i++) localDay(addDays(monday, i))};
      if (input.photoDays.intersection(week).isEmpty) {
        out.add(
          _withBank(
            ReminderEvent(
              key: photoKey(ds),
              type: ReminderType.photo,
              at: atMinute(day, _s.photoMinutes),
              title: 'Progress photo',
              body: 'Take this week\'s progress photo.',
              payload: const {'action': 'open_checkin_photo'},
            ),
            catPhoto,
            ds,
          ),
        );
      }
    }

    // DAILY LOG (today only: it lists what is still missing right now).
    if (isToday && _s.dailyLogEnabled) {
      final missing = missingToday();
      if (missing.isNotEmpty) {
        out.add(
          ReminderEvent(
            key: dailyLogKey(ds),
            type: ReminderType.dailyLog,
            at: atMinute(day, _s.dailyLogMinutes),
            title: 'Still to log today',
            body: 'Not logged yet: ${missingWords(missing)}.',
            payload: {
              'missing': [for (final m in missing) m.name],
              'action': missing.first.action,
            },
          ),
        );
      }
    }

    // GOAL and STREAK AT RISK (today only: they depend on what happens).
    if (isToday && !_blockedDay(day, ds, ReminderType.goal)) {
      if (_s.goalEnabled) {
        final goal = input.weeklyGoal;
        final monday = addDays(day, -(day.weekday - 1));
        final week = {for (var i = 0; i < 7; i++) localDay(addDays(monday, i))};
        final done = input.workouts
            .where((w) => !w.deleted && w.isDone && week.contains(w.date))
            .length;
        final remaining = goal - done;
        final daysLeft = 8 - day.weekday; // today included
        if (remaining > 0 && daysLeft - remaining <= 1) {
          out.add(
            ReminderEvent(
              key: goalKey(ds),
              type: ReminderType.goal,
              at: atMinute(day, _s.goalMinutes),
              title: 'Weekly goal at risk',
              body: '$done of $goal workouts this week, $daysLeft day${daysLeft == 1 ? '' : 's'} left',
              payload: {'done': done, 'goal': goal, 'days_left': daysLeft, 'action': 'start_workout'},
            ),
          );
        }
      }
      // The motivation streak nudge (19:30, any streak) replaces it.
      if (_s.streakEnabled && !(_motOn && _m.streakEnabled)) {
        final p = streakPreview(input.workouts, input.streakRules, today: now, marks: input.marks);
        if (p.current >= 2 && p.offDaysLeft <= 1) {
          out.add(
            ReminderEvent(
              key: streakKey(ds),
              type: ReminderType.streakRisk,
              at: atMinute(day, _s.streakMinutes),
              title: 'Streak at risk',
              body:
                  'A workout today keeps your ${p.current}-day streak; '
                  'rest days left ${(p.restPerMonth - p.restUsedThisMonth).clamp(0, 99)}/${p.restPerMonth}',
              payload: {
                'streak': p.current,
                'rest_left': (p.restPerMonth - p.restUsedThisMonth).clamp(0, 99),
                'rest_total': p.restPerMonth,
                'action': 'start_workout',
              },
            ),
          );
        }
      }
    }
    if (_motOn) out.addAll(_motivationCandidates(day, ds, isToday));
    return out;
  }

  // ---------------------------------------------------------- motivation

  bool get _motOn => input.motivation != null && _s.motivation.enabled;
  MotivationSettings get _m => _s.motivation;

  /// Motivation reminders are in play (bank loaded and switched on).
  bool get motivationOn => _motOn;

  late final StreakPreview _streak = streakPreview(
    input.workouts,
    input.streakRules,
    today: now,
    marks: input.marks,
  );

  late final Set<String> _streakDays = {
    for (final w in input.workouts)
      if (streakSession(w, input.streakRules)) w.date,
  };

  /// The current streak (today included once it counts).
  int get currentStreak => _streak.current;

  /// Consecutive missed streak days right before today (rest and excused
  /// days are skipped, not counted); 0 when yesterday counted or there is
  /// no workout history at all.
  int get missedDays {
    if (_streakDays.isEmpty) return 0;
    var n = 0;
    for (var i = 1; i <= 60; i++) {
      final ds = localDay(addDays(now, -i));
      if (_streakDays.contains(ds)) break;
      final kind = _streak.offKinds[ds];
      if (kind == null) break; // before the first streak day
      if (kind == OffKind.missed) n++;
    }
    return n;
  }

  /// An excused / rest day (marked, or the free weekly rest day nobody
  /// trains on): no nagging, a positive message at most.
  bool _restLike(DateTime day, String ds) {
    final kind = _marks.kindOn(ds);
    if (kind == markRest || kind == markSick || kind == markTravel) return true;
    final wd = day.weekday;
    return input.streakRules.weeklyRestWeekday == wd &&
        !input.targets.hasOwn(wd) &&
        input.learned.weekdayTable[wd] == null &&
        !input.plannedDays.contains(ds);
  }

  Map<String, String> _values(int? slotMinutes) {
    final ctx = input.motivation!;
    final missed = missedDays;
    return {
      if (_streak.current >= 1) 'streak': '${_streak.current}',
      if (ctx.gems != null && ctx.gems! > 0) 'gems': '${ctx.gems}',
      if (missed >= 1) 'days': '$missed',
      'minutes': '$nudgeSuggestedMinutes',
      if (slotMinutes != null) 'time': minutesText(slotMinutes),
    };
  }

  String get _gemSessionLine => '+${GemConfig.workout} $gemName for today\'s session';

  /// A bank message as a reminder; null when the category has nothing usable.
  ReminderEvent? _bankEvent({
    required ReminderType type,
    required String key,
    required DateTime at,
    required String category,
    required String ds,
    required String action,
    int? slotMinutes,
    String? gemLine,
    bool buttons = true,
  }) {
    final ctx = input.motivation!;
    final values = _values(slotMinutes);
    final msg = pickMessage(
      ctx.bank,
      category,
      style: _m.style,
      recent: ctx.recent,
      seed: ctx.seed,
      day: dayNumber(ds),
      values: values,
    );
    if (msg == null) return null;
    return ReminderEvent(
      key: key,
      type: type,
      at: at,
      title: fillPlaceholders(msg.title, values),
      body: fillPlaceholders(msg.body, values),
      payload: {
        'action': action,
        'msg_id': msg.id,
        'category': category,
        'nudge': {
          'theme': msg.theme.name,
          'emoji': msg.emoji,
          'cta': msg.cta,
          'msg_id': msg.id,
          'category': category,
          if (_m.gemsEnabled && gemLine != null) 'gem_line': gemLine,
          if (msg.source != null) 'source': msg.source,
          'buttons': buttons,
        },
      },
    );
  }

  /// [e] with a bank text (weigh-in / photo) when motivation is on.
  ReminderEvent _withBank(ReminderEvent e, String category, String ds) {
    if (!_motOn) return e;
    return _bankEvent(
          type: e.type,
          key: e.key,
          at: e.at,
          category: category,
          ds: ds,
          action: e.payload['action'] as String? ?? 'open_app',
          buttons: false,
        ) ??
        e;
  }

  /// Is a workout expected on [day]? Planned, a usual / target time, or
  /// (today) the week behind the goal's pace.
  bool _expected(DateTime day, String ds, bool isToday) {
    if (input.plannedDays.contains(ds)) return true;
    if (input.workouts.any((w) => !w.deleted && w.isPlanned && w.date == ds)) return true;
    if (slotsFor(day).isNotEmpty) return true;
    if (isToday) {
      final p = weekPace;
      return p.done < p.pace;
    }
    return false;
  }

  List<ReminderEvent> _motivationCandidates(DateTime day, String ds, bool isToday) {
    final out = <ReminderEvent>[];
    final ctx = input.motivation!;
    final rest = _restLike(day, ds);
    final slots = slotsFor(day);
    final slot = slots.isEmpty ? null : slots.first.minutes;

    // MORNING: a quote, or a kind rest-day line on an excused day.
    if (_m.morningEnabled) {
      final e = _bankEvent(
        type: ReminderType.morningQuote,
        key: morningKey(ds),
        at: atMinute(day, _m.morningMinutes),
        category: rest ? catRestDay : catMorningQuote,
        ds: ds,
        action: 'open_app',
        slotMinutes: slot,
        buttons: !rest,
      );
      if (e != null) out.add(e);
    }
    // Nothing that nags on a rest-like day, after / during a workout, at the gym.
    final blocked = rest || _blockedDay(day, ds, ReminderType.workoutNudge);

    // AFTERNOON: a comeback after missed streak days (today), else the nudge.
    final missed = isToday ? missedDays : 0;
    if (!blocked) {
      if (isToday && missed >= 1 && _m.comebackEnabled) {
        final e = _bankEvent(
          type: ReminderType.comeback,
          key: comebackKey(ds),
          at: atMinute(day, slot ?? _m.nudgeMinutes),
          category: comebackCategory(missed),
          ds: ds,
          action: 'start_workout',
          slotMinutes: slot,
          gemLine: _gemSessionLine,
        );
        if (e != null) out.add(e);
      } else if (_m.nudgeEnabled && _expected(day, ds, isToday)) {
        final weekend = day.weekday == DateTime.saturday || day.weekday == DateTime.sunday;
        final gems = ctx.gems;
        final gemDay = _m.gemsEnabled && gems != null && gems > 0 && dayNumber(ds) % 3 == 0;
        final e = _bankEvent(
          type: ReminderType.workoutNudge,
          key: nudgeKey(ds),
          at: atMinute(day, _m.nudgeMinutes),
          category: weekend ? catWeekend : (gemDay ? catGems : catNoWorkout),
          ds: ds,
          action: 'start_workout',
          slotMinutes: slot,
          gemLine: _gemSessionLine,
        );
        if (e != null) out.add(e);
      }
    }

    // EVENING streak nudge (today: it depends on what happens).
    if (isToday && !blocked && _m.streakEnabled && _streak.current >= 1 && !_workoutOn(ds)) {
      final e = _bankEvent(
        type: ReminderType.streakNudge,
        key: streakNudgeKey(ds),
        at: atMinute(day, _m.streakMinutes),
        category: catStreakRisk,
        ds: ds,
        action: 'start_workout',
        slotMinutes: slot,
        gemLine: _gemSessionLine,
      );
      if (e != null) out.add(e);
    }

    // MILESTONE right after the session that reached it (today only).
    if (isToday && _m.milestoneEnabled && _streakDays.contains(ds) && streakMilestones.contains(_streak.current)) {
      DateTime? end;
      for (final w in input.workouts) {
        if (w.date != ds || !streakSession(w, input.streakRules)) continue;
        final t = parseIso(w.endAt)?.toLocal();
        if (t != null && (end == null || t.isAfter(end))) end = t;
      }
      final gems = ctx.gems;
      final e = _bankEvent(
        type: ReminderType.milestone,
        key: milestoneKey(ds, _streak.current),
        at: end ?? now,
        category: catMilestone,
        ds: ds,
        action: 'open_app',
        gemLine: gems != null && gems > 0 ? '$gems $gemName collected' : null,
        buttons: false,
      );
      if (e != null) out.add(e);
    }
    return out;
  }

  /// Moves [e] out of quiet hours; null = dropped. A morning quiet period
  /// moves it to its end (not past the expected time for pre-gym reminders);
  /// a night one drops it.
  ReminderEvent? _quiet(ReminderEvent e) {
    final m = minuteOfDay(e.at);
    if (!_s.inQuiet(m)) return e;
    // At the gym and a milestone are "now or never" (a celebration never
    // wakes anyone: it is simply not sent inside quiet hours).
    if (e.type == ReminderType.atGym || e.type == ReminderType.milestone) return null;
    // Distance forward to the end of the quiet period.
    final wait = (_s.quietEndMin - m) % minutesPerDay;
    final moved = e.at.add(Duration(minutes: wait));
    if (localDay(moved) != e.day) return null; // the quiet period runs into tomorrow
    if (_s.inQuiet(minuteOfDay(moved))) return null;
    if (e.type == ReminderType.prepare || e.type == ReminderType.timeToGo) {
      final expected = e.payload['expected_min'] as int?;
      if (expected != null && !moved.isBefore(atMinute(e.at, expected))) return null;
    }
    return e.copyWith(at: moved);
  }

  // ----------------------------------------------------------------- plan

  /// The reminders still to send on [day] (today or later), after every
  /// rule, in time order. Already sent ones are not included; they count
  /// towards the daily cap.
  List<ReminderEvent> plan(DateTime day) => _planDetail(day).kept;

  /// [plan] with what was held back and why (Reminders page "today").
  ({List<ReminderEvent> kept, Map<String, String> held, String? dayReason}) _planDetail(DateTime day) {
    const none = <ReminderEvent>[];
    if (!_s.enabled) return (kept: none, held: const {}, dayReason: 'reminders are off');
    final ds = localDay(day);
    if (ds.compareTo(today) < 0) return (kept: none, held: const {}, dayReason: null);
    final isToday = ds == today;
    if (input.log.any((e) => e.status == LogStatus.skipped && e.day == ds)) {
      return (kept: none, held: const {}, dayReason: 'skipped today');
    }
    final backoff = backedOff;
    if (backoff && isToday) {
      final yesterday = localDay(addDays(day, -1));
      if (input.log.any((e) => e.status == LogStatus.sent && e.day == yesterday)) {
        return (kept: none, held: const {}, dayReason: 'resting after ignored days');
      }
    }
    final held = <String, String>{};

    // Snoozed reminders come back at their snooze time (the last snooze wins).
    final base = <ReminderEvent>[];
    for (final c in _candidates(day)) {
      final snoozes = input.log.where((e) => e.status == LogStatus.snoozed && e.key == c.key).toList()
        ..sort((a, b) => a.at.compareTo(b.at));
      if (snoozes.isEmpty) {
        base.add(c);
      } else if (snoozes.last.until != null) {
        base.add(
          c.copyWith(key: '${c.key}~s${snoozes.length}', at: snoozes.last.until!.toLocal(), snoozed: true),
        );
      }
    }

    // While at the gym only the at-gym reminder may speak.
    if (isToday && _atGymNow) {
      for (final e in base) {
        if (e.type != ReminderType.atGym) held[e.key] = 'you are at the gym';
      }
      base.removeWhere((e) => e.type != ReminderType.atGym);
    }
    final quiet = <ReminderEvent>[];
    for (final e in base) {
      final q = _quiet(e);
      if (q == null) {
        held[e.key] = 'in quiet hours';
      } else {
        quiet.add(q);
      }
    }
    // Caps: the classic reminders keep their own (3); with motivation on,
    // all reminders together get the motivation cap (4). Back-off: 1.
    var sentAll = 0, sentClassic = 0;
    for (final e in input.log) {
      if (e.status != LogStatus.sent || e.day != ds) continue;
      sentAll++;
      final t = ReminderType.parse(e.type) ?? _typeOfKey(e.key.split('~s').first);
      if (!(t?.isMotivation ?? false)) sentClassic++;
    }
    final classicCap = backoff && _s.maxPerDay > 1 ? 1 : _s.maxPerDay;
    final mot = _motOn ? _m.maxPerDay : _s.maxPerDay;
    final totalCap = backoff ? 1 : (mot > _s.maxPerDay ? mot : _s.maxPerDay);
    final pending = <ReminderEvent>[];
    for (final e in quiet) {
      if (_sentKeys.contains(e.key)) continue;
      // A missed, stale reminder can never be sent: it must not use a slot.
      if (now.difference(e.at) > (e.snoozed ? _snoozeStale : staleAfter(e.type))) {
        held[e.key] = 'too late now';
        continue;
      }
      pending.add(e);
    }
    pending.sort((a, b) {
      final c = b.type.priority.compareTo(a.type.priority);
      return c != 0 ? c : a.at.compareTo(b.at);
    });
    final kept = <ReminderEvent>[];
    var all = sentAll, classic = sentClassic;
    for (final e in pending) {
      final isMot = e.type.isMotivation;
      if (all >= totalCap) {
        held[e.key] = 'over the limit of $totalCap a day';
      } else if (!isMot && classic >= classicCap) {
        held[e.key] = 'over the limit of $classicCap a day';
      } else {
        kept.add(e);
        all++;
        if (!isMot) classic++;
      }
    }
    kept.sort((a, b) => a.at.compareTo(b.at));
    return (kept: kept, held: held, dayReason: null);
  }

  /// Plainly, what fires today and why (Reminders page): every reminder
  /// already sent, every one still to come, the ones held back (quiet hours,
  /// daily limit ...) and the weigh-in / daily check that have nothing to
  /// ask for. Empty when reminders are off; one line when the day is skipped.
  List<TodayLine> todayOverview() {
    if (!_s.enabled) return const [];
    final d = _planDetail(now);
    final out = <TodayLine>[];
    final reason = d.dayReason;
    if (reason != null) {
      out.add(TodayLine(ReminderType.prepare, 'Today', reason, TodayState.held));
    }
    // Sent today (snooze re-deliveries share their reminder's line).
    final sentKeys = <String>{};
    for (final e in input.log) {
      if (e.status != LogStatus.sent || e.day != today) continue;
      final base = e.key.split('~s').first;
      final t = ReminderType.parse(e.type) ?? _typeOfKey(base);
      if (t == null || !sentKeys.add(base)) continue;
      out.add(TodayLine(t, reminderLabel(t), 'sent', TodayState.sent, at: e.at.toLocal()));
    }
    String why(ReminderEvent e) {
      switch (e.type) {
        case ReminderType.weighIn:
          return 'no weight yet today';
        case ReminderType.dailyLog:
          final names = (e.payload['missing'] as List?) ?? const [];
          final items = [
            for (final m in MissingItem.values)
              if (names.contains(m.name)) m,
          ];
          return 'missing ${missingWords(items)}';
        case ReminderType.prepare:
          return 'gym at ${minutesText(e.payload['expected_min'] as int? ?? 0)}';
        case ReminderType.timeToGo:
          return 'to be there at ${minutesText(e.payload['expected_min'] as int? ?? 0)}';
        case ReminderType.photo:
          return 'no photo this week';
        case ReminderType.atGym:
          return 'you arrived';
        case ReminderType.goal || ReminderType.streakRisk:
          return e.body;
        case ReminderType.morningQuote:
          return e.payload['category'] == catRestDay ? 'a kind rest-day note' : 'a morning message';
        case ReminderType.workoutNudge:
          return 'no workout yet today';
        case ReminderType.comeback:
          return 'back after ${missedDays == 1 ? 'a missed day' : '$missedDays missed days'}';
        case ReminderType.streakNudge:
          return 'your $currentStreak-day streak is not saved yet';
        case ReminderType.milestone:
          return '$currentStreak-day streak';
      }
    }

    if (reason == null) {
      for (final e in d.kept) {
        final dueNow = !e.at.isAfter(now);
        out.add(
          TodayLine(e.type, reminderLabel(e.type), dueNow ? '${why(e)} (due now)' : why(e), TodayState.planned, at: e.at),
        );
      }
      for (final e in _candidates(now)) {
        final h = d.held[e.key];
        if (h == null || sentKeys.contains(e.key)) continue;
        out.add(TodayLine(e.type, reminderLabel(e.type), h, TodayState.held, at: e.at));
      }
    }
    // Nothing to ask for.
    final weighToday = _s.weighIn == WeighInFrequency.daily ||
        (_s.weighIn == WeighInFrequency.weekly && now.weekday == _s.weighInWeekday);
    if (weighToday && weightLoggedToday && !sentKeys.contains(weighInKey(today))) {
      out.add(
        TodayLine(
          ReminderType.weighIn,
          'Weigh-in',
          'weight logged today, nothing to send',
          TodayState.done,
          at: atMinute(now, _s.weighInMinutes),
        ),
      );
    }
    if (_s.dailyLogEnabled && missingToday().isEmpty && !sentKeys.contains(dailyLogKey(today))) {
      out.add(
        TodayLine(
          ReminderType.dailyLog,
          'Daily check',
          'nothing missing so far, nothing to send',
          TodayState.done,
          at: atMinute(now, _s.dailyLogMinutes),
        ),
      );
    }
    out.sort((a, b) {
      final x = a.at, y = b.at;
      if (x == null || y == null) return x == null ? (y == null ? 0 : -1) : 1;
      return x.compareTo(y);
    });
    return out;
  }

  static ReminderType? _typeOfKey(String key) => switch (key.startsWith('mot:') ? key.split(':').take(2).join(':') : key.split(':').first) {
    'mot:quote' => ReminderType.morningQuote,
    'mot:nudge' => ReminderType.workoutNudge,
    'mot:comeback' => ReminderType.comeback,
    'mot:streak' => ReminderType.streakNudge,
    'mot:milestone' => ReminderType.milestone,
    'prepare' => ReminderType.prepare,
    'ttg' => ReminderType.timeToGo,
    'atgym' => ReminderType.atGym,
    'weighin' => ReminderType.weighIn,
    'photo' => ReminderType.photo,
    'dailylog' => ReminderType.dailyLog,
    'goal' => ReminderType.goal,
    'streak' => ReminderType.streakRisk,
    _ => null,
  };

  /// Keys of today's reminders whose reason is gone (weight logged, nothing
  /// missing any more): an already shown notification should be removed.
  List<String> resolvedToday() => [
    if (weightLoggedToday) weighInKey(today),
    if (missingToday().isEmpty) dailyLogKey(today),
  ];

  // ------------------------------------------------------------ due / next

  /// Reminders due now: planned for today, at or before [now] and not too
  /// stale to still be useful (see [staleAfter]).
  List<ReminderEvent> due() {
    // Never deliver inside quiet hours (a late tick must not wake anyone).
    if (_s.inQuiet(minuteOfDay(now))) return const [];
    final events = plan(now);

    final out = <ReminderEvent>[];
    for (final e in events) {
      if (e.at.isAfter(now)) continue;
      final age = now.difference(e.at);
      if (age > (e.snoozed ? _snoozeStale : staleAfter(e.type))) continue;
      if (e.type == ReminderType.prepare) {
        // "Get ready" is moot once it is time to go for the same slot.
        final slot = e.payload['expected_min'] as int;
        final ttg = events.any(
              (x) => x.key == timeToGoKey(e.day, slot) && !x.at.isAfter(now),
            ) ||
            _sentKeys.contains(timeToGoKey(e.day, slot));
        if (ttg) continue;
      }
      out.add(e);
    }
    out.sort((a, b) {
      final c = b.type.priority.compareTo(a.type.priority);
      return c != 0 ? c : a.at.compareTo(b.at);
    });
    return out;
  }

  /// Planned reminders from today for [days] days (today's still-pending
  /// ones included), in time order. Goal / streak / at-gym reminders are only
  /// planned for today: they depend on what happens.
  List<ReminderEvent> upcoming({int days = 14}) {
    final out = <ReminderEvent>[];
    for (var i = 0; i < days; i++) {
      out.addAll(plan(addDays(now, i)));
    }
    return out;
  }

  /// The earliest planned reminder strictly after [now]: when to wake up next.
  DateTime? nextDueAt({int days = 14}) {
    DateTime? best;
    for (final e in upcoming(days: days)) {
      if (e.at.isAfter(now) && (best == null || e.at.isBefore(best))) best = e.at;
    }
    return best;
  }
}
