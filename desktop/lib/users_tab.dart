// Users tab (CONTRACT ADDENDUM I "Desktop GUI"): master-detail.
// Left = accounts with a red badge for NEW feedback; right = the selected person with
// Feedback (voice player) and the danger section 'Delete synced data (keeps feedback)'.
part of 'ui.dart';

/// "2026-10-06 18:42" in local time (or the raw text if it isn't a date).
String localStamp(String iso) {
  final t = DateTime.tryParse(iso)?.toLocal();
  if (t == null) return iso;
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
}

class UsersTab extends StatelessWidget {
  final ServerController controller;
  const UsersTab({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final notReady = _notReady(c);
    if (notReady != null) return notReady;
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Wrap(
            spacing: 12,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Gym Buddy accounts', style: Theme.of(context).textTheme.titleMedium),
                  if ((c.status?.mediaBytes ?? 0) > 0) ...[
                    const SizedBox(width: 12),
                    Text(
                      'Media uses ${formatBytes(c.status!.mediaBytes)}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  OutlinedButton.icon(
                    key: const Key('purge-all-open'),
                    style: OutlinedButton.styleFrom(foregroundColor: scheme.error),
                    icon: const Icon(Icons.delete_sweep_outlined),
                    label: const Text('Delete all synced data'),
                    onPressed: c.whyNot(PanelAction.purge) == null ? () => showPurgeFlow(context, c, null) : null,
                  ),
                  const SizedBox(width: 8),
                  FilledButton.tonalIcon(
                    icon: const Icon(Icons.backup_outlined),
                    label: const Text('Back up database'),
                    onPressed: c.whyNot(PanelAction.backup) == null ? () => _run(context, c.backup) : null,
                  ),
                ],
              ),
            ],
          ),
        ),
        Divider(height: 1, color: scheme.outlineVariant),
        Expanded(
          child: c.users.isEmpty
              ? const EmptyState(
                  icon: Icons.person_off_outlined,
                  title: 'No accounts yet',
                  message: 'Create an account in the Gym Buddy app on your phone; it will show up here.',
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(width: 290, child: _UserList(controller: c)),
                    VerticalDivider(width: 1, color: scheme.outlineVariant),
                    Expanded(
                      child: c.selectedUser == null
                          ? const EmptyState(
                              icon: Icons.touch_app_outlined,
                              title: 'Pick a person on the left',
                              message:
                                  'You will see their feedback (with voice notes). You can also delete '
                                  'the data they synced to this computer.',
                            )
                          : UserDetail(key: ValueKey(c.selectedUserId), controller: c, user: c.selectedUser!),
                    ),
                  ],
                ),
        ),
      ],
    );
  }
}

class _UserList extends StatelessWidget {
  final ServerController controller;
  const _UserList({required this.controller});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 6),
      children: [
        for (final u in c.users)
          ListTile(
            key: Key('user-${u.id}'),
            selected: u.id == c.selectedUserId,
            selectedTileColor: Theme.of(context).colorScheme.secondaryContainer,
            onTap: () => c.selectUser(u.id),
            leading: Badge(
              key: Key('badge-${u.id}'),
              isLabelVisible: (c.newFeedback[u.id] ?? 0) > 0,
              backgroundColor: _red,
              textColor: Colors.white,
              label: Text('${c.newFeedback[u.id] ?? 0}'),
              child: CircleAvatar(child: Text(u.username.isEmpty ? '?' : u.username[0].toUpperCase())),
            ),
            title: Text(u.username, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              (c.newFeedback[u.id] ?? 0) > 0
                  ? '${c.newFeedback[u.id]} new feedback · ${u.sessions} sessions'
                  : '${u.sessions} sessions · last seen ${timeAgo(u.lastSeen)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: u.disabled ? const Tooltip(message: 'Disabled', child: Icon(Icons.block, size: 18)) : null,
          ),
      ],
    );
  }
}

// ================================================================ detail
class UserDetail extends StatelessWidget {
  final ServerController controller;
  final UserInfo user;
  const UserDetail({super.key, required this.controller, required this.user});

