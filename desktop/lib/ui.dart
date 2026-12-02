// Screens: home (app bar with Show QR + status bar), Devices / MCP / Users / Logs / Console / Phone (USB) /
// Public / Products tabs, QR dialog, and the setup-problem screen.
import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io' show File, Process, ProcessStartMode;
import 'dart:ui' show AppExitResponse;

import 'package:audioplayers/audioplayers.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'api.dart';
import 'control_api.dart';
import 'controller.dart';
import 'labels_view.dart';
import 'logcat.dart';
import 'phone.dart';
import 'phone_stats.dart';
import 'qr.dart';
import 'session.dart' show operatorNameProblem, operatorPasswordProblem;

part 'access_tab.dart';
part 'audit_tab.dart';
part 'console_tab.dart';
part 'phone_tab.dart';
part 'products_tab.dart';
part 'public_tab.dart';
part 'tunnel_card.dart';
part 'users_tab.dart';

const _green = Color(0xFF2E7D32), _red = Color(0xFFC62828), _amber = Color(0xFFF9A825);

void _snack(BuildContext context, String msg) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(msg)));
}

/// Runs an action and reports its plain-language result (or error) in a snackbar.
Future<void> _run(BuildContext context, Future<String> Function() action) async {
  String msg;
  try {
    msg = await action();
  } on ApiException catch (e) {
    msg = e.message;
  } catch (e) {
    msg = 'Something went wrong: $e';
  }
  if (context.mounted) _snack(context, msg);
}

String devicesLabel(int n) => n == 1 ? '1 device connected' : '$n devices connected';

// =================================================================== home
class ServerHome extends StatefulWidget {
  final ServerController controller;
  final RepoPaths paths;
  final bool autoStartPolling;

  /// Phone (USB) tab logic; null = the real adb. It only runs adb while that tab is visible.
  final PhoneController? phone;

  /// ADDENDUM C2: signs this panel out (shown when the controller has a [ServerController.login]).
  final Future<void> Function()? onSignOut;
  const ServerHome({
    super.key,
    required this.controller,
    required this.paths,
    this.autoStartPolling = true,
    this.phone,
    this.onSignOut,
  });
  @override
  State<ServerHome> createState() => _ServerHomeState();
}

/// Visual tab order -> controller tab number (Products stays 4, Public access is 5, Console 6, Phone 7,
/// Access 8, Audit 9). Console and Phone sit next to Logs. Phone (USB) only on the server's own PC; Access
/// and Audit only with a server login (ADDENDUM C2).
List<int> tabNumbers({required bool remote, required bool signedIn}) => [
  0,
  1,
  2,
  3,
  6,
  if (!remote) 7,
  5,
  4,
  if (signedIn) ...[8, 9],
];
const _phoneTabNumber = 7;

