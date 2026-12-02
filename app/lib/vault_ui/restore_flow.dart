// Restore on a new phone (ADDENDUM Z, Phone UI 3): "Restore your data?" ->
// the 24 words one by one (autocomplete from the word list, typo hints, the
// checksum catches a wrong word) -> the key-check item decides whether the
// words are the RIGHT ones before anything is downloaded -> progress -> done.
// Wrong words: a clear message; after 5 wrong tries a 1-minute wait (local).
import 'dart:async';

import 'package:flutter/material.dart';

import '../h_chips.dart';
import '../vault/bip39.dart';
import '../vault/restore.dart';
import 'pin_restore.dart';
import 'vault_holder.dart';
import 'vault_widgets.dart';

class RestoreOfferScreen extends StatelessWidget {
  const RestoreOfferScreen({super.key, required this.holder});
  final VaultHolder holder;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Restore your data?')),
      body: ListView(
        key: const ValueKey('restore-offer'),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          Text('Your server holds an encrypted backup of this account.', style: t.titleLarge),
          const SizedBox(height: 12),
          const BulletText(icon: Icons.pin_outlined, text: 'Enter your 6-digit PIN and your object to bring everything back to this phone.'),
          const BulletText(icon: Icons.lock, text: 'They never leave this phone. Your phone does the unlocking; the server only hands back scrambled data.'),
          const BulletText(icon: Icons.merge, text: 'Anything already on this phone is kept; the newer version of each item wins.'),
        ],
      ),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FilledButton(
              key: const ValueKey('restore-start'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
              onPressed: () => Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => PinRestoreScreen(holder: holder))),
              child: const Text('Restore with my PIN and object'),
            ),
            TextButton(
              key: const ValueKey('restore-words'),
              style: TextButton.styleFrom(minimumSize: const Size.fromHeight(48)),
              onPressed: () => Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => RestoreScreen(holder: holder))),
              child: const Text('I have recovery words'),
            ),
            TextButton(
              key: const ValueKey('restore-skip'),
              style: TextButton.styleFrom(minimumSize: const Size.fromHeight(48)),
              onPressed: () async {
                await holder.setRestoreSkipped(true);
                if (context.mounted) Navigator.of(context).pop();
              },
              child: const Text('Skip for now'),
            ),
          ],
        ),
      ),
    );
  }
}

enum _Phase { entry, running, done }

class RestoreScreen extends StatefulWidget {
  const RestoreScreen({super.key, required this.holder, this.includeMedia = true});
  final VaultHolder holder;
  final bool includeMedia;

  @override
  State<RestoreScreen> createState() => _RestoreScreenState();
}

class _RestoreScreenState extends State<RestoreScreen> {
  final List<String> _words = List.filled(24, '');
  int _i = 0;
  final _field = TextEditingController();
  final _focus = FocusNode();
  Bip39? _bip;
  String? _error;
  int? _badWord;
  _Phase _phase = _Phase.entry;
  RestoreProgress _progress = const RestoreProgress(RestorePhase.checking, 0, 0);
  RestoreResult? _result;

  @override
  void initState() {
    super.initState();
    unawaited(widget.holder.native.secureScreen(true));
    widget.holder.bip39().then((b) {
      if (mounted) setState(() => _bip = b);
    });
  }

  @override
  void dispose() {
    unawaited(widget.holder.native.secureScreen(false));
    _field.dispose();
    _focus.dispose();
    _words.fillRange(0, 24, '');
    super.dispose();
  }

  int get _filled => _words.where((w) => w.isNotEmpty).length;

  void _goTo(int i) {
    setState(() {
      _words[_i] = _field.text.trim().toLowerCase();
      _i = i;
      _field.text = _words[i];
      _field.selection = TextSelection.collapsed(offset: _field.text.length);
    });
    _focus.requestFocus();
  }

  void _onChanged(String v) {
    // Pasted several words: spread them from the current position.
    final parts = Bip39.split(v);
    if (parts.length > 1) {
      setState(() {
        for (var k = 0; k < parts.length && _i + k < 24; k++) {
          _words[_i + k] = parts[k];
        }
        _i = (_i + parts.length).clamp(0, 23);
        _field.text = _words[_i];
        _error = null;
        _badWord = null;
      });
      return;
    }
    setState(() {
      _words[_i] = v.trim().toLowerCase();
      _error = null;
      if (_badWord == _i) _badWord = null;
    });
  }

  void _pick(String w) {
    _field.text = w; // _goTo stores the field into the current slot
    _words[_i] = w;
    if (_i < 23) {
      _goTo(_i + 1);
    } else {
      setState(() {});
    }
  }

  void _next() {
    final w = _field.text.trim().toLowerCase();
    if (w.isEmpty) return;
    if (_bip != null && !_bip!.isWord(w)) {
      setState(() => _error = '"$w" is not in the word list. Check the spelling on your paper.');
      return;
    }
    _words[_i] = w;
    if (_i < 23) _goTo(_i + 1);
  }

