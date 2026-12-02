import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'auto_update/auto_update.dart';
import 'distribution.dart';
import 'theme.dart';
import 'updater.dart';
import 'version_policy.dart';

Future<void> showUpdateDialog(BuildContext context, UpdateInfo u) =>
    showDialog(context: context, barrierDismissible: false, builder: (_) => _UpdateDialog(u));

/// Version, size, then the notes of EVERY release newer than the installed
/// build, newest first: "Major changes" / "Minor changes" per release (or
/// the notes string when there are no lists). Shared by the dialog and
/// Settings.
class UpdateDetails extends StatelessWidget {
  const UpdateDetails(this.u, {super.key, this.installed});
  final UpdateInfo u;

  /// Installed build (default: what the updater last saw).
  final int? installed;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    Widget section(String title, List<String> items) => Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: t.titleSmall),
          for (final i in items)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('•  '),
                  Expanded(child: Text(i)),
                ],
              ),
            ),
        ],
      ),
    );
    final releases = u.releasesSince(installed ?? Updater.installed ?? 0);
    final many = releases.length > 1;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Version ${u.version} (build ${u.build})', style: t.titleMedium),
        if (u.size != null) Text('Size ${formatBytes(u.size)}'),
        if (many)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text('Includes ${releases.length} releases since your version'),
          ),
        for (final r in releases) ...[
          if (many)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Text(
                'v${r.version} (build ${r.build})',
                style: t.titleSmall?.copyWith(fontWeight: FontWeight.bold),
              ),
            ),
          if (r.major.isNotEmpty) section('Major changes', r.major),
          if (r.minor.isNotEmpty) section('Minor changes', r.minor),
        ],
        if (releases.every((r) => r.major.isEmpty && r.minor.isEmpty) && u.notes.isNotEmpty)
          Padding(padding: const EdgeInsets.only(top: 12), child: Text(u.notes)),
      ],
    );
  }
}

/// "Update available" strip shown on the home screen after the silent check;
/// "Update ready" once the automatic updater has a verified download.
class UpdateBanner extends StatelessWidget {
  const UpdateBanner({super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<ReadyUpdate?>(
    valueListenable: AutoUpdate.instance.ready,
    builder: (context, ready, _) => ValueListenableBuilder<UpdateInfo?>(
      valueListenable: Updater.available,
      builder: (context, u, _) {
        if (u == null) return const SizedBox.shrink();
        if (ready != null && ready.info.build == u.build) {
          return MaterialBanner(
            key: const ValueKey('update-ready-banner'),
            leading: const Icon(Icons.system_update),
            content: Text('Update ready v${u.version}: it installs when you leave the app'),
            actions: [
              TextButton(
                onPressed: () => Updater.available.value = null,
                child: const Text('Later'),
              ),
              FilledButton(
                key: const ValueKey('update-install-now'),
                onPressed: () => AutoUpdate.instance.installNow(),
                child: const Text('Install now'),
              ),
            ],
          );
        }
        return MaterialBanner(
          leading: const Icon(Icons.system_update),
          content: Text('Update available ${u.label}'),
          actions: [
            TextButton(
              onPressed: () => Updater.available.value = null,
              child: const Text('Later'),
            ),
            FilledButton(
              onPressed: () => showUpdateDialog(context, u),
              child: const Text('Update now'),
            ),
          ],
        );
      },
    ),
  );
}

/// Settings > Account and server: the 'Update automatically' switch
/// (default on) with one plain status line and, when a verified update is
/// waiting, 'Install now'.
class AutoUpdateTile extends StatelessWidget {
  const AutoUpdateTile({super.key, this.auto});
  final AutoUpdate? auto;

  @override
  Widget build(BuildContext context) {
    final a = auto ?? AutoUpdate.instance;
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    return Card(
      key: const ValueKey('auto-update-settings'),
      margin: const EdgeInsets.only(top: 8),
      child: ListenableBuilder(
        listenable: Listenable.merge([a.enabled, a.line, a.ready, a.progress]),
        builder: (context, _) {
          final line = a.line.value;
          final ready = a.ready.value;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SwitchListTile(
                key: const ValueKey('auto-update-switch'),
                secondary: const Icon(Icons.update),
                title: const Text('Update automatically'),
                subtitle: const Text('Only on Wi-Fi, never during a workout. Checked every few hours.'),
                value: a.enabled.value,
                onChanged: a.setEnabled,
              ),
              if (line.text.isNotEmpty || a.progress.value != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (line.text.isNotEmpty)
                        Text(
                          line.text,
                          key: const ValueKey('auto-update-line'),
                          style: t.bodySmall?.copyWith(color: line.problem ? cs.error : null),
                        ),
                      if (line.busy || a.progress.value != null) ...[
                        const SizedBox(height: 6),
                        LinearProgressIndicator(value: a.progress.value),
                      ],
                    ],
                  ),
                ),
              if (ready != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: FilledButton.icon(
                    key: const ValueKey('auto-update-install'),
                    onPressed: a.installNow,
                    icon: const Icon(Icons.install_mobile),
                    label: Text('Install v${ready.info.version} now'),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// Shown once after the app was updated: what changed (the notes kept
/// before the install).
Future<void> showWhatsNew(BuildContext context, PendingNotes n) => showDialog<void>(
  context: context,
  builder: (c) => AlertDialog(
    key: const ValueKey('whats-new'),
    title: Text('Updated to v${n.version}'),
    content: SingleChildScrollView(child: ReleaseNotesList(releases: n.releases)),
    actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
  ),
);

/// Release notes, newest first, one block per release.
class ReleaseNotesList extends StatelessWidget {
  const ReleaseNotesList({super.key, required this.releases});
  final List<ReleaseNotes> releases;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final many = releases.length > 1;
    Widget section(String title, List<String> items) => Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: t.titleSmall),
          for (final i in items)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [const Text('•  '), Expanded(child: Text(i))],
              ),
            ),
        ],
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final r in releases) ...[
          if (many)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text('v${r.version} (build ${r.build})', style: t.titleSmall?.copyWith(fontWeight: FontWeight.bold)),
            ),
          if (r.major.isNotEmpty) section('Major changes', r.major),
          if (r.minor.isNotEmpty) section('Minor changes', r.minor),
        ],
      ],
    );
  }
}

