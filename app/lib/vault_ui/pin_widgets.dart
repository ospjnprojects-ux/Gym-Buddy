// PIN + object recovery (ADDENDUM Z2): the shared pieces of the setup,
// practice, change and restore screens. A custom number pad (no text field,
// so no keyboard learning, no autofill, no clipboard), the big object card,
// the plain-language warning box, the "Working..." state of the slow key
// derivation, the lock countdown, and two panels that the screens reuse:
// [ChoosePinPanel] (object + PIN twice + warning) and [PinObjectEntry]
// (PIN pad, then the object typed with autocomplete).
//
// Taps are silent (haptics policy: ordinary taps have no haptic).
import 'dart:async';

import 'package:flutter/material.dart';

import '../h_chips.dart';
import '../vault/crypto.dart' show VaultRandom;
import '../vault/recovery.dart';

/// Emoji fonts tried for the object picture (Android uses its own anyway).
const emojiFonts = ['Noto Color Emoji', 'Segoe UI Emoji'];

const pinLength = 6;

/// PINs that the first guesses of anyone would try: refused at setup.
bool isTooEasyPin(String pin) {
  if (pin.length != pinLength) return false;
  if (pin.split('').toSet().length == 1) return true; // 000000, 777777
  var up = true, down = true;
  for (var i = 1; i < pin.length; i++) {
    final d = pin.codeUnitAt(i) - pin.codeUnitAt(i - 1);
    if (d != 1) up = false;
    if (d != -1) down = false;
  }
  if (up || down) return true; // 123456, 987654
  return const {'121212', '112233', '123123', '654321', '696969', '111222'}.contains(pin);
}

