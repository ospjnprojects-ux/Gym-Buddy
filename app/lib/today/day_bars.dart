/// The pieces of the Timeline rows: date headers, the shared helpers of the
/// workout cards (pencil, centred action, time summary, details list), day
/// mark chips and the grey "No workout logged" bar. The workout card itself
/// is [ExpandingSessionCard] (session_card.dart); the colour lanes are drawn
/// by the wheel (lanes.dart).
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../day_marks.dart';
import '../drag_delete.dart';
import '../machine_ui.dart' show ExerciseTags;
import '../pickers.dart' show markIcon;
import '../presets/day_mark_presets.dart';
import '../reminders_ui/reminder_hub.dart' show GymGlance;
import '../session_style.dart';
import '../timeline/color_engine.dart';
import '../timeline/day_timeline.dart';
import '../timeline/lane_engine.dart';
import '../workout_model.dart';
import '../yoga_terms.dart';
import '../yoga_ui.dart';
import 'backdrop.dart';
import 'feel.dart';
import 'lanes.dart';
import 'session_card.dart';

/// Height of a collapsed bar.
const barHeight = 60.0;

/// Height of a day's date header.
const dayHeaderHeight = 40.0;

/// Space between rows of a day / after a day's last row.
const pieceGap = 8.0, dayGap = 14.0;

/// Height of a day-mark row and of the grey untracked bar.
const markRowHeight = 46.0, untrackedHeight = 52.0;

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

/// Local midnight of "YYYY-MM-DD".
DateTime dateOf(String iso) => DateTime.parse(iso);

/// "Tue 7 Oct".
String dayLabel(String iso) {
  final d = dateOf(iso);
  return '${_days[d.weekday - 1]} ${d.day} ${_months[d.month - 1]}';
}

/// "YYYY-MM-DD" [n] days after [iso] (negative = before).
String addDays(String iso, int n) {
  final d = dateOf(iso);
  return localDate(DateTime(d.year, d.month, d.day + n));
}

/// Whole days from [a] to [b].
int daysBetween(String a, String b) {
  final x = dateOf(a), y = dateOf(b);
  return DateTime.utc(y.year, y.month, y.day).difference(DateTime.utc(x.year, x.month, x.day)).inDays;
}

/// Everything a row needs from the screen: lanes, expansion and actions.
class TimelineCtx {
  const TimelineCtx({
    required this.today,
    required this.layout,
    required this.expansion,
    required this.largeHeight,
    required this.expand,
    required this.collapse,
    required this.toggleDetails,
    required this.add,
    required this.start,
    required this.open,
    required this.repeat,
    required this.delete,
    required this.mark,
    required this.clearMark,
    this.engine,
    this.historyFrom,
    this.detailsKey,
    this.gym,
  });

  final String today;

  /// 0.11.0: gym-time chips of done workouts and today's ETA line (null = none).
  final GymGlance? gym;
  final LaneEngine? engine;
  final LaneLayout layout;

  /// Which card is open (animated); today's cards are pinned open.
  final ExpansionDriver expansion;

  /// Height of a large card (today's, an expanded bar).
  final double largeHeight;

  /// The card (workout id) showing its exercises instead of the summary.
  final String? detailsKey;

  /// First day of the user's history: older empty days stay quiet instead
  /// of "No workout logged" (never nag about days before the first workout).
  final String? historyFrom;

  final void Function(String key) expand, toggleDetails;
  final VoidCallback collapse;
  final void Function(String date) add;
  final Future<void> Function(Workout w) start, open, repeat, delete;
  final Future<void> Function(String date, DayMark? existing) mark;
  final Future<void> Function(DayMark m) clearMark;

  int slotOf(String? session) =>
      session == null || session.isEmpty || engine == null ? -1 : engine!.slotOf(session);

  DayLanes lanesFor(String date, List<String?> pieceSessions) =>
      engine == null ? DayLanes.empty : DayLanes(engine!.laneStateForDate(date), pieceSessions);

  bool isUntracked(DayEntry e) =>
      e.derivedStatus == DayStatus.untracked && historyFrom != null && e.date.compareTo(historyFrom!) >= 0;
}

// --------------------------------------------------------------- headers

/// An opaque band behind a header: rows tucked behind the focused card go
/// behind its header too (the wheel), never through its text. Its top edge
/// is soft, so a tucked row fades away instead of being cut by a line.
class HeaderBand extends StatelessWidget {
  const HeaderBand({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final s = TimelineSurface.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const [0, 0.34],
          colors: [s.withValues(alpha: 0), s],
        ),
      ),
      child: child,
    );
  }
}

