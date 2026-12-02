// Settings > Privacy > Encrypted backup: the setup wizard (ADDENDUM Z, Phone
// UI 1, with ADDENDUM Z2). Explainer with a diagram -> what to back up (counts
// per kind, media switch + Wi-Fi only) -> "Choose your PIN" (an object picked
// for you, a 6-digit PIN twice, the warning box; screenshots blocked) -> one
// practice right away -> Turn on. The 24 words + quiz of 0.13.0 are still
// there, but only behind "Add recovery words (maximum security)"; never
// forced. A new key exists only in memory until Turn on.
import 'dart:async';

import 'package:flutter/material.dart';

import '../db.dart' show Scope;
import '../vault/crypto.dart';
import '../vault/item_codec.dart';
import '../vault/key_manager.dart';
import '../vault/recovery.dart';
import 'pin_widgets.dart';
import 'vault_holder.dart';
import 'vault_widgets.dart';

enum SetupStep { explain, choose, pin, practice, phrase, quiz, turnOn }

class BackupSetupScreen extends StatefulWidget {
  const BackupSetupScreen({
    super.key,
    required this.holder,
    this.counts,
    this.quizRandom,
    this.objectRandom,
    this.initial = SetupStep.explain,
  });
  final VaultHolder holder;

  /// Rows per kind (tests); read from the database otherwise.
  final Map<VaultCategory, int>? counts;
  final VaultRandom? quizRandom;

  /// Picks the object (tests pass a seeded one; the OS CSPRNG otherwise).
  final VaultRandom? objectRandom;
  final SetupStep initial;

  @override
  State<BackupSetupScreen> createState() => _BackupSetupScreenState();
}

/// The kinds shown as checkboxes (media has its own switch).
const setupCategories = [
  VaultCategory.workouts,
  VaultCategory.sessions,
  VaultCategory.library,
  VaultCategory.places,
  VaultCategory.streaks,
  VaultCategory.food,
  VaultCategory.notes,
  VaultCategory.reminders,
];

/// Steps where something secret is on screen (FLAG_SECURE).
const _secureSteps = {SetupStep.pin, SetupStep.practice, SetupStep.phrase, SetupStep.quiz};

class _BackupSetupScreenState extends State<BackupSetupScreen> {
  late SetupStep _step = widget.initial;
  Map<VaultCategory, int>? _counts;
  final Set<VaultCategory> _chosen = {...setupCategories};
  bool _media = false, _wifiOnly = true;
  bool _hasKey = false, _pinSet = false;

  // PIN + object (memory only until Turn on).
  ObjectList? _objects;
  ObjectPicker? _picker;
  String? _pin;
  RecoveryObject? _object;
  bool _practiced = false;

  // Optional 24 words.
  PendingKey? _pending;
  List<String>? _words;
  WordsQuiz? _quiz;
  bool _wordsAdded = false;
  final _answers = [TextEditingController(), TextEditingController(), TextEditingController()];
  String? _quizError;

  bool _busy = false;
  String? _turnOnError;
  bool _secure = false;

  VaultHolder get h => widget.holder;

  /// PIN + object still to choose (a phone with the key AND a PIN skips it).
  bool get _needsPin => !(_hasKey && _pinSet);

  @override
  void initState() {
    super.initState();
    _load();
    _applySecure();
  }

