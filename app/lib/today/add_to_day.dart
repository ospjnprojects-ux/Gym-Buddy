/// "Add to (day)" sheet of the Today planner: a saved session, a yoga
/// session, an exercise, a yoga block, a day mark, "Log a workout for this day" (today / past) and
/// "Start empty workout" (today). The screen carries out the choice.
library;

import 'package:flutter/material.dart';

import 'day_bars.dart' show dayLabel;

enum AddChoice { session, yogaSession, exercise, yoga, startEmpty, log, mark }

Future<AddChoice?> showAddToDaySheet(BuildContext context, {required String date, required String today}) =>
    showModalBottomSheet<AddChoice>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (c) => AddToDaySheet(date: date, today: today),
    );

class AddToDaySheet extends StatelessWidget {
  const AddToDaySheet({super.key, required this.date, required this.today});
  final String date, today;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final isToday = date == today;
    final past = date.compareTo(today) < 0;
    Widget tile(AddChoice c, IconData icon, Color color, String title, String sub) => ListTile(
      key: ValueKey('add-${c.name}'),
      minTileHeight: 64,
      contentPadding: const EdgeInsets.symmetric(horizontal: 20),
      leading: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(color: color.withValues(alpha: 0.14), shape: BoxShape.circle),
        child: Icon(icon, color: color),
      ),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
      subtitle: Text(sub),
      onTap: () => Navigator.pop(context, c),
    );
    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(
              isToday ? 'Add to today' : 'Add to ${dayLabel(date)}',
              style: t.titleLarge?.copyWith(fontWeight: FontWeight.w800),
            ),
          ),
          if (isToday)
            tile(
              AddChoice.startEmpty,
              Icons.play_arrow_rounded,
              const Color(0xFF1D9E75),
              'Start empty workout',
              'Begin now and add exercises as you go',
            ),
          tile(
            AddChoice.session,
            Icons.auto_awesome_motion,
            scheme.primary,
            'Add a saved session',
            past ? 'Log one from your library' : 'Plan one from your library',
          ),
          tile(
            AddChoice.yogaSession,
            Icons.spa_outlined,
            const Color(0xFF7E57C2),
            'Yoga session',
            past ? 'Log one of your yoga sessions' : 'Poses with hold times, in sets',
          ),
          tile(AddChoice.exercise, Icons.fitness_center, const Color(0xFFD85A30), 'Add exercise', 'Strength or cardio'),
          tile(
            AddChoice.yoga,
            Icons.self_improvement,
            const Color(0xFF00838F),
            'Add yoga block',
            "A few poses inside the day's workout",
          ),
          if (past || isToday)
            tile(
              AddChoice.log,
              Icons.history_edu,
              const Color(0xFF378ADD),
              'Log a workout for this day',
              'From scratch: time, gym and exercises',
            ),
          tile(
            AddChoice.mark,
            Icons.event_note,
            scheme.onSurfaceVariant,
            'Add a day mark',
            'Rest day, sick, travel ...',
          ),
        ],
      ),
    );
  }
}