class _ServerHomeState extends State<ServerHome> with SingleTickerProviderStateMixin {
  late final List<int> _numbers = tabNumbers(remote: c.remote, signedIn: c.login != null);
  late final TabController _tabs = TabController(length: _numbers.length, vsync: this);
  late final AppLifecycleListener _lifecycle = AppLifecycleListener(onExitRequested: _onExit);
  late final PhoneController _phone = widget.phone ?? PhoneController.system();
  ServerController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    _lifecycle; // create listener
    _tabs.addListener(() {
      final n = _numbers[_tabs.index];
      c.setActiveTab(n);
      // adb runs only while the Phone tab is shown; leaving it kills every adb process we started.
      unawaited(n == _phoneTabNumber ? _phone.start() : _phone.stop());
    });
    if (widget.autoStartPolling) c.startPolling();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _tabs.dispose();
    c.dispose();
    _phone.dispose();
    super.dispose();
  }

  /// Closing the window NEVER stops the server and never asks about devices (ADDENDUM S1). The first time it
  /// closes while the server runs, one short notice says so.
  Future<AppExitResponse> _onExit() async {
    await _phone.stop(); // no adb process outlives the window
    final notice = await c.takeExitNotice();
    if (notice != null && mounted) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          key: const Key('exit-notice'),
          content: Text(notice),
          actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
        ),
      );
    }
    return AppExitResponse.exit;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) => Scaffold(
        appBar: AppBar(
          toolbarHeight: 64,
          titleSpacing: 20,
          // At the 900 px minimum width the status bar leaves almost no room: show only what fits.
          title: LayoutBuilder(
            builder: (context, box) {
              final icon = Icon(Icons.fitness_center, color: Theme.of(context).colorScheme.primary);
              if (box.maxWidth < 24) return const SizedBox.shrink();
              if (box.maxWidth < 90) return Align(alignment: Alignment.centerLeft, child: icon);
              return Row(
                children: [
                  icon,
                  const SizedBox(width: 10),
                  const Flexible(child: Text('GymBuddy Server', overflow: TextOverflow.ellipsis)),
                  if ((c.status?.version ?? '').isNotEmpty) ...[
                    const SizedBox(width: 10),
                    Flexible(
                      child: Text(
                        'v${c.status!.version}',
                        overflow: TextOverflow.clip,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  ],
                ],
              );
            },
          ),
          actions: [
            if (c.login != null) ...[AccountButton(controller: c, onSignOut: widget.onSignOut), const SizedBox(width: 10)],
            Tooltip(
              message: c.isRunning ? '' : (c.remote ? 'The server is not answering' : 'Start the server first'),
              child: OutlinedButton.icon(
                key: const Key('qr-button'),
                style: OutlinedButton.styleFrom(minimumSize: const Size(0, 52)),
                onPressed: c.isRunning ? () => showQrDialog(context, c) : null,
                icon: const Icon(Icons.qr_code_2),
                label: const Text('Show QR'),
              ),
            ),
            const SizedBox(width: 12),
            StatusBar(controller: c),
            const SizedBox(width: 16),
          ],
          bottom: TabBar(
            controller: _tabs,
            // Eight tabs: centred when they fit, the row scrolls sideways in a narrow window.
            isScrollable: true,
            tabAlignment: TabAlignment.center,
            labelPadding: const EdgeInsets.symmetric(horizontal: 12),
            tabs: [for (final n in _numbers) _tabFor(n)],
          ),
        ),
        body: Column(
          children: [
            if (c.error != null)
              MaterialBanner(
                key: const Key('error-banner'),
                leading: const Icon(Icons.info_outline),
                content: Text(c.error!),
                actions: [TextButton(onPressed: c.clearError, child: const Text('Dismiss'))],
              ),
            if (c.isRunning && c.status != null) AddressPanel(status: c.status!, remote: c.remote),
            Expanded(
              child: TabBarView(controller: _tabs, children: [for (final n in _numbers) _viewFor(n)]),
            ),
          ],
        ),
      ),
    );
  }

  Widget _viewFor(int n) => switch (n) {
    0 => DevicesTab(controller: c),
    1 => McpTab(controller: c, paths: widget.paths),
    2 => UsersTab(controller: c),
    3 => LogsTab(controller: c),
    6 => ConsoleTab(controller: c),
    7 => PhoneTab(phone: _phone),
    5 => PublicTab(controller: c),
    4 => ProductsTab(controller: c),
    8 => AccessTab(controller: c, onSignOut: widget.onSignOut),
    _ => AuditTab(controller: c),
  };

  Tab _tabFor(int n) => switch (n) {
    0 => _tab(const Icon(Icons.devices), 'Devices'),
    1 => _tab(const Icon(Icons.smart_toy_outlined), 'MCP'),
    2 => _tab(
                Tooltip(
                  message: c.feedbackNewTotal > 0 ? '${c.feedbackNewTotal} new feedback' : '',
                  child: Badge(
                    key: const Key('users-tab-badge'),
                    isLabelVisible: c.isRunning && c.feedbackNewTotal > 0,
                    backgroundColor: _red,
                    textColor: Colors.white,
                    label: Text('${c.feedbackNewTotal}'),
                    child: const Icon(Icons.people_outline),
                  ),
                ),
                'Users',
                key: const Key('users-tab'),
              ),
    3 => _tab(const Icon(Icons.article_outlined), 'Logs'),
    6 => _tab(
      Tooltip(
        message: c.unackedErrors > 0 ? '${c.unackedErrors} new server errors' : '',
        child: Badge(
          key: const Key('console-tab-badge'),
          isLabelVisible: c.isRunning && c.unackedErrors > 0,
          backgroundColor: _red,
          textColor: Colors.white,
          label: Text('${c.unackedErrors}'),
          child: const Icon(Icons.terminal),
        ),
      ),
      'Console',
      key: const Key('console-tab'),
    ),
    7 => _tab(const Icon(Icons.usb), 'Phone (USB)', key: const Key('phone-tab')),
    5 => _tab(const Icon(Icons.public), 'Public', key: const Key('public-tab')),
    4 => _tab(const Icon(Icons.qr_code_scanner), 'Products', key: const Key('products-tab')),
    8 => _tab(const Icon(Icons.key), 'Access', key: const Key('access-tab')),
    _ => _tab(const Icon(Icons.fact_check_outlined), 'Audit', key: const Key('audit-tab')),
  };
}

