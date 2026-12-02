/// QUIZ (ADDENDUM Q1): rounds of 5 questions, 4 options each, instant right
/// / wrong feedback with the right answer, a 'draft fact' chip where the
/// answer is not verified, 'Doubt this? Flag it', and a round summary with
/// the Rubies earned and Play again. The quiz never changes data by itself.
/// Light confetti on the summary (none with reduced motion); no haptics.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../food/food_facade.dart';
import '../game/celebration.dart' show ConfettiBit, ConfettiPainter;
import '../gems/gem_config.dart';
import '../gems/gem_widgets.dart';
import '../workout_widgets.dart' show snack;
import 'food_ui_common.dart';

String quizKindLabel(QuizKind k) => switch (k) {
  QuizKind.enToTe => 'Pick the Telugu name',
  QuizKind.teToEn => 'Pick the English name',
  QuizKind.group => 'Which food group?',
  QuizKind.origin => 'Native to India or introduced?',
};

class QuizScreen extends StatefulWidget {
  const QuizScreen({super.key, this.food, this.seed});
  final FoodKnowledge? food;

  /// Fixed seed for the first round (tests, goldens); later rounds add 1.
  final int? seed;

  @override
  State<QuizScreen> createState() => _QuizScreenState();
}

class _QuizScreenState extends State<QuizScreen> {
  FoodKnowledge get _food => widget.food ?? FoodKnowledge.instance;

  QuizRound? _round;
  int _roundNo = 0;
  int? _picked;
  QuizOutcome? _outcome;
  int _earned = 0;
  final _flagged = <String>{};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _newRound();
  }

  Future<void> _newRound() async {
    final avoid = {...?_round?.questions.map((q) => q.id)};
    final seed = widget.seed == null ? null : widget.seed! + _roundNo;
    final r = await _food.newRound(seed: seed, avoidQuestions: avoid);
    if (!mounted) return;
    setState(() {
      _round = r;
      _roundNo++;
      _picked = null;
      _outcome = null;
      _earned = 0;
      _flagged.clear();
    });
  }

  Future<void> _pick(int i) async {
    final r = _round;
    if (r == null || _picked != null || _busy) return;
    setState(() {
      _busy = true;
      _picked = i;
    });
    final o = await _food.answerQuiz(r, i);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _outcome = o;
      if (o != null) _earned += o.gems.total;
    });
    if (o != null && o.gems.earned) showGemPop(context, o.gems.total);
  }

  void _next() => setState(() {
    _picked = null;
    _outcome = null;
  });

  Future<void> _flag(QuizQuestion q) async {
    if (_flagged.contains(q.id)) return;
    await _food.flag(q);
    if (!mounted) return;
    setState(() => _flagged.add(q.id));
    snack(context, 'Flagged. It is in your corrections, ready to send.');
  }

  @override
  Widget build(BuildContext context) {
    final r = _round;
    final o = _outcome;
    // The answered question stays on screen until Next.
    final q = o?.question ?? r?.current;
    final showSummary = r != null && r.done && o == null;
    final total = r?.questions.length ?? quizRoundSize;
    final number = r == null ? 0 : (o == null ? r.asked + 1 : r.asked);

    Widget body;
    if (r == null) {
      body = const Center(child: CircularProgressIndicator());
    } else if (r.questions.isEmpty) {
      body = const Center(
        key: ValueKey('quiz-none'),
        child: Padding(padding: EdgeInsets.all(32), child: Text('No questions yet. The food list could not be loaded.', textAlign: TextAlign.center)),
      );
    } else if (showSummary) {
      body = _Summary(
        key: const ValueKey('quiz-summary'),
        right: r.correctCount,
        total: total,
        earned: _earned,
        onAgain: _newRound,
      );
    } else {
      body = _QuestionView(
        key: ValueKey('quiz-q-${q!.id}'),
        question: q,
        number: number,
        total: total,
        picked: _picked,
        outcome: o,
        flagged: _flagged.contains(q.id),
        onPick: _pick,
        onFlag: () => _flag(q),
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Quiz')),
      body: body,
      // Thumb zone; snack bars (after a flag) float above it.
      bottomNavigationBar: o == null || r == null
          ? null
          : SafeArea(
              minimum: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: FilledButton.icon(
                key: const ValueKey('quiz-next'),
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(60)),
                onPressed: _next,
                icon: Icon(r.done ? Icons.flag_circle : Icons.arrow_forward),
                label: Text(r.done ? 'See results' : 'Next', style: const TextStyle(fontSize: 18)),
              ),
            ),
    );
  }
}

