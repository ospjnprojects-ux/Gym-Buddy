/// Reminders > Motivation (0.13.3, ADDENDUM R2): the switch, the style
/// (Cheeky / Gentle / Quotes only) with a live look-alike of the colourful
/// notification, a Preview button per style that posts a REAL notification
/// now, the per-type switches and times, the gem mention, the daily cap and
/// the read-only message library. Everything stays on this phone.
library;

import 'package:flutter/material.dart';

import '../reminders/motivation.dart';
import '../reminders/reminder_models.dart';
import '../workout_widgets.dart' show snack;
import 'nudge_card.dart';
import 'reminder_hub.dart';
import 'reminder_permission.dart' show askForNotifications;
import 'reminder_widgets.dart';
import '../native/native.dart' show NativePermission;

/// "On - cheeky, morning 08:30" (the entry on the Reminders page).
String motivationSummary(ReminderSettings s) {
  final m = s.motivation;
  if (!s.enabled) return 'Off with the reminders';
  if (!m.enabled) return 'Off';
  final parts = <String>[m.style.label.toLowerCase()];
  if (m.morningEnabled) parts.add('morning ${_mm(m.morningMinutes)}');
  if (m.streakEnabled) parts.add('streak ${_mm(m.streakMinutes)}');
  return 'On - ${parts.join(', ')}';
}

String _mm(int m) => '${(m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}';

class MotivationScreen extends StatefulWidget {
  const MotivationScreen({super.key, this.hub, this.previewSalt});

  /// Tests inject a memory hub; the app uses [ReminderHub.current].
  final ReminderHub? hub;

  /// Pins the in-app sample message (goldens); null = a fresh one per style.
  final int? previewSalt;

  @override
  State<MotivationScreen> createState() => _MotivationScreenState();
}

class _MotivationScreenState extends State<MotivationScreen> {
  late final ReminderHub _hub = widget.hub ?? ReminderHub.current;
  ReminderSettings _s = const ReminderSettings();
  MessageBank? _bank;
  MotivationPreview? _sample;
  bool _loaded = false;
  String? _open;