/// "Tue 7 Oct" with a "+" (add to this day).
class DayHeader extends StatelessWidget {
  const DayHeader({super.key, required this.date, required this.ctx, this.dim = false});
  final String date;
  final TimelineCtx ctx;
  final bool dim;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final d = dateOf(date);
    final weekend = d.weekday >= 6;
    final color = scheme.onSurfaceVariant.withValues(alpha: dim ? 0.55 : 1);
    return HeaderBand(
      child: SizedBox(
        height: dayHeaderHeight,
        child: Row(
          children: [
            Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: _days[d.weekday - 1],
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        color: weekend ? scheme.primary.withValues(alpha: dim ? 0.55 : 0.9) : color,
                      ),
                    ),
                    TextSpan(text: '  ${d.day} ${_months[d.month - 1]}'),
                    if (d.month == 1 && d.day == 1) TextSpan(text: '  ${d.year}'),
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.labelLarge?.copyWith(color: color, letterSpacing: 0.3),
              ),
            ),
            IconButton(
              key: ValueKey('add-$date'),
              tooltip: 'Add to ${dayLabel(date)}',
              onPressed: () => ctx.add(date),
              visualDensity: VisualDensity.compact,
              iconSize: 22,
              color: scheme.onSurfaceVariant.withValues(alpha: dim ? 0.6 : 0.9),
              icon: const Icon(Icons.add_circle_outline),
            ),
          ],
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ bars

String statusLabel(Workout w) => w.isRunning
    ? 'Running'
    : w.isDone
    ? 'Done'
    : 'Planned';

/// "07:10–08:25  ·  1h 15m"
String timeSpan(Workout w) =>
    '${localTime(w.startAt)}–${localTime(w.endAt)}  ·  ${formatSpan(w.elapsed())}';

/// A workout row's card: hold-drag to the top bin deletes it.
class WorkoutBar extends StatelessWidget {
  const WorkoutBar({super.key, required this.w, required this.ctx, this.hero = false});
  final Workout w;
  final TimelineCtx ctx;
  final bool hero;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    // An explicit height: the lifted copy (in the overlay) keeps the size.
    builder: (context, box) => DeleteDraggable(
      intent: DeleteIntent(w.title, () => ctx.delete(w)),
      isCard: true,
      child: SizedBox(
        height: box.hasBoundedHeight ? box.maxHeight : barHeight,
        child: ExpandingSessionCard(w: w, ctx: ctx, hero: hero),
      ),
    ),
  );
}

/// The session icon; done gets a small check, running a small play dot.
class StatusBadge extends StatelessWidget {
  const StatusBadge({super.key, required this.w, required this.size});
  final Workout w;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final c = sessionColor(w.color);
    final mark = w.isDone
        ? Icons.check_circle
        : w.isRunning
        ? Icons.play_circle
        : null;
    return SizedBox(
      width: size + 4,
      height: size + 4,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(left: 0, top: 2, child: SessionIconBadge(color: w.color, icon: w.icon, size: size)),
          if (mark != null)
            Positioned(
              right: -2,
              bottom: -2,
              child: Container(
                decoration: BoxDecoration(color: scheme.surface, shape: BoxShape.circle),
                padding: const EdgeInsets.all(1),
                child: Icon(mark, size: 15, color: w.isRunning ? Colors.green.shade600 : c),
              ),
            ),
        ],
      ),
    );
  }
}

/// The pencil (ADDENDUM N item 5): top right of every large card, 48 dp,
/// no label; opens the full workout page.
class EditPencil extends StatelessWidget {
  const EditPencil({super.key, required this.onPressed, required this.color});
  final VoidCallback onPressed;
  final Color color;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: 'Edit workout',
    onPressed: onPressed,
    color: color,
    iconSize: 22,
    style: IconButton.styleFrom(minimumSize: const Size.square(48), fixedSize: const Size.square(48)),
    icon: const Icon(Icons.edit_outlined),
  );
}

/// Width of a centred bottom action: never narrower than the old "Repeat
/// today" button (about two thirds of the row), never wider than the row.
double centredActionWidth(double row) => math.min(row, math.max(row * centredActionFraction, centredActionMin));