/// Compact tab: icon beside the label (saves vertical room for the address strip).
Tab _tab(Widget icon, String label, {Key? key}) => Tab(
  key: key,
  height: 44,
  child: Row(mainAxisSize: MainAxisSize.min, children: [icon, const SizedBox(width: 5), Text(label)]),
);

// ============================================================= status bar
class StatusBar extends StatelessWidget {
  final ServerController controller;
  const StatusBar({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    final c = controller, scheme = Theme.of(context).colorScheme;
    if (c.remote) return _remoteStatus(context, c, scheme);
    final (label, dot) = switch (c.phase) {
      ServerPhase.running => ('Running', _green),
      ServerPhase.stopped => ('Stopped', scheme.outline),
      ServerPhase.starting => ('Starting...', _amber),
      ServerPhase.stopping => ('Stopping...', _amber),
      ServerPhase.unknown => ('Checking...', scheme.outline),
    };
    final Widget button = switch (c.phase) {
      ServerPhase.running => FilledButton.icon(
        key: const Key('stop-button'),
        style: FilledButton.styleFrom(backgroundColor: _red, foregroundColor: Colors.white),
        onPressed: c.stop,
        icon: const Icon(Icons.stop),
        label: const Text('Stop'),
      ),
      ServerPhase.stopped => FilledButton.icon(
        key: const Key('start-button'),
        style: FilledButton.styleFrom(backgroundColor: _green, foregroundColor: Colors.white),
        onPressed: c.start,
        icon: const Icon(Icons.play_arrow),
        label: const Text('Start'),
      ),
      _ => FilledButton(onPressed: null, child: Text(label)),
    };
    return Container(
      key: const Key('status-bar'),
      height: 52,
      padding: const EdgeInsets.only(left: 16, right: 6),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 14,
            height: 14,
            decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
          ),
          const SizedBox(width: 10),
          Text(label, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
          // While checking / starting / stopping the count means nothing (and the 900 px window needs the room).
          if (c.isRunning || c.phase == ServerPhase.stopped) ...[
            const SizedBox(width: 14),
            SizedBox(height: 26, child: VerticalDivider(width: 1, color: scheme.outlineVariant)),
            const SizedBox(width: 14),
            Text(devicesLabel(c.isRunning ? c.devicesConnected : 0), style: const TextStyle(fontSize: 16)),
          ],
          const SizedBox(width: 16),
          SizedBox(height: 40, child: button),
        ],
      ),
    );
  }

  /// Another server: no Start/Stop (only its own PC may start or stop it); shows whether it answers.
  static Widget _remoteStatus(BuildContext context, ServerController c, ColorScheme scheme) {
    final (label, dot) = switch (c.phase) {
      ServerPhase.running => ('Connected', _green),
      ServerPhase.unknown => ('Checking...', scheme.outline),
      _ => ("Can't reach", _red),
    };
    return Container(
      key: const Key('status-bar'),
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(width: 14, height: 14, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
          const SizedBox(width: 10),
          Text(label, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
          const SizedBox(width: 14),
          SizedBox(height: 26, child: VerticalDivider(width: 1, color: scheme.outlineVariant)),
          const SizedBox(width: 14),
          Text(
            c.isRunning ? devicesLabel(c.devicesConnected) : c.login!.serverLabel,
            style: const TextStyle(fontSize: 16),
          ),
        ],
      ),
    );
  }
}

/// The signed-in login (ADDENDUM C2): who, which level, which server; menu with Sign out.
class AccountButton extends StatelessWidget {
  final ServerController controller;
  final Future<void> Function()? onSignOut;
  const AccountButton({super.key, required this.controller, this.onSignOut});

