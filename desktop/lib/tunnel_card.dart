// Cloudflare quick-tunnel card for the Public tab (v0.14). Part of ui.dart.
part of 'ui.dart';

class TunnelCard extends StatelessWidget {
  final ServerController controller;
  final String exePath;
  const TunnelCard({super.key, required this.controller, required this.exePath});

  @override
  Widget build(BuildContext context) {
    final c = controller, t = c.tunnel, scheme = Theme.of(context).colorScheme, theme = Theme.of(context);
    final (label, color) = switch (t.state) {
      'running' => ('On', _green),
      'starting' => ('Starting...', _amber),
      'error' => ('Problem', _red),
      _ => ('Off', scheme.outline),
    };
    final on = t.running || t.starting;
    return _Section(
      cardKey: const Key('tunnel-card'),
      icon: Icons.cloud_outlined,
      title: 'Cloudflare tunnel',
      trailing: Chip(
        key: const Key('tunnel-state'),
        visualDensity: VisualDensity.compact,
        avatar: Icon(Icons.circle, size: 12, color: color),
        label: Text(label),
      ),
      children: [
        const Text(
          'A quick way to reach this server from anywhere, with nothing to install on the phone and no account. '
          'The helper program (cloudflared) runs only while you keep the tunnel on.',
        ),
        const SizedBox(height: 12),
        if (!t.installed) ...[
          Container(
            key: const Key('tunnel-not-installed'),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(8)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('cloudflared is not installed yet', style: TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                const Text(
                  'Download cloudflared for Windows from Cloudflare, rename the file to cloudflared.exe and put it here:',
                ),
                const SizedBox(height: 6),
                _CommandRow(command: exePath, textKey: const Key('tunnel-exe-path'), copyKey: const Key('copy-tunnel-path')),
                const SizedBox(height: 6),
                const Text('Then come back and press Start tunnel.'),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (t.state == 'error' && t.error.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              t.error,
              key: const Key('tunnel-error'),
              style: TextStyle(color: scheme.error, fontWeight: FontWeight.w600),
            ),
          ),
        Row(
          children: [
            FilledButton.icon(
              key: const Key('tunnel-start'),
              onPressed: (on || c.tunnelBusy || !t.installed) ? null : () => _run(context, c.startTunnel),
              icon: const Icon(Icons.play_arrow),
              label: const Text('Start tunnel'),
            ),
            const SizedBox(width: 10),
            OutlinedButton.icon(
              key: const Key('tunnel-stop'),
              onPressed: (!on || c.tunnelBusy) ? null : () => _run(context, c.stopTunnel),
              icon: const Icon(Icons.stop),
              label: const Text('Stop tunnel'),
            ),
          ],
        ),
        if (t.starting) ...[
          const SizedBox(height: 10),
          const Text(
            'Waiting for Cloudflare to give an address. This usually takes a few seconds.',
            key: Key('tunnel-waiting'),
          ),
        ],
        if (t.running) ...[
          const SizedBox(height: 14),
          Row(
            key: const Key('tunnel-url-row'),
            children: [
              Expanded(
                child: SelectableText(
                  t.url,
                  key: const Key('tunnel-url'),
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
                ),
              ),
              OutlinedButton.icon(
                key: const Key('copy-tunnel-url'),
                onPressed: () => _copy(context, t.url, 'Tunnel address copied'),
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
                  '${c.api.baseUrl}/qr.png?via=tunnel',
                  key: Key('tunnel-qr-${t.url}'),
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
                  'Type this address into the Gym Buddy app (Settings) to connect from anywhere.',
                  style: theme.textTheme.bodyMedium,
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 14),
        Container(
          key: const Key('tunnel-warning'),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: scheme.errorContainer, borderRadius: BorderRadius.circular(8)),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.warning_amber_rounded, color: scheme.onErrorContainer),
              const SizedBox(width: 10),
              Expanded(
                child: DefaultTextStyle.merge(
                  style: TextStyle(color: scheme.onErrorContainer),
                  child: const Text(
                    'The address changes every time you start the tunnel. Anyone who has the address can reach the '
                    'app part of this server (sign-in, sync, downloads). This control panel and the other admin '
                    'pages stay blocked. Stop the tunnel when you do not need it.',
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
