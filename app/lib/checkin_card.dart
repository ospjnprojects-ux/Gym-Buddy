import 'package:flutter/material.dart';

import 'checkin_flow.dart';
import 'drag_delete.dart';
import 'h_chips.dart';
import 'media_store.dart';
import 'media_view.dart';
import 'voice.dart';
import 'workout_db.dart';
import 'workout_model.dart';
import 'workout_widgets.dart' show snack;

/// Body weights from check-ins, oldest first (Progress chart, prefill).
List<({DateTime at, double kg})> weightSeries(Iterable<Workout> sessions) {
  final l = [
    for (final w in sessions)
      if (!w.deleted && w.checkin?.bodyWeightKg != null)
        (at: _when(w), kg: w.checkin!.bodyWeightKg!),
  ]..sort((a, b) => a.at.compareTo(b.at));
  return l;
}

/// Check-in photos across sessions, newest first, with their session.
List<({MediaRef photo, Workout session})> photoTimeline(Iterable<Workout> sessions) {
  final l = [
    for (final w in sessions)
      if (!w.deleted && w.checkin != null)
        for (final p in w.checkin!.photos) (photo: p, session: w),
  ]..sort((a, b) => _when(b.session).compareTo(_when(a.session)));
  return l;
}

DateTime _when(Workout w) =>
    DateTime.tryParse(w.checkin?.at ?? '')?.toLocal() ??
    DateTime.tryParse(w.endAt ?? w.startAt ?? '')?.toLocal() ??
    DateTime.tryParse(w.date) ??
    DateTime(1970);

Future<double?> lastBodyWeight() async {
  try {
    final s = weightSeries(await WorkoutDb.instance.logged());
    return s.isEmpty ? null : s.last.kg;
  } catch (_) {
    return null;
  }
}

/// Opens the check-in flow (or editor, or one part of it: [only]) for [w]
/// and saves the result to that workout (marked dirty; media stays local).
Future<bool> editCheckin(BuildContext context, Workout w, {bool flow = false, CheckinPart? only}) async {
  final last = await lastBodyWeight();
  if (!context.mounted) return false;
  final r = await showCheckinSheet(context, initial: w.checkin, edit: !flow, lastWeight: last, only: only);
  if (r == null) return false;
  w.checkin = r.isEmpty && w.checkin == null ? null : r;
  await WorkoutDb.instance.save(w);
  return true;
}

/// "Check-in" card on the session screen: photo strip, weight, note, voice
/// players, videos. Media deletes by hold-drag to the top bin (with Undo).
class CheckinCard extends StatelessWidget {
  const CheckinCard({super.key, required this.workout, required this.onChanged});
  final Workout workout;
  final VoidCallback onChanged;

  Future<void> _delete(BuildContext context, MediaRef m) async {
    final c = workout.checkin;
    final r = c?.remove(m.id);
    if (r == null) return;
    await MediaStore.instance.markDeleted(m);
    await WorkoutDb.instance.save(workout);
    onChanged();
    if (!context.mounted) return;
    snack(
      context,
      'Deleted ${m.kind}',
      action: SnackBarAction(
        label: 'UNDO',
        onPressed: () async {
          if (r.list.any((x) => x.id == m.id)) return;
          r.list.insert(r.index.clamp(0, r.list.length), m);
          await MediaStore.instance.restore(m);
          await WorkoutDb.instance.save(workout);
          onChanged();
        },
      ),
    );
  }

  Widget _drag(BuildContext context, MediaRef m, Widget child, {bool stretch = false}) =>
      DeleteDraggable(
        intent: DeleteIntent(m.kind, () => _delete(context, m)),
        stretch: stretch,
        child: child,
      );

  @override
  Widget build(BuildContext context) {
    final c = workout.checkin;
    final t = Theme.of(context).textTheme;
    Future<void> edit() async {
      if (await editCheckin(context, workout)) onChanged();
    }

    // Add any kind AFTER the fact (old workouts too): all five visible.
    Widget adds() => Padding(
      padding: const EdgeInsets.only(right: 8),
      child: HChips(
        key: const ValueKey('checkin-adds'),
        children: [
          for (final p in CheckinPart.values)
            Padding(
              padding: EdgeInsets.zero,
              child: ActionChip(
                key: ValueKey('add-${p.name}'),
                avatar: Icon(_partIcon(p), size: 18),
                label: Text(checkinPartLabel(p)),
                onPressed: () async {
                  if (await editCheckin(context, workout, only: p)) onChanged();
                },
              ),
            ),
        ],
      ),
    );

    if (c == null || c.isEmpty) {
      return Card(
        key: const ValueKey('checkin-card'),
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Check-in', style: t.titleMedium),
              Padding(
                padding: const EdgeInsets.only(top: 2, bottom: 6, right: 8),
                child: Text('Add a photo, video, voice note, note or your weight', style: t.bodySmall),
              ),
              adds(),
            ],
          ),
        ),
      );
    }
    return Card(
      key: const ValueKey('checkin-card'),
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 8, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: Text('Check-in', style: t.titleMedium)),
                if (c.bodyWeightKg != null)
                  Text(
                    bodyWeightText(c.bodyWeightKg!),
                    style: t.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                  ),
                IconButton(tooltip: 'Edit check-in', onPressed: edit, icon: const Icon(Icons.edit)),
              ],
            ),
            if (c.photos.isNotEmpty)
              SizedBox(
                height: 92,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    for (final m in c.photos)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: _drag(context, m, PhotoThumb(media: m, size: 88)),
                      ),
                  ],
                ),
              ),
            if (c.note.trim().isNotEmpty)
              Padding(padding: const EdgeInsets.only(top: 8, right: 8), child: Text(c.note)),
            for (final m in c.voice) _drag(context, m, VoicePlayer(media: m), stretch: true),
            for (final m in c.videos)
              _drag(
                context,
                m,
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.play_circle_outline, size: 32),
                  title: Text('Video${m.durationS == null ? '' : '  ${m.durationS}s'}'),
                  onTap: () => Navigator.of(
                    context,
                  ).push(MaterialPageRoute(builder: (_) => VideoPage(media: m))),
                ),
                stretch: true,
              ),
            const SizedBox(height: 8),
            adds(),
          ],
        ),
      ),
    );
  }
}

IconData _partIcon(CheckinPart p) => switch (p) {
  CheckinPart.photo => Icons.photo_camera_outlined,
  CheckinPart.video => Icons.videocam_outlined,
  CheckinPart.voice => Icons.mic_none,
  CheckinPart.note => Icons.notes,
  CheckinPart.weight => Icons.monitor_weight_outlined,
};
