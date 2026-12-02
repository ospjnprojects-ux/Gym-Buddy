/// Settings -> Reminders (0.11.0, ADDENDUM V): the master switch with the
/// Android 13 notification permission flow, "Your gym time" (learned start
/// with confidence, target per weekday with a clock picker, which one is
/// used), the reminders before the gym, quiet hours, the prepare checklist
/// (hold-drag to the bin to delete), measurements, goal and streak, gym
/// presence, travel time, the home-screen widgets, a test notification and
/// the status panel. Every opt-in starts off. Everything stays on this phone.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../drag_delete.dart';
import '../h_chips.dart';
import '../native/native.dart';
import '../reminders/gym_time_model.dart';
import '../reminders/reminder_models.dart';
import '../reminders/reminder_rules.dart' show ExpectedSlot, TodayLine, TodayState;
import '../reminders/tick_log.dart';
import '../reminders/target_times.dart';
import '../reminders/time_math.dart';
import '../theme.dart';
import '../workout_widgets.dart' show snack;
import 'motivation_screen.dart';
import 'reminder_hub.dart';
import 'reminder_permission.dart';
import 'reminder_sections.dart';
import 'reminder_widgets.dart';

const _dayShort = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _dayLong = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

/// "Off. Turn on ..." / "On, next: Tue 18:15" (the Settings entry too).
String remindersSummary(ReminderSettings s, DateTime? next, DateTime now) {
  if (!s.enabled) return 'Off - weigh-in, gym time, streak and the daily check';

  if (next == null) return 'On - nothing planned yet';
  final day = localDay(next) == localDay(now)
      ? 'today'
      : localDay(next) == localDay(addDays(now, 1))
      ? 'tomorrow'
      : _dayShort[next.weekday - 1];
  return 'On - next $day at ${hhmm(next)}';
}

class RemindersScreen extends StatefulWidget {
  const RemindersScreen({super.key, this.hub});

  /// Tests inject a memory hub; the app uses [ReminderHub.current].
  final ReminderHub? hub;

  @override
  State<RemindersScreen> createState() => _RemindersScreenState();
}

class _RemindersScreenState extends State<RemindersScreen> {
  late final ReminderHub _hub = widget.hub ?? ReminderHub.current;
  ReminderSettings _s = const ReminderSettings();
  TargetTimes _t = TargetTimes.none;
  GymTimeModel? _model;
  Map<int, List<ExpectedSlot>> _slots = const {};
  DateTime? _next;
  NativePermission _notif = NativePermission.denied;
  LocationPermissionStatus _loc = const LocationPermissionStatus();
  SchedulerStatus _sched = const SchedulerStatus();
  WidgetCounts _widgets = const WidgetCounts();
  List<TodayLine> _today = const [];
  List<TickCrumb> _crumbs = const [];
  DateTime? _scheduledSince;
  bool _allCrumbs = false;
  bool _loaded = false;
  final _newItem = TextEditingController();

  @override
  void initState() {
    super.initState();
    _hub.revision.addListener(_status);
    _load();
  }

  @override
  void dispose() {
    _hub.revision.removeListener(_status);
    _newItem.dispose();
    super.dispose();
  }

  DateTime get _now => _hub.clock();

  Future<void> _load() async {
    final sch = _hub.scheduler;
    final now = _now;
    try {
      _s = await sch.settings();
      _t = await sch.targets();
      _model = await sch.gymTimeModel(now);
      final rules = await sch.rulesAt(now);
      _slots = {
        for (var i = 0; i < 7; i++) addDays(now, i).weekday: rules.slotsFor(addDays(now, i)),
      };
    } catch (_) {}
    _loaded = true;
    await _status();
  }

