// ADDENDUM C2 screens before the control panel: connection (THIS PC or ANOTHER SERVER), sign-in, first-run
// "Create your server login", and "waiting for approval". The logic lives in session.dart.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'control_api.dart';
import 'session.dart';

const _green = Color(0xFF2E7D32);

/// Shows the right screen for [session]; once signed in, [homeBuilder] makes the control panel (once per
/// sign-in, so a new login always gets a fresh panel and the old one is disposed).
class PanelRoot extends StatefulWidget {
  final PanelSession session;
  final Widget Function(PanelSession session) homeBuilder;
  const PanelRoot({super.key, required this.session, required this.homeBuilder});
  @override
  State<PanelRoot> createState() => _PanelRootState();
}

class _PanelRootState extends State<PanelRoot> {
  Widget? _home;
  int _gen = -1;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.session,
    builder: (context, _) {
      final s = widget.session;
      if (s.stage == PanelStage.ready) {
        if (_home == null || _gen != s.generation) {
          _gen = s.generation;
          _home = KeyedSubtree(key: ValueKey('home-${s.generation}'), child: widget.homeBuilder(s));
        }
        return _home!;
      }
      _home = null;
      return switch (s.stage) {
        PanelStage.loading => const Scaffold(body: Center(child: CircularProgressIndicator())),
        PanelStage.choose => ConnectScreen(session: s),
        PanelStage.firstRun => FirstRunScreen(session: s),
        PanelStage.pending => PendingScreen(session: s),
        _ => SignInScreen(session: s),
      };
    },
  );
}

// ------------------------------------------------------------------ shared
class _Frame extends StatelessWidget {
  final String title;
  final String? subtitle;
  final List<Widget> children;
  final double maxWidth;
  const _Frame({required this.title, this.subtitle, required this.children, this.maxWidth = 560});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme, scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(Icons.fitness_center, color: scheme.primary, size: 28),
                      const SizedBox(width: 10),
                      Text('GymBuddy Control', style: t.titleMedium?.copyWith(color: scheme.primary)),
                    ],
                  ),
                  const SizedBox(height: 18),
                  Text(title, style: t.headlineSmall),
                  if (subtitle != null) ...[const SizedBox(height: 6), Text(subtitle!, style: t.bodyMedium)],
                  const SizedBox(height: 20),
                  ...children,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The red problem line and the neutral notice line, both selectable so they can be copied.
class _Messages extends StatelessWidget {
  final PanelSession session;
  const _Messages(this.session);
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final s = session;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (s.error != null)
          Container(
            key: const Key('panel-error'),
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: scheme.errorContainer, borderRadius: BorderRadius.circular(8)),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.error_outline, color: scheme.onErrorContainer),
                const SizedBox(width: 10),
                Expanded(child: SelectableText(s.error!, style: TextStyle(color: scheme.onErrorContainer))),
              ],
            ),
          ),
        if (s.notice != null)
          Container(
            key: const Key('panel-notice'),
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: scheme.surfaceContainerHigh, borderRadius: BorderRadius.circular(8)),
            child: Row(
              children: [
                const Icon(Icons.info_outline),
                const SizedBox(width: 10),
                Expanded(child: SelectableText(s.notice!)),
              ],
            ),
          ),
      ],
    );
  }
}

Widget _submit(Key key, String label, bool busy, VoidCallback? onPressed) => SizedBox(
  height: 48,
  child: FilledButton(
    key: key,
    onPressed: busy ? null : onPressed,
    child: busy
        ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
        : Text(label, style: const TextStyle(fontSize: 16)),
  ),
);

// --------------------------------------------------------------- connect
class ConnectScreen extends StatefulWidget {
  final PanelSession session;
  const ConnectScreen({super.key, required this.session});
  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  final _address = TextEditingController();

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _next() => widget.session.chooseRemote(_address.text);

