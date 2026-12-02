/// SESSIONS LIBRARY (ADDENDUM L): the user's reusable plans. Searchable list
/// (colour bar + icon + name + count chip), create / edit (name, description,
/// estimated minutes, colour + icon, items), delete by hold-drag to the top
/// bin with Undo, "Start now" and "Schedule on a day".
///
/// Reusable pieces for Phase 3 (Today / More):
///   * [SessionsLibraryScreen] - full page (More -> Sessions).
///   * [SessionsLibraryView]   - the list alone (needs a [DustbinScope] above
///     it for hold-drag delete).
///   * [SessionEditorScreen], [startSessionNow], [scheduleSessionOnDay].
library;

import 'dart:async';

import 'package:flutter/material.dart';

import 'description_widgets.dart';
import 'drag_delete.dart';
import 'session_screen.dart';
import 'session_style.dart';
import 'steppers.dart' show StepperRow, typeNumber;
import 'timeline/color_engine.dart';
import 'timeline/item_count.dart';
import 'timeline/timeline_repository.dart';
import 'today/session_action_sheet.dart';
import 'variant_ui.dart';
import 'workout_db.dart';
import 'workout_model.dart';
import 'workout_widgets.dart';
import 'yoga_editor.dart';

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// "Tue 7 Oct".
String shortDay(DateTime d) => '${weekdays[d.weekday - 1].substring(0, 3)} ${d.day} ${_months[d.month - 1]}';

/// Starts a fresh workout from session [r] right now and opens it. When
/// another workout is still running, the new one stays planned for today
/// (and opens) so nothing is lost.
Future<void> startSessionNow(BuildContext context, Routine r, {String? variantId}) async {
  try {
    final w = await TimelineRepository.instance.scheduleSession(r.id, localDate(DateTime.now()), variantId: variantId);
    if (w == null) {
      if (context.mounted) snack(context, 'Save the session first');
      return;
    }
    final other = await WorkoutDb.instance.begin(w);
    if (!context.mounted) return;
    if (other != null) {
      snack(context, '"${other.title}" is still running - "${w.title}" is planned for today');
    } else {
      // 0.12.2: the start GPS fix (at_gym); this path never took one.
      unawaited(locateStart(w, SessionOps.local()));
    }
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => SessionScreen(workout: w)));
  } catch (e) {
    if (context.mounted) snack(context, 'Could not start: $e');
  }
}

/// Date picker -> a planned workout of session [r] on that day. Returns the
/// planned workout (null when cancelled).
Future<Workout?> scheduleSessionOnDay(BuildContext context, Routine r, {String? variantId}) async {
  final today = DateTime.now();
  final d = await showDatePicker(
    context: context,
    initialDate: today.add(const Duration(days: 1)),
    firstDate: DateTime(today.year, today.month, today.day),
    lastDate: today.add(const Duration(days: 365)),
    helpText: 'Schedule "${r.name}"',
    confirmText: 'Schedule',
  );
  if (d == null || !context.mounted) return null;
  try {
    final w = await TimelineRepository.instance.scheduleSession(r.id, localDate(d), variantId: variantId);
    if (context.mounted) {
      snack(context, w == null ? 'Save the session first' : '${r.name} planned for ${shortDay(d)}');
    }
    return w;
  } catch (e) {
    if (context.mounted) snack(context, 'Could not schedule: $e');
    return null;
  }
}

/// "Gym session" or "Yoga session": the first step of creating a session.
Future<String?> askSessionKind(BuildContext context) => showModalBottomSheet<String>(
  context: context,
  showDragHandle: true,
  useSafeArea: true,
  builder: (c) {
    final t = Theme.of(c).textTheme;
    Widget tile(String kind, IconData icon, Color color, String title, String sub) => ListTile(
      key: ValueKey('new-kind-$kind'),
      minTileHeight: 72,
      contentPadding: const EdgeInsets.symmetric(horizontal: 20),
      leading: Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(color: color.withValues(alpha: 0.14), shape: BoxShape.circle),
        child: Icon(icon, color: color),
      ),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 17)),
      subtitle: Text(sub),
      onTap: () => Navigator.pop(c, kind),
    );
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text('New session', style: t.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
          ),
          tile(
            kindGym,
            Icons.fitness_center,
            const Color(0xFFD85A30),
            'Gym session',
            'Exercises with sets, reps and weights',
          ),
          tile(
            kindYoga,
            Icons.self_improvement,
            const Color(0xFF7E57C2),
            'Yoga session',
            'Poses with hold times, in sets',
          ),
          const SizedBox(height: 12),
        ],
      ),
    );
  },
);

