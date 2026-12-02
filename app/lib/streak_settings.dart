/// Streak settings page (ADDENDUM L): every streak rule with a plain
/// explanation, saved as you change it, and a LIVE PREVIEW of what the
/// streak would be with these rules on the user's real data.
library;

import 'package:flutter/material.dart';

import 'day_marks.dart';
import 'presets/day_mark_presets.dart';
import 'h_chips.dart';
import 'steppers.dart' show StepperRow;
import 'streaks.dart';
import 'theme.dart';
import 'timeline/timeline_repository.dart';
import 'workout_db.dart';
import 'workout_model.dart';

/// "Rest days" label of a mark kind.
String markLabel(String kind) =>
    dayMarkPresets.where((p) => p.kind == kind).firstOrNull?.label ??
    '${kind[0].toUpperCase()}${kind.substring(1)}';

/// One-line summary of [r]: "breaks after 3 off days - rest Sun - 20+ min - at a gym".
String rulesSummary(StreakRules r) => [
  'breaks after ${r.breakAfterOffDays} off day${r.breakAfterOffDays == 1 ? '' : 's'}',
  if (r.weeklyRestWeekday != null) 'rest ${weekdays[r.weeklyRestWeekday! - 1].substring(0, 3)}',
  '${r.minMinutes}+ min',
  r.gymRequired ? 'at a gym' : 'anywhere',
].join('  -  ');

class StreakSettingsScreen extends StatefulWidget {
  const StreakSettingsScreen({
    super.key,
    this.initial,
    this.loadWorkouts,
    this.loadMarks,
    this.today,
    this.onSaved,
  });

  /// Hooks (tests): starting rules, data for the preview, "today".
  final StreakRules? initial;
  final Future<List<Workout>> Function()? loadWorkouts;
  final Future<List<DayMark>> Function()? loadMarks;
  final DateTime? today;

  /// Called after every saved change (default: [StreakRules.save]).
  final Future<void> Function(StreakRules r)? onSaved;

  @override
  State<StreakSettingsScreen> createState() => _StreakSettingsScreenState();
}

