/// Settings -> Privacy (ADDENDUM M): what may leave this phone, one switch per
/// category (all OFF until the user turns one on), and the red action that
/// deletes the synced data on the server.
library;

import 'package:flutter/material.dart';

import 'api.dart';
import 'distribution.dart';
import 'guided_capture.dart' show askShareConsent;
import 'product_store.dart' show ShareConsent;
import 'server_target.dart' show looksUnreachable;
import 'sync_permissions.dart';
import 'vault/status.dart';
import 'vault_ui/data_activity.dart';
import 'vault_ui/vault_holder.dart';
import 'vault_ui/vault_indicator.dart' show VaultTone, indicatorIcon, indicatorText;
import 'workout_widgets.dart' show snack;

/// What the server answered to POST /api/me/purge, as plain text.
String purgeSummary(Map<String, int> counts) {
  final parts = [
    for (final e in counts.entries)
      if (e.value > 0) '${e.value} ${e.key.replaceAll('_', ' ')}',
  ];
  return parts.isEmpty ? 'Nothing was stored on the server for you.' : 'Deleted: ${parts.join(', ')}.';
}

/// Plain-language reason for a failed purge.
String purgeError(Object e) {
  if (e is ApiError && e.status == 404) {
    return 'This server cannot delete data remotely yet (it needs the newer version). '
        'Nothing was deleted.';
  }
  if (looksUnreachable(e)) {
    return 'Cannot reach the server. Connect to your home network and try again. '
        'Nothing was deleted.';
  }
  return 'Could not delete: $e';
}

class PrivacyScreen extends StatefulWidget {
  const PrivacyScreen({super.key, this.purge});

  /// Replaceable in tests; defaults to [Api.purgeMyData].
  final Future<Map<String, int>> Function()? purge;

  @override
  State<PrivacyScreen> createState() => _PrivacyScreenState();
}

class _PrivacyScreenState extends State<PrivacyScreen> {
  SyncPermissions _perm = SyncPermissions.none;
  bool _loaded = false;
  bool _busy = false;

  /// Old readable-sync categories the encrypted backup carries now (0.13.0).
  Set<String> _vaulted = const {};

  @override
  void initState() {
    super.initState();
    _load();
    _loadVaulted();
  }

  Future<void> _loadVaulted() async {
    final v = await vaultedOldCategoriesNow();
    if (mounted) setState(() => _vaulted = v);
  }

