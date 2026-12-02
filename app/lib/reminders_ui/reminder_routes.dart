/// Deep links of the reminder notifications that do not live on the Timeline
/// (0.11.0): the weigh-in and progress-photo check-in.
library;

import 'package:flutter/material.dart';

import '../checkin_card.dart' show editCheckin;
import '../checkin_flow.dart' show CheckinPart;
import '../workout_db.dart';
import '../workout_model.dart';
import '../workout_widgets.dart' show snack;

/// The workout a reminder check-in is added to: today's latest workout
/// (running, done or planned), else the latest done one of the last 3 days.
Workout? checkinTarget(Iterable<Workout> workouts, DateTime now) {
  final today = localDate(now);
  final live = [
    for (final w in workouts)
      if (!w.deleted) w,
  ];
  Workout? latest(Iterable<Workout> l) {
    Workout? best;
    for (final w in l) {
      final s = w.startAt ?? w.updatedAt;
      if (best == null || s.compareTo(best.startAt ?? best.updatedAt) > 0) best = w;
    }
    return best;
  }

  final t = latest(live.where((w) => w.date == today));
  if (t != null) return t;
  final from = localDate(now.subtract(const Duration(days: 3)));
  return latest(live.where((w) => w.isDone && w.date.compareTo(from) >= 0 && w.date.compareTo(today) < 0));
}

/// Opens the check-in sheet for [part] (weight or photo) on [checkinTarget].
/// [load] replaces the database in tests. Returns true when saved.
Future<bool> openReminderCheckin(
  BuildContext context,
  CheckinPart part, {
  Future<List<Workout>> Function()? load,
  DateTime Function() clock = DateTime.now,
  Future<bool> Function(BuildContext context, Workout w, CheckinPart part)? edit,
}) async {
  List<Workout> ws;
  try {
    ws = await (load ?? WorkoutDb.instance.logged)();
  } catch (_) {
    ws = const [];
  }
  if (!context.mounted) return false;
  final w = checkinTarget(ws, clock());
  if (w == null) {
    snack(
      context,
      part == CheckinPart.weight
          ? 'Log a workout first, then add your weight to its check-in'
          : 'Log a workout first, then add a photo to its check-in',
    );
    return false;
  }
  return (edit ?? (c, w, p) => editCheckin(c, w, only: p))(context, w, part);
}
