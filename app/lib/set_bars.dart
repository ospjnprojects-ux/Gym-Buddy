import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';

import 'drag_delete.dart';
import 'haptics.dart';
import 'set_bars_feel.dart';
import 'set_follow.dart';
import 'theme.dart';
import 'units.dart';
import 'weight_steps.dart';
import 'workout_model.dart';

/// App-wide weight unit. Data is ALWAYS stored in kg; this only affects display and input.
enum WeightUnit { kg, lb }

const double kgPerLb = 0.45359237;

/// How a piece of equipment lets the weight change (from the Machine definition, see ADDENDUM O).
class WeightRules {
  const WeightRules({this.stepKg = 2.5, this.minKg, this.maxKg, this.customKg});

  /// Increment per swipe step, in kg (some stacks go up by 4, others 2.5, 5 ...).
  final double stepKg;
  final double? minKg;
  final double? maxKg;

  /// Optional explicit list of selectable weights (kg) for stacks with uneven increments;
  /// when present the bar steps through this list instead of using [stepKg].
  final List<double>? customKg;
}

enum SetBarMode { weight, reps }

/// How long a removed set can be brought back (inline Undo bar).
const setBarsUndoWindow = Duration(seconds: 5);

/// THE SETS EDITOR (ADDENDUM O, UI-B). Each set is a VERTICAL BAR; the bars
/// stand side by side in one horizontally scrolling row (rigid, snapping, see
/// lib/set_bars_feel.dart). A Weight / Reps radio above chooses what the bars
/// show and edit:
///  * swipe UP / DOWN on a bar = one step per [setBarStepPx] (weight steps from
///    [rules] via nextWeight: grid, custom list, min / max; reps by 1, min 0);
///    a flick rolls a few more steps ([flingExtraSteps]); each step plays the
///    HEAVY `setStep` haptic, selecting another bar plays `setMove`;
///  * tap a bar = select it; tap the selected bar = type an exact value;
///  * the trailing '+' bar adds a set copying the last one;
///  * hold a bar and drag it up onto the bin over the header = remove it
///    (never the last set), with an inline Undo;
///  * Ramp / Drop (each following set one step above / below the previous)
///    and 'Same as previous' act on the selected set and the current value.
///  * SET FOLLOW (ADDENDUM W): a value changed by drag or by typing is MANUAL
///    (a small dot by its label) and the later sets that were not set by
///    hand take it; earlier sets never move.
///
/// [sets] is never modified: every change reports a fresh list of fresh
/// [SetEntry] objects through [onChanged] (store it and pass it back). A
/// different list passed in later (other values) replaces the editor's sets.
class SetBarsEditor extends StatefulWidget {
  const SetBarsEditor({
    super.key,
    required this.sets,
    required this.onChanged,
    this.rules = const WeightRules(),
    this.unit = WeightUnit.kg,
    this.initialMode = SetBarMode.weight,
    this.onModeChanged,
  });

  final List<SetEntry> sets;
  final ValueChanged<List<SetEntry>> onChanged;
  final WeightRules rules;
  final WeightUnit unit;
  final SetBarMode initialMode;

  /// Optional: told when the Weight / Reps radio changes.
  final ValueChanged<SetBarMode>? onModeChanged;

  @override
  State<SetBarsEditor> createState() => SetBarsEditorState();
}

/// Public for tests (selection, mode, scroll controller).
class SetBarsEditorState extends State<SetBarsEditor> {
  static const headerHeight = 56.0;

  late List<SetEntry> _sets;
  late SetBarMode _mode;
  int _sel = 0;
  final scrollController = ScrollController();

  double _acc = 0;
  Timer? _roll;
  ({SetEntry set, int index})? _removed;
  Timer? _undoTimer;

  /// Edge (-1 start, 1 end, 0 middle) a USER scroll started at; null = none.
  int? _scrollFrom;

  int get selected => _sel;
  SetBarMode get mode => _mode;
  List<SetEntry> get sets => List.unmodifiable(_sets);