/// Opens the editor for a NEW session (auto-assigned distinct colour) of
/// [kind] (asked first when null). Returns the saved session, or null when
/// nothing was entered.
Future<Routine?> createSession(BuildContext context, {String? kind}) async {
  final k = kind ?? await askSessionKind(context);
  if (k == null || !context.mounted) return null;
  final r = Routine(
    name: '',
    kind: k,
    icon: k == kindYoga ? 'self_improvement' : null,
    yoga: k == kindYoga ? YogaBlock() : null,
  );
  final saved = await Navigator.of(context)
      .push<bool>(MaterialPageRoute(builder: (_) => SessionEditorScreen(routine: r, isNew: true)));
  return saved == true ? r : null;
}

/// Full page: app bar, the library and a "New session" button in the thumb
/// zone. Own [DustbinScope] (hold-drag a session up to delete it).
class SessionsLibraryScreen extends StatefulWidget {
  const SessionsLibraryScreen({super.key, this.loader, this.ops});

  /// Test hook: where the sessions come from (default: the local DB).
  final Future<List<Routine>> Function()? loader;

  /// Test hook: the start / plan / log operations (default: the local DB).
  final SessionOps? ops;

  @override
  State<SessionsLibraryScreen> createState() => _SessionsLibraryScreenState();
}

class _SessionsLibraryScreenState extends State<SessionsLibraryScreen> {
  final key = GlobalKey<SessionsLibraryViewState>();

  @override
  Widget build(BuildContext context) {
    final loader = widget.loader;
    return DustbinScope(
      child: Scaffold(
        appBar: AppBar(title: const Text('Sessions')),
        floatingActionButton: FloatingActionButton.extended(
          key: const ValueKey('new-session'),
          onPressed: () => key.currentState?.create(),
          icon: const Icon(Icons.add),
          label: const Text('New session'),
        ),
        body: SessionsLibraryView(key: key, loader: loader, ops: widget.ops),
      ),
    );
  }
}

/// The library list (search + session tiles). Embed it anywhere below a
/// [DustbinScope]; [SessionsLibraryViewState.create] opens a new session.
class SessionsLibraryView extends StatefulWidget {
  const SessionsLibraryView({super.key, this.loader, this.onTap, this.ops});
  final Future<List<Routine>> Function()? loader;

  /// Test hook: what Start now / Start later / log use (default: the local DB).
  final SessionOps? ops;

  /// Tap on a session (default: open the editor).
  final void Function(Routine r)? onTap;

  @override
  State<SessionsLibraryView> createState() => SessionsLibraryViewState();
}