class _StreakSettingsScreenState extends State<StreakSettingsScreen> {
  StreakRules _rules = const StreakRules();
  StreakRules? _original;
  List<Workout> _workouts = const [];
  List<DayMark> _marks = const [];
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    var r = widget.initial;
    if (r == null) {
      try {
        r = await StreakRules.load();
      } catch (_) {}
    }
    try {
      _workouts = await (widget.loadWorkouts ?? WorkoutDb.instance.logged)();
    } catch (_) {}
    try {
      _marks = await (widget.loadMarks ?? TimelineRepository.instance.allMarks)();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _rules = r ?? const StreakRules();
      _original = _rules;
      _loaded = true;
    });
  }

  void _set(StreakRules r) {
    setState(() => _rules = r);
    (widget.onSaved ?? (x) => x.save())(r).catchError((_) {});
  }

  StreakPreview _streak(StreakRules r) =>
      streakPreview(_workouts, r, today: widget.today, marks: _marks);

  Widget _section({
    required IconData icon,
    required String title,
    required String explain,
    required Widget child,
    Key? key,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return Card(
      key: key,
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(icon, color: scheme.primary),
                const SizedBox(width: 10),
                Expanded(child: Text(title, style: t.titleMedium)),
              ],
            ),
            const SizedBox(height: 4),
            Text(explain, style: t.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
            const SizedBox(height: 8),
            child,
          ],
        ),
      ),
    );
  }

  Widget _preview() {
    final s = _streak(_rules);
    final before = _original == null ? null : _streak(_original!);
    final changed = before != null && _original != _rules && before.current != s.current;
    return GradientCard(
      key: const ValueKey('streak-preview'),
      margin: const EdgeInsets.only(top: 4),
      child: Row(
        children: [
          const Icon(Icons.local_fire_department, size: 48),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Live preview', style: TextStyle(fontSize: 13, letterSpacing: 0.5)),
                const SizedBox(height: 2),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 250),
                  transitionBuilder: (c, a) => FadeTransition(
                    opacity: a,
                    child: SlideTransition(
                      position: Tween(begin: const Offset(0, 0.3), end: Offset.zero).animate(a),
                      child: c,
                    ),
                  ),
                  child: Text(
                    'With these rules your current streak would be '
                    '${s.current} day${s.current == 1 ? '' : 's'}',
                    key: ValueKey('streak-preview-text-${s.current}'),
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Best ${s.best} day${s.best == 1 ? '' : 's'}'
                  '${s.current > 0 && s.offDaysInARow > 0 ? '  -  ${s.offDaysInARow} off in a row, breaks at ${_rules.breakAfterOffDays}' : ''}'
                  '${changed ? '  -  was ${before.current} with your old rules' : ''}',
                  key: const ValueKey('streak-preview-best'),
                  style: const TextStyle(fontSize: 13),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _stepper(String key, String label, String value, VoidCallback dec, VoidCallback inc) =>
      StepperRow(key: ValueKey(key), label: label, value: value, onDec: dec, onInc: inc, onTap: () {});

  Widget _restMeter(StreakRules r) {
    final t = _streak(r);
    final used = t.restUsedThisMonth, total = r.restPerMonth;
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'rest days used this month: $used of $total',
          key: const ValueKey('streak-rest-meter-text'),
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
            key: const ValueKey('streak-rest-meter'),
            minHeight: 10,
            value: total == 0 ? 1 : (used / total).clamp(0.0, 1.0),
            color: used >= total ? scheme.error : const Color(0xFF5BB8E8),
            backgroundColor: scheme.surfaceContainerHighest,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final r = _rules;
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Streak')),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                _preview(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
                  child: Text(
                    'A streak day is a day with a finished workout that meets the rules '
                    'below. Any other day is an off day: a rest day (frozen, limited), an '
                    'excused day (free) or a missed day. Too many off days in a row break '
                    'the streak. The streak never resets by month, only the rest budget does.',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ),
                _section(
                  key: const ValueKey('streak-break-after'),
                  icon: Icons.link_off,
                  title: 'Breaks after off days in a row',
                  explain:
                      'This many off days in a row (rest and missed days, untracked days '
                      'count as missed) end the streak. With 3, one or two off days in a '
                      'row keep it alive.',
                  child: _stepper(
                    'break-stepper',
                    'Days',
                    '${r.breakAfterOffDays}',
                    () => _set(r.copyWith(breakAfterOffDays: (r.breakAfterOffDays - 1).clamp(1, 14))),
                    () => _set(r.copyWith(breakAfterOffDays: (r.breakAfterOffDays + 1).clamp(1, 14))),
                  ),
                ),
                _section(
                  key: const ValueKey('streak-max-rest'),
                  icon: Icons.ac_unit,
                  title: 'Rest days in a row',
                  explain:
                      'A rest day freezes your streak. At most this many may follow each '
                      'other; one more counts as missed.',
                  child: _stepper(
                    'max-rest-stepper',
                    'Days',
                    '${r.maxRestInARow}',
                    () => _set(r.copyWith(maxRestInARow: (r.maxRestInARow - 1).clamp(0, 7))),
                    () => _set(r.copyWith(maxRestInARow: (r.maxRestInARow + 1).clamp(0, 7))),
                  ),
                ),
                _section(
                  key: const ValueKey('streak-rest-budget'),
                  icon: Icons.calendar_month_outlined,
                  title: 'Rest days per month',
                  explain:
                      'Your rest budget. It starts fresh on the 1st of every month. A rest '
                      'day over the budget counts as missed.',
                  child: Column(
                    children: [
                      _stepper(
                        'budget-stepper',
                        'Days',
                        '${r.restPerMonth}',
                        () => _set(r.copyWith(restPerMonth: (r.restPerMonth - 1).clamp(0, 31))),
                        () => _set(r.copyWith(restPerMonth: (r.restPerMonth + 1).clamp(0, 31))),
                      ),
                      const SizedBox(height: 6),
                      Align(alignment: Alignment.centerLeft, child: _restMeter(r)),
                    ],
                  ),
                ),
                _section(
                  key: const ValueKey('streak-fixed-weekdays'),
                  icon: Icons.event_repeat,
                  title: 'Weekly rest day',
                  explain:
                      'The weekday you normally rest. If you skip it, it counts as a rest '
                      'day and uses your monthly rest budget.',
                  child: HChips(
                    spacing: 6,
                    children: [
                      for (var d = 1; d <= 7; d++)
                        ChoiceChip(
                          key: ValueKey('weekday-$d'),
                          label: Text(weekdays[d - 1].substring(0, 3)),
                          selected: r.weeklyRestWeekday == d,
                          onSelected: (_) => _set(r.copyWith(weeklyRestWeekday: d)),
                        ),
                      ChoiceChip(
                        key: const ValueKey('weekday-none'),
                        label: const Text('None'),
                        selected: r.weeklyRestWeekday == null,
                        onSelected: (_) => _set(r.copyWith(weeklyRestWeekday: null)),
                      ),
                    ],
                  ),
                ),
                _section(
                  key: const ValueKey('streak-excused'),
                  icon: Icons.verified_outlined,
                  title: 'Excused reasons',
                  explain:
                      'Days marked with one of these are free: they keep the streak alive, '
                      'use no rest budget and do not count as off days in a row. Other '
                      'reasons (e.g. overslept) count as missed.',
                  child: HChips(
                    spacing: 6,
                    children: [
                      for (final k in markKinds)
                        if (k != markRest)
                          FilterChip(
                            key: ValueKey('excused-$k'),
                            label: Text(markLabel(k)),
                            selected: r.excusedKinds.contains(k),
                            onSelected: (on) => _set(
                              r.copyWith(
                                excusedKinds: on
                                    ? {...r.excusedKinds, k}
                                    : ({...r.excusedKinds}..remove(k)),
                              ),
                            ),
                          ),
                    ],
                  ),
                ),
                _section(
                  key: const ValueKey('streak-min-minutes'),
                  icon: Icons.timer_outlined,
                  title: 'Minimum workout length',
                  explain: 'Shorter workouts are still saved, they just do not make a streak day.',
                  child: _stepper(
                    'min-stepper',
                    'Min',
                    '${r.minMinutes} min',
                    () => _set(r.copyWith(minMinutes: (r.minMinutes - 5).clamp(0, 240))),
                    () => _set(r.copyWith(minMinutes: (r.minMinutes + 5).clamp(0, 240))),
                  ),
                ),
                _section(
                  key: const ValueKey('streak-gym'),
                  icon: Icons.location_on_outlined,
                  title: 'Gym required',
                  explain:
                      'On: only workouts started at one of your saved gyms count. Off: '
                      'home workouts, runs and yoga anywhere count too.',
                  child: SwitchListTile(
                    key: const ValueKey('streak-gym-switch'),
                    contentPadding: EdgeInsets.zero,
                    title: Text(r.gymRequired ? 'Only at a saved gym' : 'Anywhere counts'),
                    value: r.gymRequired,
                    onChanged: (v) => _set(r.copyWith(gymRequired: v)),
                  ),
                ),
                const SizedBox(height: 16),
                Center(
                  child: TextButton.icon(
                    key: const ValueKey('streak-defaults'),
                    onPressed: r == const StreakRules() ? null : () => _set(const StreakRules()),
                    icon: const Icon(Icons.restart_alt),
                    label: const Text('Back to the defaults'),
                  ),
                ),
                Text(
                  'Saved on this phone for your account.',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
    );
  }
}