  @override
  Widget build(BuildContext context) {
    final l = controller.login!;
    final scheme = Theme.of(context).colorScheme;
    return PopupMenuButton<String>(
      key: const Key('account-button'),
      tooltip: 'Signed in as ${l.operator} (${levelLabel(l.level)}) on ${l.remote ? l.serverLabel : 'this PC'}',
      position: PopupMenuPosition.under,
      onSelected: (v) {
        if (v == 'out' && onSignOut != null) unawaited(_confirmSignOut(context, controller, onSignOut!));
      },
      itemBuilder: (_) => [
        PopupMenuItem<String>(
          enabled: false,
          child: Text(
            '${l.operator} · ${levelLabel(l.level)}\n${l.remote ? l.serverLabel : 'Server on this PC'}',
            style: TextStyle(color: scheme.onSurface),
          ),
        ),
        if (onSignOut != null)
          const PopupMenuItem<String>(
            value: 'out',
            key: Key('account-sign-out'),
            child: Row(children: [Icon(Icons.logout, size: 18), SizedBox(width: 8), Text('Sign out')]),
          ),
      ],
      child: Container(
        height: 52,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          border: Border.all(color: scheme.outlineVariant),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(l.remote ? Icons.lan_outlined : Icons.verified_user_outlined, size: 20),
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 110),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(l.operator, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text(levelLabel(l.level), style: TextStyle(fontSize: 11, color: _powerColor(l.level, scheme))),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ====================================================== addresses / Anywhere
/// Opens a web page in the default browser. Replaceable in tests.
Future<void> Function(String url) openInBrowser = (url) async {
  await Process.start('rundll32', ['url.dll,FileProtocolHandler', url], mode: ProcessStartMode.detached);
};

const tailscaleDownloadUrl = 'https://tailscale.com/download';

String firewallCommand(int port) =>
    'New-NetFirewallRule -DisplayName "GymBuddy (Tailscale)" -Direction Inbound -Protocol TCP '
    '-LocalPort $port -InterfaceAlias "Tailscale" -Action Allow';

Future<void> _copy(BuildContext context, String text, String done) async {
  await Clipboard.setData(ClipboardData(text: text));
  if (context.mounted) _snack(context, done);
}

class AddressPanel extends StatelessWidget {
  final ServerStatus status;

  /// Another server: its Tailscale set-up hints are for its own PC, not this one.
  final bool remote;
  const AddressPanel({super.key, required this.status, this.remote = false});

  @override
  Widget build(BuildContext context) {
    final ts = status.tailscale, scheme = Theme.of(context).colorScheme;
    final wifi = status.wifiUrl, any = status.anywhereUrl;
    Widget row(Key key, Key chipKey, IconData icon, String label, String tip, String url, String copyKey) => Row(
      key: key,
      mainAxisSize: MainAxisSize.min,
      children: [
        Tooltip(
          message: tip,
          child: Chip(
            key: chipKey,
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: EdgeInsets.zero,
            avatar: Icon(icon, size: 14),
            label: Text(label, style: const TextStyle(fontSize: 12)),
          ),
        ),
        const SizedBox(width: 6),
        Text(url.replaceFirst('https://', '').replaceFirst('http://', ''), style: const TextStyle(fontSize: 12.5)),
        IconButton(
          key: Key(copyKey),
          tooltip: 'Copy address',
          visualDensity: VisualDensity.compact,
          constraints: const BoxConstraints(minWidth: 30, minHeight: 28),
          padding: EdgeInsets.zero,
          icon: const Icon(Icons.copy, size: 16),
          onPressed: () => _copy(context, url, 'Address copied'),
        ),
      ],
    );
    return Container(
      key: const Key('address-panel'),
      width: double.infinity,
      color: scheme.surfaceContainerLow,
      padding: const EdgeInsets.fromLTRB(20, 0, 12, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 16,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (wifi.isNotEmpty)
                row(const Key('wifi-address'), const Key('wifi-chip'), Icons.wifi, 'At home (Wi-Fi)', 'Works on your home Wi-Fi', wifi, 'copy-wifi'),
              if (any.isNotEmpty)
                row(
                  const Key('anywhere-address'),
                  const Key('anywhere-chip'),
                  Icons.public,
                  'Anywhere',
                  'Anywhere (Tailscale) ${ts.ip}. Needs the Tailscale app on the phone.',
                  any,
                  'copy-anywhere',
                ),
              if (status.publicUrl.isNotEmpty)
                row(
                  const Key('public-address'),
                  const Key('public-chip'),
                  Icons.language,
                  'Public',
                  'Public internet address. No app needed on the phone.',
                  status.publicUrl,
                  'copy-public',
                ),
            ],
          ),
          if (!ts.running && !remote) TailscaleSetupCard(info: ts, port: status.port),
        ],
      ),
    );
  }
}

class TailscaleSetupCard extends StatelessWidget {
  final TailscaleInfo info;
  final int port;
  const TailscaleSetupCard({super.key, required this.info, required this.port});

