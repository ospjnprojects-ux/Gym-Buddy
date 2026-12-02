/// YOGA EDITOR (ADDENDUM P, Phone UI): define the poses of a yoga block -
/// each with its own HOLD time - the number of SETS (rounds through all
/// poses) and the TRANSITION gap. Used by
///   * the yoga SESSION editor (sessions library, kind "yoga"),
///   * the yoga BLOCK item of a gym session ([showYogaPicker] /
///     [showYogaEditor] open [YogaItemEditorScreen]),
///   * a yoga workout's own page (poses stay editable, held times shown).
///
/// Poses come from the three-script dictionary (search in any script; each
/// result shows the three names) or are typed as a custom pose, stored in
/// the user's yoga language. Reorder by the drag handle; delete by holding a
/// pose and dragging it up to the bin (Undo). The language bar switches pose
/// names and the terms Set / Pose / Time; every other label is app chrome.
library;

import 'package:flutter/material.dart';

import 'description_widgets.dart';
import 'drag_delete.dart';
import 'h_chips.dart';
import 'presets/yoga_poses.dart';
import 'steppers.dart' show RepeatButton, typeNumber;
import 'workout_model.dart';
import 'workout_widgets.dart' show snack;
import 'yoga_terms.dart';
import 'yoga_ui.dart';

// ------------------------------------------------------------ block editor

/// Reorderable pose list with the plan controls (language bar, sets,
/// transition, total time) above it and "+ Pose" below. Changes are made in
/// place on [block]; [onChanged] persists them. Needs a [DustbinScope] above
/// it for hold-drag delete.
class YogaBlockEditor extends StatefulWidget {
  const YogaBlockEditor({
    super.key,
    required this.block,
    required this.onChanged,
    this.header,
    this.belowPlan,
    this.showResults = false,
    this.autoOpenSearch = false,
    this.bottomPadding = 24,
  });
  final YogaBlock block;
  final Future<void> Function() onChanged;

  /// Above the plan card (the session header).
  final Widget? header;

  /// Between the plan card and the poses (e.g. the run button).
  final Widget? belowPlan;

  /// Show the seconds actually held under each pose.
  final bool showResults;

  /// Open the pose search right away (a new, empty block).
  final bool autoOpenSearch;
  final double bottomPadding;

  @override
  State<YogaBlockEditor> createState() => YogaBlockEditorState();
}

class YogaBlockEditorState extends State<YogaBlockEditor> {
  YogaBlock get b => widget.block;

  /// Stable list keys for the poses (a pose has no id of its own).
  final _ids = <YogaPose, int>{};
  int _next = 0;
  int _idOf(YogaPose p) => _ids.putIfAbsent(p, () => _next++);

