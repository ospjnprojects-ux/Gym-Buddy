// Data activity (ADDENDUM Z, VISIBLE SENDING b): live status, every send in
// a log (time, what, how many, how big, to which address, result), Back up
// now / Pause, "Ask me before each send", "Prove it is scrambled", and the
// one-time offer to delete the OLD readable copies on the server.
import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../privacy_screen.dart' show purgeError, purgeSummary;
import '../vault/status.dart';
import '../vault/vault_store.dart';
import 'backup_setup.dart';
import 'pin_practice.dart';
import 'pin_restore.dart';
import 'prove_it.dart';
import 'vault_holder.dart';
import 'vault_indicator.dart';
import 'vault_widgets.dart';

class DataActivityScreen extends StatefulWidget {
  const DataActivityScreen({super.key, required this.holder, this.purgeOld, this.now});
  final VaultHolder holder;

  /// Deletes the OLD readable data (POST /api/me/purge); replaceable in tests.
  final Future<Map<String, int>> Function()? purgeOld;
  final DateTime Function()? now;

  @override
  State<DataActivityScreen> createState() => _DataActivityScreenState();
}

class _DataActivityScreenState extends State<DataActivityScreen> {
  VaultSettings? _settings;
  List<ActivityEntry> _log = const [];
  int _pending = 0;
  bool _busy = false;
  bool _kdfBusy = false;
  String? _kdfResult;

  VaultHolder get h => widget.holder;

  @override
  void initState() {
    super.initState();
    h.revision.addListener(_reload);
    _reload();
    unawaited(h.refreshRecovery()); // local only
  }

  /// "KDF speed test": one real Argon2id derivation with the production
  /// parameters, in a background isolate, timed on this phone.
  Future<void> _kdfTest() async {
    if (_kdfBusy) return;
    setState(() {
      _kdfBusy = true;
      _kdfResult = null;
    });
    String text;
    try {
      final d = await h.kdfBenchmark();
      final p = h.recoveryParams;
      text = 'One PIN check takes ${(d.inMilliseconds / 1000).toStringAsFixed(1)} s on this phone '
          '(Argon2id, ${p.memoryKiB ~/ 1024} MiB, ${p.iterations} passes).';
    } catch (e) {
      text = 'The speed test failed (${e.runtimeType}).';
    }
    if (!mounted) return;
    setState(() {
      _kdfBusy = false;
      _kdfResult = text;
    });
  }

  @override
  void dispose() {
    h.revision.removeListener(_reload);
    super.dispose();
  }

  Future<void> _reload() async {
    final s = await h.sync();
    if (s == null) return;
    final st = await s.store.settings();
    final log = await s.store.activity(limit: 100);
    final pending = st.enabled ? await s.pendingCount(st) : 0;
    if (!mounted) return;
    setState(() {
      _settings = st;
      _log = log;
      _pending = pending;
    });
  }

