import 'package:flutter/material.dart';

import 'api.dart';
import 'auth.dart';
import 'distribution.dart';
import 'qr_connect.dart';
import 'server_target.dart';

/// Startup page when no session is stored. The server is connected by
/// scanning the laptop's QR (auto-opened once on first launch); typing the
/// address is only a fallback.
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key, required this.onSignedIn, this.message});
  final void Function(String status) onSignedIn;
  final String? message;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _user = TextEditingController();
  final _pass = TextEditingController();
  final _invite = TextEditingController();
  bool _needInvite = false;
  String _server = '';
  bool _loaded = false;
  ProbeResult? _reach; // null = checking / unknown
  bool _busy = false;
  bool _hide = true;
  late String? _error = widget.message;
  bool _errorOffersScan = false;

  @override
  void initState() {
    super.initState();
    _load(first: true);
  }

  Future<void> _load({bool first = false}) async {
    String url = '';
    try {
      url = await Api.serverUrl();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _server = url;
      _loaded = true;
      _reach = null;
    });
    // Google Play build: no camera popping up on first launch (the server is optional there).
    if (first && Distribution.selfUpdate && shouldAutoScan(savedUrl: url, alreadyAutoScanned: QrConnect.autoScanned)) {
      QrConnect.autoScanned = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scan();
      });
    } else if (url.isNotEmpty) {
      _checkReach();
    }
  }

  /// Quiet reachability check of the saved server (never blocks login).
  Future<void> _checkReach() async {
    ProbeResult r;
    try {
      r = await Api.probeSaved();
    } catch (_) {
      r = ProbeResult.unreachable;
    }
    if (mounted) setState(() => _reach = r);
  }

  Future<void> _afterConnect(ConnectResult? r) async {
    if (!mounted || r == null) return;
    if (r.connected) {
      setState(() {
        _error = null;
        _errorOffersScan = false;
      });
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(r.message)));
      }
    } else if (r.status != ConnectStatus.cancelled) {
      setState(() {
        _error = r.message;
        _errorOffersScan = r.canRetry;
      });
    }
  }

  Future<void> _scan() async => _afterConnect(await QrConnect.scanAndConnect(context));
  Future<void> _manual() async => _afterConnect(await QrConnect.enterManually(context));

  @override
  void dispose() {
    _user.dispose();
    _pass.dispose();
    _invite.dispose();
    super.dispose();
  }

  /// Google Play build: use the app without any server (phone-only profile).
  Future<void> _useLocal() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      widget.onSignedIn(await Session.startLocal());
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not open the phone-only profile: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submit({required bool register}) async {
    if (_busy) return;
    if (_server.isEmpty && register) {
      setState(() {
        _error = 'Scan the QR code on your laptop first to connect to the server';
        _errorOffersScan = true;
      });
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _errorOffersScan = false;
    });
    try {
      final status = await Session.signIn(
        _server,
        _user.text,
        _pass.text,
        register: register,
        inviteCode: register && _needInvite ? _invite.text : null,
      );
      _pass.clear();
      _invite.clear();
      widget.onSignedIn(status);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = '$e'.replaceFirst('Exception: ', '');
          if (e is ApiError && (e.code == kInviteRequired || (e.code ?? '').contains('invite'))) {
            _needInvite = true;
          }
          _errorOffersScan = (e is ApiError && e.status == 0) || looksUnreachable(e);
          if (_errorOffersScan) {
            _error = '$_error\nIf the laptop\'s address changed, scan its QR code again.';
          }
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _serverCard(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final hp = hostPortOf(_server);
    if (!_loaded) return const SizedBox(height: 56);
    if (hp == null) {
      return Card(
        color: cs.secondaryContainer,
        child: const ListTile(
          leading: Icon(Icons.qr_code_scanner),
          title: Text('Connect to your GymBuddy server'),
          subtitle: Text(
            'Scan the QR code shown on your laptop (server page or GymBuddy '
            'Server app). Phone and laptop must be on the same Wi-Fi.',
          ),
        ),
      );
    }
    final unreachable = _reach != null && _reach != ProbeResult.ok;
    return Card(
      child: ListTile(
        leading: Icon(
          unreachable ? Icons.wifi_off : Icons.dns_outlined,
          color: unreachable ? cs.error : cs.primary,
        ),
        title: Text('Connected to $hp'),
        subtitle: Text(switch (_reach) {
          null => 'Checking...',
          ProbeResult.ok => 'Server is reachable',
          ProbeResult.notGymBuddy => 'This address is not answering as GymBuddy - scan QR again',
          ProbeResult.unreachable =>
            'Cannot reach the server right now. Offline login still '
                'works; if the laptop\'s address changed, scan its QR again.',
        }),
        trailing: TextButton(
          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
          onPressed: _busy ? null : _scan,
          child: const Text('Change'),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final noServer = _loaded && _server.isEmpty;
    final unreachable = _reach != null && _reach != ProbeResult.ok;
    final showScanCta = noServer || unreachable || _errorOffersScan;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.all(24),
              children: [
                Icon(Icons.fitness_center, size: 56, color: cs.primary),
                const SizedBox(height: 8),
                Text('Gym Buddy', textAlign: TextAlign.center, style: t.headlineMedium),
                const SizedBox(height: 16),
                _serverCard(context),
                const SizedBox(height: 12),
                TextField(
                  controller: _user,
                  autocorrect: false,
                  enableSuggestions: false,
                  autofillHints: const [AutofillHints.username],
                  decoration: const InputDecoration(
                    labelText: 'Username',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _pass,
                  obscureText: _hide,
                  autocorrect: false,
                  enableSuggestions: false,
                  autofillHints: const [AutofillHints.password],
                  decoration: InputDecoration(
                    labelText: 'Password',
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(
                      tooltip: _hide ? 'Show password' : 'Hide password',
                      icon: Icon(_hide ? Icons.visibility : Icons.visibility_off),
                      onPressed: () => setState(() => _hide = !_hide),
                    ),
                  ),
                  onSubmitted: (_) => _submit(register: false),
                ),
                if (_needInvite) ...[
                  const SizedBox(height: 12),
                  TextField(
                    key: const ValueKey('invite-code'),
                    controller: _invite,
                    autocorrect: false,
                    enableSuggestions: false,
                    textCapitalization: TextCapitalization.characters,
                    decoration: const InputDecoration(
                      labelText: 'Invite code',
                      helperText: 'Needed once, to create an account on this server',
                      border: OutlineInputBorder(),
                    ),
                    onSubmitted: (_) => _submit(register: true),
                  ),
                ],
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_error!, style: TextStyle(color: cs.error)),
                  ),
                const SizedBox(height: 16),
                if (_busy) const LinearProgressIndicator(),
                const SizedBox(height: 8),
                FilledButton(
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                  onPressed: _busy ? null : () => _submit(register: false),
                  child: const Text('Login'),
                ),
                const SizedBox(height: 8),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                  onPressed: _busy ? null : () => _submit(register: true),
                  child: const Text('Create account'),
                ),
                if (Distribution.selfUpdate) ...[
                  const SizedBox(height: 8),
                  const OutlinedButton(
                    onPressed: null,
                    child: Text('Continue with Google (coming soon)'),
                  ),
                ],
                // Google Play build: the server is optional; everything is kept on this phone.
                if (Distribution.isPlay) ...[
                  const SizedBox(height: 16),
                  FilledButton.tonalIcon(
                    key: const ValueKey('use-local'),
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    onPressed: _busy ? null : _useLocal,
                    icon: const Icon(Icons.phone_android),
                    label: const Text('Use without a server'),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'No account needed. Everything stays on this phone.',
                    textAlign: TextAlign.center,
                    style: t.bodySmall,
                  ),
                ],
                const SizedBox(height: 16),
                Text(
                  'After one online login you can also log in offline on this phone. '
                  'Traffic is plain HTTP on your home Wi-Fi and encrypted (HTTPS) on an Anywhere address.',
                  textAlign: TextAlign.center,
                  style: t.bodySmall,
                ),
              ],
            ),
          ),
        ),
      ),
      // Thumb zone: connection actions live at the bottom of the screen.
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(16, 4, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showScanCta)
              FilledButton.icon(
                key: const ValueKey('scan-qr'),
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                onPressed: _busy ? null : _scan,
                icon: const Icon(Icons.qr_code_scanner),
                label: Text(noServer ? 'Scan QR to connect' : 'Scan QR again'),
              ),
            TextButton(
              style: TextButton.styleFrom(minimumSize: const Size.fromHeight(48)),
              onPressed: _busy ? null : _manual,
              child: const Text('Enter address manually'),
            ),
          ],
        ),
      ),
    );
  }
}