  @override
  void initState() {
    super.initState();
    if (widget.autoOpenSearch) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) openSearch();
      });
    }
  }

  Future<void> _changed() async {
    if (mounted) setState(() {});
    await widget.onChanged();
  }

  void _sets(int v) {
    b.sets = v.clamp(1, maxYogaSets);
    b.normalize();
    _changed();
  }

  void _transition(int v) {
    b.transitionS = v.clamp(0, maxTransitionS);
    _changed();
  }

  /// The dictionary search (adds as you tap; stays open).
  Future<void> openSearch() => showPoseSearch(
    context,
    onAdd: (p) {
      b.addPose(p);
      _changed();
    },
  );

  Future<void> _editPose(int i) async {
    final p = b.poses[i];
    final r = await showHoldSheet(context, p);
    if (r == null || !mounted) return;
    if (r.all) {
      b.setAllHolds(r.holdS);
    } else {
      p.holdS = r.holdS.clamp(1, maxHoldS);
    }
    if (r.name != null && p.isCustom) {
      p.names[YogaPrefs.language.value.code] = r.name!;
    }
    await _changed();
  }

  void _remove(YogaPose p) {
    final i = b.poses.indexOf(p);
    if (i < 0 || !mounted) return;
    final lang = YogaPrefs.language.value;
    final row = b.results == null ? null : [for (final r in b.results!) i < r.length ? r[i] : null];
    b.removePoseAt(i);
    _changed();
    snack(
      context,
      'Removed ${yogaName(p, lang)}',
      action: SnackBarAction(
        label: 'UNDO',
        onPressed: () {
          if (b.poses.contains(p)) return;
          final at = i.clamp(0, b.poses.length);
          b.poses.insert(at, p);
          if (b.results != null) {
            for (var s = 0; s < b.results!.length; s++) {
              final cell = row != null && s < row.length ? row[s] : null;
              b.results![s].insert(at.clamp(0, b.results![s].length), cell);
            }
          }
          b.normalize();
          _changed();
        },
      ),
    );
  }

  void _reorder(int from, int to) {
    if (from == to) return;
    b.movePose(from, to);
    _changed();
  }

  Widget _plan(BuildContext context, YogaLanguage lang) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final terms = YogaTerms.of(lang);
    return Card(
      key: const ValueKey('yoga-plan'),
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Center(child: YogaLanguageBar()),
            const SizedBox(height: 10),
            _CountRow(
              key: const ValueKey('yoga-sets'),
              label: terms.set,
              value: '${b.sets}',
              onDec: () => _sets(b.sets - 1),
              onInc: () => _sets(b.sets + 1),
              onTap: () async {
                final v = await typeNumber(context, terms.set, b.sets);
                if (v != null && mounted) _sets(v.round());
              },
            ),
            _CountRow(
              key: const ValueKey('yoga-transition'),
              label: 'Transition',
              value: holdLabel(b.transitionS),
              onDec: () => _transition(b.transitionS - 1),
              onInc: () => _transition(b.transitionS + 1),
              onTap: () async {
                final v = await typeNumber(context, 'Transition (seconds)', b.transitionS);
                if (v != null && mounted) _transition(v.round());
              },
            ),
            Divider(height: 18, color: scheme.outlineVariant.withValues(alpha: 0.6)),
            Row(
              children: [
                Text(terms.time, style: t.titleMedium),
                const Spacer(),
                Text(
                  '${b.poseCount} ${terms.poses}  ·  ${holdLabel(b.plannedTotalS)}',
                  key: const ValueKey('yoga-total'),
                  style: t.titleMedium?.copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(width: 6),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _footer(BuildContext context, YogaLanguage lang) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final empty = b.poses.isEmpty;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 6, 16, widget.bottomPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FilledButton.tonalIcon(
            key: const ValueKey('yoga-add-pose'),
            style: FilledButton.styleFrom(
              minimumSize: Size.fromHeight(empty ? 72 : 56),
              backgroundColor: scheme.primaryContainer,
              foregroundColor: scheme.onPrimaryContainer,
            ),
            onPressed: openSearch,
            icon: const Icon(Icons.add),
            label: Text(YogaTerms.of(lang).pose, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              empty
                  ? 'Add poses from the dictionary or type your own'
                  : 'Drag the handle to reorder; hold a pose and drag it up to the bin to remove it.',
              textAlign: TextAlign.center,
              style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => YogaLang(
    builder: (context, lang) => ReorderableListView.builder(
      key: const ValueKey('yoga-editor'),
      header: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [?widget.header, _plan(context, lang), ?widget.belowPlan],
      ),
      footer: _footer(context, lang),
      buildDefaultDragHandles: false,
      itemCount: b.poses.length,
      onReorderItem: _reorder,
      itemBuilder: (context, i) {
        final p = b.poses[i];
        return DeleteDraggable(
          key: ValueKey('yoga-pose-${_idOf(p)}'),
          intent: DeleteIntent(yogaName(p, lang), () => _remove(p)),
          isCard: true,
          child: PoseRow(
            index: i,
            pose: p,
            lang: lang,
            held: widget.showResults ? _held(i) : const [],
            onTap: () => _editPose(i),
          ),
        );
      },
    ),
  );

  List<int?> _held(int i) => [for (final r in b.results ?? const <List<int?>>[]) i < r.length ? r[i] : null];
}

/// "Label   (-)  value  (+)" with big touch targets (tap the value to type).
class _CountRow extends StatelessWidget {
  const _CountRow({
    super.key,
    required this.label,
    required this.value,
    required this.onDec,
    required this.onInc,
    required this.onTap,
  });
  final String label, value;
  final VoidCallback onDec, onInc, onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(child: Text(label, style: t.titleMedium)),
          RepeatButton(icon: Icons.remove, onStep: onDec),
          InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              width: 76,
              height: 48,
              child: Center(
                child: Text(
                  value,
                  style: t.headlineSmall?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                ),
              ),
            ),
          ),
          RepeatButton(icon: Icons.add, onStep: onInc),
        ],
      ),
    );
  }
}

