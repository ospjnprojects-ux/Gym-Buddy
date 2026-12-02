/// Small building blocks of Settings -> Reminders (0.11.0): the section card,
/// a 24-hour clock picker, compact time and minute rows, and the two
/// explanation dialogs (notification permission, gym presence disclosure).
library;

import 'package:flutter/material.dart';

import '../reminders/time_math.dart';
import '../steppers.dart' show RepeatButton;
import '../theme.dart';

/// One section of the Reminders page: icon badge, title, optional switch
/// on the right, then its body. [shotKey] wraps it in a RepaintBoundary
/// (golden images of single sections).
class ReminderSection extends StatelessWidget {
  const ReminderSection({
    super.key,
    required this.icon,
    required this.title,
    required this.children,
    this.subtitle,
    this.trailing,
    this.shotKey,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final List<Widget> children;
  final Key? shotKey;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final card = Padding(
      padding: const EdgeInsets.only(top: 12),
      // A Material (not a DecoratedBox): the list tiles inside paint their
      // ink on it.
      child: Material(
        color: dark ? scheme.surfaceContainer : scheme.surfaceContainerLowest,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: scheme.outlineVariant.withValues(alpha: dark ? 0.35 : 0.55)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: const BoxDecoration(shape: BoxShape.circle, gradient: brandGradient),
                    child: Icon(icon, size: 18, color: Colors.white),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                        if (subtitle != null)
                          Text(subtitle!, style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                      ],
                    ),
                  ),
                  ?trailing,
                ],
              ),
              if (children.isNotEmpty) const SizedBox(height: 6),
              ...children,
            ],
          ),
        ),
      ),
    );
    return shotKey == null ? card : RepaintBoundary(key: shotKey, child: card);
  }
}

/// Muted explanatory text inside a section.
class ReminderNote extends StatelessWidget {
  const ReminderNote(this.text, {super.key, this.icon});
  final String text;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final st = Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant, height: 1.35);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: icon == null
          ? Text(text, style: st)
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, size: 16, color: scheme.primary),
                const SizedBox(width: 6),
                Expanded(child: Text(text, style: st)),
              ],
            ),
    );
  }
}

/// A 24-hour clock picker; null when cancelled.
Future<int?> pickMinutes(BuildContext context, int initial, {String? help}) async {
  final t = await showTimePicker(
    context: context,
    initialTime: TimeOfDay(hour: (initial ~/ 60) % 24, minute: initial % 60),
    helpText: help,
    initialEntryMode: TimePickerEntryMode.dial,
    builder: (c, child) => MediaQuery(
      data: MediaQuery.of(c).copyWith(alwaysUse24HourFormat: true),
      child: child!,
    ),
  );
  return t == null ? null : t.hour * 60 + t.minute;
}

/// "Label ............ 19:00 >" - tap to pick a time.
class TimeRow extends StatelessWidget {
  const TimeRow({super.key, required this.label, required this.minutes, required this.onPick, this.enabled = true});
  final String label;
  final int minutes;
  final ValueChanged<int> onPick;
  final bool enabled;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 4),
    dense: true,
    enabled: enabled,
    title: Text(label),
    trailing: _TimeText(minutesText(minutes), enabled: enabled),
    onTap: () async {
      final m = await pickMinutes(context, minutes, help: label);
      if (m != null) onPick(m);
    },
  );
}

class _TimeText extends StatelessWidget {
  const _TimeText(this.text, {this.enabled = true});
  final String text;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: enabled ? 0.12 : 0.05),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontWeight: FontWeight.w800,
          fontSize: 15,
          color: enabled ? scheme.primary : scheme.onSurfaceVariant,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}

/// "Label     -  45 min  +" (holding repeats; silent).
class MinutesRow extends StatelessWidget {
  const MinutesRow({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.min = 0,
    this.max = 240,
    this.step = 5,
    this.unit = 'min',
    this.enabled = true,
  });

  final String label;
  final int value, min, max, step;
  final String unit;
  final ValueChanged<int> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final row = Padding(
      padding: const EdgeInsets.fromLTRB(4, 2, 0, 2),
      child: Row(
        children: [
          Expanded(child: Text(label, style: t.bodyMedium)),
          RepeatButton(icon: Icons.remove, onStep: enabled && value > min ? () => onChanged((value - step).clamp(min, max)) : () {}),
          SizedBox(
            width: 70,
            child: Text(
              '$value $unit',
              textAlign: TextAlign.center,
              style: t.titleSmall?.copyWith(fontWeight: FontWeight.w800),
            ),
          ),
          RepeatButton(icon: Icons.add, onStep: enabled && value < max ? () => onChanged((value + step).clamp(min, max)) : () {}),
        ],
      ),
    );
    return enabled ? row : Opacity(opacity: 0.45, child: IgnorePointer(child: row));
  }
}

