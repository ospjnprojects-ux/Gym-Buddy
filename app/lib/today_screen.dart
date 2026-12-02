/// THE TIMELINE tab (ADDENDUM L / L-2 / L-3 / N, reshaped into the 0.9.0
/// WHEEL of ADDENDUM Q; the code keeps the old "Today" names).
///
/// One vertical wheel: up = the past (workout history), down = the future
/// (the planner). Rows near the centre line are flat and full size; towards
/// the top and bottom edges they turn away in 3D (tilted, smaller, fainter,
/// squashed), so only the centre reads clearly. TODAY is the large card in
/// the middle; yesterday is a sliver tucked behind it, tomorrow peeks below.
/// Every workout is its own row; today's workouts are consecutive large
/// rows under TODAY. Everything is up / down: no pager, no exit-focus
/// gesture, sideways swipes do nothing. The wheel is rigid: every release
/// lands with one row exactly on the centre line (feel.dart); a workout row
/// reaching the centre ticks, landing on today's card gives the medium snap.
/// A tap on a bar brings it to the centre and expands it into the same
/// large card as today's (ExpandingSessionCard); a tap on a card toggles its
/// exercises. Colour lanes bend with the wheel; the focused card tints the
/// background. "+" on any day adds to it; hold-drag a bar to the top bin to
/// delete it (Undo).
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'day_marks.dart';
import 'game/game_engine.dart' show GameState;
import 'haptics.dart';
import 'past_session_screen.dart';
import 'pickers.dart';
import 'reminders_ui/reminder_hub.dart';
import 'session_screen.dart';
import 'streaks.dart' show StreakRules;
import 'timeline/day_timeline.dart';
import 'timeline/lane_engine.dart';
import 'today/add_to_day.dart';
import 'today/backdrop.dart';
import 'today/day_bars.dart';
import 'today/feel.dart';
import 'today/game_strip.dart';
import 'today/hero.dart';
import 'today/lanes.dart';
import 'today/session_action_sheet.dart';
import 'today/session_card.dart';
import 'today/timeline_physics.dart';
import 'today/today_source.dart';
import 'today/wheel_rows.dart';
import 'variant_ui.dart' show applyVariant, showVariantPicker;
import 'wheel/wheel_math.dart';
import 'wheel/wheel_view.dart';
import 'workout_model.dart';
import 'workout_widgets.dart';

export 'today/today_source.dart';

/// Days loaded before today at first / per chunk while scrolling up.
const pastChunkDays = 30;

/// Days shown after today.
const futureDays = 90;

/// Load older days when the centre is this close (rows) to the oldest one.
const _loadAheadRows = 40;

class TodayScreen extends StatefulWidget {
  const TodayScreen({
    super.key,
    this.source = const DbTodaySource(),
    this.clock = DateTime.now,
    this.resumeRunning = true,
    this.openWorkout,
  });

  final TodaySource source;

  /// Test hook: "now".
  final DateTime Function() clock;

  /// Re-open a running workout once per app run (e.g. after the app was
  /// killed mid-workout).
  final bool resumeRunning;

  /// Test hook: how the full workout page opens (default: SessionScreen).
  final Future<void> Function(BuildContext context, Workout w)? openWorkout;

  @override
  State<TodayScreen> createState() => TodayScreenState();
}

class TodayScreenState extends State<TodayScreen> with TickerProviderStateMixin {
  static bool _resumed = false;

  final _feel = TimelineFeel();
  late final TimelinePhysics _physics = TimelinePhysics(feel: _feel);
  TimelineScrollController? _scroll;
  late final ExpansionDriver _x = ExpansionDriver(vsync: this);
  final _strip = ValueNotifier<WheelStrip>(WheelStrip.empty);
  final _lanes = WheelLanePainter();
  final _fog = BeltFog();
  final _report = WheelReport();
  final _pill = ValueNotifier<int>(0); // 0 hidden, -1 today is above, 1 below
  final _centre = CentreTracker();
  final _viewKey = GlobalKey();

  bool _userMotion = false;
  double? _dragOrigin;

  /// The card showing its exercises (summary first everywhere else).
  String? _details;