  bool get _notInstalled => info.state == 'not_installed' || !info.installed;

  String get title => switch (info.state) {
    'needs_login' => 'Anywhere: Tailscale needs you to sign in',
    'stopped' => 'Anywhere: Tailscale is turned off',
    _ => 'Anywhere: set up Tailscale (free) to use GymBuddy away from home',
  };

  List<String> get steps => switch (info.state) {
    'needs_login' => ['Open Tailscale on this laptop (system tray icon) and sign in.', 'Use the same account on your phone.'],
    'stopped' => ['Click the Tailscale icon in the system tray and turn it on.', 'Make sure it is also on in the phone app.'],
    _ => [
      'Install Tailscale on this laptop and on your phone.',
      'Sign in with the same account on both.',
      'Turn Tailscale on. A second address then appears here.',
    ],
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const Key('tailscale-card'),
      margin: const EdgeInsets.only(bottom: 4, right: 8),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Row(
        children: [
          const Icon(Icons.public, size: 18),
          const SizedBox(width: 8),
          Expanded(child: Text(title, overflow: TextOverflow.ellipsis)),
          TextButton(
            key: const Key('tailscale-steps'),
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => TailscaleStepsDialog(steps: steps, title: title, port: port),
            ),
            child: const Text('Show steps'),
          ),
          if (_notInstalled)
            FilledButton.tonalIcon(
              key: const Key('tailscale-download'),
              onPressed: () => openInBrowser(tailscaleDownloadUrl),
              icon: const Icon(Icons.open_in_new, size: 16),
              label: const Text('Get Tailscale'),
            )
          else
            TextButton.icon(
              key: const Key('tailscale-download'),
              onPressed: () => openInBrowser(tailscaleDownloadUrl),
              icon: const Icon(Icons.open_in_new, size: 16),
              label: const Text('Tailscale website'),
            ),
        ],
      ),
    );
  }
}

class TailscaleStepsDialog extends StatelessWidget {
  final List<String> steps;
  final String title;
  final int port;
  const TailscaleStepsDialog({super.key, required this.steps, required this.title, required this.port});

  @override
  Widget build(BuildContext context) {
    final cmd = firewallCommand(port);
    return AlertDialog(
      title: Text(title, style: Theme.of(context).textTheme.titleMedium),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < steps.length; i++)
                Padding(padding: const EdgeInsets.only(bottom: 4), child: Text('${i + 1}. ${steps[i]}')),
              const Divider(height: 24),
              const Text(
                'If your phone still cannot connect, Windows may be blocking it. Run this once in PowerShell '
                'as administrator. This app never runs it for you.',
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: SelectableText(cmd, key: const Key('firewall-command'), style: const TextStyle(fontFamily: 'Consolas', fontSize: 12)),
                  ),
                  IconButton(
                    key: const Key('copy-firewall'),
                    tooltip: 'Copy command',
                    icon: const Icon(Icons.copy, size: 18),
                    onPressed: () => _copy(context, cmd, 'Command copied. Paste it into PowerShell (Run as administrator).'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => openInBrowser(tailscaleDownloadUrl), child: const Text('Open tailscale.com/download')),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
      ],
    );
  }
}

// ============================================================== QR dialog
Future<void> showQrDialog(BuildContext context, ServerController c) =>
    showDialog<void>(context: context, builder: (ctx) => _QrDialog(controller: c));

class _QrDialog extends StatefulWidget {
  final ServerController controller;
  const _QrDialog({required this.controller});
  @override
  State<_QrDialog> createState() => _QrDialogState();
}

class _QrDialogState extends State<_QrDialog> {
  String _via = 'lan';

