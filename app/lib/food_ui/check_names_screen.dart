/// CHECK NAMES (ADDENDUM Q1): one card per ingredient (uncertain ones
/// first): the Telugu name big, English, transliteration, group and a
/// 'draft' badge. Correct / Wrong / Not sure at the bottom (thumb zone);
/// Wrong asks for the right Telugu spelling and an optional note. Undo last,
/// Skip, a progress bar and a '+1 Ruby' pop. Each answer is saved at once.
library;

import 'package:flutter/material.dart';

import '../food/food_facade.dart';
import '../gems/gem_widgets.dart';
import '../workout_widgets.dart' show snack;
import 'food_ui_common.dart';

class CheckNamesScreen extends StatefulWidget {
  const CheckNamesScreen({super.key, this.food});
  final FoodKnowledge? food;

  @override
  State<CheckNamesScreen> createState() => _CheckNamesScreenState();
}

class _CheckNamesScreenState extends State<CheckNamesScreen> {
  FoodKnowledge get _food => widget.food ?? FoodKnowledge.instance;

  CheckQueue? _queue;

  /// Skipped in this visit: shown again only after the others.
  final _skipped = <String>[];

  /// After an undo, that card comes back first.
  String? _front;
  bool _busy = false;
  int _answeredHere = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final q = await _food.checkQueue();
    if (mounted) setState(() => _queue = q);
  }

  List<Ingredient> get _cards {
    final q = _queue;
    if (q == null) return const [];
    final front = <Ingredient>[], rest = <Ingredient>[], later = <Ingredient>[];
    for (final c in q.cards) {
      if (c.id == _front) {
        front.add(c);
      } else if (_skipped.contains(c.id)) {
        later.add(c);
      } else {
        rest.add(c);
      }
    }
    later.sort((a, b) => _skipped.indexOf(a.id).compareTo(_skipped.indexOf(b.id)));
    return [...front, ...rest, ...later];
  }

  Future<void> _answer(Ingredient i, Verdict v, {String? suggestion, String? note}) async {
    if (_busy) return;
    setState(() => _busy = true);
    final r = await _food.check(i, v, suggestion: suggestion, note: note);
    if (!mounted) return;
    _skipped.remove(i.id);
    if (_front == i.id) _front = null;
    _answeredHere++;
    if (r.gems.earned) showGemPop(context, r.gems.total);
    await _load();
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _wrong(Ingredient i) async {
    final res = await showModalBottomSheet<({String spelling, String note})>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _WrongSheet(ingredient: i),
    );
    if (res == null) return;
    await _answer(i, Verdict.wrong, suggestion: res.spelling, note: res.note);
  }

  Future<void> _undo() async {
    final a = await _food.undoLast();
    if (!mounted) return;
    if (a == null) {
      snack(context, 'Nothing to undo');
      return;
    }
    _front = a.ingredientId;
    if (_answeredHere > 0) _answeredHere--;
    await _load();
    if (!mounted) return;
    final name = (await _food.ingredient(a.ingredientId))?.nameEn ?? a.ingredientId;
    if (mounted) snack(context, 'Undone: $name');
  }

  void _skip(Ingredient i) => setState(() {
    _skipped
      ..remove(i.id)
      ..add(i.id);
    if (_front == i.id) _front = null;
  });

  @override
  Widget build(BuildContext context) {
    final q = _queue;
    final cards = _cards;
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final card = cards.isEmpty ? null : cards.first;

    return Scaffold(
      appBar: AppBar(title: const Text('Check names')),
      body: q == null
          ? const Center(child: CircularProgressIndicator())
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Checked ${q.done} of ${q.total}',
                          key: const ValueKey('check-progress-text'),
                          style: t.titleSmall,
                        ),
                      ),
                      if (card != null) Text('${cards.length} to go', style: t.bodySmall),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 6, 20, 4),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      key: const ValueKey('check-progress'),
                      value: q.progress,
                      minHeight: 8,
                    ),
                  ),
                ),
                Expanded(
                  child: card == null
                      ? _Empty(done: q.done, total: q.total)
                      : AnimatedSwitcher(
                          duration: motion(context, const Duration(milliseconds: 220)),
                          transitionBuilder: (child, a) => FadeTransition(
                            opacity: a,
                            child: SlideTransition(
                              position: Tween(begin: const Offset(0.08, 0), end: Offset.zero).animate(a),
                              child: child,
                            ),
                          ),
                          child: _NameCard(key: ValueKey('check-card-${card.id}'), ingredient: card, behind: cards.length - 1),
                        ),
                ),
              ],
            ),
      // The answer buttons sit in the thumb zone; snack bars float above them.
      bottomNavigationBar: q == null
          ? null
          : card == null
          ? (_answeredHere == 0
                ? null
                : SafeArea(
                    minimum: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: TextButton.icon(
                      key: const ValueKey('check-undo'),
                      style: TextButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                      onPressed: _busy ? null : _undo,
                      icon: const Icon(Icons.undo),
                      label: const Text('Undo last', style: TextStyle(fontSize: 16)),
                    ),
                  ))
          : SafeArea(
                    minimum: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (card.hasTelugu)
                          Row(
                            children: [
                              Expanded(
                                child: _BigButton(
                                  key: const ValueKey('check-correct'),
                                  label: 'Correct',
                                  icon: Icons.check_circle,
                                  tone: rightTone(context),
                                  onTap: _busy ? null : () => _answer(card, Verdict.correct),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: _BigButton(
                                  key: const ValueKey('check-wrong'),
                                  label: 'Wrong',
                                  icon: Icons.cancel,
                                  tone: wrongTone(context),
                                  onTap: _busy ? null : () => _wrong(card),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: _BigButton(
                                  key: const ValueKey('check-unsure'),
                                  label: 'Not sure',
                                  icon: Icons.help,
                                  tone: (fg: cs.onSurfaceVariant, bg: cs.surfaceContainerHighest),
                                  onTap: _busy ? null : () => _answer(card, Verdict.unsure),
                                ),
                              ),
                            ],
                          )
                        else
                          Row(
                            children: [
                              Expanded(
                                flex: 2,
                                child: _BigButton(
                                  key: const ValueKey('check-write'),
                                  label: 'Write the Telugu name',
                                  icon: Icons.keyboard,
                                  tone: rightTone(context),
                                  onTap: _busy ? null : () => _wrong(card),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: _BigButton(
                                  key: const ValueKey('check-unsure'),
                                  label: "Don't know",
                                  icon: Icons.help,
                                  tone: (fg: cs.onSurfaceVariant, bg: cs.surfaceContainerHighest),
                                  onTap: _busy ? null : () => _answer(card, Verdict.unsure),
                                ),
                              ),
                            ],
                          ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Expanded(
                              child: TextButton.icon(
                                key: const ValueKey('check-undo'),
                                style: TextButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                                onPressed: _busy ? null : _undo,
                                icon: const Icon(Icons.undo),
                                label: const Text('Undo last', style: TextStyle(fontSize: 16)),
                              ),
                            ),
                            Expanded(
                              child: TextButton.icon(
                                key: const ValueKey('check-skip'),
                                style: TextButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                                onPressed: _busy || cards.length < 2 ? null : () => _skip(card),
                                icon: const Icon(Icons.skip_next),
                                label: const Text('Skip', style: TextStyle(fontSize: 16)),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
    );
  }
}

/// The card: a stack look (edges of the next cards behind it).
class _NameCard extends StatelessWidget {
  const _NameCard({super.key, required this.ingredient, required this.behind});
  final Ingredient ingredient;
  final int behind;

  @override
  Widget build(BuildContext context) {
    final i = ingredient;
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final draft = i.uncertain || !i.verified;
    Widget shadowCard(double inset, double down) => Positioned(
      left: inset,
      right: inset,
      top: down,
      bottom: 0,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: cs.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: cs.outlineVariant),
        ),
      ),
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Stack(
        children: [
          if (behind >= 2) shadowCard(24, 16),
          if (behind >= 1) shadowCard(12, 8),
          Positioned.fill(
            bottom: behind >= 1 ? 16 : 0,
            child: Card(
              margin: EdgeInsets.zero,
              elevation: 2,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(child: Align(alignment: Alignment.centerLeft, child: GroupPill(i.group))),
                        const SizedBox(width: 8),
                        if (i.uncertain)
                          const DraftBadge(key: ValueKey('check-draft'), text: 'draft: please check')
                        else if (draft)
                          const DraftBadge(key: ValueKey('check-draft')),
                      ],
                    ),
                    Expanded(
                      child: Center(
                        child: SingleChildScrollView(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (i.hasTelugu) ...[
                                TeluguText(
                                  i.nameTe,
                                  key: const ValueKey('check-telugu'),
                                  size: 56,
                                  align: TextAlign.center,
                                  color: cs.onSurface,
                                ),
                                if (i.transliteration.isNotEmpty)
                                  Text(
                                    i.transliteration,
                                    style: TextStyle(fontSize: 20, fontStyle: FontStyle.italic, color: cs.onSurfaceVariant),
                                  ),
                              ] else ...[
                                Icon(Icons.translate, size: 48, color: cs.primary),
                                const SizedBox(height: 8),
                                Text(
                                  'What is it called in Telugu?',
                                  key: const ValueKey('check-ask'),
                                  textAlign: TextAlign.center,
                                  style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
                                ),
                              ],
                              const SizedBox(height: 14),
                              Text(
                                i.nameEn,
                                textAlign: TextAlign.center,
                                style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w600),
                              ),
                              if (i.scientificName.isNotEmpty)
                                Text(
                                  i.scientificName,
                                  textAlign: TextAlign.center,
                                  style: t.bodyMedium?.copyWith(fontStyle: FontStyle.italic, color: cs.onSurfaceVariant),
                                ),
                              if (i.aliases.isNotEmpty) ...[
                                const SizedBox(height: 6),
                                Text(
                                  'Also: ${i.aliases.take(4).join(', ')}',
                                  textAlign: TextAlign.center,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                    Text(
                      i.hasTelugu ? 'Is this the Telugu name you know?' : 'Type it if you know it, or tap Don\'t know.',
                      textAlign: TextAlign.center,
                      style: t.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BigButton extends StatelessWidget {
  const _BigButton({super.key, required this.label, required this.icon, required this.tone, required this.onTap});
  final String label;
  final IconData icon;
  final ({Color fg, Color bg}) tone;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => FilledButton(
    style: FilledButton.styleFrom(
      backgroundColor: tone.bg,
      foregroundColor: tone.fg,
      minimumSize: const Size.fromHeight(72),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
    ),
    onPressed: onTap,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 28),
        const SizedBox(height: 4),
        Text(
          label,
          textAlign: TextAlign.center,
          maxLines: 2,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
      ],
    ),
  );
}

class _Empty extends StatelessWidget {
  const _Empty({required this.done, required this.total});
  final int done, total;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final tone = rightTone(context);
    return Center(
      key: const ValueKey('check-empty'),
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircleAvatar(
              radius: 44,
              backgroundColor: tone.bg,
              child: Icon(Icons.done_all, size: 48, color: tone.fg),
            ),
            const SizedBox(height: 16),
            Text('All names checked!', style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 6),
            Text(
              'You checked $done of $total. Thank you! Send your corrections from the Quiz & Knowledge page.',
              textAlign: TextAlign.center,
              style: t.bodyLarge,
            ),
            const SizedBox(height: 20),
            FilledButton.tonal(
              style: FilledButton.styleFrom(minimumSize: const Size(200, 56)),
              onPressed: () => Navigator.of(context).maybePop(),
              child: const Text('Back', style: TextStyle(fontSize: 17)),
            ),
          ],
        ),
      ),
    );
  }
}

/// 'Wrong' (or a missing name): the right Telugu spelling and a note.
class _WrongSheet extends StatefulWidget {
  const _WrongSheet({required this.ingredient});
  final Ingredient ingredient;

  @override
  State<_WrongSheet> createState() => _WrongSheetState();
}

class _WrongSheetState extends State<_WrongSheet> {
  final _spelling = TextEditingController(), _note = TextEditingController();

  @override
  void initState() {
    super.initState();
    _spelling.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _spelling.dispose();
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final i = widget.ingredient;
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    // A missing name needs the name; a wrong one may also be just a note.
    final canSave = i.hasTelugu || _spelling.text.trim().isNotEmpty;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              i.hasTelugu ? 'What is the right name for ${i.nameEn}?' : 'What is ${i.nameEn} called in Telugu?',
              style: t.titleLarge?.copyWith(fontWeight: FontWeight.w700),
            ),
            if (i.hasTelugu)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(
                  children: [
                    Text('Shown now: ', style: t.bodyMedium),
                    Flexible(child: TeluguText(i.nameTe, size: 22, weight: FontWeight.w600)),
                  ],
                ),
              ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('check-spelling'),
              controller: _spelling,
              autofocus: true,
              maxLength: reviewMaxSuggestion,
              textInputAction: TextInputAction.next,
              style: const TextStyle(fontSize: 26, height: teluguLineHeight),
              decoration: const InputDecoration(
                labelText: 'Telugu name',
                border: OutlineInputBorder(),
                counterText: '',
              ),
            ),
            const SizedBox(height: 6),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.keyboard_outlined, size: 18, color: cs.onSurfaceVariant),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    "Use the phone's Telugu keyboard, or write 'తెలుగు | transliteration' (for example 'బియ్యం | biyyam'). Both are fine.",
                    key: const ValueKey('check-hint'),
                    style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant, height: 1.4),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('check-note'),
              controller: _note,
              maxLength: reviewMaxNote,
              minLines: 1,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: 'Note (optional)',
                hintText: "e.g. also called ..., in our area we say ...",
                border: OutlineInputBorder(),
                counterText: '',
              ),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              key: const ValueKey('check-save'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
              onPressed: canSave
                  ? () => Navigator.of(context).pop((spelling: _spelling.text, note: _note.text))
                  : null,
              icon: const Icon(Icons.check),
              label: const Text('Save', style: TextStyle(fontSize: 17)),
            ),
          ],
        ),
      ),
    );
  }
}
