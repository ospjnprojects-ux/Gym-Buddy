/// The slim strip on top of Today and Progress: the streak flame and the
/// weekly goal ring (reuses the game widgets' [ProgressRing]). No XP, level
/// or quests (ADDENDUM M).
library;

import 'package:flutter/material.dart';

import '../db.dart' show Scope;
import '../food_model.dart';
import '../game/game_engine.dart' show GameState;
import '../game/game_service.dart';
import '../game/game_widgets.dart' show ProgressRing;
import '../gems/gem_store.dart' show Gems;
import '../gems/gem_widgets.dart' show GemStripItem;
import '../workout_db.dart';

class GameStrip extends StatelessWidget {
  const GameStrip({super.key, required this.state, this.onTap, this.showGems = true, this.gems});
  final GameState state;
  final VoidCallback? onTap;

  /// 0.17.0 (G1-A): the rubies balance (pink stone) as the third part; the
  /// only place it shows (the chip at the top is gone). Tap = Rubies screen.
  final bool showGems;
  final Gems? gems;

  @override
  Widget build(BuildContext context) {
    final s = state;
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final flame = s.flameAlive ? const Color(0xFFFF8A00) : scheme.outline;
    final bold = t.titleMedium?.copyWith(fontWeight: FontWeight.w800, height: 1.1);
    final small = t.labelSmall?.copyWith(color: scheme.onSurfaceVariant, height: 1.1);
    final week = s.week;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
      child: Material(
        key: const ValueKey('game-strip'),
        color: dark ? scheme.surfaceContainerHigh : scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: onTap,
          child: Padding(
            // With the rubies part (a 48 dp tap target) the strip keeps its
            // height: 2 + 48 + 2 = 8 + 36 + 8.
            padding: showGems ? const EdgeInsets.fromLTRB(8, 2, 8, 2) : const EdgeInsets.fromLTRB(12, 8, 12, 8),
            child: Row(
              children: [
                // Streak.
                Expanded(
                  child: Semantics(
                    label: '${s.streakCurrent} day streak',
                    excludeSemantics: true,
                    child: Row(
                      key: const ValueKey('strip-streak'),
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          s.flameAlive
                              ? Icons.local_fire_department
                              : Icons.local_fire_department_outlined,
                          color: flame,
                          size: 28,
                        ),
                        const SizedBox(width: 4),
                        // Narrow phones with large text: the caption gives way.
                        Flexible(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text('${s.streakCurrent}', style: bold, maxLines: 1, overflow: TextOverflow.ellipsis),
                              Text('day streak', style: small, maxLines: 1, overflow: TextOverflow.ellipsis),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                _divider(scheme),
                // Weekly goal.
                Expanded(
                  child: Semantics(
                    label: '${week.done} of ${week.target} workouts this week',
                    excludeSemantics: true,
                    child: Row(
                      key: const ValueKey('strip-week'),
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        ProgressRing(
                          value: week.target == 0 ? 0 : week.done / week.target,
                          size: 36,
                          stroke: 4,
                          color: week.complete ? const Color(0xFF1D9E75) : scheme.tertiary,
                          track: scheme.tertiary.withValues(alpha: 0.15),
                          child: week.complete
                              ? const Icon(Icons.check, size: 18, color: Color(0xFF1D9E75))
                              : Text('${week.done}', style: bold?.copyWith(fontSize: 15)),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text('${week.done}/${week.target}', style: bold, maxLines: 1, overflow: TextOverflow.ellipsis),
                              Text('this week', style: small, maxLines: 1, overflow: TextOverflow.ellipsis),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (showGems) ...[
                  _divider(scheme),
                  Expanded(child: GemStripItem(gems: gems, bold: bold, small: small)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _divider(ColorScheme scheme) => Container(
    width: 1,
    height: 28,
    margin: EdgeInsets.symmetric(horizontal: showGems ? 6 : 10),
    color: scheme.outlineVariant,
  );
}

/// [GameStrip] for the Progress header: loads the streak and the weekly goal
/// and follows workout/food/goal changes. Empty until (or unless) available.
class StreakWeekHeader extends StatefulWidget {
  const StreakWeekHeader({super.key, this.loader});

  /// Defaults to the cached [Game.current].
  final Future<GameState?> Function()? loader;

  @override
  State<StreakWeekHeader> createState() => _StreakWeekHeaderState();
}

class _StreakWeekHeaderState extends State<StreakWeekHeader> {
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

  @override
  Widget build(BuildContext context) {
    final s = _state;
    if (s == null) return const SizedBox.shrink();
    return KeyedSubtree(key: ValueKey('streak-week-${Scope.uid}'), child: GameStrip(state: s));
  }
}