  @override
  Widget build(BuildContext ctx) {
    final c = widget.controller, st = c.status;
    final wifi = st?.wifiUrl ?? '', any = st?.anywhereUrl ?? '', pub = st?.publicUrl ?? '';
    final anywhere = _via == 'tailscale' && any.isNotEmpty;
    final public = _via == 'public' && pub.isNotEmpty;
    final via = public ? 'public' : (anywhere ? 'tailscale' : 'lan');
    final url = public ? pub : (anywhere ? any : (wifi.isNotEmpty ? wifi : null));
    return AlertDialog(
      title: const Text('Connect a phone'),
      content: SizedBox(
        width: 300,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SegmentedButton<String>(
              key: const Key('qr-switch'),
              showSelectedIcon: false,
              segments: [
                const ButtonSegment(value: 'lan', label: Text('Wi-Fi'), icon: Icon(Icons.wifi)),
                ButtonSegment(
                  value: 'tailscale',
                  label: const Text('Anywhere'),
                  icon: const Icon(Icons.public),
                  enabled: any.isNotEmpty,
                ),
                ButtonSegment(
                  value: 'public',
                  label: const Text('Public'),
                  icon: const Icon(Icons.language),
                  enabled: pub.isNotEmpty,
                ),
              ],
              selected: {via},
              onSelectionChanged: (v) => setState(() => _via = v.first),
            ),
            if (public)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'Public works from anywhere with no extra app, but the address is open to the internet.',
                  style: Theme.of(ctx).textTheme.bodySmall,
                  textAlign: TextAlign.center,
                ),
              )
            else if (any.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'Anywhere needs Tailscale turned on (see the card under the tabs).',
                  style: Theme.of(ctx).textTheme.bodySmall,
                  textAlign: TextAlign.center,
                ),
              ),
            const SizedBox(height: 10),
            Container(
              color: Colors.white,
              padding: const EdgeInsets.all(8),
              child: Image.network(
                '${c.api.baseUrl}/qr.png?via=$via',
                key: ValueKey(via),
                width: 240,
                height: 240,
                errorBuilder: (_, _, _) => const SizedBox(
                  width: 240,
                  height: 240,
                  child: Center(
                    child: Text(
                      "Couldn't load the QR code. Make sure the server is running.",
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.black),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              'Camera: opens the download page. Inside the Gym Buddy app: connects to this server.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 4),
            Text(
              public
                  ? 'No Tailscale needed on the phone. Only people with an account or invite code can sign up.'
                  : anywhere
                  ? 'Anywhere also works on mobile data, if Tailscale is on in the phone.'
                  : 'Scanning it inside the Gym Buddy app connects the app to this server.',
              textAlign: TextAlign.center,
              style: Theme.of(ctx).textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: SelectableText(
                    url ?? 'Address not known yet',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                if (url != null)
                  IconButton(
                    tooltip: 'Copy address',
                    icon: const Icon(Icons.copy),
                    onPressed: () => _copy(ctx, url, 'Address copied'),
                  ),
              ],
            ),
          ],
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
    );
  }
}

// ================================================================ shared
class EmptyState extends StatelessWidget {
  final IconData icon;
  final String title, message;
  const EmptyState({super.key, required this.icon, required this.title, required this.message});
  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 56, color: Theme.of(context).colorScheme.outline),
          const SizedBox(height: 12),
          Text(title, style: Theme.of(context).textTheme.titleLarge, textAlign: TextAlign.center),
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Text(message, textAlign: TextAlign.center),
          ),
        ],
      ),
    ),
  );
}

const _stoppedState = EmptyState(
  icon: Icons.power_settings_new,
  title: 'The server is stopped',
  message: 'Press Start (top right) to turn it on. Phones can only sync and update while it runs.',
);

Widget? _notReady(ServerController c) {
  if (c.phase == ServerPhase.unknown) return const Center(child: CircularProgressIndicator());
  if (c.phase == ServerPhase.starting) {
    return const EmptyState(
      icon: Icons.hourglass_top,
      title: 'Starting the server...',
      message: 'This takes a few seconds.',
    );
  }
  if (!c.isRunning) {
    if (c.remote) {
      return EmptyState(
        key: const Key('remote-unreachable'),
        icon: Icons.cloud_off,
        title: "Can't reach the server",
        message:
            '${c.login!.serverLabel} is not answering. It may be off, or this PC is not on its network. '
            'This panel keeps trying every few seconds. Only its own PC can start it.',
      );
    }
    return _stoppedState;
  }
  return null;
}

/// A disabled-looking action with the reason as its tooltip (level too low, or only on the server's PC).
Widget _gated(String? why, Widget child) => why == null ? child : Tooltip(message: why, child: child);

// ============================================================ devices tab
class DevicesTab extends StatelessWidget {
  final ServerController controller;
  const DevicesTab({super.key, required this.controller});

