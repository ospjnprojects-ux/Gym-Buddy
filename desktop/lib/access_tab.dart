// Access tab (ADDENDUM C2): this panel's login and level, and - on the server's own PC only - the remote
// switches, pairing codes (QR + code + 5-minute countdown), paired panels (approve / refuse / revoke) and the
// server logins. The server allows all management only from its own PC (loopback + admin key). Part of ui.dart.
part of 'ui.dart';

String _levelText(ControlLevel? l) => l == null ? '-' : levelLabel(l);

Color _powerColor(ControlLevel? l, ColorScheme s) => switch (l) {
  ControlLevel.full => s.brightness == Brightness.dark ? const Color(0xFFFF8A80) : _red,
  ControlLevel.control => s.brightness == Brightness.dark ? const Color(0xFFFFD54F) : const Color(0xFF9A6700),
  _ => s.primary,
};

class _LevelChip extends StatelessWidget {
  final ControlLevel? level;
  const _LevelChip(this.level);
  @override
  Widget build(BuildContext context) {
    final c = _powerColor(level, Theme.of(context).colorScheme);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(border: Border.all(color: c), borderRadius: BorderRadius.circular(10)),
      child: Text(_levelText(level), style: TextStyle(color: c, fontSize: 12, fontWeight: FontWeight.w600)),
    );
  }
}

class _AccessSection extends StatelessWidget {
  final String title;
  final IconData icon;
  final Widget? trailing;
  final List<Widget> children;
  const _AccessSection({required this.title, required this.icon, required this.children, this.trailing, super.key});
  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: 14),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(icon, size: 20),
              const SizedBox(width: 8),
              Expanded(child: Text(title, style: Theme.of(context).textTheme.titleMedium)),
              ?trailing,
            ],
          ),
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    ),
  );
}

class AccessTab extends StatelessWidget {
  final ServerController controller;
  final Future<void> Function()? onSignOut;
  const AccessTab({super.key, required this.controller, this.onSignOut});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final login = c.login;
    if (login == null) {
      return const EmptyState(icon: Icons.key, title: 'No server login', message: 'Sign in to see who may control this server.');
    }
    final local = c.access != null;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 980),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _ThisPanelCard(controller: c, onSignOut: onSignOut),
                if (!local)
                  const _AccessSection(
                    key: Key('access-remote-note'),
                    title: 'Logins and panels',
                    icon: Icons.admin_panel_settings_outlined,
                    children: [
                      Text(
                        "For safety, logins, pairing codes, panel approval and the remote switches can only be changed on "
                        "the server's own PC: open this app there (Access tab), or use \"gymbuddy devices list | approve | "
                        "revoke\" and \"gymbuddy remote on | off\".",
                      ),
                    ],
                  )
                else if (!c.isRunning)
                  const _AccessSection(
                    title: 'Logins and panels',
                    icon: Icons.admin_panel_settings_outlined,
                    children: [Text('Start the server to manage logins, pairing codes and panels.')],
                  )
                else ...[
                  if (c.accessError != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(c.accessError!, key: const Key('access-error'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
                    ),
                  _RemoteSwitchesCard(controller: c),
                  _PairingCard(controller: c),
                  _PanelsCard(controller: c),
                  _OperatorsCard(controller: c),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _ThisPanelCard extends StatelessWidget {
  final ServerController controller;
  final Future<void> Function()? onSignOut;
  const _ThisPanelCard({required this.controller, this.onSignOut});

  @override
  Widget build(BuildContext context) {
    final l = controller.login!;
    final t = Theme.of(context).textTheme;
    return _AccessSection(
      key: const Key('access-this-panel'),
      title: 'This panel',
      icon: Icons.verified_user_outlined,
      trailing: onSignOut == null
          ? null
          : OutlinedButton.icon(
              key: const Key('access-sign-out'),
              onPressed: () => _confirmSignOut(context, controller, onSignOut!),
              icon: const Icon(Icons.logout, size: 18),
              label: const Text('Sign out'),
            ),
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('Signed in as', style: t.bodyLarge),
            Text(l.operator.isEmpty ? '?' : l.operator, style: t.bodyLarge?.copyWith(fontWeight: FontWeight.w700)),
            _LevelChip(l.level),
            Text(l.remote ? 'on ${l.serverLabel}' : 'on the server of this PC (${l.serverLabel})', style: t.bodyLarge),
          ],
        ),
        const SizedBox(height: 6),
        Text('${levelLabel(l.level)} ${levelMeaning(l.level)}.'),
        const SizedBox(height: 6),
        Text('Panel name on the server: ${l.device.isEmpty ? '-' : l.device}', style: t.bodySmall),
        if (l.storage.isNotEmpty) Text(l.storage, key: const Key('access-storage'), style: t.bodySmall),
      ],
    );
  }
}