class _QuestionView extends StatefulWidget {
  const _QuestionView({
    super.key,
    required this.question,
    required this.number,
    required this.total,
    required this.picked,
    required this.outcome,
    required this.flagged,
    required this.onPick,
    required this.onFlag,
  });
  final QuizQuestion question;
  final int number, total;
  final int? picked;
  final QuizOutcome? outcome;
  final bool flagged;
  final ValueChanged<int> onPick;
  final VoidCallback onFlag;

  @override
  State<_QuestionView> createState() => _QuestionViewState();
}

class _QuestionViewState extends State<_QuestionView> {
  final _scroll = ScrollController();

  @override
  void didUpdateWidget(_QuestionView old) {
    super.didUpdateWidget(old);
    // Just answered: bring the feedback and the flag button into view.
    if (old.outcome == null && widget.outcome != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        final end = _scroll.position.maxScrollExtent;
        final d = motion(context, const Duration(milliseconds: 300));
        d == Duration.zero ? _scroll.jumpTo(end) : _scroll.animateTo(end, duration: d, curve: Curves.easeOut);
      });
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final question = widget.question, picked = widget.picked, outcome = widget.outcome;
    final number = widget.number, total = widget.total, flagged = widget.flagged;
    final onPick = widget.onPick, onFlag = widget.onFlag;
    final q = question;
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final answered = outcome != null;
    final right = rightTone(context), wrong = wrongTone(context);
    final teluguPrompt = hasTeluguScript(q.prompt);

    Widget option(int i) {
      final o = q.options[i];
      final isRight = i == q.correctIndex;
      final isPicked = i == picked;
      ({Color fg, Color bg}) tone = (fg: cs.onSurface, bg: cs.surfaceContainerHigh);
      IconData? mark;
      if (answered && isRight) {
        tone = right;
        mark = Icons.check_circle;
      } else if (answered && isPicked) {
        tone = wrong;
        mark = Icons.cancel;
      }
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Material(
          color: tone.bg,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey('quiz-opt-$i'),
            onTap: answered ? null : () => onPick(i),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 64),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: NameLines(o.text, sub: o.sub, size: 19, color: tone.fg, align: TextAlign.start),
                    ),
                    if (mark != null) Icon(mark, color: tone.fg, size: 28),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    final o = outcome;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
          child: Text('Question $number of $total', key: const ValueKey('quiz-count'), style: t.titleSmall),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 6, 20, 4),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(value: (number - (answered ? 0 : 1)) / total, minHeight: 8),
          ),
        ),
        Expanded(
          child: ListView(
            controller: _scroll,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            children: [
              Card(
                margin: EdgeInsets.zero,
                color: cs.primaryContainer,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              quizKindLabel(q.kind),
                              style: t.titleSmall?.copyWith(color: cs.onPrimaryContainer, fontWeight: FontWeight.w700),
                            ),
                          ),
                          if (q.draftFact) const DraftBadge(key: ValueKey('quiz-draft'), text: 'draft fact'),
                        ],
                      ),
                      const SizedBox(height: 10),
                      if (teluguPrompt)
                        TeluguText(q.prompt, size: 42, align: TextAlign.center, color: cs.onPrimaryContainer)
                      else
                        Text(
                          q.prompt,
                          textAlign: TextAlign.center,
                          style: t.headlineMedium?.copyWith(fontWeight: FontWeight.w800, color: cs.onPrimaryContainer),
                        ),
                      if (q.promptSub.isNotEmpty)
                        Text(
                          q.promptSub,
                          style: TextStyle(fontSize: 18, fontStyle: FontStyle.italic, color: cs.onPrimaryContainer),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              for (var i = 0; i < q.options.length; i++) option(i),
              if (o != null) ...[
                const SizedBox(height: 8),
                Container(
                  key: const ValueKey('quiz-feedback'),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: (o.correct ? right : wrong).bg,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        o.correct
                            ? (o.gems.earned ? 'Right! +${o.gems.total} $gemName' : 'Right!')
                            : 'Not quite.',
                        style: t.titleLarge?.copyWith(
                          fontWeight: FontWeight.w800,
                          color: (o.correct ? right : wrong).fg,
                        ),
                      ),
                      if (!o.correct) ...[
                        const SizedBox(height: 4),
                        Text('The right answer:', style: t.bodyMedium?.copyWith(color: wrong.fg)),
                        NameLines(q.correct.text, sub: q.correct.sub, size: 20, color: wrong.fg, align: TextAlign.start),
                      ],
                      if (q.explanation.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          q.explanation,
                          style: t.bodyMedium?.copyWith(color: (o.correct ? right : wrong).fg, height: teluguLineHeight),
                        ),
                      ],
                    ],
                  ),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    key: const ValueKey('quiz-flag'),
                    style: TextButton.styleFrom(minimumSize: const Size(48, 52)),
                    onPressed: flagged ? null : onFlag,
                    icon: Icon(flagged ? Icons.flag : Icons.outlined_flag),
                    label: Text(flagged ? 'Flagged, thank you' : 'Doubt this? Flag it'),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _Summary extends StatefulWidget {
  const _Summary({super.key, required this.right, required this.total, required this.earned, required this.onAgain});
  final int right, total, earned;
  final VoidCallback onAgain;

  @override
  State<_Summary> createState() => _SummaryState();
}