  static IconData kindIcon(String kind) => switch (kind) {
    'app' => Icons.phone_android,
    'browser' => Icons.language,
    _ => Icons.devices_other,
  };

  @override
  Widget build(BuildContext context) => Column(
    children: [
      if (!controller.remote) AutostartCard(controller: controller),
      Expanded(child: _body(context)),
    ],
  );

  Widget _body(BuildContext context) {
    final c = controller;
    final notReady = _notReady(c);
    if (notReady != null) return notReady;
    if (c.remote) {
      return EmptyState(
        key: const Key('devices-remote'),
        icon: Icons.devices,
        title: devicesLabel(c.devicesConnected),
        message: "The list of connected phones, and 'Start with Windows', are shown only in the panel on the server's own PC.",
      );
    }
    if (c.clients.isEmpty) {
      return const EmptyState(
        icon: Icons.phonelink_off,
        title: 'No devices connected',
        message:
            'Nothing has talked to the server in the last 5 minutes. '
            'Open Gym Buddy on your phone, or press "Show QR" and scan it to connect one.',
      );
    }
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: box.maxWidth - 32),
            child: DataTable(
              columns: const [
                DataColumn(label: Text('Device')),
                DataColumn(label: Text('User')),
                DataColumn(label: Text('IP address')),
                DataColumn(label: Text('Doing')),
                DataColumn(label: Text('Last seen')),
                DataColumn(label: Text('Requests'), numeric: true),
              ],
              rows: [
                for (final d in c.clients)
                  DataRow(
                    cells: [
                      DataCell(
                        Tooltip(
                          message: d.userAgent,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(kindIcon(d.kind), size: 20),
                              const SizedBox(width: 8),
                              Text(switch (d.kind) {
                                'app' => 'Gym Buddy app',
                                'browser' => 'Browser',
                                _ => 'Other',
                              }),
                            ],
                          ),
                        ),
                      ),
                      DataCell(Text(d.username ?? 'not signed in')),
                      DataCell(Text(d.ip)),
                      DataCell(Text(d.activity)),
                      DataCell(Text(timeAgo(d.lastSeen))),
                      DataCell(Text('${d.requests}')),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// "Start the server when I sign in to Windows" (ADDENDUM S1): off by default; turning it on says what it does.
class AutostartCard extends StatelessWidget {
  final ServerController controller;
  const AutostartCard({super.key, required this.controller});

  Future<void> _toggle(BuildContext context, bool want) async {
    final c = controller;
    final messenger = ScaffoldMessenger.of(context);
    if (want) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          key: const Key('autostart-confirm'),
          title: const Text('Start the server when you sign in?'),
          content: Text(autostartExplanation()),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Turn on')),
          ],
        ),
      );
      if (ok != true) return;
    }
    final msg = await c.setAutostart(want);
    messenger.showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: SwitchListTile(
        key: const Key('autostart-switch'),
        dense: true,
        secondary: const Icon(Icons.power_settings_new),
        title: const Text('Start the server when I sign in to Windows'),
        subtitle: Text(
          c.autostartOn == null
              ? 'Off unless you turn it on. The server keeps running in the background even if you close this window.'
              : c.autostartOn!
              ? 'On: the server starts by itself in the background when you sign in.'
              : 'Off. The server keeps running in the background even if you close this window.',
        ),
        value: c.autostartOn ?? false,
        onChanged: c.autostartBusy ? null : (v) => _toggle(context, v),
      ),
    );
  }
}

