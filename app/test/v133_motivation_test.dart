// 0.13.3 (ADDENDUM R2): Duolingo-style motivation notifications.
//  - the message bank lint (counts, ids, lengths, placeholders, content
//    rules, classic sources),
//  - theme colours (contrast, Kotlin mirror),
//  - the seeded, non-repeating pick (tones, fallback, escalation),
//  - scheduling in ReminderRules (every type's conditions, quiet hours,
//    caps, excused days, milestone, running / done workout),
//  - the settings migration,
//  - the hub (notification spec, tick + history, Later = 2 h, milestone at
//    once, Preview) and the Reminders > Motivation screen.
// Native code is faked (test_support.dart); no test reads the wall clock.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/day_marks.dart';
import 'package:gymbuddy/gems/gem_config.dart';
import 'package:gymbuddy/native/native.dart';
import 'package:gymbuddy/reminders/motivation.dart';
import 'package:gymbuddy/reminders/presence.dart';
import 'package:gymbuddy/reminders/reminder_models.dart';
import 'package:gymbuddy/reminders/reminder_rules.dart';
import 'package:gymbuddy/reminders/reminder_scheduler.dart';
import 'package:gymbuddy/reminders/tick_log.dart';
import 'package:gymbuddy/reminders_ui/motivation_screen.dart';
import 'package:gymbuddy/reminders_ui/reminder_hub.dart';
import 'package:gymbuddy/reminders_ui/reminders_screen.dart';
import 'package:gymbuddy/workout_model.dart';

import 'reminder_fakes.dart';

final bankJson = File('assets/reminders/messages.json').readAsStringSync();
final bank = MessageBank.parse(bankJson);

/// Thursday 8 October 2026.
DateTime at(int h, [int m = 0, int day = 8]) => DateTime(2026, 10, day, h, m);
const today = '2026-10-08';

/// Defaults with the classic reminders that would crowd the tests switched off.
const quietClassics = ReminderSettings(
  weighIn: WeighInFrequency.off,
  dailyLogEnabled: false,
  goalEnabled: false,
  prepareEnabled: false,
  timeToGoEnabled: false,
);

ReminderInput mk(
  DateTime now, {
  ReminderSettings s = quietClassics,
  List<Workout> workouts = const [],
  List<DayMark> marks = const [],
  List<LogEntry> log = const [],
  Set<String> planned = const {},
  Set<String> weighIn = const {},
  List<String> recent = const [],
  int? gems,
  bool motivation = true,
}) => ReminderInput(
  now: now,
  settings: s,
  workouts: workouts,
  marks: marks,
  log: log,
  presence: PresenceModel(const [], now: now),
  plannedDays: planned,
  weighInDays: weighIn,
  motivation: motivation ? MotivationContext(bank: bank, recent: recent, gems: gems, seed: 42) : null,
);

List<ReminderEvent> planToday(ReminderInput i) => ReminderRules(i).plan(i.now);

ReminderEvent? ofType(List<ReminderEvent> l, ReminderType t) {
  for (final e in l) {
    if (e.type == t) return e;
  }
  return null;
}

/// A streak day at 18:00 on 2026-10-[day] (60 min, at the gym).
Workout gymDay(int day, {int month = 10, int hour = 18}) => doneAt(DateTime(2026, month, day, hour));

const banned = [
  'fat', 'fatty', 'lazy', 'laziness', 'ugly', 'loser', 'losers', 'pathetic', 'stupid', 'idiot', 'dumb',
  'shame', 'ashamed', 'disgusting', 'gross', 'obese', 'skinny', 'chubby', 'worthless', 'failure', 'failed',
  'weak', 'die', 'dying', 'death', 'dead', 'disease', 'illness', 'heart attack', 'diabetes', 'cancer', 'cure',
  'burn fat', 'calories', 'weight loss', 'lose weight', 'beach body', 'bikini body', 'belly', 'thighs',
  'damn', 'hell', 'crap', 'sucks', 'kill', 'hate', 'guilty', 'bitch', 'shit', 'fuck', 'ass', 'diet',
];

const classicAuthors = [
  'Marcus Aurelius', 'Seneca', 'Aristotle', 'Confucius', 'Lao Tzu', 'Ralph Waldo Emerson', 'Henry David Thoreau', 'Epictetus',
];

/// Worst-case placeholder values for the length limits.
const longValues = {'streak': '100', 'gems': '9999', 'days': '30', 'minutes': '20', 'time': '18:30'};