  Future<void> _setUp() async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => BackupSetupScreen(holder: h)));
    await _reload();
  }

  Future<void> _backupNow() async {
    setState(() => _busy = true);
    await h.backupNow();
    if (mounted) setState(() => _busy = false);
    await _reload();
  }

  Future<void> _togglePause(bool paused) async {
    final s = await h.sync();
    if (s == null) return;
    paused ? await s.resume() : await s.pause();
    h.revision.value++;
    if (paused) unawaited(h.backupNow());
  }

  Future<void> _set(Future<void> Function() f) async {
    await f();
    h.revision.value++;
  }

  Future<void> _turnOff() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Turn backup off?'),
        content: const Text(
          'Nothing will be sent from now on. What is already on the server stays there (scrambled), '
          'and your key stays on this phone so you can turn it on again without setting anything up. Your PIN and object keep working.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('turn-off-confirm'), onPressed: () => Navigator.pop(ctx, true), child: const Text('Turn off')),
        ],
      ),
    );
    if (ok != true) return;
    final s = await h.sync();
    await s?.disable();
    h.revision.value++;
  }

  Future<void> _showWords() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Show your recovery words?'),
        content: const Text('Make sure nobody can see your screen. Screenshots are blocked while they are shown.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Show')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final s = await h.sync();
    final words = s == null ? null : await s.keyManager.exportPhrase(s.userId);
    if (words == null || !mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => ShowWordsScreen(holder: h, words: words)));
  }

  Future<void> _deleteOld() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete my old readable data from the server?'),
        content: const Text(
          'Before encryption, the categories you had switched on were sent to your server readable. '
          'This deletes those old copies (workouts, sessions, notes, places, machines, exercises, day marks, food, check-in files). '
          'Your encrypted backup and your feedback stay. Nothing on this phone is touched. This cannot be undone.',
        ),
        actions: [
          TextButton(key: const ValueKey('old-cancel'), onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            key: const ValueKey('old-confirm'),
            style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error, foregroundColor: Theme.of(ctx).colorScheme.onError),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete old copies'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    String msg;
    var done = false;
    try {
      msg = purgeSummary(await (widget.purgeOld ?? Api.purgeMyData)());
      done = true;
    } catch (e) {
      msg = purgeError(e);
    }
    if (done) await h.settleOldDataOffer('done');
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  String _detail(VaultStatus st, VaultSettings s) {
    final host = h.transport?.host ?? '';
    final to = host.isEmpty ? '' : ' Server: $host.';
    final base = switch (st.state) {
      VaultState.off => 'Backup is off. Nothing is sent to any server. Your data stays on this phone.',
      VaultState.revoked => 'This phone was signed out. Nothing is sent. Your data and your key stay here; log in again to continue.',
      VaultState.sending => 'Only scrambled data is sent.$to',
      _ => '${_pending == 0 ? 'Nothing waiting.' : '$_pending item${_pending == 1 ? '' : 's'} waiting to be sent.'}$to',
    };
    final rs = h.recoveryState.value;
    return s.enabled || rs.hasKey ? '$base\n${rs.line}.' : base;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([h.status, h.recoveryState]),
    builder: (context, _) {
      final st = h.status.value;
      final s = _settings;
      final on = s != null && s.enabled;
      return Scaffold(
        appBar: AppBar(title: const Text('Data activity')),
        body: s == null
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                key: const ValueKey('activity-list'),
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                children: [
                  VaultStatusCard(status: st, detail: _detail(st, s), now: widget.now),
                  if (on) PracticeCard(holder: h, margin: const EdgeInsets.only(top: 12)),
                  if (!on) ..._offPart(context),
                  if (on) ..._onPart(context, st, s),
                  const SizedBox(height: 20),
                  Text('Send log', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 4),
                  Text('Every send and receive of the last 90 days. Kept on this phone only.', style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(height: 8),
                  if (_log.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Text('Nothing was sent yet.', key: const ValueKey('log-empty'), style: Theme.of(context).textTheme.bodyLarge),
                    )
                  else
                    Card(
                      margin: EdgeInsets.zero,
                      child: Column(children: [for (final e in _log) ActivityTile(entry: e, now: widget.now)]),
                    ),
                  const SizedBox(height: 20),
                  _kdfTile(context),
                ],
              ),
        bottomNavigationBar: s == null ? null : _actions(context, st, s),
      );
    },
  );

  List<Widget> _offPart(BuildContext context) => [
    const SizedBox(height: 16),
    const EncryptionDiagram(),
    const SizedBox(height: 12),
    Text(
      'Turn on the encrypted backup to keep a copy on your server that only you can open: with a 6-digit PIN and an object you remember.',
      style: Theme.of(context).textTheme.bodyLarge,
    ),
  ];

  /// For testing on the phone: how long one PIN check (Argon2id) takes.
  Widget _kdfTile(BuildContext context) => Card(
    margin: EdgeInsets.zero,
    child: ListTile(
      key: const ValueKey('kdf-speed-test'),
      minTileHeight: 56,
      leading: _kdfBusy
          ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 3))
          : const Icon(Icons.speed),
      title: const Text('KDF speed test (for testing)'),
      subtitle: Text(
        _kdfBusy ? 'Working... this takes a few seconds' : (_kdfResult ?? 'Times one PIN check on this phone. Nothing is sent.'),
        key: const ValueKey('kdf-result'),
      ),
      onTap: _kdfBusy ? null : _kdfTest,
    ),
  );

  List<Widget> _onPart(BuildContext context, VaultStatus st, VaultSettings s) {
    final t = Theme.of(context).textTheme;
    return [
      ValueListenableBuilder<bool>(
        valueListenable: h.oldDataOffer,
        builder: (context, offer, _) => !offer
            ? const SizedBox.shrink()
            : Card(
                key: const ValueKey('old-data-offer'),
                margin: const EdgeInsets.only(top: 12),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Your first encrypted backup is done', style: t.titleMedium),
                      const SizedBox(height: 4),
                      Text(
                        'Your server may still hold readable copies sent before encryption. You can delete them now; nothing happens unless you choose to.',
                        style: t.bodyMedium,
                      ),
                      const SizedBox(height: 8),
                      FilledButton.tonal(
                        key: const ValueKey('old-delete'),
                        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                        onPressed: _busy ? null : _deleteOld,
                        child: const Text('Delete my old readable data from the server', textAlign: TextAlign.center),
                      ),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          key: const ValueKey('old-keep'),
                          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                          onPressed: () => h.settleOldDataOffer('dismissed'),
                          child: const Text('Keep for now'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
      ),
      const SizedBox(height: 12),
      Card(
        margin: EdgeInsets.zero,
        child: Column(
          children: [
            SwitchListTile(
              key: const ValueKey('ask-before-send-switch'),
              value: s.askBeforeSend,
              onChanged: (v) => _set(() async => (await h.sync())!.setAskBeforeSend(v)),
              title: const Text('Ask me before each send'),
              subtitle: const Text('Shows what is about to be sent and where; nothing goes until you tap Send'),
            ),
            SwitchListTile(
              key: const ValueKey('media-switch'),
              value: s.mediaEnabled,
              onChanged: (v) => _set(() async => (await h.sync())!.setMedia(enabled: v)),
              title: const Text('Photos, voice and video'),
              subtitle: const Text('Big files, sent encrypted in pieces'),
            ),
            SwitchListTile(
              key: const ValueKey('wifi-switch'),
              value: s.wifiOnly,
              onChanged: s.mediaEnabled ? (v) => _set(() async => (await h.sync())!.setMedia(wifiOnly: v)) : null,
              title: const Text('Photos and videos only on Wi-Fi'),
            ),
          ],
        ),
      ),
      const SizedBox(height: 12),
      Card(key: const ValueKey('activity-recovery'), margin: EdgeInsets.zero, child: RecoveryEntries(holder: h)),
      const SizedBox(height: 12),
      Card(
        margin: EdgeInsets.zero,
        child: Column(
          children: [
            ListTile(
              key: const ValueKey('prove-it-tile'),
              minTileHeight: 56,
              leading: const Icon(Icons.visibility_outlined),
              title: const Text('Prove it is scrambled'),
              subtitle: const Text('One of your items, readable here and as the server gets it'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ProveItScreen(holder: h))),
            ),
            ListTile(
              minTileHeight: 56,
              leading: const Icon(Icons.key),
              title: const Text('Show my recovery words'),
              trailing: const Icon(Icons.chevron_right),
              onTap: _showWords,
            ),
            ListTile(
              key: const ValueKey('turn-off-tile'),
              minTileHeight: 56,
              leading: const Icon(Icons.power_settings_new),
              title: const Text('Turn backup off'),
              onTap: _turnOff,
            ),
          ],
        ),
      ),
    ];
  }

  Widget _actions(BuildContext context, VaultStatus st, VaultSettings s) {
    final on = s.enabled && !s.revoked;
    return SafeArea(
      minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: on
          ? Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    key: const ValueKey('pause-button'),
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                    onPressed: () => _togglePause(s.paused),
                    icon: Icon(s.paused ? Icons.play_arrow : Icons.pause),
                    label: Text(s.paused ? 'Resume backup' : 'Pause backup'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.icon(
                    key: const ValueKey('backup-now'),
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                    onPressed: _busy || st.isSending || s.paused ? null : _backupNow,
                    icon: const Icon(Icons.cloud_upload_outlined),
                    label: const Text('Back up now'),
                  ),
                ),
              ],
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!s.revoked)
                  TextButton(
                    key: const ValueKey('restore-link'),
                    style: TextButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => PinRestoreScreen(holder: h))),
                    child: const Text('Restore my backup on this phone'),
                  ),
                if (!s.revoked)
                  FilledButton.icon(
                    key: const ValueKey('setup-backup'),
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                    onPressed: _setUp,
                    icon: const Icon(Icons.lock),
                    label: const Text('Set up encrypted backup'),
                  ),
              ],
            ),
    );
  }
}