  Future<void> _load() async {
    final s = await h.sync();
    var counts = widget.counts;
    if (counts == null && s != null) {
      try {
        counts = await categoryCounts(s.db, Scope.uid);
      } catch (_) {}
    }
    final hasKey = s != null && await s.keyManager.hasKey(s.userId);
    var pinSet = false;
    ObjectList? objects;
    try {
      objects = await h.objectList();
      pinSet = hasKey && await (await h.recovery())!.hasLocalVerifier();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _counts = counts ?? const {};
      _hasKey = hasKey;
      _pinSet = pinSet;
      _objects = objects;
      if (objects != null && objects.length > 1) _picker ??= ObjectPicker(objects, widget.objectRandom ?? VaultRandom());
    });
    if ((widget.initial == SetupStep.phrase || widget.initial == SetupStep.quiz) && _words == null) await _prepareWords();
  }

  /// The 24 words: of the new (pending) key, or of the key this phone holds.
  Future<void> _prepareWords() async {
    final s = await h.sync();
    if (s == null || !mounted) return;
    List<String>? words;
    if (_hasKey) {
      words = await s.keyManager.exportPhrase(s.userId);
    } else {
      _pending ??= s.keyManager.generate();
      words = _pending!.words;
    }
    if (words == null || !mounted) return;
    setState(() {
      _words = words;
      _quiz = WordsQuiz(words!, widget.quizRandom ?? VaultRandom());
    });
  }

  /// Screenshots / recents preview blocked while a PIN, the object or words show.
  void _applySecure() {
    final want = _secureSteps.contains(_step);
    if (want != _secure) {
      _secure = want;
      unawaited(h.native.secureScreen(want));
    }
  }

  @override
  void dispose() {
    if (_secure) unawaited(h.native.secureScreen(false));
    for (final c in _answers) {
      c.dispose();
    }
    _pending = null; // drop the only reference to the key in memory
    _words = null;
    _pin = null;
    super.dispose();
  }

  void _go(SetupStep s) {
    setState(() {
      _step = s;
      _quizError = null;
      _turnOnError = null;
    });
    _applySecure();
  }

  Future<void> _next() async {
    if (_busy) return;
    switch (_step) {
      case SetupStep.explain:
        _go(SetupStep.choose);
      case SetupStep.choose:
        if (!_hasKey) _pending ??= (await h.sync())?.keyManager.generate();
        _go(_needsPin ? SetupStep.pin : SetupStep.turnOn);
      case SetupStep.pin:
        break; // the panel's own button moves on
      case SetupStep.practice:
        if (_practiced) _go(SetupStep.turnOn);
      case SetupStep.phrase:
        for (final c in _answers) {
          c.clear();
        }
        _go(SetupStep.quiz);
      case SetupStep.quiz:
        final ok = _quiz!.check([for (final c in _answers) c.text]);
        if (ok) {
          setState(() => _wordsAdded = true);
          _go(SetupStep.turnOn);
        } else {
          setState(() => _quizError = 'At least one word does not match. Check your paper and try again.');
        }
      case SetupStep.turnOn:
        await _turnOn();
    }
  }

  void _back() {
    if (_busy) return;
    switch (_step) {
      case SetupStep.explain:
        Navigator.of(context).pop();
      case SetupStep.choose:
        _go(SetupStep.explain);
      case SetupStep.pin:
        _go(SetupStep.choose);
      case SetupStep.practice:
        _go(SetupStep.pin);
      case SetupStep.phrase:
        _go(SetupStep.turnOn);
      case SetupStep.quiz:
        _go(SetupStep.phrase);
      case SetupStep.turnOn:
        _go(_needsPin ? SetupStep.pin : SetupStep.choose);
    }
  }

  Future<void> _addWords() async {
    if (_words == null) await _prepareWords();
    if (_words != null && mounted) _go(SetupStep.phrase);
  }

  Future<void> _turnOn() async {
    final s = await h.sync();
    if (s == null || _busy) return;
    setState(() {
      _busy = true;
      _turnOnError = null;
    });
    try {
      if (!_hasKey) {
        await s.keyManager.activate(s.userId, _pending!);
        _hasKey = true;
        _pending = null;
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _turnOnError = 'Could not turn backup on: the key could not be stored on this phone (${e.runtimeType}).';
        });
      }
      return;
    }
    if (_needsPin) {
      final r = await h.setRecovery(pin: _pin!, object: _object!.word);
      if (!r.ok) {
        if (mounted) {
          setState(() {
            _busy = false;
            _turnOnError = 'Backup is not on yet: your PIN could not be saved. ${recoveryFailureText(r.failure)}';
          });
        }
        return;
      }
      _pinSet = true;
      _pin = null;
    }
    try {
      await s.enable(categories: _chosen, media: _media);
      await s.setMedia(wifiOnly: _wifiOnly);
      await h.setRestoreSkipped(false);
      if (_wordsAdded) await h.setWordsSaved(true);
      await h.refreshRecovery();
      h.revision.value++;
      unawaited(h.backupNow());
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _turnOnError = 'Could not turn backup on (${e.runtimeType}).';
        });
      }
    }
  }

  bool get _canNext => switch (_step) {
    SetupStep.explain => true,
    SetupStep.choose => _counts != null && (_chosen.isNotEmpty || _media) && (!_needsPin || _picker != null),
    SetupStep.pin => false,
    SetupStep.practice => _practiced,
    SetupStep.phrase => _words != null,
    SetupStep.quiz => _answers.every((c) => c.text.trim().isNotEmpty),
    SetupStep.turnOn => !_busy,
  };

  String get _nextLabel => switch (_step) {
    SetupStep.explain => 'Next',
    SetupStep.choose => _needsPin ? 'Next: choose your PIN' : 'Next',
    SetupStep.pin => 'Next',
    SetupStep.practice => 'Next',
    SetupStep.phrase => 'I wrote it down',
    SetupStep.quiz => 'Check',
    SetupStep.turnOn => 'Turn on encrypted backup',
  };

  String get _stepText {
    if (_step == SetupStep.phrase || _step == SetupStep.quiz) return 'Optional';
    final order = _needsPin
        ? const [SetupStep.explain, SetupStep.choose, SetupStep.pin, SetupStep.practice, SetupStep.turnOn]
        : const [SetupStep.explain, SetupStep.choose, SetupStep.turnOn];
    return 'Step ${order.indexOf(_step) + 1} of ${order.length}';
  }

  /// The PIN and practice steps bring their own pad / button at the bottom.
  bool get _ownBottom => _step == SetupStep.pin || (_step == SetupStep.practice && !_practiced);

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: _step == SetupStep.explain && !_busy,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _back();
    },
    child: Scaffold(
      appBar: AppBar(
        title: Text('Encrypted backup', key: ValueKey('setup-step-${_step.name}')),
        automaticallyImplyLeading: !_busy,
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: Center(child: Text(_stepText, style: Theme.of(context).textTheme.labelLarge)),
          ),
        ],
      ),
      body: SafeArea(bottom: _ownBottom, child: _body(context)),
      bottomNavigationBar: _ownBottom
          ? null
          : SafeArea(
              minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Right above the button, so it is never scrolled away.
                  if (_turnOnError != null && _step == SetupStep.turnOn)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        _turnOnError!,
                        key: const ValueKey('setup-error'),
                        style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: Theme.of(context).colorScheme.error),
                      ),
                    ),
                  FilledButton(
                    key: const ValueKey('setup-next'),
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                    onPressed: _canNext ? _next : null,
                    child: Text(_busy ? 'Working...' : _nextLabel),
                  ),
                ],
              ),
            ),
    ),
  );

  Widget _body(BuildContext context) => switch (_step) {
    SetupStep.explain => _explain(context),
    SetupStep.choose => _choose(context),
    SetupStep.pin => _pinView(context),
    SetupStep.practice => _practiceView(context),
    SetupStep.phrase => _phrase(context),
    SetupStep.quiz => _quizView(context),
    SetupStep.turnOn => _turnOnView(context),
  };

  Widget _explain(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Text('A copy of your data on your server that only you can read', style: t.titleLarge),
        const SizedBox(height: 16),
        const EncryptionDiagram(),
        const SizedBox(height: 20),
        const BulletText(icon: Icons.phone_android, text: 'Your phone scrambles (encrypts) everything before it is sent.'),
        const BulletText(icon: Icons.dns_outlined, text: 'Your server only stores the scrambled data. It never gets the key.'),
        const BulletText(
          icon: Icons.pin_outlined,
          text: 'A 6-digit PIN and one object you remember bring everything back on a new phone. The server never sees them.',
        ),
        const BulletText(icon: Icons.visibility_outlined, text: 'You always see when something is being sent: at the top of every main screen.'),
        const SizedBox(height: 12),
        const RedWarning(text: 'If you lose your phone AND forget your PIN or your object, nobody can recover your data, including us.'),
      ],
    );
  }

  Widget _choose(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final counts = _counts;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Text('What to back up', style: t.titleLarge),
        const SizedBox(height: 4),
        Text('Everything is on until you switch it off. Feedback stays as it is (readable by the server owner, on purpose).', style: t.bodyMedium),
        const SizedBox(height: 12),
        Card(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              for (final c in setupCategories)
                CheckboxListTile(
                  key: ValueKey('setup-cat-${c.name}'),
                  value: _chosen.contains(c),
                  onChanged: (v) => setState(() => v == true ? _chosen.add(c) : _chosen.remove(c)),
                  title: Text(c.label),
                  subtitle: Text(counts == null ? 'Counting...' : categoryCountText(c, counts[c] ?? 0)),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Card(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              SwitchListTile(
                key: const ValueKey('setup-media'),
                value: _media,
                onChanged: (v) => setState(() => _media = v),
                title: Text(VaultCategory.media.label),
                subtitle: const Text('Off by default. Big files, sent in encrypted pieces.'),
              ),
              SwitchListTile(
                key: const ValueKey('setup-wifi-only'),
                value: _wifiOnly,
                onChanged: _media ? (v) => setState(() => _wifiOnly = v) : null,
                title: const Text('Only on Wi-Fi'),
                subtitle: const Text('Photos and videos wait for Wi-Fi'),
              ),
            ],
          ),
        ),
        if (!_needsPin) ...[
          const SizedBox(height: 12),
          Text(
            'This phone already has your key and your backup PIN, so there is nothing new to remember.',
            style: t.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
          ),
        ],
      ],
    );
  }

  Widget _pinView(BuildContext context) {
    final p = _picker;
    if (p == null) return const Center(child: CircularProgressIndicator());
    return ChoosePinPanel(
      key: const ValueKey('setup-choose-pin'),
      picker: p,
      initialPin: _pin,
      onChosen: (pin, object) {
        setState(() {
          _pin = pin;
          _object = object;
          _practiced = false;
        });
        _go(SetupStep.practice);
      },
    );
  }

  Widget _practiceView(BuildContext context) {
    if (_practiced) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: const [
          SuccessMark(
            title: 'You remembered both',
            text: 'The app will ask you to practise now and then: every week at first, then once a month. Nothing is sent when you practise.',
          ),
        ],
      );
    }
    return PinObjectEntry(
      key: const ValueKey('setup-practice'),
      objects: _objects,
      title: 'Practise once now',
      intro: 'Without looking back: enter your PIN, then type your object.',
      submitLabel: 'Check',
      onSubmit: (pin, object) async {
        if (pin == _pin && normalizeObjectWord(object) == _object?.word) {
          setState(() => _practiced = true);
          return null;
        }
        return 'That does not match what you chose. Try again, or look at them once more.';
      },
      footer: Center(
        child: TextButton(
          key: const ValueKey('practice-show-again'),
          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
          onPressed: () => _go(SetupStep.pin),
          child: const Text('Show my PIN and object again'),
        ),
      ),
    );
  }

  Widget _phrase(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final w = _words;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Text('Your 24 recovery words', style: t.titleLarge),
        const SizedBox(height: 4),
        Text(
          'Optional, for maximum security. Write them on paper, in this order. With them, nobody can break into your backup, and they bring everything back even without your PIN. Screenshots are blocked on this screen.',
          style: t.bodyMedium,
        ),
        const SizedBox(height: 12),
        if (w == null) const Center(child: CircularProgressIndicator()) else PhraseGrid(words: w),
        const SizedBox(height: 12),
        const RedWarning(),
      ],
    );
  }

  Widget _quizView(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final q = _quiz;
    if (q == null) return const Center(child: CircularProgressIndicator());
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Text('Check your paper', style: t.titleLarge),
        const SizedBox(height: 4),
        Text('Type these three words from your list. This makes sure the copy on paper is right.', style: t.bodyMedium),
        const SizedBox(height: 16),
        for (var i = 0; i < q.positions.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: TextField(
              key: ValueKey('quiz-$i'),
              controller: _answers[i],
              autocorrect: false,
              enableSuggestions: false,
              enableInteractiveSelection: false,
              textInputAction: i == q.positions.length - 1 ? TextInputAction.done : TextInputAction.next,
              onChanged: (_) => setState(() => _quizError = null),
              decoration: InputDecoration(labelText: 'Word ${q.positions[i] + 1}', border: const OutlineInputBorder()),
            ),
          ),
        if (_quizError != null) ...[
          Text(_quizError!, key: const ValueKey('quiz-error'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
          TextButton(
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: () => _go(SetupStep.phrase),
            child: const Text('Show the words again'),
          ),
        ],
      ],
    );
  }

  Widget _turnOnView(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final kinds = [for (final c in setupCategories) if (_chosen.contains(c)) c.label.toLowerCase()];
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Text('Ready', style: t.titleLarge),
        const SizedBox(height: 12),
        if (_busy) ...[
          const WorkingBox(text: 'Working... this takes a few seconds'),
          const SizedBox(height: 8),
        ],
        BulletText(icon: Icons.checklist, text: 'Backed up: ${kinds.isEmpty ? 'nothing yet' : kinds.join(', ')}.'),
        BulletText(
          icon: Icons.photo_outlined,
          text: _media ? 'Photos, voice and video: yes${_wifiOnly ? ', only on Wi-Fi' : ''}.' : 'Photos, voice and video: no (you can turn them on later).',
        ),
        const BulletText(icon: Icons.pin_outlined, text: 'Recovery: your PIN + object. The app asks you to practise now and then.'),
        if (_wordsAdded) const BulletText(icon: Icons.verified_user_outlined, text: 'Recovery words: added (maximum security).'),
        const BulletText(icon: Icons.sync, text: 'Backup runs by itself while the app is open. The top of every main screen shows what is happening.'),
        const BulletText(icon: Icons.pause_circle_outline, text: 'You can pause it, back up now, or be asked before each send on the Data activity screen.'),
        if (!_wordsAdded) ...[
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const ValueKey('setup-add-words'),
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            onPressed: _busy ? null : _addWords,
            icon: const Icon(Icons.shield_outlined),
            label: const Text('Add recovery words (maximum security)'),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              'Optional. 24 words on paper that nobody can guess, even with a stolen server.',
              style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ),
        ],
      ],
    );
  }
}
