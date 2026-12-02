import 'package:flutter/material.dart';

import 'streaks.dart';
import 'workout_history.dart' show SessionTile;
import 'workout_model.dart';

// The month calendar moved to lib/progress_ui/streak_calendar.dart (0.8.2,
// ADDENDUM R); this file keeps the day sheet it opens.

/// Bottom sheet with one day's sessions; tapping one opens it. With [rules]
/// a day whose finished workouts did not count for the streak says why
/// (0.12.2: too short, not verified at a saved gym).
Future<void> showDaySheet(BuildContext context, DateTime day, List<Workout> sessions, {StreakRules? rules}) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (ctx) => SafeArea(
        // Scrolls: the note and several workouts can outgrow the sheet.
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                child: Text(
                  '${weekdays[day.weekday - 1]}, ${localDate(day)}',
                  style: Theme.of(ctx).textTheme.titleLarge,
                ),
              ),
              if (sessions.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('No workout on this day.', textAlign: TextAlign.center),
                ),
              if (rules != null) ?StreakMissNote.of(sessions, rules),
              for (final w in sessions) Card(child: SessionTile(w)),
            ],
          ),
        ),
      ),
    );

/// "Did not count for the streak" and why, per finished workout.
class StreakMissNote extends StatelessWidget {
  const StreakMissNote({super.key, required this.lines, required this.rules});

  /// "Title: reason, reason" (see [dayStreakMisses]).
  final List<String> lines;
  final StreakRules rules;

  /// Null when the day counted (or has nothing finished).
  static StreakMissNote? of(Iterable<Workout> sessions, StreakRules rules) {
    final l = dayStreakMisses(sessions, rules);
    return l == null ? null : StreakMissNote(key: const ValueKey('streak-miss'), lines: l, rules: rules);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final gym = lines.any((l) => l.contains('saved gym') || l.contains('outside every'));
    return Card(
      color: scheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.info_outline, color: scheme.onSecondaryContainer),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Did not count for the streak',
                    style: t.titleSmall?.copyWith(color: scheme.onSecondaryContainer, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 4),
                  for (final l in lines)
                    Text(l, style: t.bodyMedium?.copyWith(color: scheme.onSecondaryContainer)),
                  const SizedBox(height: 6),
                  Text(
                    [
                      'A streak day needs a finished workout of at least ${rules.minMinutes} min'
                          '${rules.gymRequired ? ' at a saved gym' : ''}.',
                      if (gym)
                        'At the gym = started within a saved gym (GPS), up to 90 min after an NFC '
                            'check-in there, or logged with a saved gym chosen. A workout without a '
                            'start location counts once you edit it and choose the gym.',
                      'Rules: Settings > Streak.',
                    ].join(' '),
                    style: t.bodySmall?.copyWith(color: scheme.onSecondaryContainer),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
