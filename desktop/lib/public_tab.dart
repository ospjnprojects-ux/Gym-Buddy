// Public access tab (ADDENDUM U): Tailscale Funnel setup + who may register. Part of ui.dart.
part of 'ui.dart';

const funnelCommand = 'tailscale funnel --bg 8000';
const funnelOffCommand = 'tailscale funnel reset';

String registrationTitle(String mode) => switch (mode) {
  'invite' => 'Invite code',
  'closed' => 'Closed',
  _ => 'Open',
};

class PublicTab extends StatelessWidget {
  final ServerController controller;
  const PublicTab({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final nr = _notReady(c);
    if (nr != null) return nr;
    final why = c.whyNot(PanelAction.registration);
    if (why != null) {
      return EmptyState(
        key: const Key('public-level'),
        icon: Icons.lock_outline,
        title: 'Needs a CONTROL login',
        message: '$why The tunnel, registration and invite codes can be changed by a CONTROL or FULL login.',
      );
    }
    final st = c.status;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                PublicAccessCard(controller: c, status: st),
                const SizedBox(height: 16),
                TunnelCard(controller: c, exePath: c.paths.cloudflaredExe),
                const SizedBox(height: 16),
                RegistrationCard(controller: c),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _Section extends StatelessWidget {
  final Key? cardKey;
  final IconData icon;
  final String title;
  final Widget? trailing;
  final List<Widget> children;
  const _Section({this.cardKey, required this.icon, required this.title, this.trailing, required this.children});

  @override
  Widget build(BuildContext context) => Card(
    key: cardKey,
    margin: EdgeInsets.zero,
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon),
              const SizedBox(width: 10),
              Expanded(child: Text(title, style: Theme.of(context).textTheme.titleLarge)),
              ?trailing,
            ],
          ),
          const SizedBox(height: 12),
          ...children,
        ],
      ),
    ),
  );
}

class _CommandRow extends StatelessWidget {
  final String command;
  final Key textKey, copyKey;
  const _CommandRow({required this.command, required this.textKey, required this.copyKey});
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.only(left: 12),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(6),
    ),
    child: Row(
      children: [
        Expanded(
          child: SelectableText(command, key: textKey, style: const TextStyle(fontFamily: 'Consolas', fontSize: 14)),
        ),
        IconButton(
          key: copyKey,
          tooltip: 'Copy command',
          icon: const Icon(Icons.copy, size: 18),
          onPressed: () => _copy(context, command, 'Command copied. Paste it into PowerShell or Command Prompt.'),
        ),
      ],
    ),
  );
}