/// A small status line: dot + text.
class StatusLine extends StatelessWidget {
  const StatusLine({super.key, required this.label, required this.value, this.ok});
  final String label, value;

  /// true green, false amber, null neutral.
  final bool? ok;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final c = ok == null
        ? scheme.outline
        : ok!
        ? const Color(0xFF2E9E6A)
        : const Color(0xFFE08A00);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3, horizontal: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Container(width: 8, height: 8, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(label, style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13)),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: scheme.onSurface),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- dialogs

/// The explanation before Android 13's notification permission dialog (or,
/// when [blocked], before the app's notification settings). True = go on.
Future<bool> showNotificationExplainer(BuildContext context, {bool blocked = false}) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => NotificationExplainer(blocked: blocked),
    ) ??
    false;

class NotificationExplainer extends StatelessWidget {
  const NotificationExplainer({super.key, this.blocked = false});
  final bool blocked;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    Widget point(IconData i, String s) => Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(i, size: 20, color: Theme.of(context).colorScheme.primary),
          const SizedBox(width: 10),
          Expanded(child: Text(s, style: t.bodyMedium)),
        ],
      ),
    );
    return AlertDialog(
      key: const ValueKey('notif-explainer'),
      icon: const Icon(Icons.notifications_active_outlined, size: 32),
      title: Text(blocked ? 'Notifications are off' : 'Allow notifications?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              blocked
                  ? 'Android blocks notifications for Gym Buddy. Turn them on in the app settings, then come back.'
                  : 'Gym Buddy shows reminders as notifications. Android asks you once to allow them.',
              style: t.bodyMedium,
            ),
            point(Icons.backpack_outlined, 'Get ready and time to leave for the gym'),
            point(Icons.monitor_weight_outlined, 'Weigh-ins and a weekly progress photo, if you want them'),
            point(Icons.local_fire_department_outlined, 'Your weekly goal or streak at risk'),
            point(Icons.do_not_disturb_on_outlined, 'At most 4 a day, never in quiet hours; each one can be turned off'),
          ],
        ),
      ),
      actions: [
        TextButton(key: const ValueKey('notif-not-now'), onPressed: () => Navigator.pop(context, false), child: const Text('Not now')),
        FilledButton(
          key: const ValueKey('notif-continue'),
          onPressed: () => Navigator.pop(context, true),
          child: Text(blocked ? 'Open settings' : 'Continue'),
        ),
      ],
    );
  }
}

/// The plain-language disclosure before gym presence is switched on. True = agreed.
Future<bool> showPresenceDisclosure(BuildContext context, {String allTheTime = 'Allow all the time'}) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => PresenceDisclosure(allTheTime: allTheTime),
    ) ??
    false;

class PresenceDisclosure extends StatelessWidget {
  const PresenceDisclosure({super.key, this.allTheTime = 'Allow all the time'});

  /// The system's own label of the background option.
  final String allTheTime;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    Widget point(IconData i, String s) => Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(i, size: 20, color: scheme.primary),
          const SizedBox(width: 10),
          Expanded(child: Text(s, style: t.bodyMedium)),
        ],
      ),
    );
    return AlertDialog(
      key: const ValueKey('presence-disclosure'),
      icon: const Icon(Icons.share_location_outlined, size: 32),
      title: const Text('Use your location for gym presence?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Gym Buddy can notice when you arrive at or leave one of your saved gyms, '
              'even when the app is closed.',
              style: t.bodyMedium,
            ),
            point(Icons.place_outlined, 'Android watches a circle around each saved gym. There is no route tracking and no constant GPS.'),
            point(Icons.alarm_on_outlined, 'Your arrival time counts for the gym-time score, and no "time to go" nudges come while you are there.'),
            point(Icons.phone_android_outlined, 'Visits stay on this phone for 90 days. They are never synced or sent anywhere.'),
            point(Icons.settings_outlined, 'Android will ask for location twice: first while using the app, then "$allTheTime".'),
            const SizedBox(height: 8),
            Text('You can turn this off any time here.', style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
          ],
        ),
      ),
      actions: [
        TextButton(key: const ValueKey('presence-no'), onPressed: () => Navigator.pop(context, false), child: const Text('No thanks')),
        FilledButton(key: const ValueKey('presence-agree'), onPressed: () => Navigator.pop(context, true), child: const Text('Turn on')),
      ],
    );
  }
}