  @override
  void initState() {
    super.initState();
    _mode = widget.initialMode;
    _sets = _copyIn(widget.sets);
    if (widget.sets.isEmpty) {
      // Minimum one set: report the default set once the frame is built.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _emit();
      });
    }
  }

  @override
  void didUpdateWidget(SetBarsEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_sameValues(widget.sets, _sets)) {
      _stopRoll();
      _sets = _copyIn(widget.sets);
      _sel = _sel.clamp(0, _sets.length - 1);
      _clearUndo();
      if (widget.sets.isEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _emit();
        });
      }
    }
  }

  @override
  void dispose() {
    _roll?.cancel();
    _undoTimer?.cancel();
    scrollController.dispose();
    super.dispose();
  }

  static List<SetEntry> _copyIn(List<SetEntry> src) {
    final l = [for (final s in src.take(maxSets)) s.copy()];
    if (l.isEmpty) l.add(SetEntry());
    return l;
  }

  static bool _sameValues(List<SetEntry> a, List<SetEntry> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].reps != b[i].reps ||
          a[i].weightKg != b[i].weightKg ||
          a[i].repsManual != b[i].repsManual ||
          a[i].weightManual != b[i].weightManual) {
        return false;
      }
    }
    return true;
  }

  void _emit() => widget.onChanged([for (final s in _sets) s.copy()]);

  // ------------------------------------------------------------- values

  void select(int i) {
    if (i < 0 || i >= _sets.length || i == _sel) return;
    setState(() => _sel = i);
    Haptics.play(HapticEvent.setMove);
  }

  /// One step of [mode]'s value on set [i]; true when it changed (then it
  /// reports and plays the step haptic). At a limit nothing happens. The set
  /// becomes MANUAL for that value and the later sets that were not set by
  /// hand follow it (set_follow.dart); earlier sets never move.
  bool step(int i, int dir, [SetBarMode? mode]) {
    if (i < 0 || i >= _sets.length || dir == 0) return false;
    final s = _sets[i];
    final m = mode ?? _mode;
    if (m == SetBarMode.weight) {
      final n = nextWeight(s.weightKg, widget.rules, dir);
      if (n == s.weightKg) return false;
      setState(() {
        s.weightKg = n;
        applyFollow(_sets, i, SetField.weight);
      });
    } else {
      final n = nextReps(s.reps, dir);
      if (n == s.reps) return false;
      setState(() {
        s.reps = n;
        applyFollow(_sets, i, SetField.reps);
      });
    }
    _emit();
    Haptics.play(HapticEvent.setStep);
    return true;
  }

  void _stopRoll() {
    _roll?.cancel();
    _roll = null;
  }

  void _dragStart(int i) {
    _stopRoll();
    _acc = 0;
    select(i);
  }

  void _dragUpdate(int i, double dy) {
    _acc -= dy; // up = more
    while (_acc.abs() >= setBarStepPx) {
      final dir = _acc > 0 ? 1 : -1;
      _acc -= dir * setBarStepPx;
      step(i, dir);
    }
  }

  void _dragEnd(int i, double velocity) {
    _acc = 0;
    var left = flingExtraSteps(velocity);
    if (left == 0) return;
    final dir = velocity < 0 ? 1 : -1; // primary velocity: down is positive
    _roll = Timer.periodic(const Duration(milliseconds: flingStepMs), (t) {
      if (!mounted || left <= 0 || !step(i, dir)) {
        _stopRoll();
        return;
      }
      left--;
    });
  }

  // ------------------------------------------------------- sets: add / remove

  bool get _canAdd => _sets.length < maxSets;

  void addSet() {
    if (!_canAdd) return;
    // A copy of the last values: not done, not manual (it follows).
    setState(() => _sets.add(SetEntry(reps: _sets.last.reps, weightKg: _sets.last.weightKg)));
    _emit();
    select(_sets.length - 1);
    _reveal(_sets.length); // the new bar and the '+' bar after it
  }

  void _remove(SetEntry s) {
    final i = _sets.indexOf(s);
    if (i < 0 || _sets.length <= 1) return;
    _stopRoll();
    setState(() {
      _sets.removeAt(i);
      _removed = (set: s, index: i);
      if (_sel > i || _sel >= _sets.length) _sel = math.max(0, _sel - 1);
    });
    _emit();
    _undoTimer?.cancel();
    _undoTimer = Timer(setBarsUndoWindow, () {
      if (mounted) setState(_clearUndo);
    });
  }

  void undo() {
    final r = _removed;
    if (r == null) return;
    setState(() {
      if (restoreSet(_sets, r.set, r.index)) _sel = _sets.indexOf(r.set);
      _clearUndo();
    });
    _emit();
    _reveal(_sel);
  }

  void _clearUndo() {
    _undoTimer?.cancel();
    _undoTimer = null;
    _removed = null;
  }

  // -------------------------------------------------------------- actions

  /// Each set after the selected one = the previous set one step up (+1) or
  /// down (-1), in the current mode; those sets become manual. A button: silent.
  void ramp(int dir) {
    if (_sel >= _sets.length - 1) return;
    setState(() {
      for (var j = _sel + 1; j < _sets.length; j++) {
        final prev = _sets[j - 1];
        if (_mode == SetBarMode.weight) {
          _sets[j]
            ..weightKg = nextWeight(prev.weightKg, widget.rules, dir)
            ..weightManual = true;
        } else {
          _sets[j]
            ..reps = nextReps(prev.reps, dir)
            ..repsManual = true;
        }
      }
    });
    _emit();
  }

  /// The selected set takes the previous set's weight and reps and follows
  /// it again (not manual); the later sets that follow it move along.
  void sameAsPrevious() {
    if (_sel == 0) return;
    final p = _sets[_sel - 1], s = _sets[_sel];
    setState(() {
      s
        ..reps = p.reps
        ..weightKg = p.weightKg
        ..repsManual = false
        ..weightManual = false;
      for (final f in SetField.values) {
        final manual = f == SetField.reps ? (SetEntry x) => x.repsManual : (SetEntry x) => x.weightManual;
        for (var j = _sel + 1; j < _sets.length && !manual(_sets[j]); j++) {
          if (f == SetField.reps) {
            _sets[j].reps = s.reps;
          } else {
            _sets[j].weightKg = s.weightKg;
          }
        }
      }
    });
    _emit();
  }

  Future<void> _typeValue(int i) async {
    final s = _sets[i];
    final weight = _mode == SetBarMode.weight;
    final unit = widget.unit;
    final text = await showDialog<String>(
      context: context,
      builder: (_) => _NumberDialog(
        title: weight ? 'Set ${i + 1} weight (${unitLabel(unit)})' : 'Set ${i + 1} reps',
        initial: weight ? (s.weightKg == null ? '' : weightNumber(s.weightKg!, unit)) : '${s.reps}',
        decimal: weight,
        hint: weight ? 'Empty = no weight' : null,
      ),
    );
    if (text == null || !mounted || !_sets.contains(s)) return;
    final t = text.trim();
    if (weight) {
      final kg = t.isEmpty ? null : parseWeightKg(t, unit);
      if (t.isNotEmpty && kg == null) return;
      setState(() {
        s.weightKg = snapWeight(kg, widget.rules);
        applyFollow(_sets, _sets.indexOf(s), SetField.weight);
      });
    } else {
      final r = int.tryParse(t);
      if (r == null) return;
      setState(() {
        s.reps = r.clamp(0, 9999);
        applyFollow(_sets, _sets.indexOf(s), SetField.reps);
      });
    }
    _emit();
  }

  // ------------------------------------------------------------ scrolling

  double _barWidth(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(barBaseWidth).clamp(barBaseWidth, barMaxWidth);

  /// Scrolls item [i] (a bar, or the '+' bar at index length) fully into view.
  void _reveal(int i) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !scrollController.hasClients) return;
      final p = scrollController.position;
      final ext = _barWidth(context) + barGap;
      final left = _rowPad + i * ext, right = left + ext;
      double? to;
      if (left < p.pixels) {
        to = left - _rowPad;
      } else if (right > p.pixels + p.viewportDimension) {
        to = right - p.viewportDimension;
      }
      if (to == null) return;
      scrollController.animateTo(
        to.clamp(p.minScrollExtent, p.maxScrollExtent),
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    });
  }

  static int _edge(ScrollMetrics m) {
    if (m.pixels <= m.minScrollExtent + 0.5) return -1;
    if (m.pixels >= m.maxScrollExtent - 0.5) return 1;
    return 0;
  }

  /// A user scroll that lands on an end of the row (coming from elsewhere)
  /// plays the rewarding `sectionChange`.
  bool _onScroll(ScrollNotification n) {
    if (n.depth != 0 || n.metrics.axis != Axis.horizontal) return false;
    if (n is ScrollStartNotification) {
      _scrollFrom = n.dragDetails != null && n.metrics.maxScrollExtent > 0 ? _edge(n.metrics) : null;
    } else if (n is ScrollEndNotification) {
      final from = _scrollFrom, to = _edge(n.metrics);
      _scrollFrom = null;
      if (from != null && to != 0 && to != from) Haptics.play(HapticEvent.sectionChange);
    }
    return false;
  }

  // ----------------------------------------------------------------- text

  String _stepText(int dir) {
    final sign = dir > 0 ? '+' : '−';
    if (_mode == SetBarMode.reps) return '${sign}1 rep';
    final c = widget.rules.customKg;
    if (c != null && c.isNotEmpty) return '${sign}1 step';
    return '$sign${weightNumber(widget.rules.stepKg, widget.unit)} ${unitLabel(widget.unit)}';
  }

  String _weightSpoken(double? kg) => kg == null
      ? 'no weight'
      : '${weightNumber(kg, widget.unit)} ${widget.unit == WeightUnit.kg ? 'kilograms' : 'pounds'}';

  String _repsSpoken(int r) => r == 1 ? '1 rep' : '$r reps';

  String _spoken(double? kg, int reps) => '${_weightSpoken(kg)}, ${_repsSpoken(reps)}';

  /// The value the bars are scaled against: the machine max when known,
  /// else the largest value in the row.
  double? _reference() {
    if (_mode == SetBarMode.reps) {
      final m = _sets.map((s) => s.reps).fold(0, math.max);
      return m > 0 ? m.toDouble() : null;
    }
    final hi = widget.rules.maxKg;
    if (hi != null && hi > 0) return hi;
    double? m;
    for (final s in _sets) {
      final w = s.weightKg;
      if (w != null && (m == null || w > m)) m = w;
    }
    return m;
  }

  // ---------------------------------------------------------------- build

  static const _rowPad = 4.0;
  static const _labelSize = 12.0, _captionSize = 14.0, _numberSize = 24.0, _unitSize = 12.0;

  double _line(TextScaler ts, double size) => ts.scale(size) * 1.4;

  @override
  Widget build(BuildContext context) {
    final ts = MediaQuery.textScalerOf(context);
    final width = _barWidth(context);
    final rowHeight =
        _line(ts, _labelSize) + 4 + barTrackHeight + 6 + _line(ts, _captionSize) + 6;
    return DustbinScope(
      inlineHeight: headerHeight,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: headerHeight),
            child: _header(context),
          ),
          const SizedBox(height: 6),
          SizedBox(
            height: rowHeight,
            child: NotificationListener<ScrollNotification>(
              onNotification: _onScroll,
              child: ListView.builder(
                key: const ValueKey('set-bars-row'),
                controller: scrollController,
                scrollDirection: Axis.horizontal,
                physics: SetBarScrollPhysics(extent: width + barGap),
                padding: const EdgeInsets.symmetric(horizontal: _rowPad),
                itemExtent: width + barGap,
                itemCount: _sets.length + (_canAdd ? 1 : 0),
                itemBuilder: (context, i) => Align(
                  alignment: Alignment.topLeft,
                  child: i < _sets.length ? _bar(context, i, width) : _addBar(context, width),
                ),
              ),
            ),
          ),
          const SizedBox(height: 4),
          _actions(context),
          if (_removed != null) _undoBar(context),
        ],
      ),
    );
  }

  Widget _header(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget label(String t) => Text(t, maxLines: 1, overflow: TextOverflow.ellipsis);
    return Center(
      child: SegmentedButton<SetBarMode>(
        key: const ValueKey('set-bars-mode'),
        expandedInsets: EdgeInsets.zero,
        showSelectedIcon: false,
        style: SegmentedButton.styleFrom(
          selectedBackgroundColor: scheme.primary,
          selectedForegroundColor: scheme.onPrimary,
          minimumSize: const Size(0, 48),
          textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(fontSize: 15, fontWeight: FontWeight.w600),
        ),
        segments: [
          ButtonSegment(
            value: SetBarMode.weight,
            icon: const Icon(Icons.fitness_center, size: 18),
            label: label('Weight ${unitLabel(widget.unit)}'),
          ),
          ButtonSegment(
            value: SetBarMode.reps,
            icon: const Icon(Icons.repeat, size: 18),
            label: label('Reps'),
          ),
        ],
        selected: {_mode},
        onSelectionChanged: (s) {
          if (s.isEmpty || s.first == _mode) return;
          _stopRoll();
          setState(() => _mode = s.first);
          widget.onModeChanged?.call(_mode);
        },
      ),
    );
  }

  Widget _bar(BuildContext context, int i, double width) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final ts = MediaQuery.textScalerOf(context);
    final s = _sets[i];
    final sel = i == _sel;
    final weightMode = _mode == SetBarMode.weight;
    final unit = widget.unit;

    final value = weightMode ? s.weightKg : s.reps.toDouble();
    final frac = barFraction(value, _reference());
    final fillH = frac == 0 ? 0.0 : math.max(barMinFill, frac * barTrackHeight);
    final number = weightMode ? (s.weightKg == null ? 'BW' : weightNumber(s.weightKg!, unit)) : '${s.reps}';
    final small = weightMode
        ? (s.weightKg == null ? 'no weight' : unitLabel(unit))
        : (s.reps == 1 ? 'rep' : 'reps');
    final caption = weightMode
        ? '× ${s.reps}'
        : (s.weightKg == null ? 'BW' : '${weightNumber(s.weightKg!, unit)} ${unitLabel(unit)}');

    final need = _line(ts, _numberSize) * 0.9 + _line(ts, _unitSize) * 0.85 + 10;
    final inside = fillH >= need;
    final top = inside ? barTrackHeight - fillH + 5 : math.max(4.0, barTrackHeight - fillH - need + 4);
    final fg = inside
        ? (sel ? Colors.white : scheme.onPrimaryContainer)
        : (sel ? scheme.primary : scheme.onSurface);

    final fillDecoration = sel
        ? BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.bottomCenter,
              end: Alignment.topCenter,
              colors: [brandBlue, brandViolet, brandPurple],
            ),
            borderRadius: BorderRadius.circular(14),
          )
        : BoxDecoration(
            color: Color.lerp(scheme.primaryContainer, scheme.primary, dark ? 0.10 : 0.22),
            borderRadius: BorderRadius.circular(14),
          );

    const anim = Duration(milliseconds: barAnimMs);
    final track = AnimatedContainer(
      duration: anim,
      curve: Curves.easeOutCubic,
      width: width,
      height: barTrackHeight,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: sel ? Color.lerp(scheme.surfaceContainer, scheme.primary, dark ? 0.14 : 0.06) : scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(16),
      ),
      foregroundDecoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        border: sel ? Border.all(color: scheme.primary, width: 2.5) : null,
      ),
      child: Stack(
        children: [
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: AnimatedContainer(
              duration: anim,
              curve: Curves.easeOutCubic,
              height: fillH,
              decoration: fillDecoration,
            ),
          ),
          AnimatedPositioned(
            duration: anim,
            curve: Curves.easeOutCubic,
            top: top,
            left: 4,
            right: 4,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    number,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: _numberSize,
                      height: 1.1,
                      fontWeight: FontWeight.w800,
                      color: fg,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    small,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: _unitSize,
                      height: 1.1,
                      fontWeight: FontWeight.w600,
                      color: fg.withValues(alpha: 0.85),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );

    // A small dot = this value was set by hand (later sets do not move it).
    // Set 1 always counts as set by hand, so it never needs the dot.
    final manual = i > 0 && (weightMode ? s.weightManual : s.repsManual);
    final visual = SizedBox(
      width: width,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: Text(
                  'Set ${i + 1}',
                  maxLines: 1,
                  overflow: TextOverflow.fade,
                  softWrap: false,
                  style: TextStyle(
                    fontSize: _labelSize,
                    fontWeight: sel ? FontWeight.w800 : FontWeight.w500,
                    color: sel ? scheme.primary : scheme.onSurfaceVariant,
                  ),
                ),
              ),
              if (manual)
                Container(
                  key: ValueKey('set-manual-$i'),
                  width: 6,
                  height: 6,
                  margin: const EdgeInsets.only(left: 4),
                  decoration: BoxDecoration(color: scheme.primary, shape: BoxShape.circle),
                ),
            ],
          ),
          const SizedBox(height: 4),
          track,
          const SizedBox(height: 6),
          Text(
            caption,
            maxLines: 1,
            overflow: TextOverflow.fade,
            softWrap: false,
            style: TextStyle(
              fontSize: _captionSize,
              fontWeight: FontWeight.w600,
              color: sel ? scheme.onSurface : scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );

    Widget body = GestureDetector(
      key: ValueKey('set-bar-$i'),
      behavior: HitTestBehavior.opaque,
      dragStartBehavior: DragStartBehavior.down,
      onTap: () => sel ? _typeValue(i) : select(i),
      onVerticalDragStart: (_) => _dragStart(i),
      onVerticalDragUpdate: (d) => _dragUpdate(i, d.delta.dy),
      onVerticalDragEnd: (d) => _dragEnd(i, d.primaryVelocity ?? 0),
      onVerticalDragCancel: () => _acc = 0,
      child: visual,
    );
    if (_sets.length > 1) {
      body = DeleteDraggable(
        intent: DeleteIntent('set ${i + 1}', () => _remove(s)),
        stretch: false,
        child: body,
      );
    }

    final what = weightMode ? 'weight' : 'reps';
    String preview(int dir) {
      if (weightMode) return _spoken(nextWeight(s.weightKg, widget.rules, dir), s.reps);
      return _spoken(s.weightKg, nextReps(s.reps, dir));
    }

    void semStep(int dir, SetBarMode m) {
      if (_sel != i) setState(() => _sel = i);
      step(i, dir, m);
    }

    return Semantics(
      key: ObjectKey(s),
      container: true,
      selected: sel,
      label: 'Set ${i + 1}',
      value: '${_spoken(s.weightKg, s.reps)}${manual ? ', set by hand' : ''}',
      increasedValue: preview(1),
      decreasedValue: preview(-1),
      hint: 'Swipe up or down to change $what',
      onTap: () => sel ? _typeValue(i) : select(i),
      onIncrease: () => semStep(1, _mode),
      onDecrease: () => semStep(-1, _mode),
      customSemanticsActions: {
        const CustomSemanticsAction(label: 'Increase weight'): () => semStep(1, SetBarMode.weight),
        const CustomSemanticsAction(label: 'Decrease weight'): () => semStep(-1, SetBarMode.weight),
        const CustomSemanticsAction(label: 'Increase reps'): () => semStep(1, SetBarMode.reps),
        const CustomSemanticsAction(label: 'Decrease reps'): () => semStep(-1, SetBarMode.reps),
        if (_sets.length > 1) const CustomSemanticsAction(label: 'Remove set'): () => _remove(s),
      },
      child: ExcludeSemantics(child: body),
    );
  }

  Widget _addBar(BuildContext context, double width) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      label: 'Add set',
      hint: 'Copies set ${_sets.length}',
      onTap: addSet,
      child: ExcludeSemantics(
        child: GestureDetector(
          key: const ValueKey('set-bar-add'),
          behavior: HitTestBehavior.opaque,
          onTap: addSet,
          child: SizedBox(
            width: width,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'New',
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.fade,
                  style: TextStyle(fontSize: _labelSize, color: scheme.onSurfaceVariant),
                ),
                const SizedBox(height: 4),
                Container(
                  width: width,
                  height: barTrackHeight,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: scheme.outlineVariant, width: 2),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(color: scheme.primaryContainer, shape: BoxShape.circle),
                        child: Icon(Icons.add, color: scheme.onPrimaryContainer, size: 26),
                      ),
                      const SizedBox(height: 6),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          'Set',
                          style: TextStyle(
                            fontSize: _captionSize,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'copy',
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.fade,
                  style: TextStyle(fontSize: _captionSize, color: scheme.onSurfaceVariant.withValues(alpha: 0.7)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _actions(BuildContext context) {
    final last = _sel >= _sets.length - 1;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: _rowPad),
      child: Row(
        children: [
          ActionChip(
            key: const ValueKey('set-ramp'),
            visualDensity: VisualDensity.compact,
            labelPadding: const EdgeInsets.symmetric(horizontal: 4),
            label: Text('Ramp ${_stepText(1)}'),
            tooltip: 'Each following set one step higher',
            onPressed: last ? null : () => ramp(1),
          ),
          const SizedBox(width: 6),
          ActionChip(
            key: const ValueKey('set-drop'),
            visualDensity: VisualDensity.compact,
            labelPadding: const EdgeInsets.symmetric(horizontal: 4),
            label: Text('Drop ${_stepText(-1)}'),
            tooltip: 'Each following set one step lower',
            onPressed: last ? null : () => ramp(-1),
          ),
          const SizedBox(width: 6),
          ActionChip(
            key: const ValueKey('set-same'),
            visualDensity: VisualDensity.compact,
            labelPadding: const EdgeInsets.symmetric(horizontal: 4),
            label: const Text('Same as previous'),
            onPressed: _sel == 0 ? null : sameAsPrevious,
          ),
        ],
      ),
    );
  }

  Widget _undoBar(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final r = _removed!;
    final w = r.set.weightKg == null ? 'no weight' : formatWeightIn(r.set.weightKg, widget.unit);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Material(
        key: const ValueKey('set-bars-undo-bar'),
        color: scheme.inverseSurface,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.only(left: 16),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Removed set ${r.index + 1} ($w × ${r.set.reps})',
                  style: TextStyle(color: scheme.onInverseSurface),
                ),
              ),
              TextButton(
                key: const ValueKey('set-bars-undo'),
                style: TextButton.styleFrom(foregroundColor: scheme.inversePrimary, minimumSize: const Size(64, 48)),
                onPressed: undo,
                child: const Text('UNDO'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Exact value entry (tap on the selected bar); owns its controller.
class _NumberDialog extends StatefulWidget {
  const _NumberDialog({required this.title, required this.initial, required this.decimal, this.hint});
  final String title, initial;
  final bool decimal;
  final String? hint;

  @override
  State<_NumberDialog> createState() => _NumberDialogState();
}

class _NumberDialogState extends State<_NumberDialog> {
  late final _c = TextEditingController(text: widget.initial)
    ..selection = TextSelection(baseOffset: 0, extentOffset: widget.initial.length);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      key: const ValueKey('set-bars-number'),
      controller: _c,
      autofocus: true,
      decoration: InputDecoration(hintText: widget.hint),
      keyboardType: TextInputType.numberWithOptions(decimal: widget.decimal),
      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(widget.decimal ? r'[0-9.,]' : r'[0-9]'))],
      onSubmitted: (v) => Navigator.pop(context, v),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: () => Navigator.pop(context, _c.text), child: const Text('OK')),
    ],
  );
}