void main() {
  // ------------------------------------------------------------ bank lint

  group('message bank lint', () {
    final raw = (jsonDecode(bankJson) as Map)['messages'] as List;

    test('parses every entry, >= 200 messages, unique ids', () {
      expect(bank.messages.length, raw.length, reason: 'an entry failed to parse');
      expect(bank.messages.length, greaterThanOrEqualTo(200));
      final ids = [for (final m in bank.messages) m.id];
      expect(ids.toSet().length, ids.length, reason: 'duplicate ids');
      for (final id in ids) {
        expect(RegExp(r'^[a-z0-9_]{3,24}$').hasMatch(id), isTrue, reason: id);
      }
    });

    test('every category has >= 12 variants; only known categories / tones / themes', () {
      for (final c in motivationCategories.keys) {
        expect(bank.inCategory(c).length, greaterThanOrEqualTo(12), reason: c);
      }
      for (final r in raw.cast<Map>()) {
        expect(motivationCategories.keys, contains(r['category']), reason: '${r['id']}');
        expect(['cheeky', 'gentle', 'quote'], contains(r['tone']), reason: '${r['id']}');
        expect(NudgeTheme.values.map((t) => t.name), contains(r['theme']), reason: '${r['id']}');
        expect((r['emoji'] as String).isNotEmpty, isTrue, reason: '${r['id']} emoji');
        expect((r['cta'] as String).length, inInclusiveRange(1, 16), reason: '${r['id']} cta');
      }
    });

    test('length limits with the longest placeholder values', () {
      for (final m in bank.messages) {
        expect(fillPlaceholders(m.title, longValues).length, lessThanOrEqualTo(40), reason: '${m.id} title');
        expect(fillPlaceholders(m.body, longValues).length, lessThanOrEqualTo(110), reason: '${m.id} body');
        expect(m.body.trim().isNotEmpty && m.title.trim().isNotEmpty, isTrue, reason: m.id);
      }
    });

    test('every placeholder is resolvable; streak texts carry {streak}', () {
      for (final m in bank.messages) {
        expect(motivationPlaceholders.containsAll(m.placeholders), isTrue, reason: '${m.id}: ${m.placeholders}');
        expect(placeholdersIn(fillPlaceholders('${m.title} ${m.body}', longValues)), isEmpty, reason: m.id);
        // No stray braces after filling.
        expect(fillPlaceholders('${m.title}${m.body}', longValues).contains(RegExp(r'[{}]')), isFalse, reason: m.id);
      }
      for (final c in [catStreakRisk, catMilestone]) {
        for (final m in bank.inCategory(c)) {
          expect(m.placeholders, contains('streak'), reason: m.id);
        }
      }
      // {days} only where a count of missed days exists.
      for (final m in bank.messages) {
        if (m.placeholders.contains('days')) {
          expect([catComeback2, catComeback3, catWelcomeBack], contains(m.category), reason: m.id);
        }
        if (m.placeholders.contains('gems')) expect(m.category, catGems, reason: m.id);
      }
    });

    test('content rules: no banned words (insults, body shaming, health fear, profanity)', () {
      for (final m in bank.messages) {
        final text = '${m.title} ${m.body} ${m.cta}'.toLowerCase();
        for (final w in banned) {
          expect(RegExp('\\b${RegExp.escape(w)}\\b').hasMatch(text), isFalse, reason: '${m.id} uses "$w"');
        }
        expect(text.contains('!!'), isFalse, reason: '${m.id} shouting');
      }
    });

    test('classics: only quotes, only the allowed public-domain authors, with a source; limited', () {
      final classics = [
        for (final m in bank.messages)
          if (m.isClassic) m,
      ];
      expect(classics.length, inInclusiveRange(8, 16));
      for (final m in classics) {
        expect(m.tone, MotivationTone.quote, reason: m.id);
        expect(m.category, catMorningQuote, reason: m.id);
        expect(classicAuthors.any((a) => m.title == a && m.source!.startsWith(a)), isTrue, reason: m.id);
        // A public-domain translation or a work published before 1927.
        final year = RegExp(r'\((\d{4})\)').firstMatch(m.source!);
        expect(year, isNotNull, reason: '${m.id}: ${m.source}');
        expect(int.parse(year!.group(1)!), lessThan(1927), reason: m.id);
      }
      // The rest are original lines (no attribution).
      final originals = bank.messages.where((m) => !m.isClassic).length;
      expect(originals, greaterThan(classics.length * 10));
    });

    test('the morning pool is large enough to never repeat within 14 sends', () {
      for (final st in MotivationStyle.values) {
        final pool = bank.inCategory(catMorningQuote).where((m) => st.tonesFor(catMorningQuote).contains(m.tone));
        expect(pool.length, greaterThanOrEqualTo(recentMessageLimit + 1), reason: st.name);
      }
    });
  });

  // ------------------------------------------------------------- themes

  group('themes', () {
    test('white text on both gradient stops >= 4.5:1', () {
      for (final t in NudgeTheme.values) {
        expect(contrastRatio(0xFFFFFFFF, t.start), greaterThanOrEqualTo(4.5), reason: '${t.name} start');
        expect(contrastRatio(0xFFFFFFFF, t.end), greaterThanOrEqualTo(4.5), reason: '${t.name} end');
      }
      // The gem pill: pink text on white.
      expect(contrastRatio(0xFFAD1457, 0xFFFFFFFF), greaterThanOrEqualTo(4.5));
    });

    test('the Kotlin colours mirror NudgeTheme', () {
      final xml = File('android/app/src/main/res/values/nudge_colors.xml').readAsStringSync();
      String hex(int c) => '#${c.toRadixString(16).toUpperCase().padLeft(8, '0')}';
      for (final t in NudgeTheme.values) {
        expect(xml, contains('<color name="nudge_${t.name}_start">${hex(t.start)}</color>'));
        expect(xml, contains('<color name="nudge_${t.name}_end">${hex(t.end)}</color>'));
        expect(xml, contains('<color name="nudge_${t.name}_accent">${hex(t.accent)}</color>'));
        expect(File('android/app/src/main/res/drawable/nudge_bg_${t.name}.xml').existsSync(), isTrue);
      }
    });
  });

  // ---------------------------------------------------------------- pick

  group('pick', () {
    const v = {'streak': '9', 'minutes': '20', 'time': '18:30', 'days': '2', 'gems': '40'};

    test('deterministic for the same seed and day; differs across days', () {
      final a = pickMessage(bank, catNoWorkout, style: MotivationStyle.cheeky, seed: 1, day: 100, values: v);
      final b = pickMessage(bank, catNoWorkout, style: MotivationStyle.cheeky, seed: 1, day: 100, values: v);
      expect(a!.id, b!.id);
      final days = {for (var d = 100; d < 110; d++) pickMessage(bank, catNoWorkout, style: MotivationStyle.cheeky, seed: 1, day: d, values: v)!.id};
      expect(days.length, greaterThan(5));
    });

    test('tone follows the style; Quotes only falls back to gentle where a category has no quotes', () {
      for (var d = 0; d < 20; d++) {
        expect(pickMessage(bank, catStreakRisk, style: MotivationStyle.cheeky, day: d, values: v)!.tone, MotivationTone.cheeky);
        expect(pickMessage(bank, catStreakRisk, style: MotivationStyle.gentle, day: d, values: v)!.tone, MotivationTone.gentle);
        expect(pickMessage(bank, catStreakRisk, style: MotivationStyle.quotes, day: d, values: v)!.tone, MotivationTone.gentle);
        expect(pickMessage(bank, catMorningQuote, style: MotivationStyle.quotes, day: d, values: v)!.tone, MotivationTone.quote);
      }
    });

    test('never one of the recent ids while another is left; then the least recently used', () {
      final pool = bank.inCategory(catStreakRisk).where((m) => m.tone == MotivationTone.cheeky).map((m) => m.id).toList();
      final recent = pool.sublist(0, pool.length - 1);
      for (var d = 0; d < 10; d++) {
        final m = pickMessage(bank, catStreakRisk, style: MotivationStyle.cheeky, recent: recent, day: d, values: v)!;
        expect(m.id, pool.last);
      }
      // Every message of the category used lately: the oldest of the preferred tone comes back.
      final all = bank.inCategory(catStreakRisk).map((m) => m.id).toList();
      final m = pickMessage(bank, catStreakRisk, style: MotivationStyle.cheeky, recent: all, values: v)!;
      expect(m.tone, MotivationTone.cheeky);
      expect(all.indexOf(m.id), all.indexWhere((id) => pool.contains(id)));
    });

    test('a message is only picked when all its placeholders can be filled', () {
      for (var d = 0; d < 30; d++) {
        final m = pickMessage(bank, catNoWorkout, style: MotivationStyle.cheeky, day: d, values: const {'minutes': '20'});
        expect(m!.placeholders.difference({'minutes'}), isEmpty);
      }
      expect(pickMessage(bank, catStreakRisk, style: MotivationStyle.cheeky, values: const {}), isNull);
    });

    test('30 days of sends: no id repeats within the last 14 sends', () {
      final hist = <String>[];
      for (var d = 0; d < 60; d++) {
        for (final c in [catMorningQuote, catNoWorkout, catStreakRisk]) {
          final recent = hist.length > recentMessageLimit ? hist.sublist(hist.length - recentMessageLimit) : hist;
          final m = pickMessage(bank, c, style: MotivationStyle.cheeky, recent: recent, seed: 9, day: 2000 + d, values: v)!;
          expect(recent.contains(m.id), isFalse, reason: 'day $d $c ${m.id}');
          hist.add(m.id);
        }
      }
    });

    test('escalation buckets for missed streak days', () {
      expect(comebackCategory(1), catComeback1);
      expect(comebackCategory(2), catComeback2);
      expect(comebackCategory(3), catComeback3);
      expect(comebackCategory(6), catComeback3);
      expect(comebackCategory(7), catWelcomeBack);
      expect(comebackCategory(40), catWelcomeBack);
    });

    test('SeededRandom is stable', () {
      final r = SeededRandom(123);
      final seq = [for (var i = 0; i < 5; i++) r.nextInt(1000)];
      final r2 = SeededRandom(123);
      expect([for (var i = 0; i < 5; i++) r2.nextInt(1000)], seq);
    });
  });

  // ---------------------------------------------------------- scheduling

  group('scheduling', () {
    test('no motivation context = no motivation reminders (the classic engine unchanged)', () {
      final l = planToday(mk(at(6), workouts: [gymDay(6), gymDay(7)], motivation: false));
      expect(l.where((e) => e.type.isMotivation), isEmpty);
    });

    test('morning message at 08:30 with Let\'s go / Later data; a rest-day note on a marked day', () {
      final l = planToday(mk(at(6)));
      final q = ofType(l, ReminderType.morningQuote)!;
      expect(q.at, at(8, 30));
      expect(q.key, morningKey(today));
      expect(q.payload['category'], catMorningQuote);
      expect((q.payload['nudge'] as Map)['buttons'], isTrue);
      expect(q.channel, 'nudges');
      final r = planToday(mk(at(6), marks: [mark(today, markSick)]));
      final rq = ofType(r, ReminderType.morningQuote)!;
      expect(rq.payload['category'], catRestDay);
      expect((rq.payload['nudge'] as Map)['buttons'], isFalse);
    });

    test('workout nudge at 16:30 only when a workout is expected', () {
      expect(ofType(planToday(mk(DateTime(2026, 10, 5, 12))), ReminderType.workoutNudge), isNull, reason: 'nothing expected on a Monday');
      final p = ofType(planToday(mk(at(12), planned: {today})), ReminderType.workoutNudge)!;
      expect(p.at, at(16, 30));
      expect(p.payload['action'], 'start_workout');
      expect((p.payload['nudge'] as Map)['gem_line'], '+${GemConfig.workout} $gemName for today\'s session');
      // A usual time (learned from 3+ workouts) also counts.
      final usual = [doneAt(DateTime(2026, 9, 29, 18)), doneAt(DateTime(2026, 10, 1, 18)), gymDay(7)];
      expect(ofType(planToday(mk(at(12), workouts: usual)), ReminderType.workoutNudge), isNotNull);
    });

    test('no nudges once a workout is done or running today, or at the gym', () {
      final done = doneAt(at(9));
      final run = doneAt(at(11), status: statusRunning);
      for (final w in [done, run]) {
        final l = planToday(mk(at(12), planned: {today}, workouts: [gymDay(7), w]));
        expect(ofType(l, ReminderType.workoutNudge), isNull, reason: w.status);
        expect(ofType(l, ReminderType.streakNudge), isNull, reason: w.status);
        expect(ofType(l, ReminderType.comeback), isNull, reason: w.status);
      }
      final atGym = ReminderInput(
        now: at(12),
        settings: quietClassics.copyWith(presenceEnabled: true),
        workouts: [gymDay(7)],
        plannedDays: {today},
        presence: PresenceModel([enter(at(11, 50))], now: at(12)),
        motivation: MotivationContext(bank: bank),
      );
      final l = planToday(atGym);
      expect(l.where((e) => e.type == ReminderType.workoutNudge || e.type == ReminderType.streakNudge), isEmpty);
    });

    test('streak nudge at 19:30 for any streak; it replaces the classic streak reminder', () {
      final w = [gymDay(5), gymDay(6), gymDay(7)];
      final l = planToday(mk(at(12), workouts: w, s: quietClassics.copyWith(streakEnabled: true)));
      final s = ofType(l, ReminderType.streakNudge)!;
      expect(s.at, at(19, 30));
      expect(s.title + s.body, contains('3'));
      expect(ofType(l, ReminderType.streakRisk), isNull);
      // Motivation streak off: the classic one (only when really at risk) is back.
      final off = quietClassics.copyWith(motivation: const MotivationSettings(streakEnabled: false));
      expect(ofType(planToday(mk(at(12), workouts: w, s: off)), ReminderType.streakNudge), isNull);
      // No streak: no nudge.
      expect(ofType(planToday(mk(at(12))), ReminderType.streakNudge), isNull);
    });

    test('comeback escalates with missed days and replaces the afternoon nudge', () {
      String? catFor(List<Workout> w) => ofType(planToday(mk(at(12), workouts: w, planned: {today})), ReminderType.comeback)?.payload['category'] as String?;
      expect(catFor([gymDay(5), gymDay(6), gymDay(7)]), isNull, reason: 'yesterday counted');
      expect(catFor([gymDay(5), gymDay(6)]), catComeback1);
      expect(catFor([gymDay(5)]), catComeback2);
      expect(catFor([gymDay(2)]), catComeback3, reason: 'Sat + Mon-Wed missed, Sunday is the rest day');
      expect(catFor([doneAt(DateTime(2026, 9, 25, 18))]), catWelcomeBack);
      expect(ReminderRules(mk(at(12), workouts: [gymDay(2)])).missedDays, 4);
      final l = planToday(mk(at(12), workouts: [gymDay(5)], planned: {today}));
      expect(ofType(l, ReminderType.workoutNudge), isNull);
      final c = ofType(l, ReminderType.comeback)!;
      expect(c.body + c.title, isNot(contains('{')));
      expect(c.at, at(16, 30), reason: 'no usual time: the nudge time');
      // With a usual time the comeback comes then.
      final usual = [doneAt(DateTime(2026, 9, 22, 18)), doneAt(DateTime(2026, 9, 24, 18)), doneAt(DateTime(2026, 9, 29, 18)), gymDay(5)];
      expect(ofType(planToday(mk(at(12), workouts: usual)), ReminderType.comeback)!.at, at(18));
      // A workout resets it.
      expect(ofType(planToday(mk(at(12), workouts: [gymDay(5), gymDay(7)])), ReminderType.comeback), isNull);
    });

    test('excused days: no nudge, no streak nudge, no comeback (a kind morning note only)', () {
      for (final kind in [markRest, markSick, markTravel]) {
        final l = planToday(mk(at(6), workouts: [gymDay(5)], planned: {today}, marks: [mark(today, kind)]));
        expect(l.map((e) => e.type), [ReminderType.morningQuote], reason: kind);
      }
      // The free weekly rest day (Sunday) is rest-like too.
      final sun = DateTime(2026, 10, 11, 6);
      final l = planToday(mk(sun, workouts: [gymDay(9), gymDay(10)]));
      expect(l.map((e) => e.type), [ReminderType.morningQuote]);
      expect(l.single.payload['category'], catRestDay);
    });

    test('weekend nudges come from the weekend bucket', () {
      final sat = DateTime(2026, 10, 10, 12);
      final e = ofType(planToday(mk(sat, planned: {'2026-10-10'})), ReminderType.workoutNudge)!;
      expect(e.payload['category'], catWeekend);
    });

    test('gem hint every third day when there are gems', () {
      final cats = <String>{};
      for (var d = 5; d <= 9; d++) {
        final now = DateTime(2026, 10, d, 12);
        if (now.weekday > 5) continue;
        final e = ofType(planToday(mk(now, planned: {localDate(now)}, gems: 40)), ReminderType.workoutNudge)!;
        cats.add(e.payload['category'] as String);
        if (e.payload['category'] == catGems) expect(e.body + e.title, isNot(contains('{')));
      }
      expect(cats, containsAll([catGems, catNoWorkout]));
      // Gems switched off: never.
      final off = quietClassics.copyWith(motivation: const MotivationSettings(gemsEnabled: false));
      for (var d = 5; d <= 9; d++) {
        final now = DateTime(2026, 10, d, 12);
        final e = ofType(planToday(mk(now, s: off, planned: {localDate(now)}, gems: 40)), ReminderType.workoutNudge);
        expect(e?.payload['category'], isNot(catGems));
        expect((e?.payload['nudge'] as Map?)?['gem_line'], isNull);
      }
    });

    test('milestone right after the session that reaches 3 days; never in quiet hours', () {
      final w = [gymDay(6), gymDay(7), doneAt(at(10))];
      final r = ReminderRules(mk(at(12), workouts: w, gems: 55));
      expect(r.currentStreak, 3);
      final due = r.due();
      final m = ofType(due, ReminderType.milestone)!;
      expect(m.key, milestoneKey(today, 3));
      expect(m.at, at(11));
      expect(m.title + m.body, contains('3'));
      expect((m.payload['nudge'] as Map)['gem_line'], '55 $gemName collected');
      expect(due.first.type, ReminderType.milestone, reason: 'highest priority');
      // Not a milestone length: nothing.
      expect(ofType(planToday(mk(at(12), workouts: [gymDay(7), doneAt(at(10))])), ReminderType.milestone), isNull);
      // Finished late at night (quiet hours): not sent.
      final late = [gymDay(6), gymDay(7), doneAt(at(22, 10))];
      expect(ofType(planToday(mk(at(23, 20), workouts: late)), ReminderType.milestone), isNull);
      // Sent once: never again.
      final log = [LogEntry(key: milestoneKey(today, 3), type: 'milestone', day: today, at: at(11), status: LogStatus.sent)];
      expect(ofType(ReminderRules(mk(at(12), workouts: w, log: log)).due(), ReminderType.milestone), isNull);
    });

    test('quiet hours: an early morning message moves to the end; a late nudge is dropped', () {
      final s = quietClassics.copyWith(motivation: const MotivationSettings(morningMinutes: 6 * 60, streakMinutes: 22 * 60 + 30));
      final l = planToday(mk(at(5), s: s, workouts: [gymDay(6), gymDay(7)]));
      expect(ofType(l, ReminderType.morningQuote)!.at, at(7));
      expect(ofType(l, ReminderType.streakNudge), isNull);
      // Nothing is delivered inside quiet hours.
      expect(ReminderRules(mk(at(23), workouts: [gymDay(6), gymDay(7)])).due(), isEmpty);
    });

    test('caps: 4 a day in all, the classic ones at most 3; back-off 1', () {
      const all = ReminderSettings(); // every classic default on
      final w = [gymDay(5), gymDay(6), gymDay(7), doneAt(DateTime(2026, 10, 1, 18))];
      final l = planToday(mk(at(5), s: all, workouts: w, planned: {today}));
      expect(l.length, 4);
      expect(l.where((e) => !e.type.isMotivation).length, lessThanOrEqualTo(3));
      // User cap 6: more fit.
      final six = all.copyWith(motivation: const MotivationSettings(maxPerDay: 6));
      expect(planToday(mk(at(5), s: six, workouts: w, planned: {today})).length, greaterThan(4));
      // Motivation off: the classic cap of 3.
      final off = all.copyWith(motivation: const MotivationSettings(enabled: false));
      expect(planToday(mk(at(5), s: off, workouts: w, planned: {today})).length, lessThanOrEqualTo(3));
      // Already 4 sent today: nothing more.
      final log = [
        for (var i = 0; i < 4; i++) LogEntry(key: 'x$i', type: 'morning_quote', day: today, at: at(5), status: LogStatus.sent),
      ];
      expect(planToday(mk(at(5), s: all, workouts: w, planned: {today}, log: log)), isEmpty);
    });

    test('master off or motivation off: no motivation reminders', () {
      final w = [gymDay(6), gymDay(7)];
      expect(planToday(mk(at(6), workouts: w, s: quietClassics.copyWith(enabled: false))), isEmpty);
      final off = quietClassics.copyWith(motivation: const MotivationSettings(enabled: false));
      expect(planToday(mk(at(6), workouts: w, s: off)).where((e) => e.type.isMotivation), isEmpty);
    });

    test('skip today and snooze apply to the motivation family too', () {
      final w = [gymDay(6), gymDay(7)];
      final skip = [LogEntry(key: skipKey(today), day: today, at: at(6), status: LogStatus.skipped)];
      expect(planToday(mk(at(6, 30), workouts: w, log: skip)), isEmpty);
      final snooze = [
        LogEntry(key: streakNudgeKey(today), day: today, at: at(19, 31), status: LogStatus.snoozed, until: at(21, 31)),
      ];
      final l = planToday(mk(at(19, 40), workouts: w, log: snooze));
      final s = ofType(l, ReminderType.streakNudge)!;
      expect(s.snoozed, isTrue);
      expect(s.at, at(21, 31));
    });

    test('weigh-in and photo use bank texts with motivation, the classic texts without', () {
      const s = ReminderSettings(dailyLogEnabled: false, photoEnabled: true, photoWeekday: DateTime.thursday);
      final l = planToday(mk(at(6), s: s));
      final wi = ofType(l, ReminderType.weighIn)!;
      expect(wi.payload['category'], catWeighIn);
      expect(wi.payload['action'], 'open_checkin_weight');
      expect(bank.byId(wi.payload['msg_id'] as String)!.category, catWeighIn);
      expect(ofType(l, ReminderType.photo)!.payload['category'], catPhoto);
      final plain = planToday(mk(at(6), s: s, motivation: false));
      expect(ofType(plain, ReminderType.weighIn)!.body, 'Time to log your weight.');
    });

    test('recent ids are not reused by the plan', () {
      final first = ofType(planToday(mk(at(6))), ReminderType.morningQuote)!.payload['msg_id'] as String;
      final again = ofType(planToday(mk(at(6), recent: [first])), ReminderType.morningQuote)!.payload['msg_id'];
      expect(again, isNot(first));
    });

    test('today overview explains the motivation lines', () {
      final lines = ReminderRules(mk(at(12), workouts: [gymDay(5)], planned: {today})).todayOverview();
      final texts = lines.map((l) => l.text).join('\n');
      expect(texts, contains('Comeback 16:30 - back after 2 missed days'));
      expect(texts, contains('Streak nudge 19:30 - your 1-day streak is not saved yet'));
    });
  });

  // ---------------------------------------------------------- settings

  group('settings migration', () {
    test('defaults: on, cheeky, 08:30 / 16:30 / 19:30, cap 4', () {
      const m = MotivationSettings();
      expect([m.enabled, m.morningEnabled, m.nudgeEnabled, m.streakEnabled, m.comebackEnabled, m.milestoneEnabled, m.gemsEnabled], everyElement(isTrue));
      expect(m.style, MotivationStyle.cheeky);
      expect([m.morningMinutes, m.nudgeMinutes, m.streakMinutes, m.maxPerDay], [510, 990, 1170, 4]);
    });

    test('an existing install (no motivation key) gets the defaults; old values kept', () {
      final old = const ReminderSettings(maxPerDay: 2, explicit: true).toJson()..remove('motivation');
      final s = ReminderSettings.fromJson(jsonDecode(jsonEncode(old)));
      expect(s.motivation, const MotivationSettings());
      expect(s.maxPerDay, 2);
      // A 0.11 install (no explicit flag, no motivation) too.
      final legacy = ReminderSettings.fromJson({'enabled': false, 'weigh_in': 'off'});
      expect(legacy.enabled, isTrue);
      expect(legacy.motivation.enabled, isTrue);
    });

    test('a deliberate off stays off (master and motivation)', () {
      final s = const ReminderSettings(explicit: true, motivation: MotivationSettings(enabled: false, style: MotivationStyle.quotes));
      final back = ReminderSettings.fromJson(jsonDecode(jsonEncode(s.toJson())));
      expect(back.motivation.enabled, isFalse);
      expect(back.motivation.style, MotivationStyle.quotes);
      final master = ReminderSettings.fromJson(jsonDecode(jsonEncode(const ReminderSettings(enabled: false, explicit: true).toJson())));
      expect(master.enabled, isFalse);
      expect(planToday(mk(at(6), s: master)), isEmpty);
    });

    test('junk is clamped / defaulted', () {
      final m = MotivationSettings.fromJson({'style': 'shouty', 'max_per_day': 99, 'morning_minutes': -5, 'nudge_enabled': 'yes'});
      expect(m.style, MotivationStyle.cheeky);
      expect(m.maxPerDay, 10);
      expect(m.morningMinutes, 0);
      expect(m.nudgeEnabled, isTrue);
    });
  });

  // ---------------------------------------------------------------- hub

  group('hub', () {
    late FakeNativeNotifications fNotif;
    late FakeNativeScheduler fSched;
    setUp(() {
      fNotif = NativeNotifications.current as FakeNativeNotifications;
      fNotif.permission = NativePermission.granted;
      fSched = NativeScheduler.current as FakeNativeScheduler;
    });

    ReminderHub hubAt(DateTime Function() clock, {List<Workout> workouts = const [], Set<String> planned = const {}}) => ReminderHub.memory(
      source: MemoryReminderDataSource(workoutList: workouts, planned: planned),
      clock: clock,
      bank: bank,
      gems: 30,
    );

    test('notificationFor: nudges channel, Let\'s go / Later, the colourful style', () {
      final e = ofType(planToday(mk(at(12), workouts: [gymDay(6), gymDay(7)])), ReminderType.streakNudge)!;
      final n = notificationFor(e);
      expect(n.channel, NotificationChannelId.nudges);
      expect(n.buttons, [NotificationButton.go, NotificationButton.later]);
      expect(n.route, NotificationRoute.start);
      expect(n.style!['theme'], isIn(NudgeTheme.values.map((t) => t.name)));
      expect(n.style!.containsKey('buttons'), isFalse);
      final map = n.toMap();
      expect(map['laterMin'], 120);
      expect((map['actions'] as List), ['go', 'later']);
      expect(jsonDecode(n.payload!)['nudge'], isNull, reason: 'the style travels separately');
      // A rest-day note: no buttons; tap opens Today.
      final r = ofType(planToday(mk(at(6), marks: [mark(today, markRest)])), ReminderType.morningQuote)!;
      expect(notificationFor(r).buttons, isEmpty);
      expect(notificationFor(r).route, NotificationRoute.timeline);
      // Weigh-in keeps its channel and snooze, gains the look.
      final w = ofType(planToday(mk(at(6), s: const ReminderSettings(dailyLogEnabled: false))), ReminderType.weighIn)!;
      final wn = notificationFor(w);
      expect(wn.channel, NotificationChannelId.measurements);
      expect(wn.buttons, [NotificationButton.snooze]);
      expect(wn.style, isNotNull);
    });

    test('tick posts the due nudge and remembers its message id', () async {
      var now = at(19, 35);
      final h = hubAt(() => now, workouts: [gymDay(6), gymDay(7)]);
      await h.scheduler.saveSettings(quietClassics.copyWith(explicit: true));
      final r = await h.tick('periodic');
      expect(r.posted, 1);
      final spec = fNotif.shown.single;
      expect(spec.channel, NotificationChannelId.nudges);
      expect(spec.key, streakNudgeKey(today));
      final id = jsonDecode(spec.payload!)['msg_id'] as String;
      expect(await h.scheduler.history.recent('u1'), [id]);
      // Not twice.
      now = at(19, 50);
      expect((await h.tick('periodic')).posted, 0);
      // The schedule for the native fallback carries the style.
      expect(fSched.schedule.any((s) => s.notification.style != null), isTrue);
    });

    test('Later snoozes for 2 hours', () async {
      final now = at(19, 35);
      final h = hubAt(() => now, workouts: [gymDay(6), gymDay(7)]);
      await h.scheduler.saveSettings(quietClassics.copyWith(explicit: true));
      await h.handleAction(
        NotificationAction(origin: 'notification', action: 'snooze', key: streakNudgeKey(today), snoozeMinutes: 120),
      );
      final log = await h.scheduler.log.since(today);
      final s = log.firstWhere((e) => e.status == LogStatus.snoozed);
      expect(s.until!.toLocal(), at(21, 35));
      expect(log.any((e) => e.status == LogStatus.sent && e.key == '${streakNudgeKey(today)}~s1' && e.at.toLocal() == at(21, 35)), isTrue);
    });

    test('Let\'s go is a start action', () {
      final a = NotificationAction.fromMap({'origin': 'notification', 'action': 'start', 'route': 'start', 'snoozeMin': null});
      expect(a.isStart, isTrue);
      expect(NotificationAction.fromMap({'action': 'snooze', 'snoozeMin': 120}).snoozeMinutes, 120);
    });

    test('a milestone is posted at once on refresh after the session', () async {
      final now = at(11, 5);
      final h = hubAt(() => now, workouts: [gymDay(6), gymDay(7), doneAt(at(10))]);
      await h.scheduler.saveSettings(quietClassics.copyWith(explicit: true));
      await h.refresh('data');
      final m = fNotif.shown.where((s) => s.key == milestoneKey(today, 3)).toList();
      expect(m, hasLength(1));
      expect(m.single.buttons, isEmpty);
      await h.refresh('data');
      expect(fNotif.shown.where((s) => s.key == milestoneKey(today, 3)), hasLength(1));
      final crumbs = await recentCrumbs(h.tickLog, now);
      expect(crumbs.any((c) => c.detail.contains('Milestone')), isTrue);
    });

    test('a native fallback send also enters the no-repeat list', () async {
      final now = at(12);
      final h = hubAt(() => now);
      fSched.fired.add(FiredReminder(key: morningKey(today), at: at(8, 31), type: 'morning_quote', msg: 'mq_q05'));
      await h.refresh('start');
      expect(await h.scheduler.history.recent('u1'), ['mq_q05']);
    });

    test('Preview posts a real notification per style, and leaves a breadcrumb', () async {
      final h = hubAt(() => at(12), workouts: [gymDay(6), gymDay(7)]);
      for (final st in MotivationStyle.values) {
        expect(await h.previewMotivation(st, salt: 3), isTrue);
      }
      expect(fNotif.shown, hasLength(3));
      for (final s in fNotif.shown) {
        expect(s.channel, NotificationChannelId.nudges);
        expect(s.style!['theme'], isNotNull);
        expect(s.title + s.body, isNot(contains('{')));
      }
      final q = bank.byId(fNotif.shown.last.style!['msg_id'] as String)!;
      expect(q.category, catMorningQuote);
      expect(q.tone, MotivationTone.quote);
      fNotif.permission = NativePermission.denied;
      expect(await h.previewMotivation(MotivationStyle.cheeky), isFalse);
      final crumbs = await recentCrumbs(h.tickLog, at(12));
      expect(crumbs.where((c) => c.reason == 'preview'), hasLength(4));
      // Without a bank: false, nothing shown.
      final none = ReminderHub.memory(clock: () => at(12));
      fNotif.permission = NativePermission.granted;
      final before = fNotif.shown.length;
      expect(await none.previewMotivation(MotivationStyle.gentle), isFalse);
      expect(fNotif.shown.length, before);
    });
  });

  // ------------------------------------------------------------------ UI

  group('screens', () {
    late FakeNativeNotifications fNotif;
    setUp(() {
      fNotif = NativeNotifications.current as FakeNativeNotifications;
      fNotif.permission = NativePermission.granted;
    });

    Future<ReminderHub> open(WidgetTester t, {Widget Function(ReminderHub)? page}) async {
      final h = ReminderHub.memory(
        source: MemoryReminderDataSource(workoutList: [gymDay(6), gymDay(7)]),
        clock: () => at(12),
        bank: bank,
        gems: 30,
      );
      t.view.physicalSize = const Size(1080, 2400);
      t.view.devicePixelRatio = 2.6;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(home: page?.call(h) ?? MotivationScreen(hub: h, previewSalt: 7)));
      await t.pumpAndSettle();
      return h;
    }

    testWidgets('Motivation: switch, style, sample card, preview buttons, library', (t) async {
      final h = await open(t);
      expect(find.text('Motivation notifications'), findsOneWidget);
      expect(find.byKey(const ValueKey('mot-sample')), findsOneWidget);
      for (final st in MotivationStyle.values) {
        expect(find.byKey(ValueKey('mot-preview-${st.name}')), findsOneWidget);
      }
      await t.tap(find.byKey(const ValueKey('mot-preview-cheeky')));
      await t.pumpAndSettle();
      expect(fNotif.shown.single.channel, NotificationChannelId.nudges);
      expect(find.textContaining('preview sent'), findsOneWidget);
      // Style: Gentle is saved (explicit) and the sample follows.
      await t.tap(find.descendant(of: find.byKey(const ValueKey('mot-style')), matching: find.text('Gentle')));
      await t.pumpAndSettle();
      final s = await h.scheduler.settings();
      expect(s.motivation.style, MotivationStyle.gentle);
      expect(s.explicit, isTrue);
      // Library: the counts and the note.
      await t.scrollUntilVisible(find.byKey(const ValueKey('mot-library')), 300);
      await t.pumpAndSettle();
      expect(find.text('Quotes: original lines plus public-domain classics.'), findsOneWidget);
      expect(find.text('${bank.messages.length} messages'), findsOneWidget);
      await t.scrollUntilVisible(find.byKey(const ValueKey('mot-cat-morning_quote')), 200);
      await t.tap(find.byKey(const ValueKey('mot-cat-morning_quote')));
      await t.pumpAndSettle();
      expect(find.textContaining('tr. George Long (1862)'), findsWidgets);
    });

    testWidgets('Motivation: turning it off saves a deliberate off', (t) async {
      final h = await open(t);
      await t.tap(find.byKey(const ValueKey('mot-switch')));
      await t.pumpAndSettle();
      final s = await h.scheduler.settings();
      expect(s.motivation.enabled, isFalse);
      expect(ReminderSettings.fromJson(jsonDecode(jsonEncode(s.toJson()))).motivation.enabled, isFalse);
    });

    testWidgets('Reminders page: the Motivation entry opens the screen', (t) async {
      await open(t, page: (h) => RemindersScreen(hub: h));
      expect(find.byKey(const ValueKey('rem-motivation')), findsOneWidget);
      expect(find.textContaining('On - cheeky'), findsOneWidget);
      expect(find.textContaining('At most 4 a day'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('rem-motivation-open')));
      await t.pumpAndSettle();
      expect(find.text('Motivation notifications'), findsOneWidget);
    });
  });

  test('summary text', () {
    expect(motivationSummary(const ReminderSettings()), 'On - cheeky, morning 08:30, streak 19:30');
    expect(motivationSummary(const ReminderSettings(motivation: MotivationSettings(enabled: false))), 'Off');
    expect(motivationSummary(const ReminderSettings(enabled: false)), 'Off with the reminders');
    // ReminderScheduler without a bank never produces motivation reminders.
    expect(ReminderScheduler(source: MemoryReminderDataSource()).bank, isNull);
  });
}
