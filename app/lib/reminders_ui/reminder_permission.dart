/// The friendly notification-permission sheet (0.12.3, ADDENDUM Y).
///
/// Reminders are on by default, but Android 13+ only shows them after the
/// user allowed notifications. On the first launch after the update (and
/// whenever the master switch is on but the permission is missing) the app
/// shows ONE in-app sheet before the Android prompt: "Allow reminders?
/// Weigh-in, gym time, streak" with Allow / Not now. "Not now" leaves the
/// banner on the Reminders page ("Notifications are off. Turn on") and the
/// sheet comes back by itself at most once a week. A permanently denied
/// permission gets an "Open settings" button instead. Never inside a
/// workout (a running workout or an open workout page).
library;

import 'package:flutter/material.dart';

import '../native/native.dart';
import '../nfc_ui.dart' show OpenSession;
import '../theme.dart';
import 'reminder_hub.dart';

/// The sheet comes back by itself at most this often.
const permissionPromptEvery = Duration(days: 7);

/// Whether the app may show the permission sheet by itself now.
bool shouldAutoPrompt({
  required bool enabled,
  required NativePermission permission,
  required DateTime now,
  DateTime? lastPrompt,
  bool inWorkout = false,
}) {
  if (!enabled || permission == NativePermission.granted || inWorkout) return false;
  return lastPrompt == null || now.difference(lastPrompt) >= permissionPromptEvery;
}

enum PermissionChoice { allow, notNow }

/// The automatic prompt can be switched off (tests turn it off globally in
/// test_support.dart so unrelated HomeShell tests never see the sheet).
class AutoPrompt {
  AutoPrompt._();
  static bool enabled = true;
}

/// Shows the sheet; null when it was dismissed (counts as "Not now").
Future<PermissionChoice?> showReminderPermissionSheet(BuildContext context, {bool blocked = false}) =>
    showModalBottomSheet<PermissionChoice>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => ReminderPermissionSheet(blocked: blocked),
    );

class ReminderPermissionSheet extends StatelessWidget {
  const ReminderPermissionSheet({super.key, this.blocked = false});

  /// Android will not ask again: the button opens the system settings.
  final bool blocked;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    Widget row(IconData icon, String title, String sub) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(color: scheme.primary.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(12)),
            child: Icon(icon, color: scheme.primary, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
                Text(sub, style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
              ],
            ),
          ),
        ],
      ),
    );
    return SafeArea(
      key: const ValueKey('perm-sheet'),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 64,
                height: 64,
                decoration: const BoxDecoration(shape: BoxShape.circle, gradient: brandGradient),
                child: const Icon(Icons.notifications_active_outlined, color: Colors.white, size: 32),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              blocked ? 'Notifications are off' : 'Allow reminders?',
              textAlign: TextAlign.center,
              style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 4),
            Text(
              'Weigh-in, gym time, streak',
              textAlign: TextAlign.center,
              style: t.titleSmall?.copyWith(color: scheme.primary, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 12),
            row(Icons.monitor_weight_outlined, 'Weigh-in', 'In the morning, only when no weight is logged yet'),
            row(Icons.alarm_on_rounded, 'Gym time', 'Get ready, and when to leave to be there on time'),
            row(Icons.local_fire_department_outlined, 'Streak and daily check', 'In the evening, only what is still missing'),
            const SizedBox(height: 8),
            Text(
              blocked
                  ? 'Android blocks notifications for Gym Buddy. Turn them on in the app settings.'
                  : 'At most 4 a day, never at night. Change them any time in Reminders.',
              textAlign: TextAlign.center,
              style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            FilledButton(
              key: const ValueKey('perm-allow'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              onPressed: () => Navigator.of(context).pop(PermissionChoice.allow),
              child: Text(blocked ? 'Open settings' : 'Allow'),
            ),
            const SizedBox(height: 4),
            TextButton(
              key: const ValueKey('perm-notnow'),
              style: TextButton.styleFrom(minimumSize: const Size.fromHeight(48)),
              onPressed: () => Navigator.of(context).pop(PermissionChoice.notNow),
              child: const Text('Not now'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Sheet, then (Allow) the Android prompt or, when Android will not ask
/// again, the app's notification settings. Returns the permission after it.
/// Used by the automatic prompt and the "Turn on" banner.
Future<NativePermission> askForNotifications(BuildContext context, ReminderHub hub) async {
  final n = NativeNotifications.current;
  var p = await n.permissionStatus();
  if (p == NativePermission.granted || !context.mounted) return p;
  final blocked = p == NativePermission.blocked;
  final choice = await showReminderPermissionSheet(context, blocked: blocked);
  if (choice != PermissionChoice.allow) return p;
  if (blocked) {
    await n.openSettings();
    return p;
  }
  p = await n.requestPermission();
  if (p == NativePermission.granted) await hub.refresh('permission');
  return p;
}

/// The automatic prompt (HomeShell, after the first frame): only when
/// reminders are on, the permission is missing, no workout is running or
/// open and the sheet was not shown in the last 7 days. Returns true when
/// the sheet was shown.
Future<bool> maybeAutoPrompt(BuildContext context, ReminderHub hub) async {
  if (!AutoPrompt.enabled) return false;
  try {

    final now = hub.clock();
    final s = await hub.scheduler.settings();
    final p = await NativeNotifications.current.permissionStatus();
    final last = await hub.tickLog.getMark(markPromptedAt);
    var inWorkout = OpenSession.current != null;
    if (!inWorkout && s.enabled && p != NativePermission.granted) {
      try {
        inWorkout = (await hub.source.workouts()).any((w) => !w.deleted && w.isRunning);
      } catch (_) {}
    }
    if (!shouldAutoPrompt(
      enabled: s.enabled,
      permission: p,
      now: now,
      lastPrompt: last == null ? null : DateTime.fromMillisecondsSinceEpoch(last),
      inWorkout: inWorkout,
    )) {
      return false;
    }
    if (!context.mounted) return false;
    await hub.tickLog.setMark(markPromptedAt, now.millisecondsSinceEpoch);
    if (!context.mounted) return false;
    await askForNotifications(context, hub);
    return true;
  } catch (_) {
    return false;
  }
}