// ================================================================ MCP tab
class McpTab extends StatelessWidget {
  final ServerController controller;
  final RepoPaths paths;
  const McpTab({super.key, required this.controller, required this.paths});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    if (c.remote) {
      return const EmptyState(
        key: Key('mcp-remote'),
        icon: Icons.smart_toy_outlined,
        title: "Only on the server's PC",
        message: "AI assistants (MCP) only work on the server's own PC and are set up there.",
      );
    }
    final cfg = c.mcp ?? c.status?.mcp;
    final editable = c.isRunning && cfg != null;
    Future<void> save(McpConfig n) => _run(context, () async {
      await c.updateMcp(n);
      return 'MCP settings saved.';
    });
    final text = Theme.of(context).textTheme;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('Let AI assistants (Claude) read your GymBuddy data on this computer', style: text.titleMedium),
        const SizedBox(height: 4),
        const Text('MCP only works on this laptop; it is never shared on the network.'),
        if (!editable)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              c.isRunning ? 'Loading settings...' : 'Start the server to change these settings.',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        SwitchListTile(
          title: const Text('Allow AI assistants to use GymBuddy (MCP)'),
          value: cfg?.enabled ?? false,
          onChanged: editable ? (v) => save(cfg.copyWith(enabled: v)) : null,
        ),
        SwitchListTile(
          title: const Text('Allow changes (add notes, create routines)'),
          subtitle: const Text('Off = assistants can only read.'),
          value: cfg?.writesEnabled ?? false,
          onChanged: editable && cfg.enabled ? (v) => save(cfg.copyWith(writesEnabled: v)) : null,
        ),
        if (cfg != null && cfg.tools.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text('Tools', style: text.titleSmall),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final e in cfg.tools.entries)
                FilterChip(
                  label: Text(e.key),
                  selected: e.value,
                  onSelected: editable && cfg.enabled
                      ? (v) => save(cfg.copyWith(tools: {...cfg.tools, e.key: v}))
                      : null,
                ),
            ],
          ),
        ],
        const Divider(height: 32),
        Text('Connect Claude', style: text.titleSmall),
        const SizedBox(height: 8),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              icon: const Icon(Icons.copy),
              label: const Text('Copy Claude Desktop config'),
              onPressed: () => _run(context, () async {
                await Clipboard.setData(ClipboardData(text: paths.claudeDesktopConfig()));
                return 'Copied. Paste it into Claude Desktop > Settings > Developer > Edit Config.';
              }),
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.copy),
              label: const Text('Copy Claude Code command'),
              onPressed: () => _run(context, () async {
                await Clipboard.setData(ClipboardData(text: paths.claudeCodeCommand()));
                return 'Copied. Paste it into a terminal once to add GymBuddy to Claude Code.';
              }),
            ),
          ],
        ),
        const Divider(height: 32),
        Text('Recent assistant requests', style: text.titleSmall),
        if (c.mcpCalls.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text('No AI assistant has used GymBuddy yet.'),
          )
        else
          for (final m in c.mcpCalls.reversed)
            ListTile(
              dense: true,
              leading: Icon(m.ok ? Icons.check_circle_outline : Icons.error_outline, color: m.ok ? _green : _red),
              title: Text(m.tool),
              subtitle: Text(m.argsSummary, maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: Text('${timeAgo(m.time)} · ${m.ms} ms'),
            ),
      ],
    );
  }
}

// =============================================================== logs tab
class LogsTab extends StatefulWidget {
  final ServerController controller;
  const LogsTab({super.key, required this.controller});
  @override
  State<LogsTab> createState() => _LogsTabState();
}

class _LogsTabState extends State<LogsTab> {
  final _scroll = ScrollController();
  bool _autoScroll = true;
  int _lastCount = -1;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final notReady = _notReady(c);
    if (notReady != null) return notReady;
    final lines = c.logs;
    if (_autoScroll && (lines.length != _lastCount || (lines.isNotEmpty && _lastCount == -1))) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
      });
    }
    _lastCount = lines.length;
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Row(
            children: [
              Text('Server log (newest at the bottom)', style: Theme.of(context).textTheme.titleMedium),
              const Spacer(),
              FilterChip(
                label: const Text('Auto-scroll'),
                selected: _autoScroll,
                onSelected: (v) => setState(() => _autoScroll = v),
              ),
            ],
          ),
        ),
        Expanded(
          child: Container(
            margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLowest,
              border: Border.all(color: scheme.outlineVariant),
              borderRadius: BorderRadius.circular(6),
            ),
            child: lines.isEmpty
                ? const Center(child: Text('Nothing logged yet.'))
                : SelectionArea(
                    child: ListView.builder(
                      controller: _scroll,
                      padding: const EdgeInsets.all(10),
                      itemCount: lines.length,
                      itemBuilder: (_, i) =>
                          Text(lines[i], style: const TextStyle(fontFamily: 'Consolas', fontSize: 13, height: 1.35)),
                    ),
                  ),
          ),
        ),
      ],
    );
  }
}

// ========================================================= setup problems
class SetupProblemScreen extends StatelessWidget {
  final String title, message;
  const SetupProblemScreen({super.key, required this.title, required this.message});
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('GymBuddy Server')),
    body: EmptyState(icon: Icons.build_circle_outlined, title: title, message: message),
  );
}
