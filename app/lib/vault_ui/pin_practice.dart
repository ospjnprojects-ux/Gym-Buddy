// PIN + object recovery (ADDENDUM Z2): practise, change, add the optional
// words. The gentle "Practise your backup PIN" card (Timeline, Data
// activity), the practice screen (local check only: nothing is sent), the
// "Set a new PIN and object" path after 3 wrong tries (the old values are
// never shown), Change PIN / object, Add recovery words, and the settings
// entries that lead there.
import 'dart:async';

import 'package:flutter/material.dart';

import '../vault/crypto.dart';
import '../vault/recovery.dart';
import 'pin_widgets.dart';
import 'vault_holder.dart';
import 'vault_widgets.dart';

DateTime Function() _clock(VaultHolder h) => h.clock ?? DateTime.now;

/// "in 7 days", "tomorrow", "today".
String dueText(DateTime? due, DateTime now) {
  if (due == null) return 'later';
  final days = (due.difference(now).inHours / 24).ceil();
  if (days <= 0) return 'today';
  if (days == 1) return 'tomorrow';
  return 'in $days days';
}

/// The gentle reminder. Hidden unless practice is due (never nags: "Not now"
/// hides it for a day).
class PracticeCard extends StatelessWidget {
  const PracticeCard({super.key, required this.holder, this.margin = const EdgeInsets.fromLTRB(12, 8, 12, 4)});
  final VaultHolder holder;
  final EdgeInsets margin;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: holder.practiceDue,
    builder: (context, due, _) {
      if (!due) return const SizedBox.shrink();
      final t = Theme.of(context).textTheme;
      final cs = Theme.of(context).colorScheme;
      return Card(
        key: const ValueKey('practice-card'),
        margin: margin,
        color: cs.secondaryContainer,
        elevation: 0,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.psychology_alt_outlined, color: cs.onSecondaryContainer),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Practise your backup PIN', style: t.titleMedium?.copyWith(color: cs.onSecondaryContainer)),
                        const SizedBox(height: 2),
                        Text(
                          'A quick check that you still remember your PIN and your object. Nothing is sent.',
                          style: t.bodyMedium?.copyWith(color: cs.onSecondaryContainer),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    key: const ValueKey('practice-snooze'),
                    style: TextButton.styleFrom(minimumSize: const Size(48, 48), foregroundColor: cs.onSecondaryContainer),
                    onPressed: () async {
                      await (await holder.practice())?.snoozeOneDay();
                      await holder.refreshRecovery();
                    },
                    child: const Text('Not now'),
                  ),
                  const SizedBox(width: 4),
                  FilledButton(
                    key: const ValueKey('practice-open'),
                    style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => PracticeScreen(holder: holder))),
                    child: const Text('Practise'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
}

enum _Practice { loading, entry, success, reset, notSet }

/// Practice: PIN on the pad, object typed with autocomplete, checked on this
/// phone against the local verifier (no network). 3 wrong in a row ->
/// "Set a new PIN and object".
class PracticeScreen extends StatefulWidget {
  const PracticeScreen({super.key, required this.holder});
  final VaultHolder holder;

  @override
  State<PracticeScreen> createState() => _PracticeScreenState();
}

class _PracticeScreenState extends State<PracticeScreen> {
  _Practice _phase = _Practice.loading;
  ObjectList? _objects;
  String _next = '';

  VaultHolder get h => widget.holder;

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
    final r = await h.recovery();
    final p = await h.practice();
    final objects = await h.objectList();
    final set = r != null && await r.hasLocalVerifier();
    final reset = p != null && await p.offerReset();
    if (!mounted) return;
    setState(() {
      _objects = objects;
      _phase = !set ? _Practice.notSet : (reset ? _Practice.reset : _Practice.entry);
    });
  }

  Future<String?> _submit(String pin, String object) async {
    final p = await h.practice();
    if (p == null) return recoveryFailureText(RecoveryFailure.unauthorized);
    final out = await p.attempt(pin: pin, object: object);
    switch (out) {
      case PracticeOutcome.success:
        final due = await p.dueAt();
        await h.refreshRecovery();
        if (mounted) {
          setState(() {
            _next = dueText(due, _clock(h)());
            _phase = _Practice.success;
          });
        }
        return null;
      case PracticeOutcome.wrong:
        final s = await p.state();
        final left = p.maxWrong - s.wrongStreak;
        return 'That does not match. Check both and try again ($left ${left == 1 ? 'try' : 'tries'} left).';
      case PracticeOutcome.wrongOfferReset:
        await h.refreshRecovery();
        if (mounted) setState(() => _phase = _Practice.reset);
        return null;
      case PracticeOutcome.invalidInput:
        return recoveryFailureText(RecoveryFailure.unknownObject);
      case PracticeOutcome.notSetUp:
        if (mounted) setState(() => _phase = _Practice.notSet);
        return null;
    }
  }