  /// Permission / scheduler / widget states and the next reminder.
  Future<void> _status() async {
    final now = _now;
    try {
      _notif = await NativeNotifications.current.permissionStatus();
      _loc = await NativePresence.current.locationStatus();
      _sched = await NativeScheduler.current.status();
      _widgets = await NativeWidgets.current.installed();
    } catch (_) {}
    try {
      _next = _s.enabled ? await _hub.scheduler.nextDueAt(now) : null;
    } catch (_) {}
    _today = await _hub.todayOverview(now);
    try {
      _crumbs = await recentCrumbs(_hub.tickLog, now);
      final since = await _hub.tickLog.getMark(markScheduledSince);
      _scheduledSince = since == null ? null : DateTime.fromMillisecondsSinceEpoch(since);
    } catch (_) {}
    if (mounted) setState(() {});
  }

  /// Every change made here is the user's own: a deliberate off stays off
  /// (0.12.3 default migration, [ReminderSettings.explicit]).
  Future<void> _save(ReminderSettings s0) async {
    final s = s0.copyWith(explicit: true);
    setState(() => _s = s);
    await _hub.scheduler.saveSettings(s);
    await _hub.refresh('settings');
    await _load();
  }

  Future<void> _saveTargets(TargetTimes t) async {
    setState(() => _t = t);
    await _hub.scheduler.saveTargets(t);
    await _hub.refresh('targets');
    await _load();
  }

  // ------------------------------------------------------------- master

  /// On: saved at once; when Android does not allow notifications yet the
  /// friendly sheet asks (Not now keeps the banner below). Off: saved as a
  /// deliberate off.
  Future<void> _master(bool on) async {
    await _save(_s.copyWith(enabled: on));
    if (!on || !mounted) return;
    if (await NativeNotifications.current.permissionStatus() == NativePermission.granted) return;
    if (!mounted) return;
    await _turnOnNotifications();
  }

  Future<void> _turnOnNotifications() async {
    final p = await askForNotifications(context, _hub);
    if (!mounted) return;
    setState(() => _notif = p);
    await _status();
  }