// ============================================================ public card
class PublicAccessCard extends StatelessWidget {
  final ServerController controller;
  final ServerStatus? status;
  const PublicAccessCard({super.key, required this.controller, required this.status});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme, theme = Theme.of(context);
    final ts = status?.tailscale ?? const TailscaleInfo();
    final url = status?.publicUrl ?? '';
    final active = url.isNotEmpty;
    final (stateLabel, stateColor) = active
        ? ('On: reachable from the internet', _green)
        : ('Off', scheme.outline);
    final tsNote = switch (ts.state) {
      _ when !ts.installed || ts.state == 'not_installed' => 'Tailscale is not installed on this computer yet.',
      'needs_login' => 'Tailscale is installed but you are not signed in yet.',
      'stopped' => 'Tailscale is installed but turned off.',
      _ => null,
    };
    return _Section(
      cardKey: const Key('public-card'),
      icon: Icons.language,
      title: 'Public access',
      trailing: Chip(
        key: const Key('public-state'),
        visualDensity: VisualDensity.compact,
        avatar: Icon(Icons.circle, size: 12, color: stateColor),
        label: Text(stateLabel),
      ),
      children: [
        const Text(
          'Let your phone reach this server from anywhere (mobile data, other Wi-Fi) without installing '
          'anything on the phone. Tailscale is only needed on this computer.',
        ),
        const SizedBox(height: 12),
        if (active) ...[
          Row(
            key: const Key('public-url-row'),
            children: [
              Expanded(
                child: SelectableText(
                  url,
                  key: const Key('public-url'),
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
                ),
              ),
              OutlinedButton.icon(
                key: const Key('copy-public-url'),
                onPressed: () => _copy(context, url, 'Public address copied'),
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('Copy'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 20,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Container(
                color: Colors.white,
                padding: const EdgeInsets.all(6),
                child: Image.network(
                  '${controller.api.baseUrl}/qr.png?via=public',
                  key: const Key('public-qr'),
                  width: 160,
                  height: 160,
                  errorBuilder: (_, _, _) => const SizedBox(
                    width: 160,
                    height: 160,
                    child: Center(
                      child: Text(
                        "Couldn't load the QR code.",
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.black),
                      ),
                    ),
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: Text(
                  'Scan this inside the Gym Buddy app (or type the address) to connect from anywhere. '
                  'You can also pick "Public" under Show QR at the top.',
                  style: theme.textTheme.bodyMedium,
                ),
              ),
            ],
          ),
        ] else ...[
          if (tsNote != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(tsNote, key: const Key('public-ts-note'), style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
          Text('Set it up once', style: theme.textTheme.titleMedium),
          const SizedBox(height: 6),
          const Text('1. Install Tailscale on this computer and sign in (it is free).'),
          const SizedBox(height: 2),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const Key('public-get-tailscale'),
              onPressed: () => openInBrowser(tailscaleDownloadUrl),
              icon: const Icon(Icons.open_in_new, size: 16),
              label: const Text('Open tailscale.com/download'),
            ),
          ),
          const Text(
            '2. In the Tailscale admin console (login.tailscale.com), allow "Funnel" for this computer '
            'and turn on HTTPS certificates.',
          ),
          const SizedBox(height: 8),
          const Text('3. Run this command once in PowerShell. This app never runs it for you:'),
          const SizedBox(height: 6),
          const _CommandRow(
            command: funnelCommand,
            textKey: Key('funnel-command'),
            copyKey: Key('copy-funnel'),
          ),
          const SizedBox(height: 8),
          const Text('Then come back here: the public address and its QR code appear within a few seconds.'),
        ],
        const SizedBox(height: 14),
        Container(
          key: const Key('public-warning'),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: scheme.errorContainer,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.warning_amber_rounded, color: scheme.onErrorContainer),
              const SizedBox(width: 10),
              Expanded(
                child: DefaultTextStyle.merge(
                  style: TextStyle(color: scheme.onErrorContainer),
                  child: const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Read this first', style: TextStyle(fontWeight: FontWeight.w700)),
                      SizedBox(height: 4),
                      Text(
                        'Turning this on puts your GymBuddy server on the public internet. Anyone who learns the '
                        'address can open the sign-in page. What protects it: every account needs a password; '
                        'you decide who may create accounts (see Registration below); too many attempts from one '
                        'place are blocked; and this control panel only works on this computer, never through the '
                        'public address. Your data stays on this computer. To turn public access off again, '
                        'run "$funnelOffCommand" in PowerShell.',
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ======================================================== registration card
class RegistrationCard extends StatelessWidget {
  final ServerController controller;
  const RegistrationCard({super.key, required this.controller});

  static const _modes = [
    ('open', 'Open', 'Anyone who can reach the server can create an account. Fine on your home Wi-Fi.'),
    ('invite', 'Invite code', 'Only people you give a code to can create an account. Each code works once.'),
    ('closed', 'Closed', 'Nobody can create a new account. People who already have one can still sign in.'),
  ];

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final publicOn = (c.status?.publicUrl ?? '').isNotEmpty;
    return _Section(
      cardKey: const Key('registration-card'),
      icon: Icons.how_to_reg_outlined,
      title: 'Who can create an account',
      children: [
        if (c.publicError != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(c.publicError!, key: const Key('registration-error')),
          ),
        if (!c.registration.explicit && c.registrationMode == 'invite')
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text(
              'Switched to Invite code automatically because a public address was detected; change it here.',
              key: Key('registration-auto-note'),
            ),
          ),
        if (publicOn && c.registrationMode == 'open')
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              'Public access is on and registration is Open: anyone on the internet could create an account. '
              'Invite code is safer.',
              key: const Key('registration-open-warning'),
              style: TextStyle(color: Theme.of(context).colorScheme.error, fontWeight: FontWeight.w600),
            ),
          ),
        RadioGroup<String>(
          groupValue: c.registrationMode,
          onChanged: (v) {
            if (v != null && v != c.registrationMode) {
              _run(context, () => c.setRegistration(v));
            }
          },
          child: Column(
            children: [
              for (final (value, title, text) in _modes)
                RadioListTile<String>(
                  key: Key('registration-$value'),
                  value: value,
                  contentPadding: EdgeInsets.zero,
                  title: Text(title),
                  subtitle: Text(text),
                ),
            ],
          ),
        ),
        if (c.registrationMode == 'invite') ...[
          const Divider(height: 24),
          InviteList(controller: c),
        ],
      ],
    );
  }
}

class InviteList extends StatelessWidget {
  final ServerController controller;
  const InviteList({super.key, required this.controller});

  Future<void> _create(BuildContext context) async {
    final opts = await showDialog<({String label, int hours})>(context: context, builder: (_) => const _CreateInviteDialog());
    if (opts == null || !context.mounted) return;
    InviteInfo? inv;
    try {
      inv = await controller.createInvite(label: opts.label, expiresHours: opts.hours);
    } on ApiException catch (e) {
      if (context.mounted) _snack(context, e.message);
      return;
    }
    if (!context.mounted) return;
    await showDialog<void>(context: context, builder: (_) => NewInviteDialog(invite: inv!));
  }

  Future<void> _revoke(BuildContext context, InviteInfo i) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Revoke this invite?'),
        content: const Text('The code stops working right away. Nobody can sign up with it.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep it')),
          FilledButton(
            key: const Key('confirm-revoke'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Revoke'),
          ),
        ],
      ),
    );
    if (ok == true && context.mounted) await _run(context, () => controller.revokeInvite(i));
  }

  @override
  Widget build(BuildContext context) {
    final list = controller.inviteList;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Invite codes (${controller.registration.activeInvites} active)',
                key: const Key('active-invites'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            FilledButton.icon(
              key: const Key('create-invite'),
              onPressed: () => _create(context),
              icon: const Icon(Icons.add),
              label: const Text('Create invite code'),
            ),
          ],
        ),
        const SizedBox(height: 4),
        const Text('A new code is shown only once, right after you create it. Give it to the person yourself.'),
        const SizedBox(height: 8),
        if (list.isEmpty)
          const Padding(
            key: Key('no-invites'),
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text('No invite codes yet.'),
          )
        else
          for (final i in list)
            ListTile(
              key: Key('invite-${i.id}'),
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.confirmation_number_outlined),
              title: Text(
                i.label.isEmpty ? i.hint : '${i.hint}  ${i.label}',
                style: const TextStyle(fontFamily: 'Consolas'),
              ),
              subtitle: Text(_inviteNote(i)),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Chip(
                    key: Key('invite-status-${i.id}'),
                    visualDensity: VisualDensity.compact,
                    label: Text(inviteStatusLabel(i)),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    key: Key('revoke-${i.id}'),
                    onPressed: i.active ? () => _revoke(context, i) : null,
                    child: const Text('Revoke'),
                  ),
                ],
              ),
            ),
      ],
    );
  }

  static String inviteStatusLabel(InviteInfo i) => switch (i.status) {
    'used' => i.usedBy.isEmpty ? 'Used' : 'Used by ${i.usedBy}',
    'revoked' => 'Revoked',
    'expired' => 'Expired',
    _ => 'Active',
  };

  static String _inviteNote(InviteInfo i) {
    final parts = <String>[
      if (i.createdAt.isNotEmpty) 'created ${timeAgo(i.createdAt)}',
      if (i.active && i.expiresAt.isNotEmpty) 'expires ${i.expiresAt.split('T').first}',
    ];
    return parts.isEmpty ? 'The full code is not stored in readable form.' : parts.join(', ');
  }
}