  Future<void> _resetPassword(BuildContext context, UserInfo u) async {
    final field = TextEditingController();
    String? problem;
    final pw = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: Text('New password for ${u.username}'),
          content: TextField(
            controller: field,
            autofocus: true,
            obscureText: true,
            decoration: InputDecoration(labelText: 'New password (at least 6 characters)', errorText: problem),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => field.text.length < 6
                  ? setState(() => problem = 'Use at least 6 characters.')
                  : Navigator.pop(ctx, field.text),
              child: const Text('Change password'),
            ),
          ],
        ),
      ),
    );
    field.dispose();
    if (pw != null && context.mounted) await _run(context, () => controller.resetPassword(u, pw));
  }

  Future<void> _toggle(BuildContext context, UserInfo u) async {
    final disable = !u.disabled;
    final ok =
        !disable ||
        await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: Text('Disable ${u.username}?'),
                content: const Text(
                  'They will be signed out and cannot sign in until you enable them again. Their data is kept.',
                ),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                  FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Disable')),
                ],
              ),
            ) ==
            true;
    if (ok && context.mounted) await _run(context, () => controller.setDisabled(u, disable));
  }

  @override
  Widget build(BuildContext context) {
    final c = controller, u = user, text = Theme.of(context).textTheme;
    final newCount = c.newFeedback[u.id] ?? 0;
    return DefaultTabController(
      length: 1,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 12, 4),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(u.username, style: text.headlineSmall, overflow: TextOverflow.ellipsis),
                          ),
                          if (u.disabled) ...[
                            const SizedBox(width: 8),
                            const Chip(label: Text('Disabled'), visualDensity: VisualDensity.compact),
                          ],
                        ],
                      ),
                      Text(
                        '${u.sessions} sessions · ${u.routines} routines · ${u.notes} notes · '
                        'last seen ${timeAgo(u.lastSeen)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        contributionLabel(u) +
                            (u.lastContribAt.isNotEmpty && (u.contribProducts + u.contribPhotos) > 0
                                ? ' · last ${timeAgo(u.lastContribAt)}'
                                : ''),
                        key: const Key('user-contrib'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodySmall?.copyWith(color: Theme.of(context).colorScheme.outline),
                      ),
                    ],
                  ),
                ),
                IconButton(tooltip: 'Refresh', onPressed: c.refreshDetail, icon: const Icon(Icons.refresh)),
                _gated(
                  c.whyNot(PanelAction.resetPassword),
                  TextButton(
                    onPressed: c.whyNot(PanelAction.resetPassword) == null ? () => _resetPassword(context, u) : null,
                    child: const Text('Reset password'),
                  ),
                ),
                const SizedBox(width: 4),
                _gated(
                  c.whyNot(PanelAction.disableUser),
                  OutlinedButton(
                    onPressed: c.whyNot(PanelAction.disableUser) == null ? () => _toggle(context, u) : null,
                    child: Text(u.disabled ? 'Enable' : 'Disable'),
                  ),
                ),
              ],
            ),
          ),
          TabBar(
            tabAlignment: TabAlignment.start,
            isScrollable: true,
            tabs: [
              Tab(
                key: const Key('feedback-subtab'),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('Feedback'),
                    if (newCount > 0) ...[
                      const SizedBox(width: 8),
                      Badge(backgroundColor: _red, textColor: Colors.white, label: Text('$newCount new')),
                    ],
                  ],
                ),
              ),
            ],
          ),
          Expanded(
            child: TabBarView(children: [FeedbackPane(controller: c, user: u)]),
          ),
          _DangerSection(controller: c, user: u),
        ],
      ),
    );
  }
}

class _ErrorPane extends StatelessWidget {
  final String what, message;
  final VoidCallback onRetry;
  const _ErrorPane({required this.what, required this.message, required this.onRetry});
  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.cloud_off, size: 48, color: Theme.of(context).colorScheme.error),
          const SizedBox(height: 10),
          Text("Couldn't load $what", style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Text(message, textAlign: TextAlign.center),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(onPressed: onRetry, icon: const Icon(Icons.refresh), label: const Text('Try again')),
        ],
      ),
    ),
  );
}

// ============================================================== feedback
class FeedbackPane extends StatefulWidget {
  final ServerController controller;
  final UserInfo user;
  const FeedbackPane({super.key, required this.controller, required this.user});
  @override
  State<FeedbackPane> createState() => _FeedbackPaneState();
}