  Widget _masterCard() {
    final on = _s.enabled;
    final blocked = on && _notif != NativePermission.granted;
    return RepaintBoundary(
      key: const ValueKey('rem-master'),
      child: GradientCard(
        padding: const EdgeInsets.fromLTRB(16, 14, 10, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.notifications_active_outlined, size: 38),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Reminders', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                      Text(
                        remindersSummary(_s, _next, _now),
                        key: const ValueKey('rem-summary'),
                        style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
                Switch(
                  key: const ValueKey('rem-master-switch'),
                  value: on,
                  activeThumbColor: brandDeep,
                  activeTrackColor: Colors.white,
                  inactiveThumbColor: Colors.white,
                  inactiveTrackColor: Colors.white24,
                  onChanged: _loaded ? _master : null,
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'At most ${_s.motivation.enabled && _s.motivation.maxPerDay > _s.maxPerDay ? _s.motivation.maxPerDay : _s.maxPerDay} a day, never in quiet hours, fewer when you ignore them. '
              'Everything is worked out on this phone.',
              style: const TextStyle(fontSize: 12.5, height: 1.3),
            ),
            if (blocked) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  const Icon(Icons.notifications_off_outlined, size: 20),
                  const SizedBox(width: 6),
                  const Expanded(
                    child: Text(
                      'Notifications are off',
                      key: ValueKey('rem-banner'),
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  FilledButton(
                    key: const ValueKey('rem-allow'),
                    style: FilledButton.styleFrom(backgroundColor: Colors.white, foregroundColor: brandDeep),
                    onPressed: _turnOnNotifications,
                    child: const Text('Turn on'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  // --------------------------------------------------------- motivation

  Future<void> _openMotivation() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => MotivationScreen(hub: _hub)));
    await _load();
  }

  Widget _motivationEntry() => ReminderSection(
    shotKey: const ValueKey('rem-motivation'),
    icon: Icons.bolt_rounded,
    title: 'Motivation',
    subtitle: motivationSummary(_s),
    trailing: FilledButton.tonal(
      key: const ValueKey('rem-motivation-open'),
      onPressed: _openMotivation,
      child: const Text('Open'),
    ),
    children: const [],
  );

  // -------------------------------------------------------------- today

  Widget _todayCard() {
    final scheme = Theme.of(context).colorScheme;
    final lines = _today;
    (IconData, Color) look(TodayState st) => switch (st) {
      TodayState.planned => (Icons.schedule_rounded, scheme.primary),
      TodayState.sent => (Icons.check_circle_rounded, Colors.green.shade600),
      TodayState.done => (Icons.task_alt_rounded, scheme.onSurfaceVariant),
      TodayState.held => (Icons.do_not_disturb_on_outlined, scheme.onSurfaceVariant),
    };
    return ReminderSection(
      shotKey: const ValueKey('rem-today'),
      icon: Icons.today_rounded,
      title: 'Today',
      subtitle: 'What fires today and why',
      children: [
        if (!_s.enabled)
          const ReminderNote('Reminders are off: nothing fires today.', key: ValueKey('today-off'))
        else if (lines.isEmpty)
          const ReminderNote('Nothing to send today.', key: ValueKey('today-none'))
        else
          for (final (i, l) in lines.indexed)
            Padding(
              key: ValueKey('today-line-$i'),
              padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(look(l.state).$1, size: 20, color: look(l.state).$2),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: l.at == null ? l.label : '${l.label} ${hhmm(l.at!)}',
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              color: l.state == TodayState.planned || l.state == TodayState.sent
                                  ? scheme.onSurface
                                  : scheme.onSurfaceVariant,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                          TextSpan(text: ' - ${l.reason}', style: TextStyle(color: scheme.onSurfaceVariant)),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
        if (_s.enabled && _notif != NativePermission.granted)
          const ReminderNote(
            'Android does not allow notifications yet, so none of these can show.',
            icon: Icons.notifications_off_outlined,
          ),
      ],
    );
  }

  // ----------------------------------------------------------- gym time

  Future<void> _editTarget(int? weekday) async {
    final current = weekday == null ? _t.global : _t.forWeekday(weekday);
    final learned = weekday == null ? _model?.overall : _model?.forWeekday(weekday);
    final m = await pickMinutes(
      context,
      current ?? learned?.minutes ?? 18 * 60,
      help: weekday == null ? 'Target gym time, every day' : 'Target gym time on ${_dayLong[weekday - 1]}s',
    );
    if (m == null) return;
    await _saveTargets(weekday == null ? _t.withGlobal(m) : _t.withWeekday(weekday, m));
  }

  String _used(int wd) {
    final s = _slots[wd] ?? const [];
    if (s.isEmpty) return '';
    if (s.length > 1) return 'both';
    return s.first.source;
  }

  Widget _gymTime() {
    final model = _model;
    final overall = model?.overall;
    final need = _s.minLearnedSamples;
    final enough = overall != null && overall.samples >= need;
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return ReminderSection(
      shotKey: const ValueKey('rem-gymtime'),
      icon: Icons.alarm_on_rounded,
      title: 'Your gym time',
      subtitle: 'When reminders expect you at the gym',
      children: [
        Row(
          children: [
            Expanded(
              child: _BigTime(
                key: const ValueKey('gym-learned'),
                label: 'Usual start',
                value: enough ? overall.text : '--:--',
                detail: enough
                    ? '${overall.samples} workouts, ${(overall.confidence * 100).round()}% sure'
                    : 'Needs $need workouts (${overall?.samples ?? 0} so far)',
                confidence: enough ? overall.confidence : null,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _BigTime(
                key: const ValueKey('gym-target'),
                label: 'Target',
                value: _t.global == null ? 'Set' : minutesText(_t.global!),
                detail: _t.global == null ? 'Tap to pick a time' : 'Every day without its own',
                onTap: () => _editTarget(null),
                onClear: _t.global == null ? null : () => _saveTargets(_t.withGlobal(null)),
                accent: true,
              ),
            ),
          ],
        ),
        if (!enough)
          ReminderNote(
            'Do $need workouts and Gym Buddy learns your usual start (per weekday after 4 on that day).',
            key: const ValueKey('gym-needs'),
            icon: Icons.school_outlined,
          ),
        const SizedBox(height: 8),
        // Weekday table: usual | workouts | target | which one reminders use.
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: DefaultTextStyle.merge(
            style: t.labelSmall?.copyWith(color: scheme.onSurfaceVariant, fontWeight: FontWeight.w700),
            child: const Row(
              children: [
                SizedBox(width: 44, child: Text('DAY')),
                Expanded(child: Text('USUAL')),
                Expanded(child: Text('TARGET')),
                SizedBox(width: 64, child: Text('USES', textAlign: TextAlign.right)),
              ],
            ),
          ),
        ),
        for (var wd = 1; wd <= 7; wd++) _dayRow(wd),
        const ReminderNote(
          'Reminders use the target when you set one, else your usual start. When they are more '
          'than 20 minutes apart you get a reminder for each.',
        ),
      ],
    );
  }

  Widget _dayRow(int wd) {
    final scheme = Theme.of(context).colorScheme;
    final own = _model?.weekdayTable[wd];
    // Without 4 workouts of its own a weekday uses the overall usual time.
    final overall = _model?.overall;
    final shared = own == null && overall != null && overall.samples >= _s.minLearnedSamples ? overall : null;
    final n = _model?.sampleCounts[wd] ?? 0;
    final target = _t.forWeekday(wd);
    final hasOwn = _t.hasOwn(wd);
    final used = _used(wd);
    final strong = TextStyle(fontWeight: FontWeight.w800, color: scheme.onSurface, fontFeatures: const [FontFeature.tabularFigures()]);
    final faint = TextStyle(color: scheme.onSurfaceVariant, fontFeatures: const [FontFeature.tabularFigures()]);
    return InkWell(
      key: ValueKey('gym-day-$wd'),
      borderRadius: BorderRadius.circular(10),
      onTap: () => _editTarget(wd),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        child: Row(
          children: [
            SizedBox(width: 44, child: Text(_dayShort[wd - 1], style: const TextStyle(fontWeight: FontWeight.w700))),
            Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(text: own?.text ?? shared?.text ?? '-', style: own != null ? strong : faint),
                    if (n > 0) TextSpan(text: '  $n', style: faint.copyWith(fontSize: 11)),
                  ],
                ),
              ),
            ),
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      target == null ? 'none' : minutesText(target),
                      style: target == null ? faint : (hasOwn ? strong.copyWith(color: scheme.primary) : faint),
                    ),
                  ),
                  if (hasOwn)
                    InkWell(
                      key: ValueKey('gym-day-clear-$wd'),
                      onTap: () => _saveTargets(_t.withWeekday(wd, null)),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Icon(Icons.close, size: 16, color: scheme.onSurfaceVariant),
                      ),
                    ),
                ],
              ),
            ),
            SizedBox(
              width: 64,
              child: Align(
                alignment: Alignment.centerRight,
                child: used.isEmpty
                    ? Text('-', style: faint)
                    : Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: (used == 'learned' ? scheme.tertiary : scheme.primary).withValues(alpha: 0.13),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          used == 'learned' ? 'usual' : used,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            color: used == 'learned' ? scheme.tertiary : scheme.primary,
                          ),
                        ),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ------------------------------------------------------- before the gym

  Widget _before() {
    final on = _s.enabled;
    return ReminderSection(
      shotKey: const ValueKey('rem-before'),
      icon: Icons.backpack_outlined,
      title: 'Before the gym',
      subtitle: on ? null : 'Turn reminders on to use these',
      children: [
        SwitchListTile(
          key: const ValueKey('rem-prepare'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          title: const Text('Get ready'),
          subtitle: const Text('Your checklist before the gym'),
          value: _s.prepareEnabled,
          onChanged: on ? (v) => _save(_s.copyWith(prepareEnabled: v)) : null,
        ),
        if (_s.prepareEnabled)
          MinutesRow(
            key: const ValueKey('rem-prepare-lead'),
            label: 'Before the gym time',
            value: _s.prepareLeadMin,
            min: 10,
            max: 180,
            enabled: on,
            onChanged: (v) => _save(_s.copyWith(prepareLeadMin: v)),
          ),
        SwitchListTile(
          key: const ValueKey('rem-go'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          title: const Text('Time to go'),
          subtitle: const Text('When to leave, with the travel time'),
          value: _s.timeToGoEnabled,
          onChanged: on ? (v) => _save(_s.copyWith(timeToGoEnabled: v)) : null,
        ),
        if (_s.timeToGoEnabled)
          MinutesRow(
            key: const ValueKey('rem-go-buffer'),
            label: 'Extra minutes',
            value: _s.leaveBufferMin,
            max: 30,
            enabled: on,
            onChanged: (v) => _save(_s.copyWith(leaveBufferMin: v)),
          ),
        SwitchListTile(
          key: const ValueKey('rem-atgym'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          title: const Text('At the gym'),
          subtitle: const Text('"Start your workout?" when you arrive (needs gym presence)'),
          value: _s.atGymEnabled,
          onChanged: on ? (v) => _save(_s.copyWith(atGymEnabled: v)) : null,
        ),
        const Divider(height: 12),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
          child: Text('Quiet hours', style: Theme.of(context).textTheme.titleSmall),
        ),
        TimeRow(
          key: const ValueKey('rem-quiet-from'),
          label: 'From',
          minutes: _s.quietStartMin,
          enabled: on,
          onPick: (m) => _save(_s.copyWith(quietStartMin: m)),
        ),
        TimeRow(
          key: const ValueKey('rem-quiet-to'),
          label: 'To',
          minutes: _s.quietEndMin,
          enabled: on,
          onPick: (m) => _save(_s.copyWith(quietEndMin: m)),
        ),
      ],
    );
  }

  // ------------------------------------------------------------ checklist

  Future<void> _addItem() async {
    final v = _newItem.text.trim();
    if (v.isEmpty) return;
    _newItem.clear();
    await _save(_s.copyWith(checklist: [..._s.checklist, v]));
  }

  Future<void> _removeItem(int i) async {
    final old = _s.checklist;
    final item = old[i];
    await _save(_s.copyWith(checklist: [...old]..removeAt(i)));
    if (!mounted) return;
    snack(
      context,
      'Removed "$item"',
      action: SnackBarAction(
        label: 'UNDO',
        onPressed: () => _save(_s.copyWith(checklist: [..._s.checklist]..insert(i.clamp(0, _s.checklist.length), item))),
      ),
    );
  }

  Widget _checklist() {
    final scheme = Theme.of(context).colorScheme;
    final items = _s.checklist;
    return ReminderSection(
      shotKey: const ValueKey('rem-checklist'),
      icon: Icons.checklist_rounded,
      title: 'Get-ready checklist',
      subtitle: 'Shown in the "get ready" reminder',
      children: [
        for (final (i, item) in items.indexed)
          DeleteDraggable(
            key: ValueKey('check-$i-$item'),
            intent: DeleteIntent('Delete "$item"', () => _removeItem(i)),
            child: Container(
              margin: const EdgeInsets.symmetric(vertical: 3),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Icon(Icons.check_box_outline_blank_rounded, size: 20, color: scheme.primary),
                  const SizedBox(width: 10),
                  Expanded(child: Text(item, style: const TextStyle(fontWeight: FontWeight.w600))),
                  Icon(Icons.drag_indicator, size: 18, color: scheme.outline),
                ],
              ),
            ),
          ),
        if (items.isEmpty) const ReminderNote('No items: the reminder just says it is time to get ready.'),
        const SizedBox(height: 4),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('check-new'),
                controller: _newItem,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(isDense: true, hintText: 'Add an item', border: OutlineInputBorder()),
                onSubmitted: (_) => _addItem(),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filledTonal(key: const ValueKey('check-add'), onPressed: _addItem, icon: const Icon(Icons.add)),
          ],
        ),
        const ReminderNote('Hold an item and drag it to the bin at the top to delete it.', icon: Icons.touch_app_outlined),
      ],
    );
  }

  // --------------------------------------------------------- measurements

  Widget _weekdayChips(String prefix, int selected, ValueChanged<int> onPick, bool enabled) => HChips(
    children: [
      for (var d = 1; d <= 7; d++)
        ChoiceChip(
          key: ValueKey('$prefix-$d'),
          label: Text(_dayShort[d - 1]),
          selected: selected == d,
          onSelected: enabled ? (_) => onPick(d) : null,
        ),
    ],
  );

  Widget _measurements() {
    final on = _s.enabled;
    final f = _s.weighIn;
    return ReminderSection(
      shotKey: const ValueKey('rem-measure'),
      icon: Icons.monitor_weight_outlined,
      title: 'Measurements',
      subtitle: 'Opens the check-in to add your weight or photo',
      children: [
        Row(
          children: [
            const Expanded(child: Text('Weigh-in')),
            SegmentedButton<WeighInFrequency>(
              key: const ValueKey('rem-weigh'),
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: WeighInFrequency.off, label: Text('Off')),
                ButtonSegment(value: WeighInFrequency.daily, label: Text('Daily')),
                ButtonSegment(value: WeighInFrequency.weekly, label: Text('Weekly')),
              ],
              selected: {f},
              onSelectionChanged: on ? (s) => _save(_s.copyWith(weighIn: s.first)) : null,
            ),
          ],
        ),
        if (f == WeighInFrequency.weekly) ...[
          const SizedBox(height: 6),
          _weekdayChips('weigh-day', _s.weighInWeekday, (d) => _save(_s.copyWith(weighInWeekday: d)), on),
        ],
        if (f != WeighInFrequency.off)
          TimeRow(
            key: const ValueKey('rem-weigh-time'),
            label: 'Weigh-in time',
            minutes: _s.weighInMinutes,
            enabled: on,
            onPick: (m) => _save(_s.copyWith(weighInMinutes: m)),
          ),
        SwitchListTile(
          key: const ValueKey('rem-photo'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          title: const Text('Weekly progress photo'),
          value: _s.photoEnabled,
          onChanged: on ? (v) => _save(_s.copyWith(photoEnabled: v)) : null,
        ),
        if (_s.photoEnabled) ...[
          _weekdayChips('photo-day', _s.photoWeekday, (d) => _save(_s.copyWith(photoWeekday: d)), on),
          TimeRow(
            key: const ValueKey('rem-photo-time'),
            label: 'Photo time',
            minutes: _s.photoMinutes,
            enabled: on,
            onPick: (m) => _save(_s.copyWith(photoMinutes: m)),
          ),
        ],
      ],
    );
  }

  // ---------------------------------------------------------- daily check

  Widget _daily() {
    final on = _s.enabled;
    return ReminderSection(
      shotKey: const ValueKey('rem-daily-card'),
      icon: Icons.playlist_add_check_rounded,
      title: 'Daily check',
      subtitle: 'One evening note, only about what is missing',
      children: [
        SwitchListTile(
          key: const ValueKey('rem-daily'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          title: const Text('Still to log today'),
          subtitle: const Text('Weight (daily weigh-in), a meal (when you use the diary), a planned or needed workout'),
          value: _s.dailyLogEnabled,
          onChanged: on ? (v) => _save(_s.copyWith(dailyLogEnabled: v)) : null,
        ),
        if (_s.dailyLogEnabled)
          TimeRow(
            key: const ValueKey('rem-daily-time'),
            label: 'At',
            minutes: _s.dailyLogMinutes,
            enabled: on,
            onPick: (m) => _save(_s.copyWith(dailyLogMinutes: m)),
          ),
        const ReminderNote('Nothing missing, no notification.', icon: Icons.notifications_paused_outlined),
      ],
    );
  }

  // --------------------------------------------------------- goal / streak

  Widget _goals() {
    final on = _s.enabled;
    return ReminderSection(
      shotKey: const ValueKey('rem-goals'),
      icon: Icons.local_fire_department_outlined,
      title: 'Goal and streak',
      subtitle: 'Only when they are really at risk',
      children: [
        SwitchListTile(
          key: const ValueKey('rem-goal'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          title: const Text('Weekly goal at risk'),
          subtitle: const Text('"2 of 3 workouts this week, 2 days left"'),
          value: _s.goalEnabled,
          onChanged: on ? (v) => _save(_s.copyWith(goalEnabled: v)) : null,
        ),
        if (_s.goalEnabled)
          TimeRow(
            key: const ValueKey('rem-goal-time'),
            label: 'At',
            minutes: _s.goalMinutes,
            enabled: on,
            onPick: (m) => _save(_s.copyWith(goalMinutes: m)),
          ),
        SwitchListTile(
          key: const ValueKey('rem-streak'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          title: const Text('Streak at risk'),
          subtitle: const Text('"A workout today keeps your 9-day streak"'),
          value: _s.streakEnabled,
          onChanged: on ? (v) => _save(_s.copyWith(streakEnabled: v)) : null,
        ),
        if (_s.streakEnabled)
          TimeRow(
            key: const ValueKey('rem-streak-time'),
            label: 'At',
            minutes: _s.streakMinutes,
            enabled: on,
            onPick: (m) => _save(_s.copyWith(streakMinutes: m)),
          ),
      ],
    );
  }

  // --------------------------------------------------------------- status

  Future<void> _test() async {
    var ok = await _hub.sendTest();
    if (!ok && mounted) {
      if (await askForNotifications(context, _hub) == NativePermission.granted) ok = await _hub.sendTest();
    }
    await _status();
    if (mounted) snack(context, ok ? 'Test notification sent' : 'Notifications are not allowed');
  }

  /// "Mon 18:15" / "18:15" (today) for the background log.
  String _when(DateTime t) {
    final l = t.toLocal();
    return localDay(l) == localDay(_now) ? hhmm(l) : '${_dayShort[l.weekday - 1]} ${hhmm(l)}';
  }

  Widget _crumbList() {
    final scheme = Theme.of(context).colorScheme;
    final shown = _allCrumbs ? _crumbs : _crumbs.take(6).toList();
    return Column(
      key: const ValueKey('rem-crumbs'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 10, 4, 2),
          child: Text('Background log (7 days, this phone only)', style: Theme.of(context).textTheme.titleSmall),
        ),
        if (_crumbs.isEmpty)
          const ReminderNote('No background check yet.')
        else
          for (final c in shown)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 74,
                    child: Text(
                      _when(c.at),
                      style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant, fontFeatures: const [FontFeature.tabularFigures()]),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      '${c.decision} (${c.reason})${c.detail.isEmpty ? '' : ': ${c.detail}'}',
                      style: TextStyle(fontSize: 12, color: c.decision == 'sent' ? scheme.onSurface : scheme.onSurfaceVariant),
                    ),
                  ),
                ],
              ),
            ),
        if (_crumbs.length > 6)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const ValueKey('rem-crumbs-more'),
              onPressed: () => setState(() => _allCrumbs = !_allCrumbs),
              child: Text(_allCrumbs ? 'Show less' : 'Show all ${_crumbs.length}'),
            ),
          ),
      ],
    );
  }

  String _perm(NativePermission p) => switch (p) {
    NativePermission.granted => 'Allowed',
    NativePermission.denied => 'Not allowed yet',
    NativePermission.blocked => 'Blocked in Android settings',
  };

  Widget _statusPanel() {
    final now = _now;
    final last = _sched.lastTick;
    return ReminderSection(
      shotKey: const ValueKey('rem-status'),
      icon: Icons.fact_check_outlined,
      title: 'Check',
      subtitle: 'Is everything allowed?',
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.tonalIcon(
            key: const ValueKey('rem-test'),
            onPressed: _test,
            icon: const Icon(Icons.notifications_outlined),
            label: const Text('Send a test notification'),
          ),
        ),
        const SizedBox(height: 6),
        StatusLine(
          key: const ValueKey('status-notifications'),
          label: 'Notifications',
          value: _perm(_notif),
          ok: _notif == NativePermission.granted,
        ),
        StatusLine(
          key: const ValueKey('status-location'),
          label: 'Location (gym presence)',
          value: !_s.presenceEnabled
              ? 'Not used'
              : _loc.ready
              ? 'All the time'
              : _loc.foreground == NativePermission.granted
              ? 'Only while using the app'
              : 'Not allowed',
          ok: !_s.presenceEnabled ? null : _loc.ready,
        ),
        StatusLine(
          key: const ValueKey('status-scheduler'),
          label: 'Background checks',
          value: !_s.enabled
              ? 'Off'
              : last == null
              ? 'Waiting for the first'
              : 'Last ${localDay(last) == localDay(now) ? hhmm(last) : '${_dayShort[last.weekday - 1]} ${hhmm(last)}'}',
          ok: _s.enabled ? last != null : null,
        ),
        StatusLine(
          key: const ValueKey('status-next'),
          label: 'Next reminder',
          value: _next == null ? 'None planned' : remindersSummary(_s, _next, now).replaceFirst('On - next ', ''),
        ),
        StatusLine(label: 'Home-screen widgets', value: '${_widgets.total}'),
        if (needsBatteryHint(enabled: _s.enabled, now: now, lastTick: last, scheduledSince: _scheduledSince))
          Container(
            key: const ValueKey('rem-battery'),
            margin: const EdgeInsets.only(top: 8),
            padding: const EdgeInsets.fromLTRB(12, 10, 8, 6),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.errorContainer,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'No background check for over 24 hours',
                  style: TextStyle(fontWeight: FontWeight.w800, color: Theme.of(context).colorScheme.onErrorContainer),
                ),
                const SizedBox(height: 4),
                Text(
                  'Your phone may be stopping Gym Buddy in the background. Open the app settings, then '
                  'Battery (or App battery usage) and choose Unrestricted / No restrictions. '
                  'Some phones also need "Auto start" or "Allow background activity" on.',
                  style: TextStyle(fontSize: 12.5, height: 1.3, color: Theme.of(context).colorScheme.onErrorContainer),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    key: const ValueKey('rem-battery-open'),
                    onPressed: () => NativePresence.current.openAppSettings(),
                    child: const Text('Open app settings'),
                  ),
                ),
              ],
            ),
          ),
        const ReminderNote(
          'Android may deliver reminders 5-15 minutes late while the phone sleeps (Doze). '
          'Battery savers that stop apps in the background can delay them more.',
          icon: Icons.info_outline,
        ),
        _crumbList(),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => DustbinScope(
    child: Scaffold(
      appBar: AppBar(title: const Text('Reminders')),
      body: ListView(
        key: const ValueKey('reminders-list'),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          _masterCard(),
          _todayCard(),
          _motivationEntry(),
          _gymTime(),
          _before(),
          _checklist(),
          _measurements(),
          _daily(),
          _goals(),
          PresenceSection(hub: _hub, settings: _s, onChanged: _save),
          TravelSection(hub: _hub),
          const WidgetsSection(),
          _statusPanel(),
        ],
      ),
    ),
  );
}

