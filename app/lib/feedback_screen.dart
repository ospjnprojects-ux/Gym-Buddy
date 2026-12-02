import 'package:flutter/material.dart';

import 'dart:async';

import 'api.dart';
import 'checkin_model.dart';
import 'diagnostics/diagnostics.dart' show Diagnostics;
import 'drag_delete.dart';
import 'feedback_model.dart';
import 'h_chips.dart';
import 'media_store.dart';
import 'voice.dart';
import 'workout_widgets.dart' show snack;

/// Tombstones [f] and queues its voice notes for deletion (local file at
/// the next sync, then DELETE /api/media/{id}, retried until it succeeds).
Future<void> deleteFeedback(FeedbackItem f) async {
  await FeedbackDb.instance.softDelete(f);
  await MediaStore.instance.markAllDeleted(f.voice);
}

/// Undo of [deleteFeedback].
Future<void> undeleteFeedback(FeedbackItem f) async {
  f.deleted = false;
  await MediaStore.instance.restoreAll(f.voice);
  await FeedbackDb.instance.save(f);
}

/// More -> Feedback (ADDENDUM I-C): own past feedback with the owner's
/// status, a bottom "New feedback" button. Delete by hold-drag to the bin.
class FeedbackScreen extends StatefulWidget {
  const FeedbackScreen({super.key});

  @override
  State<FeedbackScreen> createState() => _FeedbackScreenState();
}

