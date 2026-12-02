// The persistent "is anything leaving this phone?" indicator (ADDENDUM Z,
// VISIBLE SENDING layer a): one slim strip under the status bar on every main
// screen. Grey lock = off, green lock = backed up, moving arrow = sending,
// amber = paused, red = not backed up / signed out. Tap = Data activity.
import 'package:flutter/material.dart';

import '../vault/status.dart';

/// Backup colours, readable in light and dark (>= 4.5:1 on the surface).
class VaultTone {
  const VaultTone(this.fg, this.bg);
  final Color fg, bg;

  static VaultTone of(BuildContext context, VaultState s) {
    final cs = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return switch (s) {
      VaultState.off => VaultTone(cs.onSurfaceVariant, cs.surfaceContainerHigh),
      VaultState.idle => dark
          ? const VaultTone(Color(0xFF8CE0A4), Color(0xFF16351F))
          : const VaultTone(Color(0xFF17692F), Color(0xFFDDF3E2)),
      VaultState.sending => VaultTone(cs.onPrimaryContainer, cs.primaryContainer),
      VaultState.paused => dark
          ? const VaultTone(Color(0xFFF5C76A), Color(0xFF3D2E0B))
          : const VaultTone(Color(0xFF7A4F00), Color(0xFFFCEFD0)),
      VaultState.error || VaultState.revoked => VaultTone(cs.onErrorContainer, cs.errorContainer),
    };
  }
}

String _two(int n) => n.toString().padLeft(2, '0');
const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// "10:32" today, "21 Oct" on another day (local time).
String backupTime(DateTime at, DateTime now) {
  final l = at.toLocal(), n = now.toLocal();
  if (l.year == n.year && l.month == n.month && l.day == n.day) return '${_two(l.hour)}:${_two(l.minute)}';
  return '${l.day} ${_months[l.month - 1]}';
}

String pauseText(PauseReason? r) => switch (r) {
  PauseReason.noWifi => 'Paused: no Wi-Fi',
  PauseReason.notCharging => 'Paused: not charging',
  PauseReason.offline => 'Paused: server not reachable',
  PauseReason.askDeclined => 'Paused: you said Not now',
  PauseReason.user || null => 'Paused by you',
};

String errorText(ErrorReason? r) => switch (r) {
  ErrorReason.quota => 'Not backed up: server storage full',
  ErrorReason.noKey => 'Not backed up: key missing on this phone',
  ErrorReason.unauthorized => 'Not backed up: log in again',
  ErrorReason.rejected => 'Not backed up: server refused',
  ErrorReason.server || null => 'Not backed up: server problem',
};

/// The one line the indicator shows for [s].
String indicatorText(VaultStatus s, DateTime now) => switch (s.state) {
  VaultState.off => 'Nothing leaves this phone',
  VaultState.idle => s.lastBackupAt == null
      ? 'Backup on: nothing sent yet'
      : 'Backed up ${backupTime(s.lastBackupAt!, now)}${s.pending > 0 ? ' - ${s.pending} waiting' : ''}',
  VaultState.sending => s.total > 0 ? 'Sending ${s.done} of ${s.total} (encrypted)' : 'Sending (encrypted)',
  VaultState.paused => pauseText(s.pause),
  VaultState.error => errorText(s.error),
  VaultState.revoked => 'Signed out: not backed up',
};

IconData indicatorIcon(VaultState s) => switch (s) {
  VaultState.off => Icons.lock_outline,
  VaultState.idle => Icons.lock,
  VaultState.sending => Icons.arrow_upward,
  VaultState.paused => Icons.pause_circle_outline,
  VaultState.error => Icons.error_outline,
  VaultState.revoked => Icons.no_accounts_outlined,
};

/// The slim header strip. [onTap] opens the Data activity screen.
class VaultIndicator extends StatelessWidget {
  const VaultIndicator({super.key, required this.status, required this.onTap, this.now});
  final VaultStatus status;
  final VoidCallback onTap;

  /// Clock for "Backed up 10:32" (tests); defaults to now.
  final DateTime Function()? now;

  @override
  Widget build(BuildContext context) {
    final tone = VaultTone.of(context, status.state);
    final text = indicatorText(status, (now ?? DateTime.now)());
    return Semantics(
      button: true,
      label: '$text. Opens data activity',
      excludeSemantics: true,
      child: Material(
        key: const ValueKey('vault-indicator'),
        color: tone.bg,
        child: InkWell(
          onTap: onTap,
          enableFeedback: false, // haptics policy: ordinary taps are silent
          child: SizedBox(
            height: 40,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  status.isSending
                      ? _SendingArrow(color: tone.fg)
                      : Icon(indicatorIcon(status.state), size: 18, color: tone.fg),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      text,
                      key: const ValueKey('vault-indicator-text'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: tone.fg, fontSize: 13.5, fontWeight: FontWeight.w600),
                    ),
                  ),
                  Icon(Icons.chevron_right, size: 18, color: tone.fg),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// An arrow that rises while sending (still when reduced motion is on).
class _SendingArrow extends StatefulWidget {
  const _SendingArrow({required this.color});
  final Color color;

  @override
  State<_SendingArrow> createState() => _SendingArrowState();
}

class _SendingArrowState extends State<_SendingArrow> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (still) {
      _c.stop();
      _c.value = 0.5;
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 18,
    height: 18,
    child: ClipRect(
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, child) {
          final v = _c.value;
          return Opacity(
            opacity: v < 0.75 ? 1 : (1 - (v - 0.75) * 4).clamp(0.0, 1.0),
            child: Transform.translate(offset: Offset(0, 8 - 14 * v), child: child),
          );
        },
        child: Icon(Icons.arrow_upward, size: 18, color: widget.color),
      ),
    ),
  );
}

/// Bigger status block for the Data activity screen.
class VaultStatusCard extends StatelessWidget {
  const VaultStatusCard({super.key, required this.status, required this.detail, this.now});
  final VaultStatus status;
  final String detail;
  final DateTime Function()? now;

  @override
  Widget build(BuildContext context) {
    final tone = VaultTone.of(context, status.state);
    final t = Theme.of(context).textTheme;
    return Card(
      key: const ValueKey('vault-status-card'),
      margin: EdgeInsets.zero,
      color: tone.bg,
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            status.isSending
                ? _SendingArrow(color: tone.fg)
                : Icon(indicatorIcon(status.state), size: 28, color: tone.fg),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(indicatorText(status, (now ?? DateTime.now)()), style: t.titleMedium?.copyWith(color: tone.fg)),
                  const SizedBox(height: 4),
                  Text(detail, style: t.bodyMedium?.copyWith(color: tone.fg)),
                  if (status.isSending && status.total > 0) ...[
                    const SizedBox(height: 10),
                    LinearProgressIndicator(
                      value: status.done / status.total,
                      color: tone.fg,
                      backgroundColor: tone.fg.withValues(alpha: 0.2),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