Future<void> _confirmSignOut(BuildContext context, ServerController c, Future<void> Function() signOut) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      key: const Key('sign-out-confirm'),
      title: const Text('Sign out of this panel?'),
      content: Text(
        c.remote
            ? 'The sign-in is deleted from this PC. The server keeps running. To use it again you need a new pairing code.'
            : 'The sign-in is deleted from this PC and this panel is removed from the server. The server keeps running.',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(key: const Key('sign-out-yes'), onPressed: () => Navigator.pop(ctx, true), child: const Text('Sign out')),
      ],
    ),
  );
  if (ok == true) await signOut();
}

// --------------------------------------------------------- remote switches
class _RemoteSwitchesCard extends StatelessWidget {
  final ServerController controller;
  const _RemoteSwitchesCard({required this.controller});

  Future<void> _remote(BuildContext context, bool on) async {
    if (on) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          key: const Key('remote-on-confirm'),
          title: const Text('Allow remote control?'),
          content: const Text(
            'Panels paired with this server can then control it from other devices: on your home Wi-Fi, '
            'and through the tunnel over https. Each panel still needs a login, a pairing code and your approval. '
            'Turn it off here any time; that stops every remote panel at once.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Allow')),
          ],
        ),
      );
      if (ok != true) return;
    }
    if (context.mounted) await _run(context, () => controller.setRemoteControl(on));
  }

  @override
  Widget build(BuildContext context) {
    final s = controller.controlSettings;
    return _AccessSection(
      key: const Key('access-switches'),
      title: 'Remote control',
      icon: Icons.settings_remote_outlined,
      children: [
        SwitchListTile(
          key: const Key('remote-switch'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Allow panels on other devices'),
          subtitle: Text(
            s == null
                ? 'Loading...'
                : s.remoteEnabled
                ? 'On: approved panels can reach this server from your network or through the tunnel (https).'
                : 'Off: only a panel on this PC works. This is the safe default.',
          ),
          value: s?.remoteEnabled ?? false,
          onChanged: s == null ? null : (v) => _remote(context, v),
        ),
        SwitchListTile(
          key: const Key('lan-http-switch'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Allow plain http on the home network'),
          subtitle: const Text('Handy at home. Off = panels must use the https (tunnel) address even on your Wi-Fi.'),
          value: s?.allowLanHttp ?? true,
          onChanged: s == null ? null : (v) => _run(context, () => controller.setAllowLanHttp(v)),
        ),
      ],
    );
  }
}

// ------------------------------------------------------------------ pairing
class _PairingCard extends StatefulWidget {
  final ServerController controller;
  const _PairingCard({required this.controller});
  @override
  State<_PairingCard> createState() => _PairingCardState();
}

class _PairingCardState extends State<_PairingCard> {
  Timer? _tick;

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  void _ensureTicker(bool want) {
    if (want && _tick == null) {
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else if (!want && _tick != null) {
      _tick!.cancel();
      _tick = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final p = c.pairing;
    final now = c.now();
    final left = p?.remaining(now) ?? Duration.zero;
    final live = p != null && left > Duration.zero;
    _ensureTicker(live);
    final t = Theme.of(context).textTheme, scheme = Theme.of(context).colorScheme;
    return _AccessSection(
      key: const Key('access-pairing'),
      title: 'Pair another panel',
      icon: Icons.qr_code_2,
      trailing: FilledButton.tonalIcon(
        key: const Key('make-pairing'),
        onPressed: () => _run(context, c.createPairing),
        icon: const Icon(Icons.add_link, size: 18),
        label: Text(p == null ? 'Make a pairing code' : 'New code'),
      ),
      children: [
        if (p == null)
          const Text(
            'Another PC, the Android app or the web page signs in with a login AND a one-time pairing code made here. '
            'Each code works once, for 5 minutes. You then approve the new panel below.',
          )
        else
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Opacity(
                opacity: live ? 1 : 0.25,
                child: p.qrPayload.isEmpty
                    ? const SizedBox.shrink()
                    : QrView(key: const Key('pairing-qr'), code: QrCode.encode(utf8.encode(p.qrPayload)), size: 176),
              ),
              const SizedBox(width: 20),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Pairing code', style: t.labelLarge),
                    Row(
                      children: [
                        SelectableText(
                          p.code,
                          key: const Key('pairing-code'),
                          style: TextStyle(
                            fontFamily: 'Consolas',
                            fontSize: 30,
                            letterSpacing: 3,
                            fontWeight: FontWeight.w700,
                            decoration: live ? null : TextDecoration.lineThrough,
                          ),
                        ),
                        IconButton(
                          key: const Key('copy-pairing-code'),
                          tooltip: 'Copy code',
                          onPressed: live ? () => _copy(context, p.code, 'Pairing code copied') : null,
                          icon: const Icon(Icons.copy),
                        ),
                      ],
                    ),
                    Text(
                      live ? 'Works for ${formatCountdown(left)} more, once.' : 'This code has expired. Make a new one.',
                      key: const Key('pairing-countdown'),
                      style: t.titleMedium?.copyWith(color: live ? (left.inSeconds < 60 ? _amber : null) : scheme.error),
                    ),
                    const SizedBox(height: 8),
                    if (p.addresses.isNotEmpty) ...[
                      Text('Server address for the other panel:', style: t.bodySmall),
                      for (final a in p.addresses) SelectableText(a, style: const TextStyle(fontFamily: 'Consolas', fontSize: 13)),
                    ],
                    const SizedBox(height: 6),
                    Text(
                      'On the other PC choose "Another server", type the address, this code and a login. '
                      'The QR holds the same address and code (for the Android app).',
                      style: t.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
      ],
    );
  }
}

// ------------------------------------------------------------------- panels
class _PanelsCard extends StatefulWidget {
  final ServerController controller;
  const _PanelsCard({required this.controller});
  @override
  State<_PanelsCard> createState() => _PanelsCardState();
}

class _PanelsCardState extends State<_PanelsCard> {
  final Map<String, ControlLevel> _approveAs = {};
  bool _showRevoked = false;

  Future<void> _revoke(BuildContext context, PanelDevice d) async {
    final c = widget.controller;
    final self = d.id == c.login?.deviceId;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const Key('revoke-confirm'),
        title: Text(d.pending ? 'Refuse this request?' : 'Revoke "${d.name}"?'),
        content: Text(
          self
              ? 'This is THIS panel. It stops working at once and you will have to sign in again.'
              : d.pending
              ? 'The panel is told it was refused. It can ask again with a new pairing code.'
              : 'It stops working at once. To use it again it needs a new pairing code and your approval.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            key: const Key('revoke-yes'),
            style: FilledButton.styleFrom(backgroundColor: _red, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(d.pending ? 'Refuse' : 'Revoke'),
          ),
        ],
      ),
    );
    if (ok == true && context.mounted) await _run(context, () => c.revokePanel(d));
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final t = Theme.of(context).textTheme, scheme = Theme.of(context).colorScheme;
    final revoked = c.panels.where((d) => d.revoked).length;
    final shown = c.panels.where((d) => _showRevoked || !d.revoked).toList()
      ..sort((a, b) => (a.pending ? 0 : a.approved ? 1 : 2).compareTo(b.pending ? 0 : b.approved ? 1 : 2));
    final pending = c.panels.where((d) => d.pending).length;
    return _AccessSection(
      key: const Key('access-panels'),
      title: pending > 0 ? 'Panels ($pending waiting for approval)' : 'Panels',
      icon: Icons.devices_other,
      trailing: revoked == 0
          ? null
          : FilterChip(
              label: Text('Show revoked ($revoked)'),
              selected: _showRevoked,
              onSelected: (v) => setState(() => _showRevoked = v),
            ),
      children: [
        if (shown.isEmpty)
          const Text('No panel is paired yet.')
        else
          for (final d in shown)
            Container(
              key: Key('panel-${d.id}'),
              padding: const EdgeInsets.symmetric(vertical: 6),
              decoration: BoxDecoration(border: Border(top: BorderSide(color: scheme.outlineVariant))),
              child: Row(
                children: [
                  Icon(
                    d.pending ? Icons.hourglass_top : (d.revoked ? Icons.block : Icons.check_circle_outline),
                    color: d.pending ? _amber : (d.revoked ? scheme.outline : _green),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                d.name,
                                overflow: TextOverflow.ellipsis,
                                style: t.bodyLarge?.copyWith(
                                  fontWeight: FontWeight.w600,
                                  color: d.revoked ? scheme.outline : null,
                                ),
                              ),
                            ),
                            if (d.id == c.login?.deviceId) ...[
                              const SizedBox(width: 8),
                              Text('(this panel)', style: t.bodySmall),
                            ],
                          ],
                        ),
                        Text(
                          [
                            'login ${d.operator}',
                            if (d.pending) 'asks for ${d.requestedLevel.toUpperCase()}',
                            if (d.pending) 'asked ${timeAgo(d.createdAt, now: c.now())}',
                            if (d.approved) d.claimed ? 'last seen ${timeAgo(d.lastSeenAt, now: c.now())}' : 'approved, not collected yet',
                            if (d.revoked) 'revoked',
                            'id ${d.id.length > 8 ? d.id.substring(0, 8) : d.id}',
                          ].join('  ·  '),
                          style: t.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  if (d.approved) ...[_LevelChip(d.level), const SizedBox(width: 10)],
                  if (d.pending) ...[
                    DropdownButton<ControlLevel>(
                      key: Key('approve-level-${d.id}'),
                      value: _approveAs[d.id] ?? parseLevel(d.requestedLevel) ?? ControlLevel.watch,
                      items: [for (final l in ControlLevel.values) DropdownMenuItem(value: l, child: Text(levelLabel(l)))],
                      onChanged: (v) => setState(() => _approveAs[d.id] = v ?? ControlLevel.watch),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      key: Key('approve-${d.id}'),
                      onPressed: () => _run(
                        context,
                        () => c.approvePanel(d, _approveAs[d.id] ?? parseLevel(d.requestedLevel) ?? ControlLevel.watch),
                      ),
                      child: const Text('Approve'),
                    ),
                    const SizedBox(width: 8),
                  ],
                  if (!d.revoked)
                    TextButton(
                      key: Key('revoke-${d.id}'),
                      style: TextButton.styleFrom(foregroundColor: scheme.error),
                      onPressed: () => _revoke(context, d),
                      child: Text(d.pending ? 'Refuse' : 'Revoke'),
                    ),
                ],
              ),
            ),
      ],
    );
  }
}