String _two(int n) => n.toString().padLeft(2, '0');
const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

String logTime(DateTime at) {
  final l = at.toLocal();
  return '${l.day} ${_months[l.month - 1]} ${_two(l.hour)}:${_two(l.minute)}';
}

String kindLabel(String kind) => switch (kind) {
  'push' => 'Sent',
  'pull' => 'Received',
  'media' => 'Files',
  'restore' => 'Restored',
  'keycheck' => 'Key check sent',
  'declined' => 'Not sent',
  'paused' => 'Paused',
  'check' => 'Asked the server',
  _ => kind,
};

/// One line of the send log.
class ActivityTile extends StatelessWidget {
  const ActivityTile({super.key, required this.entry, this.now});
  final ActivityEntry entry;
  final DateTime Function()? now;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final failed = entry.result.startsWith('failed');
    final what = countsText(entry.counts);
    final parts = [
      if (what.isNotEmpty) what,
      if (entry.bytes > 0) formatBytes(entry.bytes),
      if (entry.host.isNotEmpty) 'to ${entry.host}',
    ];
    return ListTile(
      minTileHeight: 56,
      leading: Icon(
        switch (entry.kind) {
          'pull' || 'restore' => Icons.arrow_downward,
          'declined' => Icons.block,
          'check' => Icons.help_outline,
          _ => Icons.arrow_upward,
        },
        color: failed ? cs.error : cs.onSurfaceVariant,
      ),
      title: Text('${kindLabel(entry.kind)} - ${entry.result}', style: failed ? t.bodyLarge?.copyWith(color: cs.error) : null),
      subtitle: Text([logTime(entry.at), ...parts].join('  ·  ')),
    );
  }
}

/// "Show my recovery words" (screenshots blocked while visible).
class ShowWordsScreen extends StatefulWidget {
  const ShowWordsScreen({super.key, required this.holder, required this.words});
  final VaultHolder holder;
  final List<String> words;

  @override
  State<ShowWordsScreen> createState() => _ShowWordsScreenState();
}

class _ShowWordsScreenState extends State<ShowWordsScreen> {
  @override
  void initState() {
    super.initState();
    unawaited(widget.holder.native.secureScreen(true));
  }

  @override
  void dispose() {
    unawaited(widget.holder.native.secureScreen(false));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Your recovery words')),
    body: ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [PhraseGrid(words: widget.words), const SizedBox(height: 12), const RedWarning()],
    ),
  );
}
