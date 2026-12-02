import 'package:flutter/material.dart';

import 'drag_delete.dart';
import 'media_store.dart';
import 'past_session_screen.dart';
import 'session_screen.dart';
import 'workout_db.dart';
import 'workout_model.dart';
import 'workout_widgets.dart';

/// One-line summary: exercise count, times when known, duration when done,
/// e.g. "07:10-08:25  -  1h 15m  -  6 exercises", planned "~1h 15m @ Gym".
String sessionSubtitle(Workout w, {bool withDate = false}) {
  final n = w.exercises.length;
  return [
    if (withDate) '${w.day.length >= 3 ? w.day.substring(0, 3) : w.day} ${w.date}',
    if (!w.isDone && (w.estimate != null || w.gymName != null))
      [
        if (w.estimate != null) '~${formatEstimate(w.estimatedMin!)}',
        if (w.gymName != null) '@ ${w.gymName}',
      ].join(' '),
    if (w.isDone && w.gymName != null) '@ ${w.gymName}',
    if (w.isRunning) 'started ${localTime(w.startAt)}',
    if (w.isDone) ...['${localTime(w.startAt)}-${localTime(w.endAt)}', formatSpan(w.elapsed())],
    '$n exercise${n == 1 ? '' : 's'}',
  ].join('  -  ');
}

/// Deleting the session that is still running asks first; others go
/// straight to the bin with Undo.
bool sessionDeleteNeedsConfirm(Workout w) => w.isRunning && !w.deleted;

/// The single delete path for sessions (drop on the dustbin): confirm when
/// running, tombstone (syncs), Undo snackbar ~5s. True if deleted.
Future<bool> deleteSession(BuildContext context, Workout w) async {
  if (sessionDeleteNeedsConfirm(w) &&
      !await confirm(context, 'Delete "${w.title}"? It is still in progress.')) {
    return false;
  }
  if (!context.mounted) return false;
  final messenger = ScaffoldMessenger.of(context);
  try {
    await softDeleteSession(w);
  } catch (e) {
    if (context.mounted) snack(context, 'Could not delete: $e');
    return false;
  }
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text('Deleted ${w.title}'),
        persist: false,
        duration: const Duration(seconds: 5),
        action: SnackBarAction(label: 'UNDO', onPressed: () => undeleteSession(w)),
      ),
    );
  return true;
}

/// Tombstones [w] (syncs) and queues its check-in media (photos, voice,
/// videos) for deletion: local files go at the next sync, then a server
/// DELETE /api/media/{id} per file (retried until it succeeds).
Future<void> softDeleteSession(Workout w) async {
  await WorkoutDb.instance.softDelete(w);
  await MediaStore.instance.markAllDeleted(w.checkin?.allMedia ?? const []);
}

/// Undo of [softDeleteSession]; lists refresh via WorkoutDb.changes.
Future<void> undeleteSession(Workout w) async {
  w.deleted = false;
  await MediaStore.instance.restoreAll(w.checkin?.allMedia ?? const []);
  await WorkoutDb.instance.save(w);
}

/// Planned / Running / Done.
class StatusChip extends StatelessWidget {
  const StatusChip(this.status, {super.key});
  final String status;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (label, bg, fg) = switch (status) {
      statusRunning => ('Running', Colors.green.shade600, Colors.white),
      statusDone => ('Done', scheme.primaryContainer, scheme.onPrimaryContainer),
      _ => ('Planned', scheme.surfaceContainerHighest, scheme.onSurfaceVariant),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
      child: Text(
        label,
        style: TextStyle(color: fg, fontSize: 13, fontWeight: FontWeight.w600),
      ),
    );
  }
}

Future<void> openSession(BuildContext context, Workout w) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => SessionScreen(workout: w)));

/// List tile for a session; opens the session screen, then calls [onBack].
class SessionTile extends StatelessWidget {
  const SessionTile(this.w, {super.key, this.onBack, this.withDate = false});
  final Workout w;
  final VoidCallback? onBack;
  final bool withDate;