  void _toChange() => Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => ChangePinScreen(holder: h)));

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    Widget bottomButton(String label, VoidCallback onTap, {Key? key}) => SafeArea(
      minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: FilledButton(
        key: key,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
        onPressed: onTap,
        child: Text(label),
      ),
    );
    return Scaffold(
      appBar: AppBar(title: const Text('Practise your PIN')),
      body: switch (_phase) {
        _Practice.loading => const Center(child: CircularProgressIndicator()),
        _Practice.entry => PinObjectEntry(
          objects: _objects,
          title: 'Do you still remember?',
          intro: 'Enter your PIN, then type your object. This is checked on this phone only; nothing is sent.',
          submitLabel: 'Check',
          onSubmit: _submit,
        ),
        _Practice.success => ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [SuccessMark(title: 'Well remembered!', text: 'Next practice $_next.')],
        ),
        _Practice.reset => ListView(
          key: const ValueKey('practice-reset-view'),
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
          children: [
            Icon(Icons.restart_alt, size: 56, color: Theme.of(context).colorScheme.primary),
            const SizedBox(height: 12),
            Text('Set a new PIN and object', textAlign: TextAlign.center, style: t.headlineSmall),
            const SizedBox(height: 12),
            Text(
              'Three tries did not match. That happens. For your safety the app never shows the old PIN or object. '
              'Choose new ones now: your data and your backup stay exactly as they are, and the old ones stop working.',
              style: t.bodyLarge,
            ),
          ],
        ),
        _Practice.notSet => ListView(
          key: const ValueKey('practice-not-set'),
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
          children: [
            Text('No backup PIN on this phone yet', style: t.titleLarge),
            const SizedBox(height: 8),
            Text('Set a PIN and an object so a new phone can get your data back.', style: t.bodyLarge),
          ],
        ),
      },
      bottomNavigationBar: switch (_phase) {
        _Practice.success => bottomButton('Done', () => Navigator.of(context).pop(true), key: const ValueKey('practice-done')),
        _Practice.reset => bottomButton('Set a new PIN and object', _toChange, key: const ValueKey('practice-reset')),
        _Practice.notSet => bottomButton('Set PIN and object', _toChange, key: const ValueKey('practice-set')),
        _ => null,
      },
    );
  }
}

enum _Change { loading, noKey, choose, practice, done }

/// Change PIN / object (also the first PIN on a phone restored with the
/// words). Any phone that holds the key re-wraps it; nothing is re-encrypted.
class ChangePinScreen extends StatefulWidget {
  const ChangePinScreen({super.key, required this.holder, this.objectRandom});
  final VaultHolder holder;
  final VaultRandom? objectRandom;

  @override
  State<ChangePinScreen> createState() => _ChangePinScreenState();
}

class _ChangePinScreenState extends State<ChangePinScreen> {
  _Change _phase = _Change.loading;
  ObjectList? _objects;
  ObjectPicker? _picker;
  String? _pin;
  RecoveryObject? _object;
  bool _wasSet = false;

  VaultHolder get h => widget.holder;

  @override
  void initState() {
    super.initState();
    unawaited(h.native.secureScreen(true));
    _load();
  }

  @override
  void dispose() {
    unawaited(h.native.secureScreen(false));
    _pin = null;
    super.dispose();
  }

  Future<void> _load() async {
    final r = await h.recovery();
    final objects = await h.objectList();
    final hasKey = r != null && await r.keyManager!.hasKey(r.userId);
    final wasSet = r != null && await r.hasLocalVerifier();
    if (!mounted) return;
    setState(() {
      _objects = objects;
      _wasSet = wasSet;
      _picker = ObjectPicker(objects, widget.objectRandom ?? VaultRandom());
      _phase = hasKey ? _Change.choose : _Change.noKey;
    });
  }