  @override
  Widget build(BuildContext context) {
    final s = widget.session, t = Theme.of(context).textTheme, scheme = Theme.of(context).colorScheme;
    return _Frame(
      title: 'Which server do you want to control?',
      subtitle: 'This panel signs in with a server login. Your password is never stored on this PC.',
      maxWidth: 820,
      children: [
        _Messages(s),
        LayoutBuilder(
          builder: (context, box) {
            final wide = box.maxWidth > 640;
            final thisPc = Card(
              key: const Key('option-this-pc'),
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.computer, size: 28, color: scheme.primary),
                        const SizedBox(width: 10),
                        Text('This PC', style: t.titleLarge),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text('The GymBuddy server on this computer (${Uri.parse(s.localBaseUrl).authority}).'),
                    const SizedBox(height: 4),
                    Text(
                      s.thisPcAvailable
                          ? 'Signs in at once. The first time, you create your server login here.'
                          : s.localUnavailableReason ?? "Not available on this PC.",
                      style: t.bodySmall,
                    ),
                    const SizedBox(height: 16),
                    _submit(const Key('use-this-pc'), 'Use this PC', s.busy, s.thisPcAvailable ? s.chooseThisPc : null),
                  ],
                ),
              ),
            );
            final other = Card(
              key: const Key('option-remote'),
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.lan_outlined, size: 28, color: scheme.primary),
                        const SizedBox(width: 10),
                        Text('Another server', style: t.titleLarge),
                      ],
                    ),
                    const SizedBox(height: 8),
                    const Text('A GymBuddy server at home or through its tunnel. You need its address and a pairing code.'),
                    const SizedBox(height: 12),
                    TextField(
                      key: const Key('remote-address'),
                      controller: _address,
                      decoration: const InputDecoration(
                        labelText: 'Server address',
                        hintText: '192.168.1.20:8000 or https://gym.example.com',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      onSubmitted: (_) => _next(),
                    ),
                    if (s.addresses.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text('Used before', style: t.labelMedium),
                      const SizedBox(height: 4),
                      for (final a in s.addresses)
                        Row(
                          key: Key('history-$a'),
                          children: [
                            Expanded(
                              child: TextButton(
                                style: TextButton.styleFrom(alignment: Alignment.centerLeft),
                                onPressed: () => setState(() => _address.text = a),
                                child: Text(a.replaceFirst('http://', ''), overflow: TextOverflow.ellipsis),
                              ),
                            ),
                            IconButton(
                              tooltip: 'Forget this address',
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.close, size: 18),
                              onPressed: () => s.forgetAddress(a),
                            ),
                          ],
                        ),
                    ],
                    const SizedBox(height: 16),
                    _submit(const Key('remote-next'), 'Next', s.busy, _next),
                  ],
                ),
              ),
            );
            return wide
                ? IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [Expanded(child: thisPc), const SizedBox(width: 12), Expanded(child: other)],
                    ),
                  )
                : Column(children: [thisPc, const SizedBox(height: 12), other]);
          },
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- sign in
class SignInScreen extends StatefulWidget {
  final PanelSession session;
  const SignInScreen({super.key, required this.session});
  @override
  State<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends State<SignInScreen> {
  final _name = TextEditingController(), _pw = TextEditingController();
  late final _code = TextEditingController(text: widget.session.draftCode);
  ControlLevel _level = ControlLevel.control;
  bool _show = false;

  @override
  void dispose() {
    _name.dispose();
    _pw.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _go() async {
    await widget.session.signIn(operator: _name.text, password: _pw.text, code: _code.text, level: _level);
    // the password never outlives a failed attempt in the field longer than needed
    if (mounted && widget.session.stage != PanelStage.ready) _pw.clear();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.session, t = Theme.of(context).textTheme;
    final local = s.isThisPc;
    if (local && s.localServerUp == false) {
      return _Frame(
        title: 'The server on this PC is off',
        subtitle: 'Start it to sign in. It then keeps running in the background, even after you close this window.',
        children: [
          _Messages(s),
          SizedBox(
            height: 48,
            child: FilledButton.icon(
              key: const Key('local-start'),
              style: FilledButton.styleFrom(backgroundColor: _green, foregroundColor: Colors.white),
              onPressed: s.busy ? null : s.startThisPcServer,
              icon: const Icon(Icons.play_arrow),
              label: Text(s.busy ? 'Starting...' : 'Start the server'),
            ),
          ),
          const SizedBox(height: 8),
          TextButton(key: const Key('signin-back'), onPressed: s.busy ? null : s.back, child: const Text('Choose another server')),
        ],
      );
    }
    return _Frame(
      title: local ? 'Sign in to the server on this PC' : 'Sign in to ${s.hostLabel}',
      subtitle: local
          ? 'Use your server login. This PC makes its own pairing code, so you only need the name and password.'
          : 'Ask the owner for a pairing code: on the server\'s PC, Access tab > "Make a pairing code", '
                'or run "gymbuddy devices pair". A code works once, for 5 minutes.',
      children: [
        _Messages(s),
        AutofillGroup(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!local) ...[
                TextField(
                  key: const Key('signin-code'),
                  controller: _code,
                  textCapitalization: TextCapitalization.characters,
                  style: const TextStyle(fontFamily: 'Consolas', fontSize: 18, letterSpacing: 2),
                  decoration: const InputDecoration(labelText: 'Pairing code', hintText: 'ABCDE-FGHJK', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 12),
              ],
              TextField(
                key: const Key('signin-operator'),
                controller: _name,
                autofocus: true,
                autofillHints: const [AutofillHints.username],
                decoration: const InputDecoration(labelText: 'Login name', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('signin-password'),
                controller: _pw,
                obscureText: !_show,
                autofillHints: const [AutofillHints.password],
                enableSuggestions: false,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: 'Password',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    tooltip: _show ? 'Hide password' : 'Show password',
                    icon: Icon(_show ? Icons.visibility_off : Icons.visibility),
                    onPressed: () => setState(() => _show = !_show),
                  ),
                ),
                onSubmitted: (_) => _go(),
              ),
            ],
          ),
        ),
        if (!local) ...[
          const SizedBox(height: 12),
          DropdownButtonFormField<ControlLevel>(
            key: const Key('signin-level'),
            initialValue: _level,
            decoration: const InputDecoration(labelText: 'Ask for this power level', border: OutlineInputBorder()),
            items: [
              for (final l in ControlLevel.values) DropdownMenuItem(value: l, child: Text(levelLabel(l))),
            ],
            onChanged: (v) => setState(() => _level = v ?? ControlLevel.control),
          ),
          const SizedBox(height: 4),
          Text('${levelLabel(_level)} ${levelMeaning(_level)}. The owner may approve a different level.', style: t.bodySmall),
        ],
        const SizedBox(height: 18),
        _submit(const Key('signin-submit'), 'Sign in', s.busy, _go),
        const SizedBox(height: 8),
        TextButton(key: const Key('signin-back'), onPressed: s.busy ? null : s.back, child: const Text('Choose another server')),
      ],
    );
  }
}