// ---------------------------------------------------------------- operators
class _OperatorsCard extends StatelessWidget {
  final ServerController controller;
  const _OperatorsCard({required this.controller});

  Future<void> _add(BuildContext context) async {
    final r = await showDialog<(String, String, String)>(context: context, builder: (_) => const _AddOperatorDialog());
    if (r == null || !context.mounted) return;
    await _run(context, () => controller.addOperator(r.$1, r.$2, r.$3));
  }

  Future<void> _toggle(BuildContext context, OperatorInfo o) async {
    final self = o.name == controller.login?.operator;
    if (!o.disabled) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          key: const Key('operator-off-confirm'),
          title: Text('Switch off login "${o.name}"?'),
          content: Text(
            self
                ? 'This is YOUR login. Every panel signed in with it stops at once, including this one. '
                      'You can switch it on again only from the command line ("gymbuddy operator").'
                : 'Every panel signed in with it stops working at once. You can switch it on again here.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: _red, foregroundColor: Colors.white),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Switch off'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    if (context.mounted) await _run(context, () => controller.setOperatorDisabled(o, !o.disabled));
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final t = Theme.of(context).textTheme, scheme = Theme.of(context).colorScheme;
    return _AccessSection(
      key: const Key('access-operators'),
      title: 'Server logins',
      icon: Icons.badge_outlined,
      trailing: OutlinedButton.icon(
        key: const Key('add-operator'),
        onPressed: () => _add(context),
        icon: const Icon(Icons.person_add_alt, size: 18),
        label: const Text('Add a login'),
      ),
      children: [
        if (c.operators.isEmpty) const Text('No logins yet.'),
        for (final o in c.operators)
          Container(
            key: Key('operator-${o.name}'),
            padding: const EdgeInsets.symmetric(vertical: 4),
            decoration: BoxDecoration(border: Border(top: BorderSide(color: scheme.outlineVariant))),
            child: Row(
              children: [
                Icon(o.disabled ? Icons.person_off_outlined : Icons.person_outline, color: o.disabled ? scheme.outline : null),
                const SizedBox(width: 10),
                Text(o.name, style: t.bodyLarge?.copyWith(fontWeight: FontWeight.w600)),
                if (o.name == c.login?.operator) ...[const SizedBox(width: 8), Text('(you)', style: t.bodySmall)],
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    o.disabled
                        ? 'switched off'
                        : o.lockedAt(c.now())
                        ? 'locked after ${o.failedCount} wrong passwords, until ${localStamp(o.lockedUntil)}'
                        : o.failedCount > 0
                        ? '${o.failedCount} wrong password${o.failedCount == 1 ? '' : 's'} in a row'
                        : 'created ${localStamp(o.createdAt)}',
                    style: t.bodySmall?.copyWith(color: o.lockedAt(c.now()) ? scheme.error : null),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                TextButton(
                  key: Key('operator-toggle-${o.name}'),
                  onPressed: () => _toggle(context, o),
                  child: Text(o.disabled ? 'Switch on' : 'Switch off'),
                ),
              ],
            ),
          ),
        const SizedBox(height: 4),
        Text('Passwords are stored only as scrypt hashes on the server. Nobody, not even this panel, can read them.', style: t.bodySmall),
      ],
    );
  }
}

class _AddOperatorDialog extends StatefulWidget {
  const _AddOperatorDialog();
  @override
  State<_AddOperatorDialog> createState() => _AddOperatorDialogState();
}

class _AddOperatorDialogState extends State<_AddOperatorDialog> {
  final _name = TextEditingController(), _pw = TextEditingController(), _pw2 = TextEditingController();
  String? _problem;

  @override
  void dispose() {
    _name.dispose();
    _pw.dispose();
    _pw2.dispose();
    super.dispose();
  }

  void _ok() {
    final p = operatorNameProblem(_name.text) ??
        operatorPasswordProblem(_pw.text) ??
        (_pw.text == _pw2.text ? null : 'The two passwords are not the same.');
    if (p != null) {
      setState(() => _problem = p);
      return;
    }
    Navigator.pop(context, (_name.text, _pw.text, _pw2.text));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    key: const Key('add-operator-dialog'),
    title: const Text('Add a server login'),
    content: SizedBox(
      width: 420,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const Key('new-operator-name'),
            controller: _name,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'Login name', helperText: '3-32 characters: a-z, 0-9, . - _'),
          ),
          TextField(
            key: const Key('new-operator-password'),
            controller: _pw,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'Password (at least 10 characters)'),
          ),
          TextField(
            key: const Key('new-operator-confirm'),
            controller: _pw2,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'Password again'),
            onSubmitted: (_) => _ok(),
          ),
          if (_problem != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(_problem!, key: const Key('new-operator-problem'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(key: const Key('new-operator-ok'), onPressed: _ok, child: const Text('Add login')),
    ],
  );
}