class _FeedbackPaneState extends State<FeedbackPane> {
  String _filter = 'all';

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    if (c.feedbackError != null && c.userFeedback.isEmpty) {
      return _ErrorPane(what: 'feedback', message: c.feedbackError!, onRetry: c.loadFeedback);
    }
    if (c.feedbackLoading && c.userFeedback.isEmpty) return const Center(child: CircularProgressIndicator());
    final all = c.userFeedback;
    if (all.isEmpty) {
      return EmptyState(
        icon: Icons.forum_outlined,
        title: 'No feedback from ${widget.user.username} yet',
        message: 'Ideas and bug reports sent from the app (More > Feedback) appear here after the phone syncs.',
      );
    }
    int count(String s) => all.where((f) => f.status == s).length;
    final shown = _filter == 'all' ? all : all.where((f) => f.status == _filter).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: SegmentedButton<String>(
              key: const Key('feedback-filter'),
              showSelectedIcon: false,
              segments: [
                ButtonSegment(value: 'all', label: Text('All (${all.length})')),
                for (final s in feedbackStatuses)
                  ButtonSegment(value: s, label: Text('${statusLabel(s)} (${count(s)})')),
              ],
              selected: {_filter},
              onSelectionChanged: (v) => setState(() => _filter = v.first),
            ),
          ),
        ),
        if (c.feedbackError != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(c.feedbackError!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        Expanded(
          child: shown.isEmpty
              ? EmptyState(
                  icon: Icons.filter_alt_off_outlined,
                  title: 'Nothing marked ${statusLabel(_filter)}',
                  message: 'Pick "All" to see every message.',
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  itemCount: shown.length,
                  itemBuilder: (_, i) => FeedbackCard(key: ValueKey(shown[i].id), controller: c, item: shown[i]),
                ),
        ),
      ],
    );
  }
}

class FeedbackCard extends StatelessWidget {
  final ServerController controller;
  final FeedbackItem item;
  const FeedbackCard({super.key, required this.controller, required this.item});

  static (IconData, String) kindInfo(String kind) => switch (kind) {
    'idea' => (Icons.lightbulb_outline, 'Idea'),
    'bug' => (Icons.bug_report_outlined, 'Bug'),
    _ => (Icons.chat_bubble_outline, 'Other'),
  };

  @override
  Widget build(BuildContext context) {
    final f = item, scheme = Theme.of(context).colorScheme, text = Theme.of(context).textTheme;
    final (icon, label) = kindInfo(f.kind);
    final isNew = f.status == 'new';
    final details = [
      if (f.appVersion.isNotEmpty) 'App ${f.appVersion}',
      if (f.screen != null) 'sent from the ${f.screen} screen',
    ].join(' · ');
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: isNew ? scheme.primary : scheme.outlineVariant, width: isNew ? 1.5 : 1),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 10, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Chip(avatar: Icon(icon, size: 18), label: Text(label), visualDensity: VisualDensity.compact),
                const SizedBox(width: 10),
                Flexible(
                  child: Tooltip(
                    message: localStamp(f.createdAt),
                    child: Text(
                      '${timeAgo(f.createdAt)} · ${localStamp(f.createdAt)}',
                      overflow: TextOverflow.ellipsis,
                      style: text.bodySmall,
                    ),
                  ),
                ),
                const Spacer(),
                Text('Status', style: text.bodySmall),
                const SizedBox(width: 8),
                DropdownButton<String>(
                  key: Key('status-${f.id}'),
                  value: f.status,
                  underline: const SizedBox.shrink(),
                  borderRadius: BorderRadius.circular(8),
                  items: [
                    for (final s in feedbackStatuses)
                      DropdownMenuItem(
                        value: s,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              switch (s) {
                                'new' => Icons.fiber_new_outlined,
                                'seen' => Icons.visibility_outlined,
                                _ => Icons.check_circle_outline,
                              },
                              size: 18,
                              color: s == 'new' ? _red : (s == 'done' ? _green : null),
                            ),
                            const SizedBox(width: 6),
                            Text(statusLabel(s)),
                          ],
                        ),
                      ),
                  ],
                  onChanged: (v) {
                    if (v != null) _run(context, () => controller.setFeedbackStatus(f, v));
                  },
                ),
              ],
            ),
            const SizedBox(height: 6),
            if (f.message.trim().isNotEmpty)
              SelectableText(f.message, style: text.bodyLarge)
            else
              Text(
                f.voice.isEmpty ? '(empty message)' : '(voice note only)',
                style: text.bodyMedium?.copyWith(fontStyle: FontStyle.italic, color: scheme.outline),
              ),
            for (final v in f.voice)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: VoicePlayer(
                  key: ValueKey('voice-${v.id}'),
                  api: controller.api,
                  userId: f.userId.isEmpty ? controller.selectedUserId ?? '' : f.userId,
                  media: v,
                ),
              ),
            if (details.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(details, style: text.bodySmall?.copyWith(color: scheme.outline)),
            ],
          ],
        ),
      ),
    );
  }
}