/// "0:42", "9:59", "3 h 20 min" (rounded up so it never shows 0:00 early).
String formatWait(Duration d) {
  var s = (d.inMilliseconds / 1000).ceil();
  if (s < 0) s = 0;
  if (s >= 3600) {
    final h = s ~/ 3600, m = ((s % 3600) / 60).ceil();
    return m == 0 ? '$h h' : '$h h $m min';
  }
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

/// One clear message per failure. A wrong PIN and a wrong object read the
/// same: the message never says which part was wrong.
String recoveryFailureText(RecoveryFailure? f, {int? fails}) {
  switch (f) {
    case RecoveryFailure.wrongSecret:
      final left = fails == null ? 0 : triesBeforeNextLock(fails);
      final hint = left > 0 && left <= 3 ? ' $left more ${left == 1 ? 'try' : 'tries'} before a wait.' : '';
      return 'That PIN and object do not open your backup. Check both and try again.$hint';
    case RecoveryFailure.locked:
      return 'Too many wrong tries. Wait until the timer ends, then try again.';
    case RecoveryFailure.badPin:
      return 'Enter all 6 digits of your PIN.';
    case RecoveryFailure.unknownObject:
      return 'Pick your object from the list as you type.';
    case RecoveryFailure.noPackage:
      return 'Your server holds no PIN backup for this account. Use your recovery words if you saved them.';
    case RecoveryFailure.noKey:
      return 'This phone does not hold your backup key, so it cannot set a PIN.';
    case RecoveryFailure.proofRejected:
      return 'Your server already holds a PIN backup made with a different key. Set the PIN from a phone that has your data.';
    case RecoveryFailure.offline:
      return 'Could not reach your server. Nothing was changed. Try again on your home Wi-Fi.';
    case RecoveryFailure.revoked:
      return 'This phone was signed out of your account. Log in again, then try again.';
    case RecoveryFailure.unauthorized:
      return 'Your login has ended. Log in again, then try again.';
    case RecoveryFailure.rateLimited:
      return 'Your server is busy. Wait a moment and try again.';
    case RecoveryFailure.corrupt:
      return 'The backup package could not be opened (it looks damaged). Use your recovery words if you saved them.';
    case RecoveryFailure.server || null:
      return 'Your server had a problem. Nothing was changed. Try again later.';
  }
}

// ------------------------------------------------------------- small pieces

/// The object: a big picture and its word. [onReroll] null = no button.
class ObjectCard extends StatelessWidget {
  const ObjectCard({super.key, required this.object, this.onReroll, this.rerollsLeft = 0, this.compact = false});
  final RecoveryObject object;
  final VoidCallback? onReroll;
  final int rerollsLeft;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final showButton = onReroll != null || rerollsLeft == 0 && !compact;
    return Card(
      key: const ValueKey('object-card'),
      margin: EdgeInsets.zero,
      color: cs.secondaryContainer,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, compact ? 12 : 18, 16, compact ? 12 : 10),
        child: Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  object.emoji,
                  key: const ValueKey('object-emoji'),
                  style: TextStyle(fontSize: compact ? 40 : 72, height: 1.15, fontFamilyFallback: emojiFonts),
                ),
                const SizedBox(width: 16),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('Your object', style: t.labelLarge?.copyWith(color: cs.onSecondaryContainer)),
                      Text(
                        object.word,
                        key: const ValueKey('object-word'),
                        style: (compact ? t.headlineSmall : t.headlineMedium)?.copyWith(
                          color: cs.onSecondaryContainer,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (showButton) ...[
              const SizedBox(height: 6),
              TextButton.icon(
                key: const ValueKey('object-reroll'),
                style: TextButton.styleFrom(minimumSize: const Size(48, 48), foregroundColor: cs.onSecondaryContainer),
                onPressed: onReroll,
                icon: const Icon(Icons.refresh),
                label: Text(onReroll == null ? 'No more changes: this is your object' : 'Show another ($rerollsLeft left)'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Six circles, filled for each digit typed. Never shows the digits.
class PinDots extends StatelessWidget {
  const PinDots({super.key, required this.filled, this.error = false});
  final int filled;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final on = error ? cs.error : cs.primary;
    return Semantics(
      label: '$filled of $pinLength digits entered',
      excludeSemantics: true,
      child: Row(
        key: const ValueKey('pin-dots'),
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var i = 0; i < pinLength; i++)
            Container(
              width: 18,
              height: 18,
              margin: const EdgeInsets.symmetric(horizontal: 8),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: i < filled ? on : Colors.transparent,
                border: Border.all(color: i < filled ? on : cs.outline, width: 2),
              ),
            ),
        ],
      ),
    );
  }
}

/// The custom number pad (thumb zone; big keys; silent).
class PinPad extends StatelessWidget {
  const PinPad({super.key, required this.onDigit, required this.onBackspace, this.enabled = true});
  final void Function(String digit) onDigit;
  final VoidCallback onBackspace;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    Widget key(String label, {Widget? child, VoidCallback? onTap, String? semantic, Key? k}) => Expanded(
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Semantics(
          button: true,
          label: semantic ?? label,
          excludeSemantics: true,
          child: Material(
            key: k,
            color: onTap == null ? Colors.transparent : cs.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(16),
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              enableFeedback: false,
              onTap: enabled ? onTap : null,
              child: SizedBox(
                height: 58,
                child: Center(
                  child: child ??
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.w600,
                          color: enabled ? cs.onSurface : cs.onSurface.withValues(alpha: 0.38),
                        ),
                      ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    Widget digit(String d) => key(d, onTap: () => onDigit(d), k: ValueKey('pin-key-$d'));
    return Column(
      key: const ValueKey('pin-pad'),
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final row in const [
          ['1', '2', '3'],
          ['4', '5', '6'],
          ['7', '8', '9'],
        ])
          Row(children: [for (final d in row) digit(d)]),
        Row(
          children: [
            key('', semantic: ''),
            digit('0'),
            key(
              '',
              semantic: 'Delete last digit',
              k: const ValueKey('pin-backspace'),
              onTap: onBackspace,
              child: Icon(Icons.backspace_outlined, color: enabled ? cs.onSurface : cs.onSurface.withValues(alpha: 0.38)),
            ),
          ],
        ),
      ],
    );
  }
}

/// The plain-language box of the contract: both parts needed, we cannot
/// recover them, the honest limit, and what removes it.
class RecoveryWarningBox extends StatelessWidget {
  const RecoveryWarningBox({super.key});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final fg = cs.onTertiaryContainer;
    return Container(
      key: const ValueKey('recovery-warning'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: cs.tertiaryContainer, borderRadius: BorderRadius.circular(14)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, color: fg),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'To get your data back on a new phone you need BOTH this PIN and this object. We cannot recover them for you.',
                  style: t.bodyLarge?.copyWith(color: fg, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                Text(
                  'Honest limit: someone who steals your server\'s files and has a lot of computing time could still try to guess them. '
                  'Adding the optional recovery words makes it unbreakable.',
                  style: t.bodyMedium?.copyWith(color: fg),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The slow derivation is running (by design). Shown instead of the inputs,
/// so nothing can be tapped twice.
class WorkingBox extends StatelessWidget {
  const WorkingBox({super.key, this.text = 'Working... this takes a few seconds'});
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      key: const ValueKey('pin-working'),
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Column(
        children: [
          const SizedBox(width: 40, height: 40, child: CircularProgressIndicator(strokeWidth: 4)),
          const SizedBox(height: 16),
          Text(text, textAlign: TextAlign.center, style: t.titleMedium),
          const SizedBox(height: 4),
          Text(
            'Your phone does slow, careful math on purpose: it makes guessing very slow too.',
            textAlign: TextAlign.center,
            style: t.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

/// "Too many tries. Try again in 0:42" (live), or the permanent lock.
class LockNotice extends StatefulWidget {
  const LockNotice({super.key, required this.lock, required this.now, this.onExpired});
  final RecoveryLock lock;
  final DateTime Function() now;
  final VoidCallback? onExpired;

  @override
  State<LockNotice> createState() => _LockNoticeState();
}

class _LockNoticeState extends State<LockNotice> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void didUpdateWidget(LockNotice old) {
    super.didUpdateWidget(old);
    if (old.lock != widget.lock) _start();
  }

  void _start() {
    _tick?.cancel();
    if (widget.lock.needsOwner) return;
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (widget.lock.remaining(widget.now()) == Duration.zero) {
        _tick?.cancel();
        widget.onExpired?.call();
      }
      setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final perm = widget.lock.needsOwner;
    final left = widget.lock.remaining(widget.now());
    return Container(
      key: ValueKey(perm ? 'lock-permanent' : 'lock-countdown'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: cs.errorContainer, borderRadius: BorderRadius.circular(14)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(perm ? Icons.lock : Icons.timer_outlined, color: cs.onErrorContainer),
          const SizedBox(width: 10),
          Expanded(
            child: perm
                ? Text(
                    'Recovery is locked after too many wrong tries. Ask the owner to unlock it from the server PC, then try again.',
                    style: t.bodyLarge?.copyWith(color: cs.onErrorContainer, fontWeight: FontWeight.w600),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Too many wrong tries. Try again in',
                        style: t.bodyLarge?.copyWith(color: cs.onErrorContainer),
                      ),
                      Text(
                        formatWait(left),
                        key: const ValueKey('lock-remaining'),
                        style: t.headlineMedium?.copyWith(color: cs.onErrorContainer, fontWeight: FontWeight.w700),
                      ),
                      Text(
                        'Each wait is longer. Check your PIN and object calmly before the next try.',
                        style: t.bodyMedium?.copyWith(color: cs.onErrorContainer),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

/// The object typed with autocomplete (picture + word chips).
class ObjectField extends StatelessWidget {
  const ObjectField({super.key, required this.objects, required this.controller, this.onChanged, this.onSubmitted, this.autofocus = false, this.focusNode});
  final ObjectList? objects;
  final TextEditingController controller;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final bool autofocus;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final list = objects;
    final typed = controller.text;
    final exact = list?.find(typed);
    final suggestions = list == null || exact != null ? const <RecoveryObject>[] : list.suggest(typed, limit: 8);
    final noMatch = list != null && normalizeObjectWord(typed).isNotEmpty && exact == null && suggestions.isEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const ValueKey('object-field'),
          controller: controller,
          focusNode: focusNode,
          autofocus: autofocus,
          autocorrect: false,
          enableSuggestions: false,
          autofillHints: const [],
          keyboardType: TextInputType.visiblePassword, // keyboards do not learn it
          textInputAction: TextInputAction.done,
          onChanged: onChanged,
          onSubmitted: onSubmitted,
          decoration: InputDecoration(
            labelText: 'Your object',
            hintText: 'Start typing, then pick it',
            border: const OutlineInputBorder(),
            prefixIcon: exact == null
                ? const Icon(Icons.category_outlined)
                : Padding(
                    padding: const EdgeInsets.only(left: 12, right: 8),
                    child: Text(exact.emoji, style: const TextStyle(fontSize: 24, fontFamilyFallback: emojiFonts)),
                  ),
            prefixIconConstraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            suffixIcon: exact != null ? Icon(Icons.check_circle, color: cs.primary) : null,
            errorText: noMatch ? 'Not in the list of objects' : null,
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 48,
          child: suggestions.isEmpty
              ? const SizedBox.shrink()
              : HChips(
                  children: [
                    for (final o in suggestions)
                      ActionChip(
                        key: ValueKey('object-suggest-${o.word}'),
                        avatar: Text(o.emoji, style: const TextStyle(fontSize: 18, fontFamilyFallback: emojiFonts)),
                        label: Text(o.word),
                        onPressed: () {
                          controller.text = o.word;
                          controller.selection = TextSelection.collapsed(offset: o.word.length);
                          onChanged?.call(o.word);
                        },
                      ),
                  ],
                ),
        ),
      ],
    );
  }
}

/// A short, small celebration (still when reduced motion is on).
class SuccessMark extends StatelessWidget {
  const SuccessMark({super.key, required this.title, required this.text});
  final String title, text;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final icon = Icon(Icons.check_circle, size: 72, color: cs.primary);
    return Column(
      key: const ValueKey('practice-success'),
      children: [
        const SizedBox(height: 24),
        still
            ? icon
            : TweenAnimationBuilder<double>(
                tween: Tween(begin: 0.4, end: 1),
                duration: const Duration(milliseconds: 450),
                curve: Curves.elasticOut,
                builder: (context, v, child) => Transform.scale(scale: v, child: child),
                child: icon,
              ),
        const SizedBox(height: 12),
        Text(title, textAlign: TextAlign.center, style: t.headlineSmall),
        const SizedBox(height: 8),
        Text(text, textAlign: TextAlign.center, style: t.bodyLarge),
      ],
    );
  }
}

/// Three random positions of the 24 words to type back (the optional words).
class WordsQuiz {
  WordsQuiz(this.words, VaultRandom random, {int count = 3}) : positions = _pick(words.length, random, count);
  final List<String> words;
  final List<int> positions;

  static List<int> _pick(int n, VaultRandom r, int count) {
    final picked = <int>{};
    while (picked.length < count) {
      picked.add(r.nextInt(n));
    }
    return picked.toList()..sort();
  }

  bool check(List<String> answers) {
    if (answers.length != positions.length) return false;
    for (var i = 0; i < positions.length; i++) {
      if (answers[i].trim().toLowerCase() != words[positions[i]]) return false;
    }
    return true;
  }
}

// ------------------------------------------------------------------- panels

enum _ChooseStage { enter, confirm, done }

/// "Choose your PIN": the object (Show another, limited), a 6-digit PIN
/// typed twice on the pad, then both together with the warning box.
/// [onChosen] gets the result when the user taps the button of the last stage.
class ChoosePinPanel extends StatefulWidget {
  const ChoosePinPanel({
    super.key,
    required this.picker,
    required this.onChosen,
    this.initialPin,
    this.title = 'Choose your PIN',
    this.nextLabel = 'Next: practise once',
  });
  final ObjectPicker picker;
  final void Function(String pin, RecoveryObject object) onChosen;

  /// Coming back from practice: start at the summary with this PIN.
  final String? initialPin;
  final String title, nextLabel;

  @override
  State<ChoosePinPanel> createState() => _ChoosePinPanelState();
}

class _ChoosePinPanelState extends State<ChoosePinPanel> {
  late _ChooseStage _stage = widget.initialPin == null ? _ChooseStage.enter : _ChooseStage.done;
  late String _first = widget.initialPin ?? '';
  String _typed = '';
  String? _error;
  bool _showPin = false;

  @override
  void dispose() {
    _first = _typed = '';
    super.dispose();
  }

  void _digit(String d) {
    if (_typed.length >= pinLength) return;
    setState(() {
      _typed += d;
      _error = null;
    });
    if (_typed.length == pinLength) _complete();
  }

  void _back() {
    if (_typed.isEmpty) return;
    setState(() => _typed = _typed.substring(0, _typed.length - 1));
  }

  void _complete() {
    setState(() {
      if (_stage == _ChooseStage.enter) {
        if (isTooEasyPin(_typed)) {
          _error = 'That PIN is too easy to guess. Choose six digits that are not a row or a repeat.';
          _typed = '';
          return;
        }
        _first = _typed;
        _typed = '';
        _stage = _ChooseStage.confirm;
      } else if (_typed == _first) {
        _typed = '';
        _stage = _ChooseStage.done;
      } else {
        _error = 'The two PINs are not the same. Choose your PIN again.';
        _first = _typed = '';
        _stage = _ChooseStage.enter;
      }
    });
  }

  void _restart() => setState(() {
    _first = _typed = '';
    _error = null;
    _showPin = false;
    _stage = _ChooseStage.enter;
  });

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final p = widget.picker;
    final done = _stage == _ChooseStage.done;
    return Column(
      key: ValueKey('choose-pin-${_stage.name}'),
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            children: [
              Text(done ? 'Remember these two' : widget.title, style: t.titleLarge),
              const SizedBox(height: 4),
              Text(
                done
                    ? 'Your PIN and your object belong together. Say them to yourself once: "${_showPin ? _first : 'my PIN'} and ${p.current.word}".'
                    : 'Remember this object and a 6-digit PIN. You need both to get your data back on a new phone.',
                style: t.bodyMedium,
              ),
              const SizedBox(height: 12),
              ObjectCard(
                object: p.current,
                compact: _stage != _ChooseStage.enter,
                rerollsLeft: p.maxRerolls - p.rerolls,
                onReroll: _stage == _ChooseStage.enter && p.canReroll ? () => setState(p.reroll) : null,
              ),
              const SizedBox(height: 16),
              if (!done) ...[
                Text(
                  _stage == _ChooseStage.enter ? 'Choose a 6-digit PIN' : 'Enter the same PIN again',
                  key: const ValueKey('pin-prompt'),
                  textAlign: TextAlign.center,
                  style: t.titleMedium,
                ),
                const SizedBox(height: 12),
                PinDots(filled: _typed.length, error: _error != null),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_error!, key: const ValueKey('pin-error'), textAlign: TextAlign.center, style: t.bodyLarge?.copyWith(color: cs.error)),
                  ),
                if (_stage == _ChooseStage.confirm)
                  Center(
                    child: TextButton(
                      style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                      onPressed: _restart,
                      child: const Text('Start over'),
                    ),
                  ),
              ] else ...[
                Card(
                  margin: EdgeInsets.zero,
                  child: ListTile(
                    minTileHeight: 64,
                    leading: const Icon(Icons.pin_outlined),
                    title: const Text('Your PIN'),
                    subtitle: Text(
                      _showPin ? _first.split('').join(' ') : '● ● ● ● ● ●',
                      key: const ValueKey('pin-summary'),
                      style: t.titleLarge?.copyWith(letterSpacing: 2),
                    ),
                    trailing: IconButton(
                      key: const ValueKey('pin-show'),
                      tooltip: _showPin ? 'Hide PIN' : 'Show PIN',
                      onPressed: () => setState(() => _showPin = !_showPin),
                      icon: Icon(_showPin ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                const RecoveryWarningBox(),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    key: const ValueKey('pin-choose-again'),
                    style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                    onPressed: _restart,
                    child: const Text('Choose a different PIN'),
                  ),
                ),
              ],
            ],
          ),
        ),
        SafeArea(
          top: false,
          minimum: const EdgeInsets.fromLTRB(12, 4, 12, 12),
          child: done
              ? FilledButton(
                  key: const ValueKey('pin-done-next'),
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                  onPressed: () => widget.onChosen(_first, p.current),
                  child: Text(widget.nextLabel),
                )
              : PinPad(onDigit: _digit, onBackspace: _back),
        ),
      ],
    );
  }
}

/// PIN on the pad, then the object typed with autocomplete, then [onSubmit]
/// (slow: shows [WorkingBox], inputs gone, so no double tap). [onSubmit]
/// returns null when accepted, else the message to show; after a message
/// both inputs are cleared (it never says which part was wrong).
class PinObjectEntry extends StatefulWidget {
  const PinObjectEntry({
    super.key,
    required this.objects,
    required this.title,
    required this.intro,
    required this.submitLabel,
    required this.onSubmit,
    this.locked = false,
    this.header,
    this.footer,
    this.error,
  });
  final ObjectList? objects;
  final String title, intro, submitLabel;
  final Future<String?> Function(String pin, String object) onSubmit;

  /// While locked the pad and the button do nothing.
  final bool locked;
  final Widget? header, footer;

  /// A message from outside (e.g. "no PIN backup on the server").
  final String? error;

  @override
  State<PinObjectEntry> createState() => _PinObjectEntryState();
}

class _PinObjectEntryState extends State<PinObjectEntry> {
  String _pin = '';
  bool _objectStage = false, _busy = false;
  final _obj = TextEditingController();
  final _focus = FocusNode();
  String? _error;

  @override
  void dispose() {
    _pin = '';
    _obj.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _digit(String d) {
    if (_pin.length >= pinLength || widget.locked) return;
    setState(() {
      _pin += d;
      _error = null;
      if (_pin.length == pinLength) _objectStage = true;
    });
    if (_objectStage) WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _focus.requestFocus() : null);
  }

  void _back() {
    if (_pin.isEmpty) return;
    setState(() => _pin = _pin.substring(0, _pin.length - 1));
  }

  bool get _canSubmit => !_busy && !widget.locked && _pin.length == pinLength && (widget.objects?.find(_obj.text) != null);

  Future<void> _submit() async {
    if (!_canSubmit) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await widget.onSubmit(_pin, _obj.text);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (err != null) {
        _error = err;
        _pin = '';
        _obj.clear();
        _objectStage = false;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final err = _error ?? widget.error;
    return Column(
      key: const ValueKey('pin-object-entry'),
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            children: [
              Text(widget.title, style: t.titleLarge),
              const SizedBox(height: 4),
              Text(widget.intro, style: t.bodyMedium),
              if (widget.header != null) ...[const SizedBox(height: 12), widget.header!],
              const SizedBox(height: 16),
              if (_busy)
                const WorkingBox()
              else ...[
                Text(
                  _objectStage ? 'PIN entered' : 'Your 6-digit PIN',
                  key: const ValueKey('entry-prompt'),
                  textAlign: TextAlign.center,
                  style: t.titleMedium,
                ),
                const SizedBox(height: 12),
                PinDots(filled: _pin.length, error: err != null && _pin.isEmpty),
                if (_objectStage) ...[
                  Center(
                    child: TextButton(
                      key: const ValueKey('entry-change-pin'),
                      style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                      onPressed: () => setState(() {
                        _pin = '';
                        _objectStage = false;
                      }),
                      child: const Text('Type the PIN again'),
                    ),
                  ),
                  const SizedBox(height: 4),
                  ObjectField(
                    objects: widget.objects,
                    controller: _obj,
                    focusNode: _focus,
                    onChanged: (_) => setState(() => _error = null),
                    onSubmitted: (_) => _submit(),
                  ),
                ],
                if (err != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(err, key: const ValueKey('entry-error'), textAlign: TextAlign.center, style: t.bodyLarge?.copyWith(color: cs.error)),
                  ),
              ],
              if (widget.footer != null && !_busy) ...[const SizedBox(height: 12), widget.footer!],
            ],
          ),
        ),
        if (!_busy)
          SafeArea(
            top: false,
            minimum: const EdgeInsets.fromLTRB(12, 4, 12, 12),
            child: _objectStage
                ? FilledButton(
                    key: const ValueKey('entry-submit'),
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                    onPressed: _canSubmit ? _submit : null,
                    child: Text(widget.submitLabel),
                  )
                : PinPad(onDigit: _digit, onBackspace: _back, enabled: !widget.locked),
          ),
      ],
    );
  }
}