  late String _today = localDate(widget.clock());
  final _days = <String, DayEntry>{};
  late String _pastFrom = addDays(_today, -pastChunkDays);
  late String _minDate = _pastFrom;
  String? _earliest;
  LaneEngine? _engine;
  GameState? _game;
  GymGlance? _gym;
  bool _loaded = false, _loadingMore = false, _reloadQueued = false;
  int _slots = 0;
  int _gen = 0;

  List<TimelineRow> _rows = const [];
  double _large = largeCardMin, _vh = 0;

  /// The row on the centre line: its tint and its lane at full strength.
  String? _tint, _focusSession;

  TodaySource get _src => widget.source;

  @visibleForTesting
  ScrollController get scrollController => _scroll!;

  @visibleForTesting
  int get gutterSlots => _slots;

  /// The rows of the wheel (oldest first).
  @visibleForTesting
  List<TimelineRow> get rows => _rows;

  @visibleForTesting
  WheelStrip get strip => _strip.value;

  /// The geometry the wheel painted last (transforms per row).
  @visibleForTesting
  WheelGeometry? get geometry => _report.geometry;

  /// Height of a large card (today's / an expanded bar).
  @visibleForTesting
  double get largeHeight => _large;

  /// Key of the row on the centre line.
  @visibleForTesting
  String? get centreKey {
    final s = _strip.value;
    if (s.isEmpty || _scroll == null || !_scroll!.hasClients) return null;
    return s.keys[s.nearest(_scroll!.position.pixels)] as String;
  }

  /// Scroll offset that puts row [key] on the centre line.
  @visibleForTesting
  double anchorOf(String key) {
    final s = _strip.value;
    return s.anchor(s.indexOfKey(key));
  }

  /// The open bar (workout id), if any.
  @visibleForTesting
  String? get expandedId => _x.open;

  /// Expansion of card [id] (0 bar .. 1 large; the single source of truth).
  @visibleForTesting
  double expansionOf(String id) => _x.t(id);

  /// The finger is collapsing the open card.
  @visibleForTesting
  bool get collapsingByFinger => _x.dragging;

  /// The lane painter (tests paint it onto a recording canvas).
  @visibleForTesting
  WheelLanePainter get lanePainter => _lanes;

  @override
  void initState() {
    super.initState();
    _src.changes.addListener(_changed);
    _feel.resolve = _resolve;
    _feel.retarget = () {
      final k = _targetKey;
      if (k == null) return null;
      final i = _strip.value.indexOfKey(k);
      return i < 0 ? null : _strip.value.anchor(i);
    };
    _x.addListener(_expansionTick);
    ReminderHub.intents.addListener(_intent);
    _load();
  }