  /// Settings > Privacy > Encrypted backup (0.13.0): status + the way in.
  Widget _backupCard(BuildContext context) {
    final holder = VaultHolder.current;
    return ListenableBuilder(
      listenable: Listenable.merge([holder.status, holder.recoveryState]),
      builder: (context, _) {
        final st = holder.status.value;
        final rs = holder.recoveryState.value;
        final tone = VaultTone.of(context, st.state);
        return Card(
          key: const ValueKey('privacy-backup'),
          margin: const EdgeInsets.only(bottom: 12),
          child: ListTile(
            minTileHeight: 72,
            leading: CircleAvatar(backgroundColor: tone.bg, child: Icon(indicatorIcon(st.state), color: tone.fg)),
            title: const Text('Encrypted backup'),
            subtitle: Text(
              st.state == VaultState.off
                  ? 'Off. Keep a copy on your server that only you can open, with a PIN and an object you remember.'
                  : '${indicatorText(st, DateTime.now())}\n${rs.line}',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () async {
              await Navigator.of(context).push(MaterialPageRoute(builder: (_) => DataActivityScreen(holder: holder)));
              await _loadVaulted();
            },
          ),
        );
      },
    );
  }

  Future<void> _load() async {
    final p = await SyncPermissions.load();
    if (mounted) {
      setState(() {
        _perm = p;
        _loaded = true;
      });
    }
  }

  Future<void> _toggle(String category, bool value) async {
    if (category == syncProductsShare && value) {
      final c = await askShareConsent(context);
      if (c != ShareConsent.allowed) {
        await _load();
        return;
      }
    } else {
      await SyncPermissions.setEnabled(category, value);
    }
    await _load();
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete my synced data from the server?'),
        content: const Text(
          'This removes your workouts, sessions, notes, locations, machines, exercise library, '
          'day marks, food entries and check-in files that were sent to the server earlier. '
          'Your feedback stays. '
          'Everything on this phone is kept. This cannot be undone.',
        ),
        actions: [
          TextButton(
            key: const ValueKey('purge-cancel'),
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('purge-confirm'),
            style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete from server'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    String msg;
    try {
      msg = purgeSummary(await (widget.purge ?? Api.purgeMyData)());
    } catch (e) {
      msg = purgeError(e);
    }
    if (!mounted) return;
    setState(() => _busy = false);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('purge-result'),
        title: const Text('Server data'),
        content: Text(msg),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
      ),
    );
    if (mounted) snack(context, msg);
  }

  static const _updateChecks = 'Update checks';

  static const _leaves = [
    (
      'Feedback',
      'Messages and voice notes you send on purpose from the Feedback page. Always allowed.',
    ),
    (
      'Barcode lookups',
      'When you scan a food, only its barcode goes to Open Food Facts (and your optional contact email if you entered one).',
    ),
    (_updateChecks, 'Asking your own server whether a newer app version exists.'),
    (
      'Server addresses',
      'Your saved Wi-Fi and Anywhere (Tailscale) addresses only talk to your own server. '
          'Nothing is sent to any other address, and the app only asks your server for its own addresses.',
    ),
    (
      'Shared products',
      'Product data and label photos, only if you switch on sharing below. Never your diary.',
    ),
    (
      'Travel time (opt-in)',
      'Only if you pick Mapbox, TomTom or Google in Reminders and allow it: your current position and '
          'your gym\'s coordinates go to that one provider with your own key, at most 3 times a day plus '
          'when you tap Test. With "Fixed minutes" nothing is sent.',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Privacy')),
      body: ListView(
        key: const ValueKey('privacy-list'),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          _backupCard(context),
          Text(
            'Everything you log stays on this phone. Nothing is sent to your server unless you '
            'switch it on here, one kind of data at a time. Turning a switch off never deletes '
            'anything on this phone.',
            style: t.bodyMedium,
          ),
          const SizedBox(height: 4),
          Text(
            'Photos, voice and video from check-ins never leave the phone at all.',
            style: t.bodyMedium,
          ),
          const SizedBox(height: 4),
          Text(
            'NFC tags stay on this phone: the stickers you paired and your gym check-ins are never synced.',
            key: const ValueKey('privacy-nfc'),
            style: t.bodyMedium,
          ),
          const SizedBox(height: 4),
          Text(
            'Reminders stay on this phone: your usual gym time, your target times, the reminder log '
            'and gym visits are worked out and stored here and never synced.',
            key: const ValueKey('privacy-reminders'),
            style: t.bodyMedium,
          ),
          const SizedBox(height: 4),
          Text(
            'Gym presence is off until you turn it on in Reminders. Then Android tells Gym Buddy when '
            'you arrive at or leave a saved gym (no route, no constant GPS); visits are kept for 90 days '
            'on this phone only. Home-screen widgets show your streak to anyone who sees your screen.',
            key: const ValueKey('privacy-presence'),
            style: t.bodyMedium,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 20, 4, 4),
            child: Text('Sync with my server', style: t.titleSmall?.copyWith(color: scheme.primary)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
            child: Text(
              'Your locations (gyms and Home) follow the Gyms switch. Machines and the exercises '
              'you created are local-only until you switch them on.',
              key: const ValueKey('privacy-local-only'),
              style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          Card(
            margin: EdgeInsets.zero,
            child: Column(
              children: [
                for (final c in syncCategories)
                  SwitchListTile(
                    key: ValueKey('perm-$c'),
                    title: Text(syncLabels[c]!.title),
                    subtitle: Text(
                      _vaulted.contains(c)
                          ? 'In your encrypted backup now: no longer sent readable.'
                          : syncLabels[c]!.detail,
                    ),
                    value: _loaded && _perm.allows(c) && !_vaulted.contains(c),
                    onChanged: _loaded && !_busy && !_vaulted.contains(c) ? (v) => _toggle(c, v) : null,
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 20, 4, 4),
            child: Text('What can leave this phone', style: t.titleSmall?.copyWith(color: scheme.primary)),
          ),
          Card(
            key: const ValueKey('leave-list'),
            margin: EdgeInsets.zero,
            child: Column(
              children: [
                for (final (title, detail) in _leaves)
                  // Google Play build: never asks the server for app versions.
                  if (title != _updateChecks || Distribution.selfUpdate)
                  ListTile(
                    leading: const Icon(Icons.arrow_outward),
                    title: Text(title),
                    subtitle: Text(detail),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          if (_busy) const Padding(padding: EdgeInsets.only(bottom: 8), child: LinearProgressIndicator()),
          FilledButton.icon(
            key: const ValueKey('purge-button'),
            style: FilledButton.styleFrom(
              backgroundColor: scheme.error,
              foregroundColor: scheme.onError,
              minimumSize: const Size.fromHeight(52),
            ),
            onPressed: _busy ? null : _delete,
            icon: const Icon(Icons.delete_forever),
            label: const Text('Delete my synced data from the server'),
          ),
          const SizedBox(height: 8),
          Text(
            'Removes what was sent to your server earlier. Your feedback stays. Your data on this phone is not touched.',
            style: t.bodySmall,
          ),
        ],
      ),
    );
  }
}
