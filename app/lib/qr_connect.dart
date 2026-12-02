import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'api.dart';
import 'server_addresses.dart';
import 'server_target.dart';

/// What the scanner page returned.
class ScanOutcome {
  const ScanOutcome._(this.code, this.manual);
  const ScanOutcome.code(String c) : this._(c, false);
  static const cancelled = ScanOutcome._(null, false);
  static const manualEntry = ScanOutcome._(null, true);
  final String? code;
  final bool manual;
}

/// In-app QR connect (ADDENDUM E). [scan] is replaceable in widget tests.
class QrConnect {
  static Future<ScanOutcome> Function(BuildContext context) scan = _scanWithCamera;

  /// The first-launch auto scan happens once per app start.
  static bool autoScanned = false;

  /// Asks for the camera (runtime permission), opens the scanner, then
  /// validates + confirms + saves. Null = the user backed out.
  ///
  /// [asPreferred] false (Settings "add another address") keeps the current
  /// preferred address and only adds the new one to the list.
  static Future<ConnectResult?> scanAndConnect(
    BuildContext context, {
    bool asPreferred = true,
  }) async {
    final out = await scan(context);
    if (!context.mounted) return null;
    if (out.manual) return enterManually(context, asPreferred: asPreferred, prefill: asPreferred);
    final code = out.code;
    if (code == null) return null;
    return _connect(context, code, asPreferred);
  }

  /// After a connection: add the server's address of the other kind
  /// (GET /api/addresses, 3 s, failures ignored).
  static Future<void> _learn(ConnectResult r) async {
    final t = r.target;
    if (r.connected && t != null) await ServerAddresses.learn(t.baseUrl);
  }

  static Future<ConnectResult> _connect(BuildContext context, String raw, bool asPreferred) async {
    final flow = ConnectFlow(
      probe: (t) => _withProgress(context, 'Checking ${t.hostPort}...', Api.probeServer(t)),
      confirmPublic: (t) => _ask(
        context,
        title: 'Not a home-network address',
        body:
            '${t.hostPort} is not on your home Wi-Fi. Your password will be sent '
            'to this address. Only continue if you trust it.',
        ok: 'Continue anyway',
        icon: Icons.warning_amber,
      ),
      confirmConnect: (t) => _ask(
        context,
        title: 'Connect to ${t.hostPort}?',
        body:
            'Found a GymBuddy server at ${t.baseUrl}. Your login will be sent '
            'to this address.',
        ok: 'Connect',
        icon: Icons.qr_code_2,
      ),
      save: asPreferred ? Api.setServerUrl : Api.addServerUrl,
    );
    final r = await flow.run(raw);
    await _learn(r);
    return r;
  }

  /// "Enter address manually" fallback. The user typed it, so public
  /// hosts are allowed, and an unreachable server can still be saved.
  static Future<ConnectResult?> enterManually(
    BuildContext context, {
    bool asPreferred = true,
    bool prefill = true,
  }) async {
    final ctl = TextEditingController(text: prefill ? await Api.serverUrl() : '');
    if (!context.mounted) return null;
    final text = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Server address'),
        content: TextField(
          controller: ctl,
          autofocus: true,
          keyboardType: TextInputType.url,
          autocorrect: false,
          decoration: const InputDecoration(
            labelText: 'Server URL',
            hintText: 'http://192.168.1.10:8000 or https://name.tailnet.ts.net',
          ),
          onSubmitted: (v) => Navigator.pop(c, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, ctl.text), child: const Text('Save')),
        ],
      ),
    );
    ctl.dispose();
    if (text == null || !context.mounted) return null;
    final parsed = parseServerUrl(normalizeUrl(text), allowPublic: true);
    final t = parsed.target;
    if (!parsed.ok || t == null) {
      return ConnectResult(ConnectStatus.invalid, parsed.message.replaceFirst('QR code', 'text'));
    }
    final probe = await _withProgress(context, 'Checking ${t.hostPort}...', Api.probeServer(t));
    if (!context.mounted) return null;
    if (probe != ProbeResult.ok) {
      final keep = await _ask(
        context,
        title: probe == ProbeResult.unreachable
            ? 'Cannot reach ${t.hostPort}'
            : '${t.hostPort} is not a GymBuddy server',
        body: 'Save this address anyway? You can still log in offline.',
        ok: 'Save anyway',
        icon: Icons.wifi_off,
      );
      if (!keep) return const ConnectResult(ConnectStatus.cancelled, 'Not changed');
    }
    asPreferred ? await Api.setServerUrl(t.baseUrl) : await Api.addServerUrl(t.baseUrl);
    if (probe == ProbeResult.ok) await ServerAddresses.learn(t.baseUrl);
    return ConnectResult(
      ConnectStatus.connected,
      probe == ProbeResult.ok ? 'Connected to ${t.hostPort}' : 'Saved ${t.hostPort}',
      t,
    );
  }

  static Future<bool> _ask(
    BuildContext context, {
    required String title,
    required String body,
    required String ok,
    required IconData icon,
  }) async {
    if (!context.mounted) return false;
    final r = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        icon: Icon(icon),
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(ok)),
        ],
      ),
    );
    return r == true;
  }

  static Future<T> _withProgress<T>(BuildContext context, String label, Future<T> work) async {
    if (!context.mounted) return work;
    final nav = Navigator.of(context);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: [
              const SizedBox(width: 24, height: 24, child: CircularProgressIndicator()),
              const SizedBox(width: 16),
              Expanded(child: Text(label)),
            ],
          ),
        ),
      ),
    );
    try {
      return await work;
    } finally {
      nav.pop();
    }
  }

  /// The camera permission is requested at runtime by mobile_scanner when
  /// the scanner starts; a denial is handled on the scanner page.
  static Future<ScanOutcome> _scanWithCamera(BuildContext context) async {
    final r = await Navigator.of(context)
        .push<ScanOutcome>(MaterialPageRoute(builder: (_) => const QrScannerPage()));
    return r ?? ScanOutcome.cancelled;
  }

  static const _platform = MethodChannel('gymbuddy/installer');

  /// Android "App info" page, to re-allow a permanently denied camera.
  static Future<void> openAppSettings() async {
    try {
      await _platform.invokeMethod('openAppSettings');
    } catch (_) {}
  }
}