  @override
  Widget build(BuildContext context) => ListTile(
    minTileHeight: 64,
    leading: Icon(
      w.isRunning
          ? Icons.play_circle
          : w.isDone
          ? Icons.check_circle_outline
          : Icons.event_note,
      color: w.isRunning ? Colors.green : null,
    ),
    title: Row(
      children: [
        Flexible(child: Text(w.title, overflow: TextOverflow.ellipsis)),
        const SizedBox(width: 8),
        StatusChip(w.status),
      ],
    ),
    subtitle: Text(sessionSubtitle(w, withDate: withDate)),
    trailing: w.dirty ? const Icon(Icons.cloud_upload_outlined, size: 18) : null,
    onTap: () async {
      await openSession(context, w);
      onBack?.call();
    },
  );
}

/// Past (started or finished) sessions grouped by date, newest first.
/// Planned sessions are not history. Tap = open and edit everything; hold
/// and drag up to the top bin = delete (Undo). Bottom: "Add past workout".
class WorkoutHistoryScreen extends StatefulWidget {
  const WorkoutHistoryScreen({super.key, this.loader, this.onDelete});

  /// Tests inject the list; the app reads WorkoutDb.
  final Future<List<Workout>> Function()? loader;

  /// Tests replace the delete (default: [deleteSession], with Undo).
  final Future<bool> Function(BuildContext, Workout)? onDelete;

  @override
  State<WorkoutHistoryScreen> createState() => _WorkoutHistoryScreenState();
}

class _WorkoutHistoryScreenState extends State<WorkoutHistoryScreen> {
  List<Workout>? _items;

  @override
  void initState() {
    super.initState();
    WorkoutDb.instance.changes.addListener(_load); // Undo, edits elsewhere
    _load();
  }

  @override
  void dispose() {
    WorkoutDb.instance.changes.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    var l = <Workout>[];
    try {
      l = await (widget.loader ?? WorkoutDb.instance.logged)();
    } catch (_) {} // DB unavailable (tests)
    if (mounted) setState(() => _items = l.where((w) => !w.deleted).toList());
  }

  Future<void> _delete(Workout w) async {
    if (await (widget.onDelete ?? deleteSession)(context, w) && mounted) {
      setState(() => _items?.removeWhere((x) => x.id == w.id));
    }
  }

  Future<void> _addPast() async {
    final added = await Navigator.of(context)
        .push<bool>(MaterialPageRoute(builder: (_) => const PastSessionScreen()));
    if (added == true) {
      await _load();
      if (mounted) snack(context, 'Past workout saved');
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    final rows = <Widget>[];
    String? date;
    for (final w in items ?? const <Workout>[]) {
      if (w.date != date) {
        date = w.date;
        rows.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Text('${w.day}, ${w.date}', style: Theme.of(context).textTheme.titleSmall),
          ),
        );
      }
      rows.add(
        DeleteDraggable(
          key: ValueKey('history-${w.id}'),
          intent: DeleteIntent(w.title, () => _delete(w)),
          isCard: true,
          child: Card(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: SessionTile(w, onBack: _load),
          ),
        ),
      );
    }
    return DustbinScope(
      child: Scaffold(
        appBar: AppBar(title: const Text('Workout history')),
        body: items == null
            ? const Center(child: CircularProgressIndicator())
            : items.isEmpty
            ? const Center(child: Text('No workouts yet.'))
            : ListView(
                padding: const EdgeInsets.only(bottom: 16),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                    child: Text(
                      'Tap a workout to change anything. Hold and drag it up to the bin to delete.',
                      key: const ValueKey('history-hint'),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  ...rows,
                ],
              ),
        bottomNavigationBar: SafeArea(
          minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: FilledButton.tonalIcon(
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
            onPressed: _addPast,
            icon: const Icon(Icons.history_edu),
            label: const Text('Add past workout', style: TextStyle(fontSize: 18)),
          ),
        ),
      ),
    );
  }
}
