/// Gamification UI on the Progress tab (ADDENDUM K): header (level ring, XP
/// bar, streak flame, weekly goal ring), daily quests, achievements, XP
/// history and the "New record" toast. Everything hides when disabled.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../food_model.dart';
import '../haptics.dart';
import '../theme.dart';
import '../workout_db.dart';
import '../workout_model.dart' show localDate, trimNum;
import 'game_engine.dart';
import 'game_service.dart';

const tierColors = {
  'bronze': Color(0xFFC07A3A),
  'silver': Color(0xFF8E9AAF),
  'gold': Color(0xFFE0A800),
};

const _icons = <String, IconData>{
  'directions_run': Icons.directions_run,
  'fitness_center': Icons.fitness_center,
  'local_fire_department': Icons.local_fire_department,
  'schedule': Icons.schedule,
  'emoji_events': Icons.emoji_events,
  'scale': Icons.scale,
  'route': Icons.route,
  'self_improvement': Icons.self_improvement,
  'photo_camera': Icons.photo_camera,
  'monitor_weight': Icons.monitor_weight,
  'restaurant': Icons.restaurant,
  'qr_code_scanner': Icons.qr_code_scanner,
  'wb_twilight': Icons.wb_twilight,
  'bedtime': Icons.bedtime,
  'flag': Icons.flag,
  'military_tech': Icons.military_tech,
};

IconData badgeIcon(String name) => _icons[name] ?? Icons.star;

String _int(int n) {
  final s = n.abs().toString();
  final b = StringBuffer(n < 0 ? '-' : '');
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return b.toString();
}

String formatXp(int xp) => '${_int(xp)} XP';

/// "3 / 5", "2.4 / 10 h", "3.2 / 10 t" for a badge's progress.
String badgeProgressText(BadgeStatus b) {
  final m = badgeMetric[b.def.id];
  String n(double v) => trimNum(v, 1);
  return switch (m) {
    'volumeKg' => '${n(b.current / 1000)} / ${n(b.target / 1000)} t',
    'hours' => '${n(b.current)} / ${n(b.target)} h',
    'bestWorkoutKm' || 'totalKm' => '${n(b.current)} / ${n(b.target)} km',
    'longestHoldS' => '${b.current.round()} / ${b.target.round()} s',
    'holdMinutes' => '${b.current.floor()} / ${b.target.round()} min',
    _ => '${b.current.floor()} / ${b.target.round()}',
  };
}

// ---------------------------------------------------------------- rings

class _RingPainter extends CustomPainter {
  _RingPainter(this.value, this.track, this.color, this.stroke);
  final double value;
  final Color track, color;
  final double stroke;

  @override
  void paint(Canvas canvas, Size size) {
    final r = (math.min(size.width, size.height) - stroke) / 2;
    final c = size.center(Offset.zero);
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(c, r, p..color = track);
    final v = value.clamp(0.0, 1.0);
    if (v > 0) {
      canvas.drawArc(
        Rect.fromCircle(center: c, radius: r),
        -math.pi / 2,
        2 * math.pi * v,
        false,
        p..color = color,
      );
    }
  }

  @override
  bool shouldRepaint(_RingPainter o) =>
      o.value != value || o.color != color || o.track != track || o.stroke != stroke;
}

/// A progress ring around [child], animated to [value].
class ProgressRing extends StatelessWidget {
  const ProgressRing({
    super.key,
    required this.value,
    required this.child,
    this.size = 72,
    this.stroke = 7,
    this.color = Colors.white,
    this.track = Colors.white24,
  });
  final double value, size, stroke;
  final Widget child;
  final Color color, track;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: TweenAnimationBuilder<double>(
      tween: Tween(end: value),
      duration: const Duration(milliseconds: 700),
      curve: Curves.easeOutCubic,
      builder: (context, v, child) => CustomPaint(
        painter: _RingPainter(v, track, color, stroke),
        child: Center(child: child),
      ),
      child: child,
    ),
  );
}

// ---------------------------------------------------------------- header