  Future<String?> _save(String pin, String object) async {
    if (pin != _pin || normalizeObjectWord(object) != _object?.word) {
      return 'That does not match what you chose. Try again, or go back and look at them once more.';
    }
    final r = await h.setRecovery(pin: pin, object: object);
    if (!r.ok) return 'Not saved. ${recoveryFailureText(r.failure)}';
    if (mounted) setState(() => _phase = _Change.done);
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return PopScope(
      canPop: _phase != _Change.practice,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(() => _phase = _Change.choose);
      },
      child: Scaffold(
        appBar: AppBar(title: Text(_wasSet ? 'Change PIN / object' : 'Set PIN and object')),
        body: switch (_phase) {
          _Change.loading => const Center(child: CircularProgressIndicator()),
          _Change.noKey => ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            children: [Text(recoveryFailureText(RecoveryFailure.noKey), key: const ValueKey('change-no-key'), style: t.bodyLarge)],
          ),
          _Change.choose => ChoosePinPanel(
            key: const ValueKey('change-choose'),
            picker: _picker!,
            initialPin: _pin,
            title: _wasSet ? 'Choose a new PIN' : 'Choose your PIN',
            onChosen: (pin, object) => setState(() {
              _pin = pin;
              _object = object;
              _phase = _Change.practice;
            }),
          ),
          _Change.practice => PinObjectEntry(
            key: const ValueKey('change-practice'),
            objects: _objects,
            title: 'Practise once, then save',
            intro: 'Without looking back: enter the PIN, then type the object.',
            submitLabel: 'Save',
            onSubmit: _save,
            footer: Center(
              child: TextButton(
                style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: () => setState(() => _phase = _Change.choose),
                child: const Text('Show my PIN and object again'),
              ),
            ),
          ),
          _Change.done => ListView(
            key: const ValueKey('change-done'),
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              SuccessMark(
                title: _wasSet ? 'New PIN and object saved' : 'PIN and object saved',
                text: _wasSet ? 'Use them from now on. The old ones no longer open your backup.' : 'A new phone can now get your data back with them.',
              ),
            ],
          ),
        },
        bottomNavigationBar: _phase == _Change.done
            ? SafeArea(
                minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: FilledButton(
                  key: const ValueKey('change-close'),
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                  onPressed: () => Navigator.of(context).pop(true),
                  child: const Text('Done'),
                ),
              )
            : null,
      ),
    );
  }
}

enum _Words { loading, none, phrase, quiz, done }

/// "Add recovery words (maximum security)" for a phone that holds the key:
/// the 0.13.0 words + 3-word quiz, screenshots blocked.
class AddWordsScreen extends StatefulWidget {
  const AddWordsScreen({super.key, required this.holder, this.quizRandom});
  final VaultHolder holder;
  final VaultRandom? quizRandom;

  @override
  State<AddWordsScreen> createState() => _AddWordsScreenState();
}

class _AddWordsScreenState extends State<AddWordsScreen> {
  _Words _phase = _Words.loading;
  List<String>? _words;
  WordsQuiz? _quiz;
  final _answers = [TextEditingController(), TextEditingController(), TextEditingController()];
  String? _error;

  VaultHolder get h => widget.holder;

  @override
  void initState() {
    super.initState();
    unawaited(h.native.secureScreen(true));
    _load();
  }

  @override
  void dispose() {
    unawaited(h.native.secureScreen(false));
    for (final c in _answers) {
      c.dispose();
    }
    _words = null;
    super.dispose();
  }

  Future<void> _load() async {
    final s = await h.sync();
    final w = s == null ? null : await s.keyManager.exportPhrase(s.userId);
    if (!mounted) return;
    setState(() {
      _words = w;
      _quiz = w == null ? null : WordsQuiz(w, widget.quizRandom ?? VaultRandom());
      _phase = w == null ? _Words.none : _Words.phrase;
    });
  }

