/// Settings > Diagnostics (ADDENDUM D2-A): the problem reports kept on this
/// phone (list, detail with the exact text that is sent, Copy, Send, Clear),
/// the 'Send problem reports' setting shown read-only (it is changed in
/// Settings > Privacy and backup; the line links there) and a manual
/// 'Send report' that always works.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'diag_prompt.dart' show exactWireText, monoStyle;
import 'diag_report.dart';
import 'diag_store.dart';
import 'diagnostics.dart';
import 'outbox.dart' show OutboxOutcome;

const diagWhatText =
    'A report holds the app version, phone model, Android version, the screen, the error '
    'and the names of the last screens. Never your food, workouts, notes, names, places, '
    'photos, barcodes or passwords. It goes only to your own server.';

/// One line in Settings.
class DiagnosticsSettingsEntry extends StatelessWidget {
  const DiagnosticsSettingsEntry({super.key, this.onShowSetting});

  /// Brings Settings' 'Send problem reports' row into view (passed on to
  /// [DiagnosticsScreen]'s link).
  final VoidCallback? onShowSetting;

  @override
  Widget build(BuildContext context) => Card(
    key: const ValueKey('settings-diagnostics'),
    margin: const EdgeInsets.only(top: 8),
    child: ListTile(
      minTileHeight: 64,
      leading: const Icon(Icons.bug_report_outlined),
      title: const Text('Diagnostics'),
      subtitle: const Text('Problem reports: look at them, copy them or send them to your server'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          settings: const RouteSettings(name: 'DiagnosticsScreen'),
          builder: (_) => DiagnosticsScreen(onShowSetting: onShowSetting),
        ),
      ),
    ),
  );
}

String _two(int n) => n.toString().padLeft(2, '0');

/// Local 'yyyy-mm-dd hh:mm'.
String whenText(DateTime t) {
  final l = t.toLocal();
  return '${l.year}-${_two(l.month)}-${_two(l.day)} ${_two(l.hour)}:${_two(l.minute)}';
}

const stateLabels = {
  DiagState.local: 'On this phone',
  DiagState.queued: 'Waiting to send',
  DiagState.sent: 'Sent',
  DiagState.rejected: 'Not accepted',
};

const kindLabels = {kindError: 'Error', kindCrash: 'Crash', kindManual: 'Manual report'};

IconData _kindIcon(String kind) => switch (kind) {
  kindCrash => Icons.dangerous_outlined,
  kindManual => Icons.assignment_outlined,
  _ => Icons.error_outline,
};

/// Plain words for what a Send did.
String sendOutcomeText(OutboxOutcome o) {
  if (o.busy) return 'Already sending, one moment.';
  if (o.sent > 0) return o.sent == 1 ? 'Sent to your server.' : 'Sent ${o.sent} reports to your server.';
  if (o.rejected > 0) return 'Your server did not accept the report.';
  if (o.remaining == 0) return 'Nothing to send.';
  return switch (o.status) {
    0 => 'Could not reach your server. It is kept and sent later.',
    401 || 403 => 'Sign in to your server first. It is kept and sent later.',
    404 || 405 => 'Your server cannot take reports yet. It is kept for later.',
    426 => 'Update the app first. It is kept for later.',
    429 => 'Too many tries. It is sent again later.',
    _ => 'Not sent (HTTP ${o.status}). It is tried again later.',
  };
}

class _StateChip extends StatelessWidget {
  const _StateChip(this.state);
  final DiagState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final c = switch (state) {
      DiagState.sent => Colors.green.shade700,
      DiagState.queued => scheme.primary,
      DiagState.rejected => scheme.error,
      DiagState.local => scheme.outline,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(border: Border.all(color: c), borderRadius: BorderRadius.circular(12)),
      child: Text(stateLabels[state]!, style: TextStyle(color: c, fontSize: 12, fontWeight: FontWeight.w600)),
    );
  }
}

class DiagnosticsScreen extends StatefulWidget {
  const DiagnosticsScreen({super.key, this.onShowSetting});

  /// Called after the 'Change it in Settings' link closed this screen, so
  /// Settings can bring its 'Send problem reports' row into view.
  final VoidCallback? onShowSetting;

  @override
  State<DiagnosticsScreen> createState() => _DiagnosticsScreenState();
}

class _DiagnosticsScreenState extends State<DiagnosticsScreen> {
  bool _busy = false;
  late final DiagStore _store = Diagnostics.store;

  @override
  void initState() {
    super.initState();
    _store.changes.addListener(_changed);
    DiagPrefs.mode.addListener(_changed);
    _store.load();
    DiagPrefs.load();
  }