/// Level ring + XP bar, streak flame, weekly goal ring.
class GameHeader extends StatelessWidget {
  const GameHeader({super.key, required this.state, this.onTap});
  final GameState state;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final s = state;
    final days = s.streakCurrent == 1 ? '1 day' : '${s.streakCurrent} days';
    return GradientCard(
      key: const ValueKey('game-header'),
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              ProgressRing(
                key: const ValueKey('game-level'),
                value: s.levelProgress,
                size: 76,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('LEVEL', style: TextStyle(fontSize: 10, letterSpacing: 1)),
                    Text(
                      '${s.level}',
                      style: const TextStyle(
                        fontSize: 26,
                        height: 1.1,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Level ${s.level}',
                      style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 6),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: TweenAnimationBuilder<double>(
                        tween: Tween(end: s.levelProgress),
                        duration: const Duration(milliseconds: 700),
                        curve: Curves.easeOutCubic,
                        builder: (context, v, _) => LinearProgressIndicator(
                          value: v,
                          minHeight: 10,
                          color: Colors.white,
                          backgroundColor: Colors.white24,
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${_int(s.xpIntoLevel)} / ${_int(s.xpForNextLevel)} XP',
                      key: const ValueKey('game-xp'),
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      'Total ${formatXp(s.totalXp)}',
                      style: const TextStyle(fontSize: 12, color: Colors.white70),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: Row(
                  key: const ValueKey('game-streak'),
                  children: [
                    Icon(
                      s.flameAlive ? Icons.local_fire_department : Icons.local_fire_department_outlined,
                      size: 34,
                      color: s.flameAlive ? const Color(0xFFFFB74D) : Colors.white54,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            days,
                            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                          ),
                          const Text('streak', style: TextStyle(color: Colors.white70)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Row(
                  key: const ValueKey('game-week'),
                  children: [
                    ProgressRing(
                      value: s.week.target == 0 ? 0 : s.week.done / s.week.target,
                      size: 44,
                      stroke: 5,
                      color: s.week.complete ? const Color(0xFF69F0AE) : Colors.white,
                      child: s.week.complete
                          ? const Icon(Icons.check, size: 20)
                          : const Icon(Icons.flag, size: 18),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${s.week.done}/${s.week.target} this week',
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                          ),
                          Text(
                            s.week.complete
                                ? 'Goal reached'
                                : s.week.daysLeft == 1
                                ? 'last day'
                                : '${s.week.daysLeft} days left',
                            style: const TextStyle(color: Colors.white70),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- quests

class DailyQuestsCard extends StatelessWidget {
  const DailyQuestsCard({super.key, required this.quests});
  final List<Quest> quests;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final done = quests.where((q) => q.done).length;
    final all = quests.isNotEmpty && done == quests.length;
    return Card(
      key: const ValueKey('game-quests'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.task_alt, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(child: Text('Daily quests', style: t.titleMedium)),
                Text('$done/${quests.length}', style: t.titleMedium),
              ],
            ),
            for (final q in quests)
              Padding(
                key: ValueKey('quest-${q.id}'),
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    Icon(
                      q.done ? Icons.check_circle : Icons.radio_button_unchecked,
                      color: q.done ? scheme.primary : scheme.outline,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        q.title,
                        style: q.done
                            ? TextStyle(
                                color: scheme.onSurfaceVariant,
                                decoration: TextDecoration.lineThrough,
                              )
                            : null,
                      ),
                    ),
                    Text(
                      '+${q.xp} XP',
                      style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
              ),
            Text(
              all
                  ? 'All done today: +${GameConfig.questAllBonusXp} bonus XP'
                  : 'All ${quests.length}: +${GameConfig.questAllBonusXp} bonus XP. New quests tomorrow.',
              style: t.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- achievements

class BadgeTile extends StatelessWidget {
  const BadgeTile({super.key, required this.badge, this.onTap});
  final BadgeStatus badge;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final b = badge;
    final color = tierColors[b.def.tier] ?? scheme.primary;
    return InkWell(
      key: ValueKey('badge-${b.def.id}'),
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: b.unlocked ? brandGradient : null,
                color: b.unlocked ? null : scheme.surfaceContainerHighest,
                border: Border.all(color: b.unlocked ? color : scheme.outlineVariant, width: 3),
              ),
              child: Icon(
                b.unlocked ? badgeIcon(b.def.icon) : Icons.lock_outline,
                color: b.unlocked ? Colors.white : scheme.outline,
                semanticLabel: b.unlocked ? 'unlocked' : 'locked',
              ),
            ),
            const SizedBox(height: 6),
            Text(
              b.def.title,
              maxLines: 2,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: b.unlocked ? null : scheme.outline,
              ),
            ),
            if (!b.unlocked) ...[
              const SizedBox(height: 4),
              ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: LinearProgressIndicator(
                  value: b.progress,
                  minHeight: 5,
                  color: scheme.outline,
                  backgroundColor: scheme.surfaceContainerHighest,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

String _date(DateTime d) => localDate(d.toLocal());

Future<void> showBadgeDetails(BuildContext context, BadgeStatus b) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  builder: (context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final color = tierColors[b.def.tier] ?? scheme.primary;
    return SafeArea(
      minimum: const EdgeInsets.fromLTRB(24, 0, 24, 16),
      child: Column(
        key: const ValueKey('badge-details'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 96,
              height: 96,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: b.unlocked ? brandGradient : null,
                color: b.unlocked ? null : scheme.surfaceContainerHighest,
                border: Border.all(color: b.unlocked ? color : scheme.outlineVariant, width: 4),
              ),
              child: Icon(
                badgeIcon(b.def.icon),
                size: 48,
                color: b.unlocked ? Colors.white : scheme.outline,
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text(b.def.title, textAlign: TextAlign.center, style: t.headlineSmall),
          Text(
            '${b.def.tier[0].toUpperCase()}${b.def.tier.substring(1)}',
            textAlign: TextAlign.center,
            style: TextStyle(color: color, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Text(b.def.description, textAlign: TextAlign.center, style: t.bodyLarge),
          const SizedBox(height: 12),
          if (b.unlocked)
            Text(
              'Unlocked on ${_date(b.unlockedAt!)}',
              textAlign: TextAlign.center,
              style: t.titleMedium?.copyWith(color: scheme.primary),
            )
          else ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(5),
              child: LinearProgressIndicator(value: b.progress, minHeight: 10),
            ),
            const SizedBox(height: 6),
            Text(badgeProgressText(b), textAlign: TextAlign.center, style: t.titleMedium),
          ],
          const SizedBox(height: 16),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  },
);

/// Grid of every badge; locked ones greyed with their progress. Loads the
/// state itself when [state] is null.
class AchievementsScreen extends StatefulWidget {
  const AchievementsScreen({super.key, this.state});
  final GameState? state;

  @override
  State<AchievementsScreen> createState() => _AchievementsScreenState();
}

class _AchievementsScreenState extends State<AchievementsScreen> {
  late GameState? _state = widget.state;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    if (_state == null) {
      _loading = true;
      Game.instance.current().then((s) {
        if (mounted) {
          setState(() {
            _state = s;
            _loading = false;
          });
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = _state;
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Achievements')),
      body: s == null
          ? Center(
              child: _loading
                  ? const CircularProgressIndicator()
                  : const Text('Nothing to show yet.'),
            )
          : CustomScrollView(
              slivers: [
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
                    child: Text(
                      '${s.unlockedBadges.length} of ${s.badges.length} unlocked',
                      key: const ValueKey('badges-count'),
                      style: t.titleMedium,
                    ),
                  ),
                ),
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                  sliver: SliverGrid.builder(
                    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 120,
                      mainAxisExtent: 128,
                    ),
                    itemCount: s.badges.length,
                    itemBuilder: (context, i) => BadgeTile(
                      badge: s.badges[i],
                      onTap: () => showBadgeDetails(context, s.badges[i]),
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

// ---------------------------------------------------------------- XP history

class XpEventTile extends StatelessWidget {
  const XpEventTile(this.e, {super.key, this.showDate = false});
  final XpEvent e;
  final bool showDate;

  static IconData icon(String source) => switch (source) {
    xpSourceWorkout => Icons.fitness_center,
    xpSourceExercises => Icons.check_circle_outline,
    xpSourceCheckin => Icons.photo_camera_outlined,
    xpSourcePr => Icons.emoji_events,
    xpSourceStreak => Icons.local_fire_department,
    xpSourceDiet => Icons.restaurant,
    xpSourceGoal => Icons.flag,
    xpSourceQuest || xpSourceQuestBonus => Icons.task_alt,
    _ => Icons.star,
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      dense: true,
      leading: Icon(icon(e.source), color: scheme.primary),
      title: Text(e.label),
      subtitle: showDate ? Text(_date(e.date)) : null,
      trailing: Text(
        '+${e.xp} XP',
        style: TextStyle(fontWeight: FontWeight.bold, color: scheme.primary),
      ),
    );
  }
}

/// The full ledger, newest first, grouped by day.
class XpHistoryScreen extends StatelessWidget {
  const XpHistoryScreen({super.key, required this.events});
  final List<XpEvent> events;

  @override
  Widget build(BuildContext context) {
    // Rows: a String = day header, an XpEvent = entry.
    final rows = <Object>[];
    final perDay = <String, int>{};
    String? last;
    for (final e in events) {
      final d = _date(e.date);
      perDay[d] = (perDay[d] ?? 0) + e.xp;
      if (d != last) rows.add(d);
      rows.add(e);
      last = d;
    }
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('XP history')),
      body: events.isEmpty
          ? const Center(child: Text('No XP yet. Finish a workout to earn some.'))
          : ListView.builder(
              padding: const EdgeInsets.only(bottom: 24),
              itemCount: rows.length,
              itemBuilder: (context, i) {
                final r = rows[i];
                if (r is String) {
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                    child: Row(
                      children: [
                        Expanded(child: Text(r, style: t.titleSmall)),
                        Text('+${perDay[r]} XP', style: t.titleSmall),
                      ],
                    ),
                  );
                }
                return XpEventTile(r as XpEvent);
              },
            ),
    );
  }
}

// ---------------------------------------------------------------- section

/// Everything game-related on the Progress tab; empty when disabled or when
/// there is no data source. Recomputes only when data/settings change.
class GameSection extends StatefulWidget {
  const GameSection({super.key, this.loader});

  /// Defaults to the cached [Game.current].
  final Future<GameState?> Function()? loader;

  @override
  State<GameSection> createState() => _GameSectionState();
}

class _GameSectionState extends State<GameSection> {
  GameState? _state;
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    WorkoutDb.instance.changes.addListener(_load);
    FoodDb.instance.changes.addListener(_load);
    Game.instance.prefs.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    WorkoutDb.instance.changes.removeListener(_load);
    FoodDb.instance.changes.removeListener(_load);
    Game.instance.prefs.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final gen = ++_gen;
    GameState? s;
    try {
      s = await (widget.loader ?? Game.instance.current)();
    } catch (_) {
      s = null;
    }
    if (mounted && gen == _gen) setState(() => _state = s);
  }

  void _push(Widget page) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));

  @override
  Widget build(BuildContext context) {
    final s = _state;
    if (s == null || !Game.instance.enabled) return const SizedBox.shrink();
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final recent = s.xpEvents.take(5).toList();
    Widget pad(Widget w) => Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 4), child: w);
    return Column(
      key: const ValueKey('game-section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        pad(GameHeader(state: s, onTap: () => _push(AchievementsScreen(state: s)))),
        pad(DailyQuestsCard(quests: s.quests)),
        pad(
          Card(
            margin: EdgeInsets.zero,
            child: Column(
              children: [
                ListTile(
                  key: const ValueKey('open-achievements'),
                  minTileHeight: 56,
                  leading: Icon(Icons.military_tech, color: scheme.primary),
                  title: const Text('Achievements'),
                  subtitle: Text('${s.unlockedBadges.length} of ${s.badges.length} unlocked'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _push(AchievementsScreen(state: s)),
                ),
                const Divider(height: 1),
                ListTile(
                  key: const ValueKey('open-xp-history'),
                  minTileHeight: 56,
                  leading: Icon(Icons.history, color: scheme.primary),
                  title: const Text('XP history'),
                  subtitle: Text('Total ${formatXp(s.totalXp)}'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _push(XpHistoryScreen(events: s.xpEvents)),
                ),
                if (recent.isNotEmpty) ...[
                  const Divider(height: 1),
                  for (final e in recent) XpEventTile(e, showDate: true),
                ] else
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text('Finish a workout to earn your first XP.', style: t.bodySmall),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- record toast

/// A small banner at the top ("New record: Bench 62.5kg"); auto-hides.
/// Does nothing while gamification is off.
void showRecordToast(BuildContext context, List<String> labels) {
  if (labels.isEmpty || !Game.instance.enabled) return;
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => RecordToast(
      labels: labels,
      onDone: () {
        if (entry.mounted) entry.remove();
      },
    ),
  );
  overlay.insert(entry);
  Haptics.play(HapticEvent.celebration); // not on the allow-list: silent
}

class RecordToast extends StatefulWidget {
  const RecordToast({super.key, required this.labels, required this.onDone});
  final List<String> labels;
  final VoidCallback onDone;

  static const duration = Duration(milliseconds: 3200);

  @override
  State<RecordToast> createState() => _RecordToastState();
}

class _RecordToastState extends State<RecordToast> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: RecordToast.duration)
    ..addStatusListener((s) {
      if (s == AnimationStatus.completed) widget.onDone();
    })
    ..forward();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top + 8;
    return Positioned(
      top: top,
      left: 16,
      right: 16,
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, child) {
          final v = _c.value;
          final inT = Curves.easeOutBack.transform((v / 0.12).clamp(0.0, 1.0));
          final out = v < 0.85 ? 1.0 : 1 - (v - 0.85) / 0.15;
          return Opacity(
            opacity: out.clamp(0.0, 1.0),
            child: Transform.translate(offset: Offset(0, -80 * (1 - inT)), child: child),
          );
        },
        child: GestureDetector(
          onTap: widget.onDone,
          child: Material(
            key: const ValueKey('record-toast'),
            elevation: 6,
            borderRadius: BorderRadius.circular(16),
            clipBehavior: Clip.antiAlias,
            child: Ink(
              decoration: const BoxDecoration(gradient: brandGradient),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  const Icon(Icons.emoji_events, color: Color(0xFFFFD54F), size: 30),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final l in widget.labels)
                          Text(
                            l,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                      ],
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
}