class SessionsLibraryViewState extends State<SessionsLibraryView> {
  List<Routine>? _items;
  final _q = TextEditingController();
  final _hidden = <String>{}; // binned, waiting for the DB to confirm

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    var l = <Routine>[];
    try {
      l = await (widget.loader ?? RoutineDb.instance.all)();
    } catch (_) {} // DB unavailable (tests): empty state
    if (mounted) setState(() => _items = l);
  }

  Future<void> reload() => _load();

  Future<void> create() async {
    final r = await createSession(context);
    await _load();
    if (r != null && mounted) snack(context, 'Session "${r.name}" created');
  }

  Future<void> _edit(Routine r) async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => SessionEditorScreen(routine: r)));
    await _load();
  }

  /// Drag-to-dustbin: no dialog, Undo instead (the tombstone syncs).
  Future<void> _binned(Routine r) async {
    setState(() => _hidden.add(r.id));
    try {
      await RoutineDb.instance.softDelete(r);
    } catch (_) {}
    await _load();
    if (mounted) setState(() => _hidden.remove(r.id));
    if (!mounted) return;
    snack(
      context,
      'Deleted session ${r.name}',
      action: SnackBarAction(
        label: 'UNDO',
        onPressed: () async {
          r.deleted = false;
          try {
            await RoutineDb.instance.save(r);
          } catch (_) {}
          await _load();
        },
      ),
    );
  }

  bool _matches(Routine r, String q) =>
      q.isEmpty ||
      r.name.toLowerCase().contains(q) ||
      r.description.toLowerCase().contains(q) ||
      r.exercises.any((e) => e.name.toLowerCase().contains(q)) ||
      (r.yoga?.poses.any((p) => p.names.values.any((n) => n.toLowerCase().contains(q))) ?? false);

  @override
  Widget build(BuildContext context) {
    final items = _items;
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    if (items == null) return const Center(child: CircularProgressIndicator());
    final q = _q.text.trim().toLowerCase();
    final shown = [
      for (final r in items)
        if (!_hidden.contains(r.id) && _matches(r, q)) r,
    ];
    if (items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.auto_awesome_motion, size: 64, color: scheme.primary),
              const SizedBox(height: 16),
              Text('No sessions yet', style: t.titleLarge),
              const SizedBox(height: 8),
              Text(
                'A session is a reusable plan - e.g. "Push day" or "Morning yoga". '
                'Create one, then start it or schedule it on a day.',
                textAlign: TextAlign.center,
                style: t.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                key: const ValueKey('empty-new-session'),
                style: FilledButton.styleFrom(minimumSize: const Size(220, 52)),
                onPressed: create,
                icon: const Icon(Icons.add),
                label: const Text('Create a session'),
              ),
            ],
          ),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: 96),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: TextField(
            key: const ValueKey('session-search'),
            controller: _q,
            decoration: InputDecoration(
              hintText: 'Search sessions',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _q.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Clear search',
                      icon: const Icon(Icons.close),
                      onPressed: () => setState(_q.clear),
                    ),
              filled: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(28), borderSide: BorderSide.none),
            ),
            onChanged: (_) => setState(() {}),
          ),
        ),
        for (final r in shown)
          DeleteDraggable(
            key: ValueKey('session-${r.id}'),
            intent: DeleteIntent(r.name, () => _binned(r)),
            isCard: true,
            child: SessionTile(
              routine: r,
              onTap: () => widget.onTap == null ? _edit(r) : widget.onTap!(r),
              onStart: () async {
                final ops = widget.ops ?? SessionOps.local();
                await sessionPicked(context, r, date: localDate(ops.clock()), ops: ops, allowDayChange: true);
                await _load();
              },
            ),
          ),
        if (shown.isEmpty)
          Padding(
            padding: const EdgeInsets.all(32),
            child: Text(
              'No session matches "${_q.text.trim()}"',
              textAlign: TextAlign.center,
              style: t.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
          child: Text(
            'Tip: hold a session and drag it up to the bin to delete it.',
            textAlign: TextAlign.center,
            style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }
}

/// One session in a list: colour bar, icon badge, name (+ one line of the
/// description), count chip; optional "Start now" button.
class SessionTile extends StatelessWidget {
  const SessionTile({super.key, required this.routine, this.onTap, this.onStart, this.selected = false});
  final Routine routine;
  final VoidCallback? onTap, onStart;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final r = routine;
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final c = sessionColor(r.color);
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: selected ? BorderSide(color: c, width: 2) : BorderSide.none,
      ),
      child: InkWell(
        onTap: onTap,
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(width: 6, color: c),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 8, 12),
                  child: Row(
                    children: [
                      SessionIconBadge(color: r.color, icon: r.icon),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              r.name.isEmpty ? '(unnamed)' : r.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                            ),
                            if (r.description.trim().isNotEmpty || r.estimatedMin != null)
                              Text(
                                [
                                  if (r.estimatedMin != null) '~${formatEstimate(r.estimatedMin!)}',
                                  if (r.description.trim().isNotEmpty) r.description.trim(),
                                ].join('  -  '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      CountChip(count: sessionCount(r), color: r.color),
                      if (onStart != null)
                        IconButton(
                          key: ValueKey('start-${r.id}'),
                          tooltip: 'Start, plan or log',
                          iconSize: 30,
                          color: c,
                          icon: const Icon(Icons.play_circle_fill),
                          onPressed: onStart,
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Create / edit a session: name, description, estimated minutes, colour +
/// icon, items (the same editors as a workout). Saved as you go; a new
/// session is only stored once something was entered. Bottom bar: Schedule
/// on a day / Start now. Pops true when the session exists.
class SessionEditorScreen extends StatefulWidget {
  const SessionEditorScreen({super.key, required this.routine, this.isNew = false, this.others});
  final Routine routine;
  final bool isNew;

  /// Test hook: the other sessions' colours (default: from the DB).
  final List<SessionColor>? others;

  @override
  State<SessionEditorScreen> createState() => _SessionEditorScreenState();
}

class _SessionEditorScreenState extends State<SessionEditorScreen> {
  Routine get r => widget.routine;
  late final _name = TextEditingController(text: r.name);
  late final _desc = TextEditingController(text: r.description);
  late bool _stored = !widget.isNew;
  List<SessionColor> _others = const [];

  /// ADDENDUM W: the version being edited (null = main) and the list shown
  /// for it (copies; written back by [syncRoutineView] on every save).
  String? _variant;
  late List<Exercise> _view = r.exercisesFor(null);

  void _sync() {
    if (!_yoga) syncRoutineView(r, _variant, _view);
  }

  void _selectVariant(String? id) {
    if (id == _variant) return;
    _sync();
    setState(() {
      _variant = r.variantById(id)?.id;
      _view = r.exercisesFor(_variant);
    });
  }

  Future<void> _newVariant() async {
    _sync();
    final n = await showNewVariantSheet(context, r, from: _variant);
    if (n == null || !mounted) return;
    final v = r.addVariant(n.name, n.from);
    if (v == null) {
      snack(context, 'Could not add "${n.name}"');
      return;
    }
    setState(() {
      _variant = v.id;
      _view = r.exercisesFor(v.id);
    });
    await _save();
  }

  Future<void> _variantMenu(RoutineVariant v) async {
    _sync();
    final res = await editVariant(context, r, v);
    if (res == null || !mounted) return;
    setState(() {
      if (r.variantById(_variant) == null) _variant = null;
      _view = r.exercisesFor(_variant);
    });
    await _save();
  }
  Timer? _debounce;
  bool _popping = false;

  @override
  void initState() {
    super.initState();
    _others = widget.others ?? const [];
    if (widget.others == null) {
      RoutineDb.instance.colors(except: r.id).then((o) {
        if (!mounted) return;
        setState(() {
          _others = o;
          _ensureColor();
        });
      }, onError: (_) {});
    }
    _ensureColor();
  }

  /// New sessions get an auto-picked colour far from every other one.
  void _ensureColor() {
    if (cleanColor(r.color) == null || (!_stored && isTooClose(r.color!, _others) != null)) {
      r.color = assignColor(_others.map((o) => o.color));
    }
    r.icon ??= defaultIcon;
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _name.dispose();
    _desc.dispose();
    super.dispose();
  }

  bool get _hasContent =>
      _name.text.trim().isNotEmpty ||
      _desc.text.trim().isNotEmpty ||
      r.exercises.isNotEmpty ||
      (r.yoga?.poses.isNotEmpty ?? false);

  bool get _yoga => r.isYogaSession && r.yoga != null;

  Future<void> _save() async {
    _debounce?.cancel();
    _sync();
    final y = r.yoga;
    if (_yoga && y != null) {
      // A plan never carries held times; its estimate is the plan's length.
      y.resetResults();
      r.estimatedMin = y.poses.isEmpty ? null : ((y.plannedTotalS + 59) ~/ 60).clamp(1, 600);
    }
    r
      ..name = _name.text.trim().isEmpty && _hasContent ? 'Untitled session' : _name.text.trim()
      ..description = _desc.text.trim();
    if (!_stored && !_hasContent) return;
    try {
      await RoutineDb.instance.save(r); // may adjust an exact duplicate colour
      _stored = true;
    } catch (_) {} // no DB (tests)
    if (mounted) setState(() {});
  }

  void _soon() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 700), _save);
  }

  Future<void> _close() async {
    if (_popping) return;
    _popping = true;
    await _save();
    if (mounted) Navigator.of(context).pop(_stored);
  }

  Future<void> _style() async {
    final c = await showColorIconPicker(
      context,
      color: r.color ?? assignColor(_others.map((o) => o.color)),
      icon: r.icon ?? defaultIcon,
      others: _others,
      name: _name.text,
    );
    if (c == null || !mounted) return;
    setState(() {
      r
        ..color = c.color
        ..icon = c.icon;
    });
    await _save();
  }

  Future<void> _start() async {
    await _save();
    if (!mounted) return;
    if (!_stored) {
      snack(context, 'Give the session a name or an item first');
      return;
    }
    await startSessionNow(context, r, variantId: _variant);
  }

  Future<void> _schedule() async {
    await _save();
    if (!mounted) return;
    if (!_stored) {
      snack(context, 'Give the session a name or an item first');
      return;
    }
    await scheduleSessionOnDay(context, r, variantId: _variant);
  }

  void _estimate(int? m) {
    setState(() => r.estimatedMin = m == null || m <= 0 ? null : m.clamp(5, 600));
    _save();
  }

  Widget _header() {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final est = r.estimatedMin;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AnimatedContainer(duration: const Duration(milliseconds: 300), height: 6, color: sessionColor(r.color)),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Tooltip(
                      message: 'Colour & icon',
                      child: InkResponse(
                        key: const ValueKey('session-style'),
                        radius: 34,
                        onTap: _style,
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            SessionIconBadge(color: r.color, icon: r.icon, size: 60),
                            Positioned(
                              right: -4,
                              bottom: -4,
                              child: CircleAvatar(
                                radius: 12,
                                backgroundColor: scheme.surface,
                                child: Icon(Icons.palette_outlined, size: 16, color: scheme.onSurface),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: TextField(
                        key: const ValueKey('session-name'),
                        controller: _name,
                        autofocus: widget.isNew,
                        textCapitalization: TextCapitalization.words,
                        style: t.headlineSmall,
                        decoration: InputDecoration(
                          hintText: _yoga ? 'Yoga session name' : 'Session name',
                          border: InputBorder.none,
                        ),
                        onChanged: (_) => _soon(),
                        onSubmitted: (_) => _save(),
                      ),
                    ),
                    CountChip(count: sessionCount(r), color: r.color),
                  ],
                ),
                const SizedBox(height: 12),
                DescriptionField(
                  controller: _desc,
                  label: 'Description (optional)',
                  hint: 'Goal, warm-up, notes ...',
                  onChanged: (_) => _soon(),
                ),
                if (!_yoga) const SizedBox(height: 4),
                if (!_yoga)
                  StepperRow(
                    key: const ValueKey('session-estimate'),
                    label: 'Time',
                    value: est == null ? 'none' : '~${formatEstimate(est)}',
                    onDec: () => _estimate(est == null ? null : est - 5),
                    onInc: () => _estimate((est ?? 40) + 5),
                    onTap: () async {
                      final v = await typeNumber(context, 'Estimated minutes (empty = none)', est);
                      if (mounted) _estimate(v?.round());
                    },
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _close();
    },
    child: DustbinScope(
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            _yoga
                ? (widget.isNew ? 'New yoga session' : 'Yoga session')
                : (widget.isNew ? 'New session' : 'Edit session'),
          ),
          leading: BackButton(onPressed: _close),
        ),
        body: _yoga
            ? YogaBlockEditor(
                block: r.yoga!,
                onChanged: () async {
                  setState(() {});
                  _soon();
                },
                header: _header(),
              )
            : ExerciseList(
                key: ValueKey('session-items-$_variant'),
                items: _view,
                save: _save,
                onChanged: () => setState(() {}),
                header: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _header(),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                      child: Text('Versions', style: Theme.of(context).textTheme.titleSmall),
                    ),
                    VariantChips(
                      routine: r,
                      selected: _variant,
                      onSelected: _selectVariant,
                      onAdd: _newVariant,
                      onLongPress: _variantMenu,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 6, 20, 6),
                      child: Text(
                        _variant == null
                            ? 'Planned items. Workouts started from this session begin with these; '
                                  'hold a card and drag it up to the bin to delete it. A variant keeps '
                                  'the same exercises with its own sets; hold a variant to rename or delete it.'
                            : 'Editing "${variantLabel(r, _variant)}": set changes apply to this variant only; '
                                  'names and new or removed exercises apply to every version.',
                        key: const ValueKey('variant-hint'),
                        style: Theme.of(context).textTheme.bodySmall
                            ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                      ),
                    ),
                  ],
                ),
              ),
        bottomNavigationBar: SafeArea(
          minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Row(
            children: [
              Expanded(
                child: FilledButton.tonalIcon(
                  key: const ValueKey('session-schedule'),
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                  onPressed: _schedule,
                  icon: const Icon(Icons.event),
                  label: const Text('Schedule'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  key: const ValueKey('session-start'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(56),
                    backgroundColor: sessionColor(r.color),
                    foregroundColor: Color(textColorOn(r.color ?? neutralColor)),
                  ),
                  onPressed: _start,
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('Start now'),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