  Future<void> _next() async {
    switch (_phase) {
      case _Words.phrase:
        for (final c in _answers) {
          c.clear();
        }
        setState(() => _phase = _Words.quiz);
      case _Words.quiz:
        if (_quiz!.check([for (final c in _answers) c.text])) {
          await h.setWordsSaved(true);
          if (mounted) setState(() => _phase = _Words.done);
        } else {
          setState(() => _error = 'At least one word does not match. Check your paper and try again.');
        }
      case _Words.done:
        Navigator.of(context).pop(true);
      case _Words.loading || _Words.none:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final q = _quiz;
    return Scaffold(
      appBar: AppBar(title: const Text('Recovery words')),
      body: switch (_phase) {
        _Words.loading => const Center(child: CircularProgressIndicator()),
        _Words.none => ListView(
          padding: const EdgeInsets.all(16),
          children: [Text(recoveryFailureText(RecoveryFailure.noKey), style: t.bodyLarge)],
        ),
        _Words.phrase => ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            Text('Your 24 recovery words', style: t.titleLarge),
            const SizedBox(height: 4),
            Text(
              'Maximum security: with these words nobody can break into your backup, even with a stolen server, and they bring everything back even without your PIN. '
              'Write them on paper, in this order. Screenshots are blocked on this screen.',
              style: t.bodyMedium,
            ),
            const SizedBox(height: 12),
            PhraseGrid(words: _words!),
            const SizedBox(height: 12),
            const RedWarning(text: 'Keep the paper safe: anyone with these words can open your backup.'),
          ],
        ),
        _Words.quiz => ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            Text('Check your paper', style: t.titleLarge),
            const SizedBox(height: 4),
            Text('Type these three words from your list.', style: t.bodyMedium),
            const SizedBox(height: 16),
            for (var i = 0; i < q!.positions.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: TextField(
                  key: ValueKey('words-quiz-$i'),
                  controller: _answers[i],
                  autocorrect: false,
                  enableSuggestions: false,
                  enableInteractiveSelection: false,
                  onChanged: (_) => setState(() => _error = null),
                  decoration: InputDecoration(labelText: 'Word ${q.positions[i] + 1}', border: const OutlineInputBorder()),
                ),
              ),
            if (_error != null) Text(_error!, key: const ValueKey('words-quiz-error'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
        ),
        _Words.done => ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: const [SuccessMark(title: 'Recovery words saved', text: 'Your backup now has the strongest protection. Keep the paper somewhere safe.')],
        ),
      },
      bottomNavigationBar: switch (_phase) {
        _Words.phrase || _Words.quiz || _Words.done => SafeArea(
          minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: FilledButton(
            key: const ValueKey('words-next'),
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
            onPressed: _phase == _Words.quiz && _answers.any((c) => c.text.trim().isEmpty) ? null : _next,
            child: Text(switch (_phase) {
              _Words.phrase => 'I wrote it down',
              _Words.quiz => 'Check',
              _ => 'Done',
            }),
          ),
        ),
        _ => null,
      },
    );
  }
}

/// The settings entries: Practice now, Change PIN / object, Add recovery
/// words, under the one-line key state. Shown once this phone holds the key.
class RecoveryEntries extends StatelessWidget {
  const RecoveryEntries({super.key, required this.holder});
  final VaultHolder holder;

  Future<void> _open(BuildContext context, Widget page) async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));
    await holder.refreshRecovery();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<RecoveryState>(
    valueListenable: holder.recoveryState,
    builder: (context, st, _) {
      final cs = Theme.of(context).colorScheme;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            minTileHeight: 56,
            leading: Icon(st.pinSet ? Icons.verified_user_outlined : Icons.gpp_maybe_outlined, color: st.pinSet ? cs.primary : cs.error),
            title: Text(st.line, key: const ValueKey('recovery-state-line')),
            subtitle: Text(
              st.pinSet
                  ? 'A new phone gets your data back with your PIN and your object.'
                  : 'Set a PIN and an object so a new phone can get your data back.',
            ),
          ),
          if (st.pinSet)
            ListTile(
              key: const ValueKey('recovery-practice'),
              minTileHeight: 56,
              leading: const Icon(Icons.psychology_alt_outlined),
              title: const Text('Practice now'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _open(context, PracticeScreen(holder: holder)),
            ),
          ListTile(
            key: const ValueKey('recovery-change'),
            minTileHeight: 56,
            leading: const Icon(Icons.pin_outlined),
            title: Text(st.pinSet ? 'Change PIN / object' : 'Set PIN and object'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _open(context, ChangePinScreen(holder: holder)),
          ),
          if (!st.wordsSaved)
            ListTile(
              key: const ValueKey('recovery-add-words'),
              minTileHeight: 56,
              leading: const Icon(Icons.shield_outlined),
              title: const Text('Add recovery words'),
              subtitle: const Text('Optional, maximum security'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _open(context, AddWordsScreen(holder: holder)),
            ),
        ],
      );
    },
  );
}

/// Settings card: the recovery entries once the key is on this phone.
class RecoverySettingsCard extends StatelessWidget {
  const RecoverySettingsCard({super.key, required this.holder});
  final VaultHolder holder;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<RecoveryState>(
    valueListenable: holder.recoveryState,
    builder: (context, st, _) => !st.hasKey
        ? const SizedBox.shrink()
        : Card(
            key: const ValueKey('settings-recovery'),
            margin: const EdgeInsets.only(top: 8),
            child: RecoveryEntries(holder: holder),
          ),
  );
}
