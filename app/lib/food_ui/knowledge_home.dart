/// FOOD > QUIZ & KNOWLEDGE home (ADDENDUM Q1): three big tiles (CHECK NAMES,
/// QUIZ, FACTS) with live counts, then 'Send my corrections (N)', the plain
/// privacy note and the 'send automatically' switch (off by default). Opened
/// from the Diet tab.
library;

import 'package:flutter/material.dart';

import '../food/food_facade.dart';
import '../gems/gem_config.dart';
import '../workout_widgets.dart' show snack;
import 'check_names_screen.dart';
import 'facts_screen.dart';
import 'food_ui_common.dart';
import 'quiz_screen.dart';

class QuizKnowledgeScreen extends StatefulWidget {
  const QuizKnowledgeScreen({super.key, this.food});

  /// Defaults to [FoodKnowledge.instance] (tests pass a fake). No rubies chip
  /// in the app bar since 0.17.0 (G1): the balance shows only in the progress
  /// strip on Today / Progress, which also opens the Rubies screen.
  final FoodKnowledge? food;

  @override
  State<QuizKnowledgeScreen> createState() => _QuizKnowledgeScreenState();
}

class _QuizKnowledgeScreenState extends State<QuizKnowledgeScreen> {
  FoodKnowledge get _food => widget.food ?? FoodKnowledge.instance;

  int? _total, _groups;
  ReviewCounts _counts = const ReviewCounts();
  int _unsent = 0;
  ({int checks, int quiz}) _left = (checks: GemConfig.foodCheckMaxPerDay, quiz: GemConfig.foodQuizMaxPerDay);
  bool _auto = false, _sending = false;

  @override
  void initState() {
    super.initState();
    _food.changes.addListener(_load);
    _load();
    _food.autoSend().then((v) {
      if (mounted) setState(() => _auto = v);
    });
    // 'send automatically' is honoured when the screen opens.
    _food.sendIfAuto();
  }

  @override
  void dispose() {
    _food.changes.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final repo = await _food.repo();
    final counts = await _food.counts();
    final unsent = await _food.unsentCount();
    final left = await _food.gemsLeftToday();
    if (!mounted) return;
    setState(() {
      _total = repo.length;
      _groups = repo.groups.length;
      _counts = counts;
      _unsent = unsent;
      _left = left;
    });
  }

  Future<void> _send() async {
    setState(() => _sending = true);
    final o = await _food.send();
    if (!mounted) return;
    setState(() => _sending = false);
    snack(context, sendMessage(o));
  }

  Future<void> _setAuto(bool on) async {
    setState(() => _auto = on);
    await _food.setAutoSend(on);
    if (on) {
      final o = await _food.sendIfAuto();
      if (o != null && mounted && o.sent > 0) snack(context, sendMessage(o));
    }
  }

  void _open(Widget page) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final total = _total;
    final checked = _counts.ingredientsChecked;
    String rubies(int n) => n == 1 ? '1 $gemName left today' : '$n $gemName left today';

    return Scaffold(
      appBar: AppBar(title: const Text('Quiz & Knowledge')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        children: [
          Text(
            'Telugu and English names of everyday foods. Check the names, play a quick quiz, read the facts.',
            style: t.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          _Tile(
            key: const ValueKey('qk-check'),
            icon: Icons.spellcheck,
            title: 'CHECK NAMES',
            line1: total == null ? 'Loading...' : 'Checked $checked of $total',
            line2: '+${GemConfig.foodCheck} ${GemConfig.foodCheck == 1 ? 'Ruby' : gemName} per name - ${rubies(_left.checks)}',
            progress: total == null || total == 0 ? null : checked / total,
            onTap: () => _open(CheckNamesScreen(food: _food)),
          ),
          _Tile(
            key: const ValueKey('qk-quiz'),
            icon: Icons.quiz_outlined,
            title: 'QUIZ',
            line1: 'Rounds of $quizRoundSize questions',
            line2: '+${GemConfig.foodQuiz} $gemName per right answer - ${rubies(_left.quiz)}',
            onTap: () => _open(QuizScreen(food: _food)),
          ),
          _Tile(
            key: const ValueKey('qk-facts'),
            icon: Icons.menu_book_outlined,
            title: 'FACTS',
            line1: total == null ? 'Loading...' : '$total foods in ${_groups ?? 0} groups',
            line2: 'Names, origin, IFCT nutrients row, sources',
            onTap: () => _open(FactsScreen(food: _food)),
          ),
          const SizedBox(height: 8),
          Card(
            key: const ValueKey('qk-send-card'),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Your corrections', style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 2),
                  Text(
                    _unsent == 0
                        ? (_counts.total == 0 ? 'Nothing checked yet.' : 'Everything is sent.')
                        : '$_unsent not sent yet. They are saved on this phone.',
                    key: const ValueKey('qk-unsent-line'),
                    style: t.bodyMedium,
                  ),
                  SwitchListTile(
                    key: const ValueKey('qk-auto'),
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Send automatically'),
                    subtitle: const Text('Off: you decide when, with the button below'),
                    value: _auto,
                    onChanged: _setAuto,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
      // Thumb zone: the send button stays at the bottom with its privacy note.
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FilledButton.icon(
              key: const ValueKey('qk-send'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(58)),
              onPressed: _unsent == 0 || _sending ? null : _send,
              icon: _sending
                  ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2.5))
                  : const Icon(Icons.send),
              label: Text('Send my corrections ($_unsent)', style: const TextStyle(fontSize: 17)),
            ),
            const SizedBox(height: 6),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.lock_outline, size: 16, color: cs.onSurfaceVariant),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    sendPrivacyNote,
                    key: const ValueKey('qk-privacy'),
                    style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant),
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

/// One big tile of the home (min 112 dp tall, the whole card is the target).
class _Tile extends StatelessWidget {
  const _Tile({
    super.key,
    required this.icon,
    required this.title,
    required this.line1,
    required this.line2,
    required this.onTap,
    this.progress,
  });
  final IconData icon;
  final String title, line1, line2;
  final double? progress;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 6),
      color: cs.primaryContainer,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 112),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
            child: Row(
              children: [
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(color: cs.primary, borderRadius: BorderRadius.circular(16)),
                  child: Icon(icon, size: 32, color: cs.onPrimary),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: t.titleLarge?.copyWith(
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0.8,
                          color: cs.onPrimaryContainer,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(line1, style: t.bodyLarge?.copyWith(color: cs.onPrimaryContainer, fontWeight: FontWeight.w600)),
                      Text(line2, style: t.bodyMedium?.copyWith(color: cs.onPrimaryContainer)),
                      if (progress != null) ...[
                        const SizedBox(height: 8),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: progress,
                            minHeight: 6,
                            backgroundColor: cs.surface.withValues(alpha: 0.6),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Icon(Icons.chevron_right, size: 30, color: cs.onPrimaryContainer),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