class _CreateInviteDialog extends StatefulWidget {
  const _CreateInviteDialog();
  @override
  State<_CreateInviteDialog> createState() => _CreateInviteDialogState();
}

class _CreateInviteDialogState extends State<_CreateInviteDialog> {
  final _label = TextEditingController();
  int _hours = 168;
  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Create invite code'),
    content: SizedBox(
      width: 360,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            key: const Key('invite-label'),
            controller: _label,
            maxLength: 40,
            decoration: const InputDecoration(labelText: 'Who is it for? (optional note)'),
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<int>(
            key: const Key('invite-expiry'),
            initialValue: _hours,
            decoration: const InputDecoration(labelText: 'Stops working after'),
            items: const [
              DropdownMenuItem(value: 24, child: Text('1 day')),
              DropdownMenuItem(value: 168, child: Text('7 days')),
              DropdownMenuItem(value: 720, child: Text('30 days')),
              DropdownMenuItem(value: 8760, child: Text('1 year')),
            ],
            onChanged: (v) => setState(() => _hours = v ?? 168),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(
        key: const Key('confirm-create-invite'),
        onPressed: () => Navigator.pop(context, (label: _label.text.trim(), hours: _hours)),
        child: const Text('Create'),
      ),
    ],
  );
}

class NewInviteDialog extends StatelessWidget {
  final InviteInfo invite;
  const NewInviteDialog({super.key, required this.invite});

  @override
  Widget build(BuildContext context) {
    final code = invite.code;
    return AlertDialog(
      title: const Text('Your new invite code'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (code.isEmpty)
              const Text('The server did not send the code back. Revoke this invite and create another one.')
            else ...[
              Row(
                children: [
                  Expanded(
                    child: SelectableText(
                      code,
                      key: const Key('new-invite-code'),
                      style: const TextStyle(fontFamily: 'Consolas', fontSize: 26, fontWeight: FontWeight.w700),
                    ),
                  ),
                  IconButton(
                    key: const Key('copy-invite'),
                    tooltip: 'Copy code',
                    icon: const Icon(Icons.copy),
                    onPressed: () => _copy(context, code, 'Invite code copied'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              const Text(
                'Copy it now: for safety it is not shown again. It works for one new account. '
                'The person types it when creating an account in the app.',
              ),
            ],
          ],
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Done'))],
    );
  }
}