// ================================================================= media
class PhotoThumb extends StatelessWidget {
  final AdminApi api;
  final String userId;
  final MediaRef media;
  const PhotoThumb({super.key, required this.api, required this.userId, required this.media});

  static Widget _broken(BuildContext context, String msg) => Container(
    color: Theme.of(context).colorScheme.surfaceContainerHighest,
    alignment: Alignment.center,
    padding: const EdgeInsets.all(6),
    child: Tooltip(message: msg, child: const Icon(Icons.broken_image_outlined)),
  );

  @override
  Widget build(BuildContext context) {
    final url = api.mediaUrl(userId, media.id);
    return Tooltip(
      message: 'Click to view full size',
      child: InkWell(
        key: Key('photo-${media.id}'),
        borderRadius: BorderRadius.circular(8),
        onTap: () => showPhotoDialog(context, api, userId, media),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: SizedBox(
            width: 120,
            height: 120,
            child: Image.network(
              url,
              headers: api.authHeaders,
              fit: BoxFit.cover,
              cacheWidth: 240,
              errorBuilder: (ctx, _, _) =>
                  _broken(ctx, "Couldn't load this photo. The phone may not have uploaded it yet."),
              loadingBuilder: (ctx, child, p) => p == null
                  ? child
                  : const Center(
                      child: SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2)),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> showPhotoDialog(BuildContext context, AdminApi api, String userId, MediaRef m) {
  return showDialog<void>(
    context: context,
    builder: (ctx) {
      final size = MediaQuery.sizeOf(ctx);
      return Dialog(
        insetPadding: const EdgeInsets.all(24),
        child: SizedBox(
          width: size.width * 0.85,
          height: size.height * 0.85,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        [
                          if (m.createdAt.isNotEmpty) localStamp(m.createdAt),
                          if (m.bytes > 0) formatBytes(m.bytes),
                          'scroll to zoom',
                        ].join(' · '),
                        style: Theme.of(ctx).textTheme.bodySmall,
                      ),
                    ),
                    IconButton(tooltip: 'Close', onPressed: () => Navigator.pop(ctx), icon: const Icon(Icons.close)),
                  ],
                ),
              ),
              Expanded(
                child: InteractiveViewer(
                  maxScale: 6,
                  child: Center(
                    child: Image.network(
                      api.mediaUrl(userId, m.id),
                      headers: api.authHeaders,
                      fit: BoxFit.contain,
                      errorBuilder: (_, _, _) => const Padding(
                        padding: EdgeInsets.all(24),
                        child: Text(
                          "Couldn't load this photo. The phone may not have uploaded it yet, "
                          'or the server is stopped.',
                          textAlign: TextAlign.center,
                        ),
                      ),
                      loadingBuilder: (_, child, p) =>
                          p == null ? child : const Center(child: CircularProgressIndicator()),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// In-app voice-note player: play/pause, seek bar, time / duration.
/// The audio file is downloaded to a temp copy on first play (the admin key can't be passed to the
/// Windows media engine as a header), and the native player is only created then.
class VoicePlayer extends StatefulWidget {
  final AdminApi api;
  final String userId;
  final MediaRef media;
  const VoicePlayer({super.key, required this.api, required this.userId, required this.media});
  @override
  State<VoicePlayer> createState() => _VoicePlayerState();
}

class _VoicePlayerState extends State<VoicePlayer> {
  AudioPlayer? _player;
  final _subs = <StreamSubscription<Object?>>[];
  bool _loading = false, _playing = false;
  Duration _pos = Duration.zero;
  late Duration _dur = Duration(seconds: widget.media.durationS ?? 0);
  double? _dragMs;
  String? _error;

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _player?.dispose();
    super.dispose();
  }

  Future<void> _toggle() async {
    setState(() => _error = null);
    try {
      if (_player == null) {
        setState(() => _loading = true);
        final f = await cachedMedia(widget.api, widget.userId, widget.media);
        if (!mounted) return;
        final p = AudioPlayer();
        _player = p;
        _subs
          ..add(
            p.onPositionChanged.listen((d) {
              if (mounted) setState(() => _pos = d);
            }),
          )
          ..add(
            p.onDurationChanged.listen((d) {
              if (mounted && d > Duration.zero) setState(() => _dur = d);
            }),
          )
          ..add(
            p.onPlayerStateChanged.listen((s) {
              if (mounted) setState(() => _playing = s == PlayerState.playing);
            }),
          )
          ..add(
            p.onPlayerComplete.listen((_) {
              if (mounted) {
                setState(() {
                  _playing = false;
                  _pos = Duration.zero;
                });
              }
            }),
          );
        await p.setReleaseMode(ReleaseMode.stop);
        await p.setSource(DeviceFileSource(f.path, mimeType: widget.media.mime.isEmpty ? null : widget.media.mime));
        final d = await p.getDuration();
        if (d != null && d > Duration.zero && mounted) setState(() => _dur = d);
        await p.resume();
      } else if (_playing) {
        await _player!.pause();
      } else {
        await _player!.resume();
      }
    } on ApiException catch (e) {
      _error = e.message;
    } catch (_) {
      _error = "Couldn't play this voice note on this computer.";
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final maxMs = _dur.inMilliseconds.toDouble();
    final posMs = (_dragMs ?? _pos.inMilliseconds.toDouble()).clamp(0.0, maxMs > 0 ? maxMs : 0.0);
    return Container(
      constraints: const BoxConstraints(maxWidth: 560),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(color: scheme.surfaceContainerHigh, borderRadius: BorderRadius.circular(24)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IconButton(
                key: Key('play-${widget.media.id}'),
                tooltip: _playing ? 'Pause' : 'Play voice note',
                onPressed: _loading ? null : _toggle,
                icon: _loading
                    ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : Icon(_playing ? Icons.pause_circle_filled : Icons.play_circle_fill, color: scheme.primary),
                iconSize: 32,
              ),
              const Icon(Icons.mic_none, size: 18),
              Expanded(
                child: Slider(
                  value: posMs,
                  max: maxMs > 0 ? maxMs : 1,
                  onChanged: _player == null || maxMs <= 0 ? null : (v) => setState(() => _dragMs = v),
                  onChangeEnd: _player == null || maxMs <= 0
                      ? null
                      : (v) async {
                          setState(() {
                            _dragMs = null;
                            _pos = Duration(milliseconds: v.round());
                          });
                          try {
                            await _player?.seek(Duration(milliseconds: v.round()));
                          } catch (_) {}
                        },
                ),
              ),
              Text(
                '${formatDuration(Duration(milliseconds: posMs.round()))} / '
                '${_dur > Duration.zero ? formatDuration(_dur) : '--:--'}',
                style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
              ),
              const SizedBox(width: 10),
            ],
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
              child: Text(_error!, style: TextStyle(color: scheme.error)),
            ),
        ],
      ),
    );
  }
}

// ============================================================ danger zone
class _DangerSection extends StatelessWidget {
  final ServerController controller;
  final UserInfo user;
  const _DangerSection({required this.controller, required this.user});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const Key('danger-section'),
      margin: const EdgeInsets.fromLTRB(16, 2, 16, 8),
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      decoration: BoxDecoration(
        color: scheme.errorContainer.withValues(alpha: 0.25),
        border: Border.all(color: scheme.error.withValues(alpha: 0.6)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        alignment: WrapAlignment.spaceBetween,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.warning_amber_rounded, color: scheme.error),
              const SizedBox(width: 8),
              Text('Danger zone', style: TextStyle(color: scheme.error, fontWeight: FontWeight.w600)),
            ],
          ),
          OutlinedButton.icon(
            key: const Key('purge-user-open'),
            style: OutlinedButton.styleFrom(foregroundColor: scheme.error),
            icon: const Icon(Icons.delete_forever_outlined),
            label: const Text('Delete synced data (keeps feedback)'),
            onPressed: controller.whyNot(PanelAction.purge) == null ? () => showPurgeFlow(context, controller, user) : null,
          ),
        ],
      ),
    );
  }
}

const _purgeLabels = <(String, String)>[
  ('notes', 'Notes'),
  ('workouts', 'Workouts'),
  ('sessions', 'Sessions'),
  ('gyms', 'Gyms'),
  ('day_marks', 'Day marks'),
  ('food', 'Food entries'),
];

/// Preview -> typed DELETE confirmation -> purge -> result. [user] null means all users.
Future<void> showPurgeFlow(BuildContext context, ServerController c, UserInfo? user) async {
  final who = user == null ? 'all users' : user.username;
  PurgePreview preview;
  try {
    preview = await c.api.purgePreview(userId: user?.id);
  } on ApiException catch (e) {
    if (context.mounted) {
      await _infoDialog(context, "Couldn't check what would be deleted", e.message, key: const Key('purge-error'));
    }
    return;
  }
  if (!context.mounted) return;
  final go = await showDialog<bool>(
    context: context,
    builder: (_) => _PurgeConfirmDialog(who: who, preview: preview),
  );
  if (go != true || !context.mounted) return;
  try {
    final r = await c.api.purge(userId: user?.id);
    await c.refreshAfterPurge();
    if (!context.mounted) return;
    await _infoDialog(
      context,
      'Synced data deleted',
      r.total == 0 ? 'There was nothing to delete for $who.' : 'Deleted for $who: ${r.summary}.',
      key: const Key('purge-result'),
    );
  } on ApiException catch (e) {
    if (context.mounted) {
      await _infoDialog(context, 'Nothing was deleted', '${e.message}\nYou can try again.', key: const Key('purge-error'));
    }
  }
}

Future<void> _infoDialog(BuildContext context, String title, String message, {Key? key}) => showDialog<void>(
  context: context,
  builder: (ctx) => AlertDialog(
    key: key,
    title: Text(title),
    content: Text(message),
    actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
  ),
);

class _PurgeConfirmDialog extends StatefulWidget {
  final String who;
  final PurgePreview preview;
  const _PurgeConfirmDialog({required this.who, required this.preview});
  @override
  State<_PurgeConfirmDialog> createState() => _PurgeConfirmDialogState();
}

class _PurgeConfirmDialogState extends State<_PurgeConfirmDialog> {
  final _field = TextEditingController();

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.preview, scheme = Theme.of(context).colorScheme;
    final typed = _field.text.trim() == 'DELETE';
    return AlertDialog(
      key: const Key('purge-dialog'),
      title: Text('Delete synced data for ${widget.who}?'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (p.total == 0)
              const Text('There is nothing to delete. Feedback is always kept.', key: Key('purge-empty'))
            else ...[
              const Text('This will permanently delete:'),
              const SizedBox(height: 6),
              for (final (k, label) in _purgeLabels) Text('  $label: ${p.counts[k] ?? 0}', key: Key('purge-count-$k')),
              for (final e in p.counts.entries)
                if (!_purgeLabels.any((l) => l.$1 == e.key)) Text('  ${e.key}: ${e.value}'),
              Text('  Media files: ${p.mediaFiles}', key: const Key('purge-count-media')),
            ],
            const SizedBox(height: 8),
            Text('Feedback and voice notes sent as feedback are kept.', style: Theme.of(context).textTheme.bodySmall),
            Text('There is no backup. This cannot be undone.', style: TextStyle(color: scheme.error)),
            const SizedBox(height: 12),
            TextField(
              key: const Key('purge-confirm-field'),
              controller: _field,
              autofocus: true,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(labelText: 'Type DELETE to confirm'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(
          key: const Key('purge-confirm'),
          style: FilledButton.styleFrom(backgroundColor: scheme.error, foregroundColor: scheme.onError),
          onPressed: typed ? () => Navigator.pop(context, true) : null,
          child: const Text('Delete'),
        ),
      ],
    );
  }
}