/// A big time with its label (usual start / target) in the gym-time card.
class _BigTime extends StatelessWidget {
  const _BigTime({
    super.key,
    required this.label,
    required this.value,
    required this.detail,
    this.confidence,
    this.onTap,
    this.onClear,
    this.accent = false,
  });

  final String label, value, detail;
  final double? confidence;
  final VoidCallback? onTap, onClear;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final c = accent ? scheme.primary : scheme.tertiary;
    return Material(
      color: c.withValues(alpha: 0.09),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      label.toUpperCase(),
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 0.6, color: c),
                    ),
                  ),
                  if (onClear != null)
                    InkWell(
                      key: const ValueKey('gym-target-clear'),
                      onTap: onClear,
                      child: Icon(Icons.close, size: 16, color: scheme.onSurfaceVariant),
                    ),
                ],
              ),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  value,
                  style: TextStyle(fontSize: 30, fontWeight: FontWeight.w900, color: scheme.onSurface, height: 1.15),
                ),
              ),
              if (confidence != null)
                Padding(
                  padding: const EdgeInsets.only(top: 2, bottom: 4, right: 6),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: LinearProgressIndicator(
                      value: confidence!.clamp(0.05, 1.0),
                      minHeight: 5,
                      color: c,
                      backgroundColor: c.withValues(alpha: 0.15),
                    ),
                  ),
                ),
              Text(detail, style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant, height: 1.25)),
            ],
          ),
        ),
      ),
    );
  }
}