/// Full-screen camera view; pops with the first QR text it reads.
class QrScannerPage extends StatefulWidget {
  const QrScannerPage({super.key});

  @override
  State<QrScannerPage> createState() => _QrScannerPageState();
}

class _QrScannerPageState extends State<QrScannerPage> {
  final _controller = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
    detectionSpeed: DetectionSpeed.noDuplicates,
  );
  bool _done = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_done) return;
    for (final b in capture.barcodes) {
      final v = b.rawValue;
      if (v != null && v.isNotEmpty) {
        _done = true;
        Navigator.of(context).pop(ScanOutcome.code(v));
        return;
      }
    }
  }

  Widget _error(BuildContext context, MobileScannerException e) {
    final denied = e.errorCode == MobileScannerErrorCode.permissionDenied;
    final msg = switch (e.errorCode) {
      MobileScannerErrorCode.permissionDenied =>
        'Gym Buddy needs the camera only to read the QR code on your laptop.\n\n'
            'Camera access was denied. Tap "Try again", or if Android no longer asks, '
            'allow Camera in the app settings. You can also enter the address manually.',
      MobileScannerErrorCode.unsupported =>
        'This phone has no usable camera. Enter the address manually instead.',
      _ => 'The camera could not be started. Try again or enter the address manually.',
    };
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.all(24),
          children: [
            const Icon(Icons.no_photography_outlined, color: Colors.white, size: 48),
            const SizedBox(height: 16),
            Text(
              msg,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 16),
            ),
            const SizedBox(height: 24),
            if (e.errorCode != MobileScannerErrorCode.unsupported)
              FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                onPressed: _retry,
                child: const Text('Try again'),
              ),
            if (denied) ...[
              const SizedBox(height: 8),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                  foregroundColor: Colors.white,
                ),
                onPressed: QrConnect.openAppSettings,
                child: const Text('Open app settings'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _retry() async {
    try {
      await _controller.stop();
      await _controller.start();
    } catch (_) {
      // The error builder keeps showing the reason.
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    appBar: AppBar(title: const Text('Scan server QR')),
    body: Stack(
      fit: StackFit.expand,
      children: [
        MobileScanner(controller: _controller, onDetect: _onDetect, errorBuilder: _error),
        IgnorePointer(
          child: Center(
            child: Container(
              width: 240,
              height: 240,
              decoration: BoxDecoration(
                border: Border.all(color: Colors.white, width: 3),
                borderRadius: BorderRadius.circular(16),
              ),
            ),
          ),
        ),
        const Positioned(
          left: 24,
          right: 24,
          top: 16,
          child: Text(
            'Point the camera at the QR code on the GymBuddy server page or app on your laptop.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.white, fontSize: 16),
          ),
        ),
      ],
    ),
    bottomNavigationBar: SafeArea(
      minimum: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButton(
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(52),
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.of(context).pop(ScanOutcome.manualEntry),
              child: const Text('Enter address manually'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              onPressed: () => Navigator.of(context).pop(ScanOutcome.cancelled),
              child: const Text('Cancel'),
            ),
          ),
        ],
      ),
    ),
  );
}