  @override
  void dispose() {
    _store.changes.removeListener(_changed);
    DiagPrefs.mode.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _snack(String s) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(s)));

  Future<void> _sendManual() async {
    setState(() => _busy = true);
    try {
      final r = await Diagnostics.snapshot();
      final o = await Diagnostics.queue(r, force: true);
      if (mounted) _snack(sendOutcomeText(o));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Clear problem reports?'),
        content: const Text(
          'Removes every report kept on this phone. Reports already sent stay on your server.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(
            key: const ValueKey('diag-clear-confirm'),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (ok == true) {
      _store.clear();
      if (mounted) _snack('Cleared.');
    }
  }

  /// Back to Settings, at its 'Send problem reports' row.
  void _openSetting() {
    Navigator.of(context).maybePop();
    widget.onShowSetting?.call();
  }

  /// 'Send problem reports' is changed only in Settings > Privacy and backup
  /// (0.17.0): here it is a read-only line with a link back to that row.
  Widget _settingCard() {
    final t = Theme.of(context).textTheme;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            key: const ValueKey('diag-mode'),
            minTileHeight: 64,
            leading: const Icon(Icons.outbox_outlined),
            title: Text(
              'Send problem reports: ${sendModeLabels[DiagPrefs.mode.value]}',
              key: const ValueKey('diag-mode-value'),
            ),
            subtitle: const Text('Change it in Settings > Privacy and backup'),
            trailing: const Icon(Icons.chevron_right),
            onTap: _openSetting,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
            child: Text(diagWhatText, style: t.bodySmall),
          ),
        ],
      ),
    );
  }

  Widget _row(DiagReport r) => ListTile(
    key: ValueKey('diag-row-${r.clientId}'),
    leading: Icon(_kindIcon(r.kind)),
    title: Text(
      r.kind == kindManual ? kindLabels[kindManual]! : r.errorType,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ),
    subtitle: Text(
      '${r.screen.isEmpty ? 'unknown screen' : r.screen}\n${whenText(r.occurredAt)}'
      '${r.repeats > 0 ? ' - ${r.repeats + 1} times' : ''}',
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    ),
    isThreeLine: true,
    trailing: _StateChip(r.state),
    onTap: () => Navigator.of(context).push(
      MaterialPageRoute<void>(
        settings: const RouteSettings(name: 'DiagReportScreen'),
        builder: (_) => DiagReportScreen(report: r),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final items = _store.all;
    final waiting = items.where((r) => r.state == DiagState.queued).length;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Diagnostics'),
        actions: [
          IconButton(
            key: const ValueKey('diag-clear'),
            tooltip: 'Clear',
            onPressed: items.isEmpty ? null : _clear,
            icon: const Icon(Icons.delete_sweep_outlined),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 16),
        children: [
          _settingCard(),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
            child: Text(
              items.isEmpty
                  ? 'No problems recorded.'
                  : '${items.length} report${items.length == 1 ? '' : 's'} on this phone'
                        '${waiting > 0 ? ', $waiting waiting to send' : ''}',
              style: Theme.of(context).textTheme.labelLarge,
            ),
          ),
          if (items.isEmpty)
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 4, 20, 0),
              child: Text('Errors are kept here (the last 200) so you can look at them and send them.'),
            ),
          for (final r in items) _row(r),
        ],
      ),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: FilledButton.icon(
          key: const ValueKey('diag-send-manual'),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
          onPressed: _busy ? null : _sendManual,
          icon: const Icon(Icons.send_outlined),
          label: const Text('Send report', style: TextStyle(fontSize: 17)),
        ),
      ),
    );
  }
}

/// One report: its facts and EXACTLY the text that is sent, Copy and Send.
class DiagReportScreen extends StatefulWidget {
  const DiagReportScreen({super.key, required this.report});
  final DiagReport report;

  @override
  State<DiagReportScreen> createState() => _DiagReportScreenState();
}

class _DiagReportScreenState extends State<DiagReportScreen> {
  bool _busy = false;

  void _snack(String s) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(s)));

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.report.toPlainText()));
    if (mounted) _snack('Copied.');
  }

  Future<void> _send() async {
    setState(() => _busy = true);
    try {
      final o = await Diagnostics.queue(widget.report, force: true);
      if (mounted) _snack(sendOutcomeText(o));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.report;
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    Widget fact(String k, String v) => Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 92, child: Text(k, style: t.bodySmall)),
          Expanded(child: Text(v.isEmpty ? '-' : v)),
        ],
      ),
    );
    return Scaffold(
      appBar: AppBar(title: Text(kindLabels[r.kind] ?? 'Report')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            children: [
              Expanded(child: Text(r.errorType, style: t.titleMedium)),
              _StateChip(r.state),
            ],
          ),
          const SizedBox(height: 10),
          fact('Screen', r.screen),
          fact('When', '${whenText(r.occurredAt)}${r.repeats > 0 ? '  (${r.repeats + 1} times)' : ''}'),
          fact('App', '${r.appVersion} (build ${r.build})'),
          fact('Phone', '${r.deviceModel}, Android ${r.android}'),
          fact('Memory', r.freeMb == null ? '' : '${r.freeMb} MB free of ${r.totalMb ?? '?'} MB'),
          fact('Message', r.message),
          const SizedBox(height: 12),
          Text('This is exactly what is sent:', style: t.labelLarge),
          const SizedBox(height: 6),
          Container(
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(8),
            ),
            padding: const EdgeInsets.all(10),
            child: SelectableText(exactWireText(r), key: const ValueKey('diag-exact'), style: monoStyle),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                key: const ValueKey('diag-copy'),
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                onPressed: _copy,
                icon: const Icon(Icons.copy),
                label: const Text('Copy'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton.icon(
                key: const ValueKey('diag-send'),
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                onPressed: _busy || r.state == DiagState.sent ? null : _send,
                icon: const Icon(Icons.send_outlined),
                label: Text(r.state == DiagState.sent ? 'Sent' : 'Send'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
