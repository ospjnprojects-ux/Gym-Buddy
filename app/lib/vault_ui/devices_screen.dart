// Settings > Devices (ADDENDUM Z, Phone UI 4): the phones signed in to this
// account (name, last seen) with "Sign out", and the screen a signed-out
// phone shows.
import 'package:flutter/material.dart';

import '../auth.dart';
import '../vault/transport.dart';
import 'vault_holder.dart';
import 'vault_indicator.dart' show backupTime;

class DevicesScreen extends StatefulWidget {
  const DevicesScreen({super.key, required this.holder, this.now});
  final VaultHolder holder;
  final DateTime Function()? now;

  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends State<DevicesScreen> {
  List<VaultDevice>? _list;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<VaultTransport?> _t() async {
    await widget.holder.sync();
    final t = widget.holder.transport;
    if (t is LiveVaultTransport) await t.resolve();
    return t;
  }

  String _why(Object e) => e is VaultTransportException
      ? switch (e.kind) {
          VaultErrorKind.offline => 'Cannot reach your server. Try again on your home Wi-Fi.',
          VaultErrorKind.revoked => 'This phone was signed out.',
          VaultErrorKind.unauthorized => 'Log in again to see your devices.',
          VaultErrorKind.rejected when e.status == 404 => 'Your server needs the newer version for this.',
          _ => 'The server could not answer. Try again later.',
        }
      : 'Cannot reach your server. Try again on your home Wi-Fi.';

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final t = await _t();
      if (t == null) return;
      final l = await t.devices();
      if (mounted) setState(() => _list = l);
    } catch (e) {
      if (e is VaultTransportException && e.kind == VaultErrorKind.revoked) await Session.revoked();
      if (mounted) setState(() => _error = _why(e));
    }
  }

  Future<void> _signOut(VaultDevice d) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(d.current ? 'Sign out this phone?' : 'Sign out ${d.name.isEmpty ? 'this device' : d.name}?'),
        content: Text(
          d.current
              ? 'This phone stops syncing and backing up at once. Your data and your key stay on it; log in again to continue.'
              : 'That phone can no longer reach your server: its backup stops and it shows "This phone was signed out". '
                    'Nothing on it is deleted. If it is found later, log in on it again and its backup merges back.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('device-signout-confirm'), onPressed: () => Navigator.pop(ctx, true), child: const Text('Sign out')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      final t = await _t();
      await t!.revokeDevice(d.id);
      if (d.current) {
        await Session.revoked();
        return;
      }
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_why(e))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _seen(VaultDevice d) {
    final at = DateTime.tryParse(d.lastSeenAt ?? '');
    if (at == null) return 'Last seen: unknown';
    return 'Last seen ${backupTime(at, (widget.now ?? DateTime.now)())}';
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final l = _list;
    return Scaffold(
      appBar: AppBar(title: const Text('Devices')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          key: const ValueKey('devices-list'),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            Text('Phones signed in to your account. Signing one out stops it from reaching your server; it deletes nothing on it.', style: t.bodyMedium),
            const SizedBox(height: 12),
            if (_busy) const LinearProgressIndicator(),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(_error!, key: const ValueKey('devices-error'), style: t.bodyLarge?.copyWith(color: Theme.of(context).colorScheme.error)),
              )
            else if (l == null)
              const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
            else if (l.isEmpty)
              Text('No devices listed by your server.', style: t.bodyLarge)
            else
              Card(
                margin: EdgeInsets.zero,
                child: Column(
                  children: [
                    for (final d in [...l.where((d) => d.current), ...l.where((d) => !d.current)])
                      ListTile(
                        key: ValueKey('device-${d.id}'),
                        minTileHeight: 64,
                        leading: Icon(d.current ? Icons.smartphone : Icons.phone_android_outlined),
                        title: Text(d.name.isEmpty ? 'Unnamed device' : d.name),
                        subtitle: Text(d.current ? 'This phone  ·  ${_seen(d)}' : _seen(d)),
                        trailing: TextButton(
                          key: ValueKey('device-signout-${d.id}'),
                          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                          onPressed: _busy ? null : () => _signOut(d),
                          child: const Text('Sign out'),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// What a signed-out phone shows (401 device_revoked).
class RevokedScreen extends StatelessWidget {
  const RevokedScreen({super.key, required this.onLogin});
  final VoidCallback onLogin;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      body: SafeArea(
        child: ListView(
          key: const ValueKey('revoked-screen'),
          padding: const EdgeInsets.fromLTRB(24, 48, 24, 24),
          children: [
            Icon(Icons.no_accounts_outlined, size: 64, color: cs.error),
            const SizedBox(height: 16),
            Text('This phone was signed out', textAlign: TextAlign.center, style: t.headlineSmall),
            const SizedBox(height: 16),
            Text(
              'Someone signed this phone out of your account (from Devices on another phone, or the server owner). '
              'Syncing and backup have stopped.',
              textAlign: TextAlign.center,
              style: t.bodyLarge,
            ),
            const SizedBox(height: 12),
            Text(
              'Your data is still on this phone, and so is your backup key. Log in again and your backup continues and merges.',
              textAlign: TextAlign.center,
              style: t.bodyLarge,
            ),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: FilledButton(
          key: const ValueKey('revoked-login'),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
          onPressed: onLogin,
          child: const Text('Log in again'),
        ),
      ),
    );
  }
}
