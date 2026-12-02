// Restore on a new phone with PIN + object (ADDENDUM Z2): PIN pad, object
// typed with autocomplete, "Working... this takes a few seconds" while the
// phone derives the key (Argon2id in an isolate), then the usual progress
// (key check, items, media) and the summary. A wrong try gives ONE message
// that never says which part was wrong; the server's lock shows as a live
// countdown, a permanent lock as "ask the owner to unlock it from the server
// PC". Offline / signed out / no package each have their own plain line.
// "I have recovery words" keeps the 0.13.0 path.
import 'dart:async';

import 'package:flutter/material.dart';

import '../vault/recovery.dart';
import '../vault/restore.dart';
import 'pin_widgets.dart';
import 'restore_flow.dart';
import 'vault_holder.dart';

enum _Phase { entry, running, done }

class PinRestoreScreen extends StatefulWidget {
  const PinRestoreScreen({super.key, required this.holder, this.includeMedia = true});
  final VaultHolder holder;
  final bool includeMedia;

  @override
  State<PinRestoreScreen> createState() => _PinRestoreScreenState();
}

class _PinRestoreScreenState extends State<PinRestoreScreen> {
  _Phase _phase = _Phase.entry;
  ObjectList? _objects;
  RecoveryLock? _lock;
  String? _notice; // from the status check (no package, offline, ...)
  RestoreProgress _progress = const RestoreProgress(RestorePhase.checking, 0, 0);
  RestoreResult? _result;

  VaultHolder get h => widget.holder;
  DateTime _now() => (h.clock ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    unawaited(h.native.secureScreen(true));
    _load();
  }

  @override
  void dispose() {
    unawaited(h.native.secureScreen(false));
    super.dispose();
  }

  Future<void> _load() async {
    final objects = await h.objectList();
    if (mounted) setState(() => _objects = objects);
    // Is there a package, and is it locked? (One GET; never the secret.)
    final st = await h.recoveryStatus();
    if (!mounted) return;
    setState(() {
      if (!st.ok) {
        _notice = recoveryFailureText(st.failure);
        return;
      }
      final s = st.value!;
      if (!s.exists) {
        _notice = recoveryFailureText(RecoveryFailure.noPackage);
      } else if (s.permanent) {
        _lock = const RecoveryLock(needsOwner: true);
      } else if (s.retryAfter != null) {
        _lock = RecoveryLock(until: _now().add(s.retryAfter!));
      }
    });
  }

  bool get _locked => _lock != null && _lock!.activeAt(_now());

  Future<String?> _submit(String pin, String object) async {
    final out = await h.restoreWithPin(
      pin: pin,
      object: object,
      includeMedia: widget.includeMedia,
      onProgress: (p) {
        if (!mounted) return;
        setState(() {
          _progress = p;
          _phase = _Phase.running;
        });
      },
    );
    if (!mounted) return null;
    if (out.ok) {
      setState(() {
        _result = out.restore;
        _phase = _Phase.done;
      });
      return null;
    }
    final rec = out.recovery;
    final String msg;
    if (rec != null) {
      msg = rec.failure == RecoveryFailure.locked && rec.lock != null
          ? recoveryFailureText(RecoveryFailure.locked)
          : recoveryFailureText(rec.failure, fails: rec.fails);
    } else {
      msg = restoreFailureText(out.restore!);
    }
    // After the progress screen the entry is a new one: it shows [_notice].
    final wasRunning = _phase == _Phase.running;
    setState(() {
      _phase = _Phase.entry;
      _notice = wasRunning ? msg : null;
      if (rec?.lock != null) _lock = rec!.lock;
    });
    return msg;
  }

  void _words() => Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => RestoreScreen(holder: h)));

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: _phase != _Phase.running,
    child: Scaffold(
      appBar: AppBar(
        title: Text(switch (_phase) {
          _Phase.entry => 'Restore your data',
          _Phase.running => 'Restoring',
          _Phase.done => 'Restored',
        }),
        automaticallyImplyLeading: _phase != _Phase.running,
      ),
      body: switch (_phase) {
        _Phase.entry => PinObjectEntry(
          key: const ValueKey('pin-restore'),
          objects: _objects,
          title: 'Enter your PIN and your object',
          intro: 'The ones you chose when you turned on the backup. Your phone does the unlocking; the PIN and object never leave it.',
          submitLabel: 'Restore my data',
          locked: _locked,
          error: _notice,
          onSubmit: _submit,
          header: _lock == null || !_lock!.activeAt(_now())
              ? null
              : LockNotice(lock: _lock!, now: _now, onExpired: () => setState(() => _lock = null)),
          footer: Center(
            child: TextButton.icon(
              key: const ValueKey('restore-with-words'),
              style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
              onPressed: _words,
              icon: const Icon(Icons.key),
              label: const Text('I have recovery words'),
            ),
          ),
        ),
        _Phase.running => RestoreProgressView(progress: _progress, withPin: true),
        _Phase.done => RestoreDoneView(result: _result!),
      },
      bottomNavigationBar: _phase == _Phase.done
          ? SafeArea(
              minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: FilledButton(
                key: const ValueKey('restore-done'),
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('Done'),
              ),
            )
          : null,
    ),
  );
}