  Future<void> _run() async {
    _words[_i] = _field.text.trim().toLowerCase();
    // Typos first, locally (an unknown word or a failed checksum).
    final bip = _bip;
    if (bip != null) {
      try {
        bip.decode(_words);
      } on PhraseException catch (e) {
        setState(() {
          _error = e.message;
          _badWord = e.wordIndex;
          if (e.wordIndex != null) {
            _i = e.wordIndex!;
            _field.text = _words[_i];
          }
        });
        return;
      }
    }
    setState(() {
      _phase = _Phase.running;
      _error = null;
    });
    final r = await widget.holder.restore(
      List.of(_words),
      includeMedia: widget.includeMedia,
      onProgress: (p) {
        if (mounted) setState(() => _progress = p);
      },
    );
    if (!mounted) return;
    if (r.ok) {
      _words.fillRange(0, 24, '');
      _field.clear();
      setState(() {
        _result = r;
        _phase = _Phase.done;
      });
      return;
    }
    setState(() {
      _phase = _Phase.entry;
      _error = restoreFailureText(r);
      _badWord = r.phraseError?.wordIndex;
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(switch (_phase) {
        _Phase.entry => 'Enter your recovery words',
        _Phase.running => 'Restoring',
        _Phase.done => 'Restored',
      }),
      automaticallyImplyLeading: _phase != _Phase.running,
    ),
    body: switch (_phase) {
      _Phase.entry => _entry(context),
      _Phase.running => RestoreProgressView(progress: _progress),
      _Phase.done => RestoreDoneView(result: _result!),
    },
    bottomNavigationBar: switch (_phase) {
      _Phase.running => null,
      _Phase.done => SafeArea(
        minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: FilledButton(
          key: const ValueKey('restore-done'),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Done'),
        ),
      ),
      _Phase.entry => SafeArea(
        minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Row(
          children: [
            Expanded(
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                onPressed: _i == 0 ? null : () => _goTo(_i - 1),
                child: const Text('Back'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              flex: 2,
              child: _filled == 24 || _i == 23
                  ? FilledButton(
                      key: const ValueKey('restore-check'),
                      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                      onPressed: _filled == 24 || (_i == 23 && _field.text.trim().isNotEmpty) ? _run : null,
                      child: const Text('Check and restore'),
                    )
                  : FilledButton(
                      key: const ValueKey('restore-next'),
                      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                      onPressed: _field.text.trim().isEmpty ? null : _next,
                      child: const Text('Next word'),
                    ),
            ),
          ],
        ),
      ),
    },
  );

  Widget _entry(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final typed = _field.text.trim().toLowerCase();
    final suggestions = _bip == null || typed.isEmpty ? const <String>[] : _bip!.suggest(typed, limit: 6);
    final exact = _bip != null && typed.isNotEmpty && _bip!.isWord(typed);
    final noMatch = typed.isNotEmpty && suggestions.isEmpty && _bip != null;
    return ListView(
      key: const ValueKey('restore-entry'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Row(
          children: [
            Expanded(child: Text('Word ${_i + 1} of 24', key: const ValueKey('restore-word-no'), style: t.titleLarge)),
            Text('$_filled entered', style: t.bodyMedium?.copyWith(color: cs.onSurfaceVariant)),
          ],
        ),
        const SizedBox(height: 8),
        LinearProgressIndicator(value: _filled / 24),
        const SizedBox(height: 16),
        TextField(
          key: const ValueKey('restore-field'),
          controller: _field,
          focusNode: _focus,
          autofocus: true,
          autocorrect: false,
          enableSuggestions: false,
          keyboardType: TextInputType.visiblePassword, // keyboards do not learn these words
          textInputAction: _i == 23 ? TextInputAction.done : TextInputAction.next,
          onChanged: _onChanged,
          onSubmitted: (_) => _i == 23 ? _run() : _next(),
          decoration: InputDecoration(
            labelText: 'Word ${_i + 1}',
            border: const OutlineInputBorder(),
            suffixIcon: exact ? Icon(Icons.check_circle, color: cs.primary) : null,
            errorText: noMatch ? 'Not in the word list' : null,
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 48,
          child: suggestions.isEmpty
              ? const SizedBox.shrink()
              : HChips(
                  children: [
                    for (final s in suggestions)
                      ActionChip(key: ValueKey('suggest-$s'), label: Text(s), onPressed: () => _pick(s)),
                  ],
                ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            child: Text(_error!, key: const ValueKey('restore-error'), style: t.bodyLarge?.copyWith(color: cs.error)),
          ),
        const SizedBox(height: 8),
        _WordsGrid(words: _words, current: _i, bad: _badWord, onTap: _goTo),
      ],
    );
  }
}

String restoreFailureText(RestoreResult r) => switch (r.failure) {
  RestoreFailure.badPhrase => r.phraseError?.message ?? 'One of the words is not right.',
  RestoreFailure.wrongPhrase => r.retryAt != null
      ? 'These words do not open this account\'s backup. Too many tries: wait a minute, then check your paper again.'
      : 'These words do not open this account\'s backup. Check them against your paper and try again.',
  RestoreFailure.locked => 'Too many tries. Wait a minute, then try again.',
  RestoreFailure.noVault => 'Your server holds no backup for this account.',
  RestoreFailure.transport || null => 'Could not reach your server. Nothing was changed. Try again on your home Wi-Fi.',
};

class _WordsGrid extends StatelessWidget {
  const _WordsGrid({required this.words, required this.current, required this.bad, required this.onTap});
  final List<String> words;
  final int current;
  final int? bad;
  final void Function(int) onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    Widget cell(int i) {
      final isCur = i == current, isBad = i == bad;
      return Expanded(
        child: Padding(
          padding: const EdgeInsets.all(3),
          child: Material(
            color: isBad ? cs.errorContainer : (isCur ? cs.primaryContainer : cs.surfaceContainerHigh),
            borderRadius: BorderRadius.circular(8),
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              enableFeedback: false,
              onTap: () => onTap(i),
              child: SizedBox(
                height: 40,
                child: Row(
                  children: [
                    const SizedBox(width: 6),
                    Text('${i + 1}', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        words[i].isEmpty ? '' : words[i],
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: isBad ? cs.onErrorContainer : null),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Column(
      key: const ValueKey('restore-grid'),
      children: [
        for (var r = 0; r < 8; r++)
          Row(children: [for (var c = 0; c < 3; c++) cell(r * 3 + c)]),
      ],
    );
  }
}

/// Progress of a restore (also used by the golden test).
class RestoreProgressView extends StatelessWidget {
  const RestoreProgressView({super.key, required this.progress, this.withPin = false});
  final RestoreProgress progress;

  /// Opened with PIN + object (0.13.1) rather than the 24 words.
  final bool withPin;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final p = progress;
    Widget step(String label, RestorePhase phase) {
      final done = p.phase.index > phase.index;
      final now = p.phase == phase;
      return ListTile(
        leading: done
            ? Icon(Icons.check_circle, color: cs.primary)
            : now
            ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 3))
            : Icon(Icons.radio_button_unchecked, color: cs.outline),
        title: Text(label, style: now ? t.titleMedium : t.bodyLarge),
        subtitle: now && p.total > 0 ? Text('${p.done} of ${p.total}') : null,
      );
    }

    final value = p.total > 0 ? (p.done / p.total).clamp(0.0, 1.0) : null;
    return ListView(
      key: const ValueKey('restore-progress'),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        Text(switch (p.phase) {
          RestorePhase.checking => withPin ? 'Checking your key...' : 'Checking your words...',
          RestorePhase.items => 'Bringing back your data',
          RestorePhase.media => 'Bringing back photos and videos',
          RestorePhase.done => 'Finishing',
        }, style: t.titleLarge),
        const SizedBox(height: 12),
        LinearProgressIndicator(value: p.phase == RestorePhase.checking ? null : value),
        const SizedBox(height: 12),
        step(withPin ? 'PIN and object opened your key' : 'Words checked with your backup', RestorePhase.checking),
        step('Items (workouts, sessions, notes, ...)', RestorePhase.items),
        step('Photos, voice and video', RestorePhase.media),
        const SizedBox(height: 12),
        Text('Keep the app open. Everything is decrypted on this phone.', style: t.bodyMedium?.copyWith(color: cs.onSurfaceVariant)),
      ],
    );
  }
}

class RestoreDoneView extends StatelessWidget {
  const RestoreDoneView({super.key, required this.result});
  final RestoreResult result;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final r = result;
    return ListView(
      key: const ValueKey('restore-summary'),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        Icon(Icons.check_circle, size: 56, color: Theme.of(context).colorScheme.primary),
        const SizedBox(height: 12),
        Text('Your data is back', textAlign: TextAlign.center, style: t.headlineSmall),
        const SizedBox(height: 16),
        BulletText(icon: Icons.inventory_2_outlined, text: '${r.rows} item${r.rows == 1 ? '' : 's'} restored (${r.items} received).'),
        if (r.media > 0 || r.mediaFailed > 0)
          BulletText(icon: Icons.photo_outlined, text: '${r.media} file${r.media == 1 ? '' : 's'} restored${r.mediaFailed > 0 ? ', ${r.mediaFailed} could not be restored' : ''}.'),
        if (r.unreadable > 0)
          BulletText(icon: Icons.error_outline, text: '${r.unreadable} item${r.unreadable == 1 ? '' : 's'} could not be read and were skipped.'),
        const BulletText(icon: Icons.sync, text: 'Backup is on for this phone and continues by itself.'),
      ],
    );
  }
}