class _FeedbackScreenState extends State<FeedbackScreen> {
  List<FeedbackItem> _items = [];
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    FeedbackDb.instance.changes.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    FeedbackDb.instance.changes.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    List<FeedbackItem> l;
    try {
      l = await FeedbackDb.instance.all();
    } catch (_) {
      l = [];
    }
    if (mounted) {
      setState(() {
        _items = l;
        _loaded = true;
      });
    }
  }

  Future<void> _new() async {
    final ok = await Navigator.of(
      context,
    ).push<bool>(MaterialPageRoute(builder: (_) => const FeedbackCompose()));
    if (ok == true && mounted) snack(context, 'Saved - it is sent at the next sync');
  }

  Future<void> _delete(FeedbackItem f) async {
    try {
      await deleteFeedback(f);
    } catch (e) {
      if (mounted) snack(context, 'Could not delete: $e');
      return;
    }
    if (!mounted) return;
    snack(
      context,
      'Deleted feedback',
      action: SnackBarAction(label: 'UNDO', onPressed: () => undeleteFeedback(f)),
    );
  }

  Widget _card(FeedbackItem f) {
    final scheme = Theme.of(context).colorScheme;
    final statusColor = switch (f.status) {
      'done' => Colors.green.shade700,
      'seen' => scheme.primary,
      _ => scheme.outline,
    };
    final when = DateTime.tryParse(f.createdAt)?.toLocal();
    return DeleteDraggable(
      key: ValueKey(f.id),
      intent: DeleteIntent('feedback', () => _delete(f)),
      isCard: true,
      child: Card(
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Chip(
                    label: Text(feedbackKindLabels[f.kind]!),
                    visualDensity: VisualDensity.compact,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      when == null
                          ? ''
                          : '${when.year}-${when.month.toString().padLeft(2, '0')}-'
                                '${when.day.toString().padLeft(2, '0')}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  if (f.dirty) const Icon(Icons.cloud_upload_outlined, size: 18),
                  const SizedBox(width: 6),
                  Chip(
                    key: ValueKey('status-${f.id}'),
                    label: Text(
                      feedbackStatusLabels[f.status]!,
                      style: TextStyle(color: statusColor, fontWeight: FontWeight.bold),
                    ),
                    side: BorderSide(color: statusColor),
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
              if (f.message.isNotEmpty)
                Padding(padding: const EdgeInsets.only(top: 4), child: Text(f.message)),
              for (final v in f.voice) VoicePlayer(media: v, feedback: true),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => DustbinScope(
    child: Scaffold(
      appBar: AppBar(title: const Text('Feedback')),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : _items.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Text(
                  'Ideas or bugs? Send them to whoever runs your Gym Buddy server.',
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.only(top: 4, bottom: 16),
              children: [for (final f in _items) _card(f)],
            ),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: FilledButton.icon(
          key: const ValueKey('feedback-new'),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(60)),
          onPressed: _new,
          icon: const Icon(Icons.add_comment_outlined),
          label: const Text('New feedback', style: TextStyle(fontSize: 18)),
        ),
      ),
    ),
  );
}

/// New feedback: kind chips, text, optional voice note. Saved locally
/// (offline-safe) and sent with the "feedback" sync key.
class FeedbackCompose extends StatefulWidget {
  const FeedbackCompose({super.key, this.screen = 'More'});
  final String screen;

  @override
  State<FeedbackCompose> createState() => _FeedbackComposeState();
}

class _FeedbackComposeState extends State<FeedbackCompose> {
  final _text = TextEditingController();
  final _voice = <MediaRef>[];
  String _kind = 'idea';
  bool _sent = false;

  /// 0.16.0 (D2-A): a bug can carry a problem snapshot (off by default).
  bool _snapshot = false;

  @override
  void dispose() {
    _text.dispose();
    if (!_sent) {
      for (final v in _voice) {
        MediaStore.instance.discard(v).catchError((_) {});
      }
    }
    super.dispose();
  }

  Future<void> _send() async {
    if (_text.text.trim().isEmpty && _voice.isEmpty) {
      snack(context, 'Write something or record a voice note');
      return;
    }
    final f = FeedbackItem(
      kind: _kind,
      message: _text.text.trim(),
      voice: List.of(_voice),
      appVersion: await Api.appVersion(),
      screen: widget.screen,
    );
    if (_kind == 'bug' && _snapshot) {
      try {
        final r = await Diagnostics.snapshot(note: 'Attached to feedback');
        f.extra['diagnostic_id'] = r.clientId;
        unawaited(Diagnostics.queue(r));
      } catch (_) {}
    }
    await FeedbackDb.instance.save(f);
    _sent = true;
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) => DustbinScope(
    child: Scaffold(
      appBar: AppBar(title: const Text('New feedback')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          HChips(
            children: [
              for (final k in feedbackKinds)
                ChoiceChip(
                  label: Text(feedbackKindLabels[k]!),
                  selected: _kind == k,
                  onSelected: (_) => setState(() => _kind = k),
                ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('feedback-text'),
            controller: _text,
            minLines: 4,
            maxLines: 10,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              labelText: 'Your message',
              border: OutlineInputBorder(),
            ),
          ),
          if (_kind == 'bug')
            SwitchListTile(
              key: const ValueKey('feedback-snapshot'),
              contentPadding: EdgeInsets.zero,
              value: _snapshot,
              onChanged: (v) => setState(() => _snapshot = v),
              title: const Text('Attach a problem snapshot'),
              subtitle: const Text(
                'Sends the app version, phone model, the last screen names and recent error types '
                'to your server. No food, workouts, notes, names, places or photos.',
              ),
            ),
          const SizedBox(height: 12),
          for (final v in _voice)
            DeleteDraggable(
              intent: DeleteIntent('voice note', () async {
                setState(() => _voice.remove(v));
                await MediaStore.instance.discard(v);
              }),
              child: Card(child: VoicePlayer(media: v, feedback: true)),
            ),
          VoiceRecorder(forFeedback: true, onRecorded: (r) => setState(() => _voice.add(r))),
        ],
      ),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: FilledButton.icon(
          key: const ValueKey('feedback-send'),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(60)),
          onPressed: _send,
          icon: const Icon(Icons.send),
          label: const Text('Save and send at next sync', style: TextStyle(fontSize: 17)),
        ),
      ),
    ),
  );
}