enum _Stage { ready, downloading, verified, failed }

class _UpdateDialog extends StatefulWidget {
  const _UpdateDialog(this.u);
  final UpdateInfo u;

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  _Stage _stage = _Stage.ready;
  double? _progress;
  String _msg = '';
  File? _apk;

  Future<void> _download() async {
    setState(() {
      _stage = _Stage.downloading;
      _progress = null;
      _msg = 'Downloading...';
    });
    try {
      final f = await Updater.download(widget.u, (got, total) {
        if (!mounted) return;
        setState(() {
          _progress = total == null || total <= 0 ? null : got / total;
          _msg = '${formatBytes(got)}${total == null ? '' : ' of ${formatBytes(total)}'}';
        });
      });
      _apk = f;
      if (!mounted) return;
      setState(() {
        _stage = _Stage.verified;
        _msg = 'Download verified (SHA-256 OK).';
      });
      await _install();
    } catch (e) {
      if (mounted) {
        setState(() {
          _stage = _Stage.failed;
          _msg = '$e'.replaceFirst('Exception: ', '');
        });
      }
    }
  }

  Future<void> _install() async {
    final f = _apk;
    if (f == null) return;
    try {
      if (!await Updater.canInstall()) {
        setState(() => _msg = 'Allow Gym Buddy to install apps, then come back and tap Install.');
        await Updater.openInstallSettings();
        return;
      }
      await AutoUpdate.instance.installManual(widget.u, f);
      if (mounted) {
        setState(() => _msg = 'Installing. If Android asks, tap Update to finish.');
      }
    } catch (e) {
      if (mounted) setState(() => _msg = 'Could not open the installer: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final u = widget.u;
    final busy = _stage == _Stage.downloading;
    return AlertDialog(
      title: const Text('Update available'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            UpdateDetails(u),
            if (_stage != _Stage.ready) ...[
              const SizedBox(height: 12),
              if (busy) LinearProgressIndicator(value: _progress),
              const SizedBox(height: 8),
              Text(
                _msg,
                style: _stage == _Stage.failed
                    ? TextStyle(color: Theme.of(context).colorScheme.error)
                    : null,
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            if (busy) {
              Updater.cancel();
            } else {
              Navigator.pop(context);
            }
          },
          child: Text(busy ? 'Cancel' : 'Close'),
        ),
        if (_stage == _Stage.ready)
          FilledButton(onPressed: _download, child: const Text('Update now')),
        if (_stage == _Stage.failed) FilledButton(onPressed: _download, child: const Text('Retry')),
        if (_stage == _Stage.verified)
          FilledButton(onPressed: _install, child: const Text('Install')),
      ],
    );
  }
}

/// Blocking screen after the server answered 426 (this build is too old to
/// sync). Local data is untouched; syncing stays off until updated.
class UpdateRequiredScreen extends StatefulWidget {
  const UpdateRequiredScreen({super.key});

  @override
  State<UpdateRequiredScreen> createState() => _UpdateRequiredScreenState();
}

class _UpdateRequiredScreenState extends State<UpdateRequiredScreen> {
  bool _busy = false;
  String? _error;

  Future<void> _update() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      // Google Play build: the update comes from Google Play.
      if (!Distribution.selfUpdate) {
        final ok = await launchUrl(Uri.parse(Distribution.playStoreUrl), mode: LaunchMode.externalApplication);
        if (!ok && mounted) setState(() => _error = 'Open Google Play and update Gym Buddy there.');
        return;
      }
      final u = await Updater.check();
      if (!mounted) return;
      if (u == null) {
        setState(() => _error = 'No newer version on the server yet - try again later.');
      } else {
        await showUpdateDialog(context, u);
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not reach the server: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      body: DecoratedBox(
        decoration: const BoxDecoration(gradient: brandGradient),
        child: SafeArea(
          minimum: const EdgeInsets.fromLTRB(24, 24, 24, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Spacer(),
              const Icon(Icons.system_update, size: 88, color: Colors.white),
              const SizedBox(height: 16),
              Text(
                'Update required',
                textAlign: TextAlign.center,
                style: t.headlineMedium?.copyWith(color: Colors.white, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              Text(
                'This version of Gym Buddy is too old to sync with your server. '
                'Your workouts are safe on this phone - update to keep syncing.',
                textAlign: TextAlign.center,
                style: t.bodyLarge?.copyWith(color: Colors.white),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: t.bodyMedium?.copyWith(color: Colors.white),
                ),
              ],
              const Spacer(),
              if (_busy) const LinearProgressIndicator(color: Colors.white),
              const SizedBox(height: 12),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(60),
                  backgroundColor: Colors.white,
                  foregroundColor: brandDeep,
                  textStyle: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
                onPressed: _busy ? null : _update,
                icon: const Icon(Icons.download),
                label: Text(Distribution.selfUpdate ? 'Update now' : 'Update in Google Play'),
              ),
              const SizedBox(height: 4),
              Text(
                'Needs build ${VersionGate.required.value ?? '?'} or newer',
                textAlign: TextAlign.center,
                style: t.bodySmall?.copyWith(color: Colors.white),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