  @override
  void didUpdateWidget(TodayScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source) {
      oldWidget.source.changes.removeListener(_changed);
      widget.source.changes.addListener(_changed);
      _load();
    }
  }

  @override
  void dispose() {
    ReminderHub.intents.removeListener(_intent);
    _src.changes.removeListener(_changed);
    _scroll?.dispose();
    _x.dispose();
    _strip.dispose();
    _lanes.dispose();
    _fog.dispose();
    _pill.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------- data

  void _changed() {
    if (_reloadQueued) return;
    _reloadQueued = true;
    scheduleMicrotask(() {
      _reloadQueued = false;
      if (mounted) _load();
    });
  }

  Future<void> _load() async {
    final today = localDate(widget.clock());
    var days = <DayEntry>[];
    LaneEngine? engine;
    String? earliest;
    GameState? game;
    var from = _pastFrom;
    if (today != _today) from = addDays(today, -pastChunkDays); // new day
    try {
      earliest = await _src.earliest();
      days = await _src.days(from, addDays(today, futureDays), today);
      engine = await _src.lanes(today);
    } catch (_) {} // no database (tests): an empty timeline
    try {
      game = await _src.game();
    } catch (_) {}
    GymGlance? gym;
    try {
      gym = await _src.gymGlance(widget.clock());
    } catch (_) {}
    if (!mounted) return;
    final floor = addDays(today, -pastChunkDays);
    final first = !_loaded;
    setState(() {
      _gym = gym;
      _today = today;
      _pastFrom = from;
      _earliest = earliest;
      _minDate = earliest != null && earliest.compareTo(floor) < 0 ? earliest : floor;
      _days
        ..clear()
        ..addEntries(days.map((e) => MapEntry(e.date, e)));
      _engine = engine;
      _game = game;
      _loaded = true;
      _rebuildRows();
      _slots = engine?.gutterSlots(_centreDate()) ?? 0;
    });
    if (first) WidgetsBinding.instance.addPostFrameCallback((_) => _intent());
    if (widget.resumeRunning && !_resumed && ReminderHub.intents.value == null) {
      _resumed = true;
      final r = _days[today]?.workouts.where((w) => w.isRunning).firstOrNull;
      if (r != null) _open(r);
    }
  }

  // ------------------------------------------------- reminder intents

  /// Start workout / Skip today from a notification or widget (0.11.0),
  /// handled once the timeline has loaded.
  void _intent() {
    final i = ReminderHub.intents.value;
    if (i == null || !mounted || !_loaded) return;
    switch (i.kind) {
      case ReminderIntentKind.start:
        ReminderHub.intents.value = null;
        unawaited(startSuggested(i.routineId));
      case ReminderIntentKind.skip:
        ReminderHub.intents.value = null;
        unawaited(_mark(_today, null));
      case ReminderIntentKind.timeline:
        ReminderHub.intents.value = null;
        unawaited(jumpToToday());
      case ReminderIntentKind.checkinWeight || ReminderIntentKind.checkinPhoto || ReminderIntentKind.dietAdd:
        break; // HomeShell opens the check-in / the Diet tab

    }
  }

  /// The start flow for today: the running workout opens, a planned one
  /// starts; else the suggested session's Start now / later / log sheet;
  /// else the session picker.
  Future<void> startSuggested(String? routineId) async {
    final e = _entry(_today);
    final running = e.workouts.where((w) => w.isRunning).firstOrNull;
    if (running != null) return _open(running);
    final planned = e.workouts.where((w) => w.isPlanned).firstOrNull;
    if (planned != null) return _start(planned);
    if (routineId != null) {
      List<Routine> all = const [];
      try {
        all = await _src.sessions();
      } catch (_) {}
      final r = all.where((x) => x.id == routineId).firstOrNull;
      if (r != null && mounted) {
        await sessionPicked(context, r, date: _today, ops: _ops());
        if (mounted) _changed();
        return;
      }
    }
    if (mounted) await _pickSession(_today);
  }

  /// Older days, 30 at a time, down to the earliest workout.
  Future<void> _loadMore() async {
    if (_loadingMore || _pastFrom.compareTo(_minDate) <= 0) return;
    _loadingMore = true;
    final to = addDays(_pastFrom, -1);
    var from = addDays(_pastFrom, -pastChunkDays);
    if (from.compareTo(_minDate) < 0) from = _minDate;
    var days = <DayEntry>[];
    try {
      days = await _src.days(from, to, _today);
    } catch (_) {}
    _loadingMore = false;
    if (!mounted) return;
    setState(() {
      for (final e in days) {
        _days[e.date] = e;
      }
      _pastFrom = from;
      _rebuildRows();
    });
  }

  DayEntry _entry(String date) =>
      _days[date] ??
      DayEntry(
        date: date,
        workouts: const [],
        derivedStatus: date.compareTo(_today) < 0 ? DayStatus.untracked : DayStatus.empty,
      );

  bool _untracked(DayEntry e) =>
      e.derivedStatus == DayStatus.untracked && _earliest != null && e.date.compareTo(_earliest!) >= 0;

  DayLanes _lanesFor(String date, List<String?> sessions) =>
      _engine == null ? DayLanes.empty : DayLanes(_engine!.laneStateForDate(date), sessions);

  /// Running > first planned > last done.
  static Workout? primaryOf(DayEntry e) =>
      e.workouts.where((w) => w.isRunning).firstOrNull ??
      e.workouts.where((w) => w.isPlanned).firstOrNull ??
      e.workouts.where((w) => w.isDone).lastOrNull;

  void _rebuildRows() {
    _rows = buildRows(
      from: _pastFrom,
      to: addDays(_today, futureDays),
      today: _today,
      entry: _entry,
      untracked: _untracked,
      lanesFor: _lanesFor,
    );
    _x.pinned = {
      for (final w in _entry(_today).workouts) w.id,
    };
    final open = _x.open;
    if (open != null && !_rows.any((r) => r.w?.id == open)) _x.forget(open);
    if (_details != null && !_rows.any((r) => r.w?.id == _details)) _details = null;
    _gen++;
    _updateStrip();
    _lanes.refresh();
    // After this frame: the tint and the tracker follow the (new) centre.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final i = _centreIndex;
      if (_centre.row == null && i >= 0 && i < _rows.length) _centre.settle(_rows[i].key);
      _refreshFocus();
    });
  }

  int get _origin => _rows.indexWhere((r) => r.today);

  void _updateStrip() {
    _strip.value = buildStrip(_rows, large: _large, t: _x.t, origin: _origin < 0 ? 0 : _origin);
  }

  void _expansionTick() {
    _updateStrip();
    if (!_x.animating) _refreshFocus();
  }

  /// Index of today's primary row (the one the wheel opens on).
  int get _todayIndex {
    final p = primaryOf(_entry(_today));
    if (p != null) {
      final i = _rows.indexWhere((r) => r.w?.id == p.id);
      if (i >= 0) return i;
    }
    final o = _origin;
    return o < 0 ? 0 : o;
  }

  double get _todayAnchor {
    final s = _strip.value;
    return s.isEmpty ? 0 : s.anchor(_todayIndex.clamp(0, s.length - 1));
  }

  // ------------------------------------------------------------ scroll

  double get _pixels => _scroll != null && _scroll!.hasClients ? _scroll!.position.pixels : _todayAnchor;

  int get _centreIndex {
    final s = _strip.value;
    return s.isEmpty ? -1 : s.nearest(_pixels);
  }

  String _centreDate() {
    final i = _centreIndex;
    if (i < 0 || i >= _rows.length) return _today;
    return _rows[i].date ?? _today;
  }

  void _scrolled() {
    final i = _centreIndex;
    if (i < 0 || i >= _rows.length) return;
    final row = _rows[i];
    if (_userMotion && _centre.cross(row.key, row.feel)) Haptics.play(HapticEvent.timelineBarEnter);
    final t0 = _rows.indexWhere((r) => r.today), t1 = _rows.lastIndexWhere((r) => r.today);
    _pill.value = t0 < 0
        ? 0
        : i < t0 - todayButtonRows
        ? 1
        : i > t1 + todayButtonRows
        ? -1
        : 0;
    if (i < _loadAheadRows && _pastFrom.compareTo(_minDate) > 0) _loadMore();
    _refreshFocus();
  }

  /// The tint and the full-strength lane follow the card on the centre line.
  void _refreshFocus() {
    final i = _centreIndex;
    String? tint, session;
    if (i >= 0 && i < _rows.length) {
      final w = _rows[i].w;
      if (w != null && (_rows[i].today || _x.isOpen(w.id))) {
        tint = cleanColor(w.color);
        session = w.routineId;
      }
    }
    if (tint != _tint || session != _focusSession) {
      setState(() {
        _tint = tint;
        _focusSession = session;
      });
    }
  }

  void _pointerDown(PointerDownEvent e) {
    // A finger that stops a moving wheel re-snaps it when it lifts.
    final s = _scroll;
    if (s != null && s.hasClients && s.position.isScrollingNotifier.value) _feel.release = true;
  }

  void _beginDrag() {
    final p = _pixels;
    final snaps = _strip.value.anchorsNear(p, 1);
    _dragOrigin = snaps.where((s) => (s - p).abs() < 0.5).firstOrNull;
    _userMotion = true;
    _targetKey = null;
    _feel.beginDrag();
    // An open bar on the centre line now follows the finger (0.9.4).
    _finger = 0;
    final open = _x.open;
    if (open != null && centreKey == 'w:$open') _x.beginDrag(open);
  }

  /// Finger travel of the current drag (collapse progress), in dp.
  double _finger = 0;

  /// Row the last release chose: the landing follows it while heights change.
  String? _targetKey;

  /// Collapse progress for finger travel [d] (both directions, reversible).
  static double collapseProgress(double d) => ((d.abs() - collapseDeadZone) / collapseDistance).clamp(0.0, 1.0);

  /// Where a release lands (TimelineFeel.resolve): a row on the centre line;
  /// a fling never skips over today. A finger-driven collapse completes or
  /// reverses here, on the release itself (never later).
  double? _resolve(double pixels, double velocity) {
    _userMotion = true; // the landing still belongs to the finger
    final open = _x.open;
    if (_x.dragging && open != null) {
      final collapse = _x.dragProgress >= collapseCommit || velocity.abs() >= flingMinVelocity;
      _x.endDrag(collapse: collapse, velocity: collapse ? -velocity.abs() / collapseDistance : 0);
      if (!collapse) {
        _targetKey = 'w:$open';
        return anchorOf(_targetKey!); // springs back open, centred
      }
    }
    final t = snapRelease(
      snaps: _strip.value.anchorsNear(pixels, _vh * 6 + 2000),
      pixels: pixels,
      velocity: velocity,
      viewport: _vh,
      origin: _dragOrigin,
      focus: _todayAnchor,
    );
    final s = _strip.value;
    final i = s.isEmpty ? -1 : s.nearest(t);
    _targetKey = i >= 0 && (s.anchor(i) - t).abs() < 0.5 ? s.keys[i] as String : null;
    return t;
  }

  bool _onScroll(ScrollNotification n) {
    if (n.depth != 0) return false;
    if (n is ScrollStartNotification && n.dragDetails != null) {
      _beginDrag();
      return false;
    }
    if (n is ScrollUpdateNotification) {
      final d = n.dragDetails;
      if (d != null && _x.dragging) {
        // The card follows the finger: one progress value, every frame.
        _finger += d.delta.dy;
        _x.dragTo(collapseProgress(_finger));
      }
      _scrolled();
      return false;
    }
    if (n is! ScrollEndNotification) return false;
    _feel.target = null;
    _targetKey = null;
    // A drag that ended without a release decision (cancelled): spring back.
    if (_x.dragging) _x.endDrag(collapse: _x.dragProgress >= collapseCommit);
    final i = _centreIndex;
    if (i >= 0 && i < _rows.length) {
      final row = _rows[i];
      if (_userMotion) {
        if (_centre.land(row.key, row.feel)) Haptics.play(HapticEvent.snapFocus);
      } else {
        _centre.settle(row.key);
      }
      // An open bar folds once the wheel rests on another row.
      final open = _x.open;
      if (open != null && row.w?.id != open && !_x.animating) _collapse();
    }
    _userMotion = false;
    final slots = _engine?.gutterSlots(_centreDate()) ?? 0;
    if (slots != _slots) setState(() => _slots = slots);
    return false;
  }

  /// Back to today (the "Today" button).
  Future<void> jumpToToday() async {
    final s = _scroll;
    if (s == null || !s.hasClients) return;
    final target = _todayAnchor;
    final p = s.position.pixels;
    if ((p - target).abs() > jumpSkipDistance) s.jumpTo(target + (p - target).sign * jumpSkipTo); // long way: skip ahead
    await s.animateTo(target, duration: const Duration(milliseconds: jumpToTodayMs), curve: Curves.easeOutCubic);
    if (!mounted || !s.hasClients) return;
    final i = _centreIndex;
    if (i >= 0 && (s.position.pixels - target).abs() < 0.5) {
      _centre.settle(_rows[i].key);
      Haptics.play(HapticEvent.snapFocus);
    }
  }

  /// Centres row [key] (programmatic, no snap decision).
  Future<void> _centreRow(String key) async {
    final s = _scroll;
    if (s == null || !s.hasClients) return;
    final i = _strip.value.indexOfKey(key);
    if (i < 0) return;
    final target = _strip.value.anchor(i);
    if ((s.position.pixels - target).abs() < 0.5) return;
    final still = MediaQuery.disableAnimationsOf(context);
    if (still) {
      s.jumpTo(target);
    } else {
      await s.animateTo(target, duration: const Duration(milliseconds: expandMs), curve: expandCurve);
    }
    if (mounted) _centre.settle(key);
  }

  // ----------------------------------------------------------- actions

  /// A tap on a bar: to the centre, then it opens (the open one folds).
  Future<void> _expand(String id) async {
    if (_x.isOpen(id)) return;
    await _centreRow('w:$id');
    if (!mounted) return;
    setState(() {
      _details = null; // a fresh expansion starts with the summary
      _gen++;
    });
    _x.expand(id);
  }

  void _collapse() {
    if (_x.open == null) return;
    setState(() {
      if (_details == _x.open) _details = null;
      _gen++;
    });
    _x.collapse();
  }

  void _toggleDetails(String id) => setState(() {
    _details = _details == id ? null : id;
    _gen++;
  });

  Future<void> _open(Workout w) async {
    final f = widget.openWorkout;
    if (f != null) {
      await f(context, w);
    } else {
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => SessionScreen(workout: w)));
    }
    if (mounted) _changed();
  }

  /// Slide to start: begins the planned workout (today) and opens it. When
  /// its session has variants, the version is chosen first (the planned one
  /// preselected; ADDENDUM W).
  Future<void> _start(Workout w) async {
    final rid = w.routineId;
    if (rid != null && w.isPlanned && !w.isYogaSession) {
      Routine? r;
      try {
        r = (await _src.sessions()).where((x) => x.id == rid).firstOrNull;
      } catch (_) {}
      if (!mounted) return;
      if (r != null && r.variants.isNotEmpty) {
        final pick = await showVariantPicker(context, r, selected: w.variantId);
        if (pick == null || !mounted) return;
        if (r.variantById(pick.id)?.id != w.variantId) applyVariant(w, r, pick.id);
      }
    }
    try {
      final other = await _src.begin(w);
      if (!mounted) return;
      if (other != null) {
        snack(context, '"${other.title}" is still running - finish it first');
        return;
      }
    } catch (e) {
      if (mounted) snack(context, 'Could not start: $e');
      return;
    }
    // 0.12.2: the start GPS fix (at_gym) like every other start path. This
    // path never took one, so a workout slid to start on the Timeline was
    // "at the gym" only by an NFC check-in and its day did not count for the
    // streak (gym required by default).
    unawaited(locateStart(w, _ops()));
    if (_x.open == w.id) _collapse();
    await _open(w);
  }

  Future<void> _repeat(Workout w) async {
    try {
      final n = await _src.repeat(w.id, _today);
      if (!mounted) return;
      snack(context, n == null ? 'Could not repeat' : '"${w.title}" planned for today');
      if (_x.open != null) _collapse();
      _changed();
      // After the reload: the new plan is today's card.
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      if (mounted) unawaited(jumpToToday());
    } catch (e) {
      if (mounted) snack(context, 'Could not repeat: $e');
    }
  }

  Future<void> _delete(Workout w) async {
    try {
      await _src.delete(context, w);
    } catch (_) {}
    _changed();
  }

  Future<void> _mark(String date, DayMark? existing) async {
    var rules = const StreakRules();
    try {
      rules = await _src.streakRules();
    } catch (_) {}
    if (!mounted) return;
    final known = existing ?? _days[date]?.mark;
    final m = await showDayMarkSheet(
      context,
      dateOf(date),
      existing: known,
      rules: rules,
      // The loaded timeline already knows the day's mark.
      lookupExisting: known == null && !_days.containsKey(date),
      onSave: (d, k, r, n) => _src.setMark(d, k, r, n),
    );
    if (m != null) _changed();
  }

  Future<void> _clearMark(DayMark m) async {
    try {
      await _src.clearMark(m.date);
    } catch (_) {}
    _changed();
    if (!mounted) return;
    snack(
      context,
      'Removed ${markLabel(m.kind)}',
      action: SnackBarAction(
        label: 'UNDO',
        onPressed: () async {
          await _src.setMark(m.date, m.kind, m.reason, m.note);
          _changed();
        },
      ),
    );
  }

  /// "Start empty workout": plan while working out (add items as you go).
  Future<void> _startEmpty() async {
    final w = Workout.plan(now: widget.clock());
    try {
      final other = await _src.begin(w);
      if (!mounted) return;
      if (other != null) {
        snack(context, '"${other.title}" is still running - finish it first');
        return;
      }
    } catch (e) {
      if (mounted) snack(context, 'Could not start: $e');
      return;
    }
    unawaited(locateStart(w, _ops())); // at_gym by the start GPS fix (0.12.2)
    await _open(w);
  }

  Future<void> _pickSession(String date, {String? kind}) async {
    final r = await showSessionPicker(context, loader: _src.sessions, kind: kind);
    if (r == null || !mounted) return;
    // Start now / Start later / Already done - log it (past days: the log).
    await sessionPicked(context, r, date: date, ops: _ops());
    if (mounted) _changed();
  }

  SessionOps _ops() => SessionOps(
    schedule: _src.scheduleSession,
    begin: _src.begin,
    save: _src.save,
    open: (c, w) => _open(w),
    gyms: _src.gyms,
    fix: _src.fix,
    clock: widget.clock,
    nfcAtGym: _src.nfcAtGym,
  );

  Future<void> _addItem(String date, Exercise? e) async {
    if (e == null || !mounted) return;
    try {
      final w = await _src.addItem(date, e);
      if (mounted) snack(context, 'Added ${e.name.isEmpty ? 'item' : e.name} to ${w.title}');
    } catch (err) {
      if (mounted) snack(context, 'Could not add: $err');
    }
    _changed();
  }

  Future<void> addToDay(String date) async {
    final c = await showAddToDaySheet(context, date: date, today: _today);
    if (c == null || !mounted) return;
    switch (c) {
      case AddChoice.session:
        await _pickSession(date);
      case AddChoice.yogaSession:
        await _pickSession(date, kind: kindYoga);
      case AddChoice.exercise:
        await _addItem(date, await showExercisePicker(context));
      case AddChoice.yoga:
        await _addItem(date, await showYogaPicker(context));
      case AddChoice.startEmpty:
        await _startEmpty();
      case AddChoice.log:
        final ok = await Navigator.of(context).push<bool>(
          MaterialPageRoute(builder: (_) => PastSessionScreen(date: dateOf(date), saver: _src.save)),
        );
        if (ok == true && mounted) snack(context, 'Workout logged');
        _changed();
      case AddChoice.mark:
        await _mark(date, null);
    }
  }

  Future<void> _plan() async {
    final now = widget.clock();
    final d = await showDatePicker(
      context: context,
      initialDate: now.add(const Duration(days: 1)),
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: now.add(const Duration(days: futureDays)),
      helpText: 'Plan for which day?',
    );
    if (d != null && mounted) await addToDay(localDate(d));
  }

  // ------------------------------------------------------------- build

  TimelineCtx _ctx(LaneLayout layout) => TimelineCtx(
    today: _today,
    engine: _engine,
    layout: layout,
    expansion: _x,
    largeHeight: _large,
    detailsKey: _details,
    historyFrom: _earliest,
    expand: _expand,
    collapse: _collapse,
    toggleDetails: _toggleDetails,
    add: addToDay,
    start: _start,
    open: _open,
    repeat: _repeat,
    delete: _delete,
    mark: _mark,
    clearMark: _clearMark,
    gym: _gym,
  );

  /// The large card size for a wheel [vh] tall. BIG (0.9.1):
  /// [largeCardFraction] of the height, but the card with its header always
  /// stays on the flat belt with a [neighbourSliver] of the days before /
  /// after it still flat and readable.
  static double largeFor(double vh) {
    final belt = vh - 2 * timelineWheel.rollerFor(vh);
    final fits = belt - dayHeaderHeight - dayGap - 2 * neighbourSliver;
    final want = (vh * largeCardFraction).clamp(largeCardMin, largeCardMax);
    return math.max(barHeight * 2, math.min(want, fits));
  }

  Widget _wheel(BoxConstraints box, LaneLayout layout, Color surface) {
    final vh = box.maxHeight;
    final large = largeFor(vh);
    if (vh != _vh || large != _large) {
      _vh = vh;
      _large = large;
      _gen++;
      _updateStrip();
    }
    _scroll ??= TimelineScrollController(_feel, initialScrollOffset: _todayAnchor);
    final ctx = _ctx(layout);
    final empty = HeroEmptyActions(pickSession: () => _pickSession(_today), startEmpty: _startEmpty, plan: _plan);
    final rows = _rows;
    final more = _pastFrom.compareTo(_minDate) > 0;
    _lanes.update(
      infoOf: (i) {
        if (i < 0 || i >= rows.length) return null;
        final r = rows[i];
        final edge = r.kind == RowKind.start
            ? (i + 1 < rows.length ? rows[i + 1] : null)
            : r.kind == RowKind.end
            ? (i > 0 ? rows[i - 1] : null)
            : null;
        return rowLanes(r, ctx, edge: edge);
      },
      nodeOf: (i) => i < rows.length ? laneNode(rows[i], _strip.value.extent(i)) : 0,
      layout: layout,
      surface: surface,
      focus: _focusSession,
    );
    _fog.surface = surface;
    final still = MediaQuery.disableAnimationsOf(context);
    _x.still = still;
    return NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: Listener(
        onPointerDown: _pointerDown,
        child: ClipRect(
          child: WheelScrollView(
            key: const ValueKey('today-timeline'),
            viewKey: _viewKey,
            controller: _scroll!,
            physics: _physics,
            strip: _strip,
            style: still ? timelineWheel.copyWith(flat: true) : timelineWheel,
            generation: Object.hash(_gen, layout.slots),
            background: _lanes,
            foreground: _fog,
            report: _report,
            itemBuilder: (context, i) => TimelineRowView(
              row: rows[i],
              ctx: ctx,
              empty: empty,
              moreAbove: more,
              historyStarted: _earliest != null,
            ),
          ),
        ),
      ),
    );
  }

  Widget _todayPill() => ValueListenableBuilder<int>(
    valueListenable: _pill,
    builder: (context, v, _) => AnimatedSlide(
      offset: v == 0 ? const Offset(0, 2) : Offset.zero,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      child: AnimatedOpacity(
        opacity: v == 0 ? 0 : 1,
        duration: const Duration(milliseconds: 180),
        child: IgnorePointer(
          ignoring: v == 0,
          child: FilledButton.icon(
            key: const ValueKey('back-to-today'),
            style: FilledButton.styleFrom(
              elevation: 4,
              shadowColor: Colors.black45,
              minimumSize: const Size(0, 44),
              padding: const EdgeInsets.symmetric(horizontal: 18),
            ),
            onPressed: jumpToToday,
            icon: Icon(v < 0 ? Icons.arrow_upward : Icons.arrow_downward, size: 18),
            label: const Text('Today'),
          ),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    // The session-colour background eases in (ADDENDUM N item 4).
    final still = MediaQuery.disableAnimationsOf(context);
    return TweenAnimationBuilder<Color?>(
      tween: ColorTween(end: timelineBackground(context, _tint)),
      duration: Duration(milliseconds: still ? 0 : tintMs),
      curve: Curves.easeOutCubic,
      builder: (context, bg, child) => ColoredBox(
        key: const ValueKey('timeline-backdrop'),
        color: bg!,
        child: TimelineSurface(color: bg, child: _scaffold(bg)),
      ),
    );
  }

  Widget _scaffold(Color surface) {
    final game = _game;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            if (game != null) GameStrip(state: game),
            Expanded(
              child: !_loaded
                  ? const Center(child: CircularProgressIndicator())
                  : Stack(
                      children: [
                        Positioned.fill(
                          child: TweenAnimationBuilder<double>(
                            tween: Tween(end: _slots.toDouble()),
                            duration: const Duration(milliseconds: 260),
                            curve: Curves.easeOutCubic,
                            builder: (context, slots, _) => LayoutBuilder(
                              builder: (context, box) => _wheel(box, LaneLayout(slots), surface),
                            ),
                          ),
                        ),
                        Positioned(left: 0, right: 0, bottom: 16, child: Center(child: _todayPill())),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