// --------------------------------------------------------------- first run
class FirstRunScreen extends StatefulWidget {
  final PanelSession session;
  const FirstRunScreen({super.key, required this.session});
  @override
  State<FirstRunScreen> createState() => _FirstRunScreenState();
}

class _FirstRunScreenState extends State<FirstRunScreen> {
  final _name = TextEditingController(text: 'owner'), _pw = TextEditingController(), _pw2 = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    _pw.dispose();
    _pw2.dispose();
    super.dispose();
  }

  Future<void> _go() => widget.session.createFirstLogin(_name.text, _pw.text, _pw2.text);

  @override
  Widget build(BuildContext context) {
    final s = widget.session, t = Theme.of(context).textTheme;
    return _Frame(
      title: 'Create your server login',
      subtitle:
          'This server has no logins yet. Make the first one now: it signs this panel in, and later your phone or '
          'another PC. Only this PC can create logins.',
      children: [
        _Messages(s),
        TextField(
          key: const Key('firstrun-name'),
          controller: _name,
          decoration: const InputDecoration(
            labelText: 'Login name',
            helperText: '3-32 characters: a-z, 0-9, dot, dash, underscore',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          key: const Key('firstrun-password'),
          controller: _pw,
          obscureText: true,
          enableSuggestions: false,
          autocorrect: false,
          decoration: const InputDecoration(
            labelText: 'Password',
            helperText: 'At least 10 characters. Never stored on this PC.',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          key: const Key('firstrun-confirm'),
          controller: _pw2,
          obscureText: true,
          enableSuggestions: false,
          autocorrect: false,
          decoration: const InputDecoration(labelText: 'Password again', border: OutlineInputBorder()),
          onSubmitted: (_) => _go(),
        ),
        const SizedBox(height: 8),
        Text(
          'After 5 wrong passwords in a row the login locks for a minute, then longer. If you forget it, '
          'make a new login on this PC with "gymbuddy operator add".',
          style: t.bodySmall,
        ),
        const SizedBox(height: 18),
        _submit(const Key('firstrun-submit'), 'Create login and sign in', s.busy, _go),
        const SizedBox(height: 8),
        TextButton(key: const Key('signin-back'), onPressed: s.busy ? null : s.back, child: const Text('Back')),
      ],
    );
  }
}

// ----------------------------------------------------------------- pending
class PendingScreen extends StatelessWidget {
  final PanelSession session;
  const PendingScreen({super.key, required this.session});

  @override
  Widget build(BuildContext context) {
    final s = session, t = Theme.of(context).textTheme;
    final next = s.nextClaimAt;
    String two(int v) => v.toString().padLeft(2, '0');
    final nextText = next == null ? '' : ' Next check at ${two(next.toLocal().hour)}:${two(next.toLocal().minute)}:${two(next.toLocal().second)}.';
    final approve = 'gymbuddy devices approve ${s.pendingDeviceId}';
    return _Frame(
      title: 'Waiting for approval',
      subtitle: 'Your request reached ${s.hostLabel} as login "${s.pendingOperator}". The owner must approve this panel on the server\'s PC.',
      children: [
        _Messages(s),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.5)),
                    SizedBox(width: 12),
                    Expanded(child: Text('This panel asks the server by itself about once a minute.')),
                  ],
                ),
                const SizedBox(height: 12),
                const Text('On the server\'s PC: open the Access tab and press Approve next to this panel, or run:'),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: SelectableText(approve, key: const Key('pending-command'), style: const TextStyle(fontFamily: 'Consolas')),
                    ),
                    IconButton(
                      tooltip: 'Copy command',
                      icon: const Icon(Icons.copy, size: 18),
                      onPressed: () => Clipboard.setData(ClipboardData(text: approve)),
                    ),
                  ],
                ),
                Text('Keep this window open until it is approved.$nextText', style: t.bodySmall),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(key: const Key('pending-cancel'), onPressed: s.busy ? null : s.cancelPending, child: const Text('Stop waiting')),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton(key: const Key('pending-check'), onPressed: s.busy ? null : s.pollClaim, child: const Text('Check now')),
            ),
          ],
        ),
      ],
    );
  }
}