class _SummaryState extends State<_Summary> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 2400));
  late final List<ConfettiBit> _bits = _makeBits(28);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    // Light confetti only for a good round; none with reduced motion.
    if (!still && widget.right * 2 >= widget.total && !_c.isAnimating && _c.value == 0) _c.forward();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final tone = gemTone(context);
    final perfect = widget.right == widget.total;
    return Stack(
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: AnimatedBuilder(
              animation: _c,
              builder: (context, _) => CustomPaint(painter: ConfettiPainter(_bits, _c.value)),
            ),
          ),
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(perfect ? Icons.emoji_events : Icons.school, size: 72, color: cs.primary),
                      const SizedBox(height: 12),
                      Text(
                        '${widget.right} of ${widget.total} right',
                        key: const ValueKey('quiz-score'),
                        style: t.headlineMedium?.copyWith(fontWeight: FontWeight.w900),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        perfect
                            ? 'Perfect round!'
                            : widget.right * 2 >= widget.total
                            ? 'Nice work.'
                            : 'Every round teaches a few more names.',
                        style: t.titleMedium,
                      ),
                      const SizedBox(height: 20),
                      Container(
                        key: const ValueKey('quiz-earned'),
                        padding: const EdgeInsets.fromLTRB(16, 12, 20, 12),
                        decoration: BoxDecoration(color: tone.bg, borderRadius: BorderRadius.circular(24)),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const GemStone(size: 36),
                            const SizedBox(width: 10),
                            Text(
                              '+${widget.earned} $gemName',
                              style: TextStyle(fontSize: 26, fontWeight: FontWeight.w900, color: tone.fg),
                            ),
                          ],
                        ),
                      ),
                      if (widget.earned == 0 && widget.right > 0)
                        Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: Text(
                            'No $gemName this time: each question pays once a day, up to ${GemConfig.foodQuizMaxPerDay} a day.',
                            textAlign: TextAlign.center,
                            style: t.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            SafeArea(
              top: false,
              minimum: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FilledButton.icon(
                    key: const ValueKey('quiz-again'),
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(60)),
                    onPressed: widget.onAgain,
                    icon: const Icon(Icons.replay),
                    label: const Text('Play again', style: TextStyle(fontSize: 18)),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton(
                    key: const ValueKey('quiz-done'),
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    onPressed: () => Navigator.of(context).maybePop(),
                    child: const Text('Done', style: TextStyle(fontSize: 16)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

const _bitColors = [Color(0xFFFFC1DA), Color(0xFFF48FB1), Color(0xFFFFD54F), Color(0xFF80D8FF), Color(0xFF69F0AE)];

List<ConfettiBit> _makeBits(int n) {
  final r = math.Random(11);
  return [
    for (var i = 0; i < n; i++)
      ConfettiBit(
        r.nextDouble(),
        r.nextDouble() * 0.3,
        0.6 + r.nextDouble() * 0.5,
        (r.nextDouble() - 0.5) * 0.1,
        (r.nextDouble() - 0.5) * 10,
        5 + r.nextDouble() * 4,
        _bitColors[i % _bitColors.length],
        r.nextDouble() * math.pi * 2,
      ),
  ];
}