  MotivationSettings get _m => _s.motivation;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      _s = await _hub.scheduler.settings();
      await _hub.loadBank?.call();
      _bank = _hub.scheduler.bank?.call();
    } catch (_) {}
    await _loadSample();
    _loaded = true;
    if (mounted) setState(() {});
  }

  Future<void> _loadSample() async {
    try {
      _sample = await _hub.previewMessage(_m.style, salt: widget.previewSalt ?? 7);
    } catch (_) {
      _sample = null;
    }
  }

  Future<void> _save(MotivationSettings m) async {
    final s = _s.copyWith(motivation: m, explicit: true);
    setState(() => _s = s);
    await _hub.scheduler.saveSettings(s);
    await _loadSample();
    if (mounted) setState(() {});
    await _hub.refresh('settings');
  }

  Future<void> _preview(MotivationStyle style) async {
    var ok = await _hub.previewMotivation(style);
    if (!ok && mounted && _bank != null) {
      if (await askForNotifications(context, _hub) == NativePermission.granted) ok = await _hub.previewMotivation(style);
    }
    if (mounted) {
      snack(
        context,
        ok
            ? '${style.label} preview sent: pull down the notification panel'
            : (_bank == null ? 'The message library could not be read' : 'Notifications are not allowed'),
      );
    }
  }

  // --------------------------------------------------------------- top card

  Widget _top() {
    final on = _s.enabled;
    return ReminderSection(
      shotKey: const ValueKey('mot-top'),
      icon: Icons.bolt_rounded,
      title: 'Motivation',
      subtitle: 'Bright nudges that help you fill the streak every day',
      children: [
        SwitchListTile(
          key: const ValueKey('mot-switch'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          title: const Text('Motivation notifications'),
          subtitle: Text(on ? 'Never in quiet hours, at most ${_m.maxPerDay} reminders a day in all' : 'Turn on the reminders first'),
          value: on && _m.enabled,
          onChanged: on && _loaded ? (v) => _save(_m.copyWith(enabled: v)) : null,
        ),
        const SizedBox(height: 4),
        SegmentedButton<MotivationStyle>(
          key: const ValueKey('mot-style'),
          showSelectedIcon: false,
          segments: [
            for (final st in MotivationStyle.values) ButtonSegment(value: st, label: Text(st.label)),
          ],
          selected: {_m.style},
          onSelectionChanged: on && _m.enabled ? (v) => _save(_m.copyWith(style: v.first)) : null,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 6, 4, 10),
          child: Text(_m.style.hint, style: Theme.of(context).textTheme.bodySmall),
        ),
        if (_sample != null)
          NudgeCard(
            key: const ValueKey('mot-sample'),
            theme: _sample!.message.theme,
            emoji: _sample!.message.emoji,
            title: _sample!.title,
            body: _sample!.body,
            gemLine: _sample!.gemLine,
            source: _sample!.message.source,
          )
        else if (_loaded)
          const ReminderNote('The message library could not be read.', icon: Icons.error_outline),
        const SizedBox(height: 10),
        Text('Preview on this phone', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 4),
        Row(
          children: [
            for (final st in MotivationStyle.values) ...[
              Expanded(
                child: FilledButton.tonal(
                  key: ValueKey('mot-preview-${st.name}'),
                  style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 6)),
                  onPressed: _loaded ? () => _preview(st) : null,
                  child: FittedBox(fit: BoxFit.scaleDown, child: Text(st.label)),
                ),
              ),
              if (st != MotivationStyle.values.last) const SizedBox(width: 8),
            ],
          ],
        ),
        const ReminderNote(
          'Preview posts a real notification right now, so you can see the colours in your notification panel.',
          icon: Icons.visibility_outlined,
        ),
      ],
    );
  }

  // ---------------------------------------------------------------- types

  Widget _switch(String key, String title, String subtitle, bool value, ValueChanged<bool> on) => SwitchListTile(
    key: ValueKey(key),
    contentPadding: const EdgeInsets.symmetric(horizontal: 4),
    title: Text(title),
    subtitle: Text(subtitle),
    value: value,
    onChanged: _s.enabled && _m.enabled ? on : null,
  );

  Widget _types() {
    final en = _s.enabled && _m.enabled;
    return ReminderSection(
      shotKey: const ValueKey('mot-types'),
      icon: Icons.schedule_rounded,
      title: 'When',
      subtitle: 'Nothing nags on rest, sick or travel days, or once you trained',
      children: [
        _switch('mot-morning', 'Morning message', 'A quote or a kind word; a rest-day note on rest days', _m.morningEnabled,
            (v) => _save(_m.copyWith(morningEnabled: v))),
        if (_m.morningEnabled)
          TimeRow(
            key: const ValueKey('mot-morning-time'),
            label: 'At',
            minutes: _m.morningMinutes,
            enabled: en,
            onPick: (v) => _save(_m.copyWith(morningMinutes: v)),
          ),
        _switch('mot-nudge', 'No workout yet', 'Afternoon, only when a workout is planned, usual or needed for the goal',
            _m.nudgeEnabled, (v) => _save(_m.copyWith(nudgeEnabled: v))),
        if (_m.nudgeEnabled)
          TimeRow(
            key: const ValueKey('mot-nudge-time'),
            label: 'At',
            minutes: _m.nudgeMinutes,
            enabled: en,
            onPick: (v) => _save(_m.copyWith(nudgeMinutes: v)),
          ),
        _switch('mot-streak', 'Streak at risk', 'Evening, when today does not count yet', _m.streakEnabled,
            (v) => _save(_m.copyWith(streakEnabled: v))),
        if (_m.streakEnabled)
          TimeRow(
            key: const ValueKey('mot-streak-time'),
            label: 'At',
            minutes: _m.streakMinutes,
            enabled: en,
            onPick: (v) => _save(_m.copyWith(streakMinutes: v)),
          ),
        _switch('mot-comeback', 'Comeback', 'After 1, 2 or 3+ missed days, at your usual time; a bit more drama each day, never mean',
            _m.comebackEnabled, (v) => _save(_m.copyWith(comebackEnabled: v))),
        _switch('mot-milestone', 'Milestones', 'Right after the session that reaches 3, 7, 14, 30, 50 or 100 days',
            _m.milestoneEnabled, (v) => _save(_m.copyWith(milestoneEnabled: v))),
        _switch('mot-gems', 'Mention gems', 'Your balance and what today\'s session earns', _m.gemsEnabled,
            (v) => _save(_m.copyWith(gemsEnabled: v))),
        MinutesRow(
          key: const ValueKey('mot-cap'),
          label: 'Reminders a day, at most',
          value: _m.maxPerDay,
          min: 1,
          max: 10,
          step: 1,
          unit: '',
          enabled: en,
          onChanged: (v) => _save(_m.copyWith(maxPerDay: v)),
        ),
        const ReminderNote(
          'Android: the "GymBuddy nudges" channel can be muted on its own in the app\'s notification settings.',
          icon: Icons.info_outline,
        ),
      ],
    );
  }

  // -------------------------------------------------------------- library

  Widget _library() {
    final bank = _bank;
    final t = Theme.of(context).textTheme;
    return ReminderSection(
      shotKey: const ValueKey('mot-library'),
      icon: Icons.menu_book_rounded,
      title: 'Message library',
      subtitle: bank == null ? 'Not loaded' : '${bank.messages.length} messages',
      children: [
        const ReminderNote('Quotes: original lines plus public-domain classics.', icon: Icons.format_quote_rounded),
        if (bank != null)
          for (final e in motivationCategories.entries)
            if (bank.inCategory(e.key).isNotEmpty) ...[
              ListTile(
                key: ValueKey('mot-cat-${e.key}'),
                dense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                title: Text(e.value),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('${bank.inCategory(e.key).length}', style: t.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                    Icon(_open == e.key ? Icons.expand_less : Icons.expand_more),
                  ],
                ),
                onTap: () => setState(() => _open = _open == e.key ? null : e.key),
              ),
              if (_open == e.key)
                for (final m in bank.inCategory(e.key))
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 2, 4, 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(width: 30, child: Text(m.emoji, style: const TextStyle(fontSize: 18))),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(m.title, style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w700)),
                              Text(m.body, style: t.bodySmall),
                              Text(
                                m.source ?? '${m.tone.name}, ${m.theme.name}',
                                style: t.labelSmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
            ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Motivation')),
    body: ListView(
      key: const ValueKey('motivation-list'),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
      children: [_top(), _types(), _library()],
    ),
  );
}