/// One centred action at the bottom of a large card.
class CentredAction extends StatelessWidget {
  const CentredAction({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => Center(
      child: SizedBox(width: centredActionWidth(box.maxWidth), child: child),
    ),
  );
}

/// "1h 15m" (done), "~1h 10m" (planned), "Started 08:20" (running).
String timeSummary(Workout w) {
  if (w.isDone) return formatSpan(w.elapsed());
  if (w.isRunning) return 'Started ${localTime(w.startAt)}';
  return w.estimate != null ? '~${formatEstimate(w.estimatedMin!)}' : 'Planned';
}

IconData timeIcon(Workout w) => w.isDone
    ? Icons.timer_outlined
    : w.isRunning
    ? Icons.play_circle_outline
    : Icons.timelapse;

/// "Details v": the tap-to-toggle hint of a large card.
class DetailsHint extends StatelessWidget {
  const DetailsHint({super.key, required this.open, required this.color});
  final bool open;
  final Color color;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(open ? 'Hide' : 'Details', style: Theme.of(context).textTheme.labelMedium?.copyWith(color: color)),
      AnimatedRotation(
        turns: open ? 0.5 : 0,
        duration: const Duration(milliseconds: heroDetailsMs),
        curve: Curves.easeOutCubic,
        child: Icon(Icons.expand_more, size: 18, color: color),
      ),
    ],
  );
}

/// Description, estimate / gym / time, then every item with a compact
/// summary ("12x3 @ 40kg", "5.2 km - 30:00", "3 x 1:00", flow poses).
class WorkoutDetails extends StatelessWidget {
  const WorkoutDetails({
    super.key,
    required this.w,
    required this.fg,
    required this.muted,
    required this.accent,
    this.big = false,
  });
  final Workout w;
  final Color fg, muted, accent;

  /// Inside a large card: bigger rows, type and icons (0.9.1).
  final bool big;

  static IconData typeIcon(Exercise e) => e.isYoga
      ? Icons.self_improvement
      : e.isCardio
      ? Icons.directions_run
      : Icons.fitness_center;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final meta = <(IconData, String)>[
      if (w.isDone) (Icons.schedule, timeSpan(w)),
      if (w.isRunning) (Icons.play_circle_outline, 'Started ${localTime(w.startAt)}'),
      if (!w.isDone && w.estimate != null) (Icons.timelapse, '~${formatEstimate(w.estimatedMin!)}'),
      if (w.gymName != null) (Icons.place_outlined, w.gymName!),
    ];
    final rowPad = big ? 9.0 : 5.0, icon = big ? 22.0 : 18.0;
    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (w.description.trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(w.description.trim(), style: t.bodyMedium?.copyWith(color: muted)),
          ),
        if (meta.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Wrap(
              spacing: 14,
              runSpacing: 4,
              children: [
                for (final (icon, text) in meta)
                  Text.rich(
                    TextSpan(
                      children: [
                        WidgetSpan(
                          alignment: PlaceholderAlignment.middle,
                          child: Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: Icon(icon, size: 16, color: accent),
                          ),
                        ),
                        TextSpan(text: text),
                      ],
                    ),
                    style: t.bodySmall?.copyWith(color: fg, fontWeight: FontWeight.w600),
                  ),
              ],
            ),
          ),
        if (w.yoga != null)
          Padding(
            key: const ValueKey('details-yoga'),
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: YogaPoseLines(block: w.yoga!, fg: fg, muted: muted, accent: accent),
          ),
        if (w.exercises.isEmpty && w.yoga == null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(
              'No items yet - add them on the full page or with + on this day.',
              style: t.bodySmall?.copyWith(color: muted),
            ),
          ),
        for (final e in w.exercises)
          Padding(
            padding: EdgeInsets.symmetric(vertical: rowPad),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(e.done ? Icons.check_circle : typeIcon(e), size: icon, color: accent),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        e.isCardio ? e.title : (e.name.isEmpty ? 'Item' : e.name),
                        style: t.bodyMedium?.copyWith(color: fg, fontWeight: FontWeight.w600),
                      ),
                      if (e.isYoga && e.yoga.poses.isNotEmpty)
                        Text(
                          e.yoga.poses.map((p) => yogaName(p, YogaPrefs.language.value)).join('  ›  '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: t.bodySmall?.copyWith(color: muted),
                        ),
                      // The small machine chip + muscle chips (ADDENDUM O).
                      if (ExerciseTags.has(e)) ExerciseTags(exercise: e, color: fg, maxMuscles: 3),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 160),
                  child: Text(
                    e.isYoga ? yogaBlockSummary(e.yoga, YogaPrefs.language.value) : e.setsText,
                    textAlign: TextAlign.right,
                    style: t.bodySmall?.copyWith(color: muted, fontFeatures: const [FontFeature.tabularFigures()]),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
    if (!big) return column;
    // A large card reads from further away: everything 15 % larger.
    final mq = MediaQuery.of(context);
    return MediaQuery(
      data: mq.copyWith(textScaler: TextScaler.linear(mq.textScaler.scale(1) * 1.15)),
      child: column,
    );
  }
}