/// One pose card: drag handle, number, the name in the yoga script with the
/// other scripts below, the held times (workouts) and the hold pill.
class PoseRow extends StatelessWidget {
  const PoseRow({
    super.key,
    required this.index,
    required this.pose,
    required this.lang,
    this.held = const [],
    this.onTap,
  });
  final int index;
  final YogaPose pose;
  final YogaLanguage lang;
  final List<int?> held;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final name = yogaName(pose, lang);
    final others = otherNames(pose.names, lang, main: name);
    final done = held.where((h) => h != null).toList();
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: InkWell(
        key: ValueKey('yoga-pose-tap-$index'),
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 72),
          child: Row(
            children: [
              ReorderableDragStartListener(
                index: index,
                child: SizedBox(
                  width: 44,
                  height: 72,
                  child: Tooltip(
                    message: 'Drag to reorder',
                    child: Icon(Icons.drag_indicator, color: scheme.outline),
                  ),
                ),
              ),
              Container(
                width: 28,
                height: 28,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: scheme.primaryContainer, shape: BoxShape.circle),
                child: Text(
                  '${index + 1}',
                  style: t.labelLarge?.copyWith(color: scheme.onPrimaryContainer, fontWeight: FontWeight.w800),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name.isEmpty ? 'Unnamed pose' : name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: t.titleMedium?.copyWith(fontWeight: FontWeight.w600, height: 1.25),
                      ),
                      if (others.isNotEmpty)
                        Text(
                          others,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      if (done.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            'Held ${done.map((h) => holdLabel(h!)).join(' · ')}',
                            key: ValueKey('yoga-held-$index'),
                            style: t.bodySmall?.copyWith(
                              color: scheme.primary,
                              fontWeight: FontWeight.w600,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(left: 8, right: 12),
                child: Container(
                  key: ValueKey('yoga-hold-$index'),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(color: scheme.secondaryContainer, borderRadius: BorderRadius.circular(20)),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.timer_outlined, size: 16, color: scheme.onSecondaryContainer),
                      const SizedBox(width: 4),
                      Text(
                        holdLabel(pose.holdS),
                        style: t.titleSmall?.copyWith(
                          color: scheme.onSecondaryContainer,
                          fontWeight: FontWeight.w700,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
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

// ------------------------------------------------------------ hold sheet

typedef HoldChoice = ({int holdS, bool all, String? name});

/// A pose's hold time: (-) value (+) (5 s steps, hold to repeat, tap to
/// type seconds), quick chips 0:15 0:30 1:00 2:00, "Same for every pose";
/// a custom pose can be renamed here (in the yoga language).
Future<HoldChoice?> showHoldSheet(BuildContext context, YogaPose pose) => showModalBottomSheet<HoldChoice>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  useSafeArea: true,
  builder: (_) => HoldSheet(pose: pose),
);

class HoldSheet extends StatefulWidget {
  const HoldSheet({super.key, required this.pose});
  final YogaPose pose;

  @override
  State<HoldSheet> createState() => _HoldSheetState();
}

class _HoldSheetState extends State<HoldSheet> {
  late int _s = widget.pose.holdS;
  late final _name = TextEditingController(text: poseName(widget.pose, YogaPrefs.language.value));

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _set(int v) => setState(() => _s = v.clamp(1, maxHoldS));

  void _done({bool all = false}) {
    final n = _name.text.trim();
    Navigator.pop<HoldChoice>(context, (holdS: _s, all: all, name: widget.pose.isCustom && n.isNotEmpty ? n : null));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return YogaLang(
      builder: (context, lang) {
        final terms = YogaTerms.of(lang);
        final step = _s >= 120 ? 15 : 5;
        return Padding(
          padding: EdgeInsets.fromLTRB(20, 0, 20, MediaQuery.viewInsetsOf(context).bottom + 16),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.pose.isCustom)
                  TextField(
                    key: const ValueKey('hold-name'),
                    controller: _name,
                    textCapitalization: TextCapitalization.words,
                    style: t.titleLarge,
                    decoration: InputDecoration(labelText: terms.pose, border: const OutlineInputBorder()),
                  )
                else
                  Text(
                    yogaName(widget.pose, lang),
                    textAlign: TextAlign.center,
                    style: t.titleLarge?.copyWith(fontWeight: FontWeight.w700),
                  ),
                const SizedBox(height: 18),
                Text(
                  terms.time,
                  textAlign: TextAlign.center,
                  style: t.labelLarge?.copyWith(color: scheme.onSurfaceVariant),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    RepeatButton(icon: Icons.remove, onStep: () => _set(_s - step)),
                    InkWell(
                      key: const ValueKey('hold-value'),
                      borderRadius: BorderRadius.circular(12),
                      onTap: () async {
                        final v = await typeNumber(context, 'Hold (seconds)', _s);
                        if (v != null && mounted) _set(v.round());
                      },
                      child: SizedBox(
                        width: 170,
                        height: 84,
                        child: Center(
                          child: Text(
                            holdLabel(_s),
                            style: t.displayMedium?.copyWith(
                              fontWeight: FontWeight.w300,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                      ),
                    ),
                    RepeatButton(icon: Icons.add, onStep: () => _set(_s + step)),
                  ],
                ),
                const SizedBox(height: 10),
                Center(
                  child: HChips(
                    key: const ValueKey('hold-quick'),
                    children: [
                      for (final q in yogaQuickHolds)
                        ChoiceChip(
                          key: ValueKey('hold-quick-$q'),
                          label: Text(holdLabel(q), style: const TextStyle(fontSize: 16)),
                          selected: _s == q,
                          onSelected: (_) => _set(q),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        key: const ValueKey('hold-all'),
                        style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                        onPressed: () => _done(all: true),
                        child: const Text('Same for all', maxLines: 1),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        key: const ValueKey('hold-done'),
                        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                        onPressed: _done,
                        child: const Text('Done', style: TextStyle(fontSize: 17)),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

// ----------------------------------------------------------- pose search

/// The dictionary in all three scripts: search (any script, with or without
/// diacritics), tap to ADD (the sheet stays open and counts), or add the
/// typed text as your own pose (stored in the yoga language).
Future<void> showPoseSearch(BuildContext context, {required void Function(YogaPose p) onAdd}) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (_) => PoseSearchSheet(onAdd: onAdd),
    );

class PoseSearchSheet extends StatefulWidget {
  const PoseSearchSheet({super.key, required this.onAdd});
  final void Function(YogaPose p) onAdd;

  @override
  State<PoseSearchSheet> createState() => _PoseSearchSheetState();
}

class _PoseSearchSheetState extends State<PoseSearchSheet> {
  final _q = TextEditingController();
  final _added = <String, int>{}; // dictionary key / custom name -> times added
  int _count = 0;

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  void _add(String id, YogaPose p) {
    widget.onAdd(p);
    setState(() {
      _added[id] = (_added[id] ?? 0) + 1;
      _count++;
    });
  }

  void _custom(YogaLanguage lang) {
    final n = _q.text.trim();
    if (n.isEmpty) return;
    _add('custom:$n', YogaPose.custom(n, lang: lang.code, holdS: defaultHoldS));
    _q.clear();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return YogaLang(
      builder: (context, lang) {
        final terms = YogaTerms.of(lang);
        final q = _q.text.trim();
        final hits = searchYogaPoses(q);
        final exact = hits.any((d) => [d.sa, d.te, d.en, poseLatin(d)].any((n) => n.toLowerCase() == q.toLowerCase()));
        return SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.88,
          child: Padding(
            padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 12, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _count == 0 ? '+ ${terms.pose}' : '+ ${terms.posesLabel(_count)}',
                          key: const ValueKey('pose-search-count'),
                          style: t.titleLarge?.copyWith(fontWeight: FontWeight.w700),
                        ),
                      ),
                      FilledButton(
                        key: const ValueKey('pose-search-done'),
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Done'),
                      ),
                    ],
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 6),
                  child: Center(child: YogaLanguageBar(compact: true)),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                  child: TextField(
                    key: const ValueKey('yoga-search'),
                    controller: _q,
                    textInputAction: TextInputAction.done,
                    decoration: InputDecoration(
                      hintText: 'Search in any script, or type your own',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: q.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'Clear',
                              icon: const Icon(Icons.close),
                              onPressed: () => setState(_q.clear),
                            ),
                      filled: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(28), borderSide: BorderSide.none),
                    ),
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (_) {
                      if (hits.isEmpty) _custom(lang);
                    },
                  ),
                ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.only(bottom: 24),
                    children: [
                      if (q.isNotEmpty && !exact && hits.isEmpty) _customTile(context, q, lang),
                      for (final d in hits) _hit(context, d, lang),
                      if (q.isNotEmpty && !exact && hits.isNotEmpty) _customTile(context, q, lang),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _customTile(BuildContext context, String q, YogaLanguage lang) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      key: const ValueKey('yoga-custom'),
      minTileHeight: 64,
      leading: CircleAvatar(
        backgroundColor: scheme.secondaryContainer,
        child: Icon(Icons.edit_outlined, color: scheme.onSecondaryContainer),
      ),
      title: Text('"$q"', style: const TextStyle(fontWeight: FontWeight.w700)),
      subtitle: Text('Add as your own ${YogaTerms.of(lang).pose.toLowerCase()}'),
      onTap: () => _custom(lang),
    );
  }

  Widget _hit(BuildContext context, PoseDef d, YogaLanguage lang) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final n = _added[d.key] ?? 0;
    final main = defName(d, lang);
    final others = otherNames(d.names, lang, main: main);
    return ListTile(
      key: ValueKey('yoga-pick-${d.key}'),
      minTileHeight: 68,
      contentPadding: const EdgeInsets.symmetric(horizontal: 20),
      title: Text(main, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
      subtitle: Text(others, maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            holdLabel(d.holdS),
            style: t.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(width: 10),
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 180),
            child: n == 0
                ? Icon(Icons.add_circle_outline, key: const ValueKey('add'), color: scheme.primary)
                : CircleAvatar(
                    key: ValueKey('n$n'),
                    radius: 13,
                    backgroundColor: scheme.primary,
                    child: Text(
                      '$n',
                      style: TextStyle(color: scheme.onPrimary, fontSize: 13, fontWeight: FontWeight.w800),
                    ),
                  ),
          ),
        ],
      ),
      onTap: () => _add(d.key, d.toPose()),
    );
  }
}

// ---------------------------------------------------- gym-session blocks

/// "Add yoga block" (gym sessions, Timeline): a new yoga block item in the
/// editor page, the pose search open. Returns the item or null.
Future<Exercise?> showYogaPicker(BuildContext context) =>
    showYogaEditor(context, Exercise(name: '', type: typeYoga, category: 'bodyweight', yoga: YogaBlock()), isNew: true);

/// Edits a yoga block item on a copy. Returns the saved item (same id when
/// editing) or null when nothing was kept.
Future<Exercise?> showYogaEditor(BuildContext context, Exercise item, {bool isNew = false}) => Navigator.of(context)
    .push<Exercise>(
      MaterialPageRoute(
        builder: (_) => YogaItemEditorScreen(initial: item, isNew: isNew),
      ),
    );

/// Full page for a yoga block inside a gym session: name, description and
/// the [YogaBlockEditor]. Back or "Done" keeps it (a block needs a pose).
class YogaItemEditorScreen extends StatefulWidget {
  const YogaItemEditorScreen({super.key, required this.initial, this.isNew = false});
  final Exercise initial;
  final bool isNew;

  @override
  State<YogaItemEditorScreen> createState() => _YogaItemEditorScreenState();
}

class _YogaItemEditorScreenState extends State<YogaItemEditorScreen> {
  late final Exercise e = widget.initial.copy()..setType(typeYoga);
  late final _name = TextEditingController(text: e.name);
  late final _desc = TextEditingController(text: e.description);
  bool _popping = false;

  @override
  void dispose() {
    _name.dispose();
    _desc.dispose();
    super.dispose();
  }

  Exercise? _result() {
    final b = e.yoga;
    if (b.poses.isEmpty) return null;
    if (widget.isNew) b.resetResults();
    final lang = YogaPrefs.language.value;
    final name = _name.text.trim();
    final fallback = yogaName(b.poses.first, lang);
    return Exercise.fromJson({...e.toJson(), 'id': widget.isNew ? e.id : widget.initial.id})
      ..name = name.isNotEmpty ? name : (b.poses.length == 1 && fallback.isNotEmpty ? fallback : 'Yoga')
      ..description = _desc.text.trim();
  }

  void _close() {
    if (_popping) return;
    _popping = true;
    final r = _result();
    if (r == null && !widget.isNew && mounted) {
      snack(context, 'A yoga block needs at least one pose - nothing changed');
    }
    Navigator.of(context).pop(r);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: DustbinScope(
        child: Scaffold(
          appBar: AppBar(
            title: Text(widget.isNew ? 'New yoga block' : 'Yoga block'),
            leading: BackButton(onPressed: _close),
          ),
          body: YogaBlockEditor(
            block: e.yoga,
            autoOpenSearch: widget.isNew && e.yoga.poses.isEmpty,
            onChanged: () async {},
            header: Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    key: const ValueKey('yoga-name'),
                    controller: _name,
                    textCapitalization: TextCapitalization.words,
                    style: t.headlineSmall,
                    decoration: const InputDecoration(hintText: 'Block name (optional)', border: InputBorder.none),
                  ),
                  DescriptionField(controller: _desc, label: 'Description (optional)', hint: 'Notes, focus ...'),
                ],
              ),
            ),
          ),
          bottomNavigationBar: SafeArea(
            minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: FilledButton.icon(
              key: const ValueKey('yoga-save'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
              onPressed: _close,
              icon: const Icon(Icons.check),
              label: Text(widget.isNew ? 'Add to session' : 'Done', style: const TextStyle(fontSize: 17)),
            ),
          ),
        ),
      ),
    );
  }
}