// ------------------------------------------------------- untracked / marks

/// Past day with neither a workout nor a mark.
class UntrackedBar extends StatelessWidget {
  const UntrackedBar({super.key, required this.date, required this.ctx});
  final String date;
  final TimelineCtx ctx;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return Material(
      color: Color.alphaBlend(scheme.surfaceContainerHigh.withValues(alpha: 0.7), TimelineSurface.of(context)),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => ctx.mark(date, null),
        child: SizedBox(
          height: untrackedHeight,
          child: Padding(
            padding: const EdgeInsets.only(left: 14, right: 8),
            child: Row(
              children: [
                Icon(Icons.radio_button_unchecked, size: 18, color: scheme.outline),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'No workout logged',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
                FilledButton.tonal(
                  key: ValueKey('why-$date'),
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    minimumSize: const Size(0, 34),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    textStyle: t.labelLarge?.copyWith(fontWeight: FontWeight.w800),
                  ),
                  onPressed: () => ctx.mark(date, null),
                  child: const Text('Why?'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Soft colour of a mark kind (rest = ice, sick = amber, ...).
String markColor(String kind) => switch (kind) {
  markRest => '#5BB8E8', // ice: a frozen (rest) day
  markSick => '#BA7517',
  markTravel => '#378ADD',
  markOverslept => '#7E57C2',
  markMissed => '#D85A30',
  markBusy => '#546E7A',
  _ => neutralColor,
};

String markLabel(String kind) =>
    dayMarkPresets.where((p) => p.kind == kind).firstOrNull?.label ?? 'Other';

/// "Rest day - legs sore": a soft tinted chip; tap edits, hold-drag deletes.
class MarkChip extends StatelessWidget {
  const MarkChip({super.key, required this.mark, required this.ctx});
  final DayMark mark;
  final TimelineCtx ctx;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: DeleteDraggable(
      stretch: false,
      intent: DeleteIntent(markLabel(mark.kind), () => ctx.clearMark(mark)),
      child: MarkPill(mark: mark, onTap: () => ctx.mark(mark.date, mark)),
    ),
  );
}

class MarkPill extends StatelessWidget {
  const MarkPill({super.key, required this.mark, this.onTap, this.onSolid = false});
  final DayMark mark;
  final VoidCallback? onTap;

  /// On a coloured card: white translucent instead of the kind's tint.
  final bool onSolid;

  @override
  Widget build(BuildContext context) {
    final b = Theme.of(context).brightness;
    final hex = markColor(mark.kind);
    final fg = onSolid ? Colors.white : Color(onTintColor(hex, b));
    final bg = onSolid ? Colors.white.withValues(alpha: 0.2) : Color(tintFor(hex, b));
    final label = markLabel(mark.kind);
    final reason = mark.reason.trim();
    return Material(
      key: ValueKey('mark-${mark.date}'),
      color: bg,
      shape: const StadiumBorder(),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 16, 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(markIcon(mark.kind), size: 18, color: fg),
              const SizedBox(width: 8),
              Flexible(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(text: label, style: const TextStyle(fontWeight: FontWeight.w800)),
                      if (reason.isNotEmpty && reason.toLowerCase() != label.toLowerCase())
                        TextSpan(text: '  ·  $reason'),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: fg),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- dashes

/// Dashed rounded-rectangle outline (planned bars).
class DashedRRectPainter extends CustomPainter {
  DashedRRectPainter({required this.color, this.radius = 18, this.stroke = 1.6, this.dash = 7, this.gap = 5});
  final Color color;
  final double radius, stroke, dash, gap;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(stroke / 2);
    final path = Path()..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)));
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    for (final m in path.computeMetrics()) {
      var d = 0.0;
      while (d < m.length) {
        canvas.drawPath(m.extractPath(d, math.min(d + dash, m.length)), p);
        d += dash + gap;
      }
    }
  }

  @override
  bool shouldRepaint(DashedRRectPainter o) =>
      o.color != color || o.radius != radius || o.stroke != stroke || o.dash != dash || o.gap != gap;
}
