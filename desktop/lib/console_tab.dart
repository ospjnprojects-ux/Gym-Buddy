// Console tab (ADDENDUM L1): live server log, grouped errors and activity, readable without AI.
// Polled every 2 s by the controller only while this tab is visible. Part of ui.dart.
part of 'ui.dart';

/// Asks where to save a .txt file and writes it. Returns the path, or null when cancelled.
/// Replaceable in tests.
Future<String?> Function(String suggestedName, String text) saveTextFile = (name, text) async {
  const group = XTypeGroup(label: 'Text files', extensions: ['txt']);
  final loc = await getSaveLocation(suggestedName: name, acceptedTypeGroups: const [group]);
  if (loc == null) return null;
  final path = loc.path.toLowerCase().endsWith('.txt') ? loc.path : '${loc.path}.txt';
  await File(path).writeAsString(text);
  return path;
};

/// "gymbuddy-server-log-20261102-2127.txt".
String exportFileName(String what, [DateTime? now]) {
  final t = now ?? DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  return 'gymbuddy-$what-${t.year}${two(t.month)}${two(t.day)}-${two(t.hour)}${two(t.minute)}.txt';
}

Future<void> _export(BuildContext context, String what, String text) => _run(context, () async {
  final path = await saveTextFile(exportFileName(what), text);
  return path == null ? 'Not saved.' : 'Saved to $path';
});

const _mono = TextStyle(fontFamily: 'Consolas', fontSize: 13, height: 1.35);

/// ERROR red, WARN amber, DEBUG grey, INFO normal text.
Color? _levelColor(String level, ColorScheme scheme) => switch (level) {
  'ERROR' || 'E' || 'F' || 'A' => scheme.brightness == Brightness.dark ? const Color(0xFFFF8A80) : _red,
  'WARN' || 'W' => scheme.brightness == Brightness.dark ? const Color(0xFFFFD54F) : const Color(0xFF9A6700),
  'DEBUG' || 'D' || 'V' => scheme.outline,
  _ => null,
};

/// The server-off state with a Start button (used by the Console tab).
Widget? _consoleNotReady(ServerController c) {
  if (c.phase == ServerPhase.stopped && !c.remote) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const EmptyState(
            key: Key('console-off'),
            icon: Icons.power_settings_new,
            title: 'The server is off',
            message:
                'Start it to see its live log, errors and activity. Errors saved earlier are shown again when it runs.',
          ),
          FilledButton.icon(
            key: const Key('console-start'),
            style: FilledButton.styleFrom(backgroundColor: _green, foregroundColor: Colors.white),
            onPressed: c.start,
            icon: const Icon(Icons.play_arrow),
            label: const Text('Start the server'),
          ),
        ],
      ),
    );
  }
  return _notReady(c);
}

class ConsoleTab extends StatefulWidget {
  final ServerController controller;
  const ConsoleTab({super.key, required this.controller});
  @override
  State<ConsoleTab> createState() => _ConsoleTabState();
}

class _ConsoleTabState extends State<ConsoleTab> {
  int _view = 0; // 0 live log, 1 errors, 2 activity

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final nr = _consoleNotReady(c);
    if (nr != null) return nr;
    if (c.consoleMissing) {
      return const EmptyState(
        key: Key('console-missing'),
        icon: Icons.system_update_alt,
        title: 'This server version has no console yet',
        message:
            'Update the server and restart it to see the live log, errors and activity here. '
            'The Logs tab still shows the plain server log.',
      );
    }
    if (!c.consoleLoaded) return const Center(child: CircularProgressIndicator());
    final unacked = c.unackedErrors;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
          child: Row(
            children: [
              SegmentedButton<int>(
                key: const Key('console-views'),
                showSelectedIcon: false,
                segments: [
                  const ButtonSegment(value: 0, icon: Icon(Icons.receipt_long), label: Text('Live log')),
                  ButtonSegment(
                    value: 1,
                    icon: const Icon(Icons.error_outline),
                    label: Text(unacked > 0 ? 'Errors ($unacked new)' : 'Errors'),
                  ),
                  const ButtonSegment(value: 2, icon: Icon(Icons.speed), label: Text('Activity')),
                ],
                selected: {_view},
                onSelectionChanged: (v) => setState(() => _view = v.first),
              ),
              const Spacer(),
              if (c.consoleError != null)
                Flexible(
                  child: Text(
                    c.consoleError!,
                    key: const Key('console-error'),
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Theme.of(context).colorScheme.error),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: switch (_view) {
            1 => ErrorsPanel(controller: c),
            2 => ActivityPanel(controller: c),
            _ => LiveLogPanel(controller: c),
          },
        ),
      ],
    );
  }
}

// ================================================================ live log
class LiveLogPanel extends StatefulWidget {
  final ServerController controller;
  const LiveLogPanel({super.key, required this.controller});
  @override
  State<LiveLogPanel> createState() => _LiveLogPanelState();
}

class _LiveLogPanelState extends State<LiveLogPanel> {
  final _scroll = ScrollController();
  final _search = TextEditingController();
  bool _follow = true;
  String _minLevel = 'DEBUG';
  String? _cat;

  /// What was on screen when Pause was pressed (null = following).
  List<LogEvent>? _frozen;

  @override
  void dispose() {
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  List<LogEvent> _visible(List<LogEvent> all) {
    final q = _search.text.trim().toLowerCase();
    final min = logLevelRank(_minLevel);
    return all
        .where(
          (e) =>
              logLevelRank(e.level) >= min &&
              (_cat == null || e.cat == _cat) &&
              (q.isEmpty || e.msg.toLowerCase().contains(q) || (e.route ?? '').toLowerCase().contains(q)),
        )
        .toList();
  }

  void _setFollow(bool f) => setState(() {
    _follow = f;
    _frozen = f ? null : List.of(widget.controller.consoleEvents);
  });

  @override
  Widget build(BuildContext context) {
    final c = widget.controller, scheme = Theme.of(context).colorScheme;
    final source = _frozen ?? c.consoleEvents;
    final shown = _visible(source);
    final waiting = _frozen == null ? 0 : c.consoleEvents.length - _frozen!.length;
    if (_follow) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
      });
    }
    final text = shown.map((e) => e.toLine()).join('\n');
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Row(
            children: [
              FilledButton.tonalIcon(
                key: const Key('log-follow'),
                onPressed: () => _setFollow(!_follow),
                icon: Icon(_follow ? Icons.pause : Icons.play_arrow),
                label: Text(_follow ? 'Pause' : 'Follow'),
              ),
              const SizedBox(width: 12),
              DropdownButton<String>(
                key: const Key('log-level'),
                value: _minLevel,
                items: const [
                  DropdownMenuItem(value: 'DEBUG', child: Text('All levels')),
                  DropdownMenuItem(value: 'INFO', child: Text('Info and up')),
                  DropdownMenuItem(value: 'WARN', child: Text('Warnings and errors')),
                  DropdownMenuItem(value: 'ERROR', child: Text('Errors only')),
                ],
                onChanged: (v) => setState(() => _minLevel = v ?? 'DEBUG'),
              ),
              const SizedBox(width: 12),
              DropdownButton<String?>(
                key: const Key('log-cat'),
                value: _cat,
                items: [
                  const DropdownMenuItem<String?>(value: null, child: Text('All categories')),
                  for (final k in logCategories) DropdownMenuItem<String?>(value: k, child: Text(k)),
                ],
                onChanged: (v) => setState(() => _cat = v),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  key: const Key('log-search'),
                  controller: _search,
                  decoration: const InputDecoration(
                    isDense: true,
                    prefixIcon: Icon(Icons.search, size: 18),
                    hintText: 'Search messages and routes',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                key: const Key('log-copy'),
                tooltip: 'Copy what is on screen',
                icon: const Icon(Icons.copy),
                onPressed: shown.isEmpty ? null : () => _copy(context, text, 'Copied ${shown.length} lines'),
              ),
              IconButton(
                key: const Key('log-export'),
                tooltip: 'Export what is on screen to a .txt file',
                icon: const Icon(Icons.save_alt),
                onPressed: shown.isEmpty ? null : () => _export(context, 'server-log', text),
              ),
            ],
          ),
        ),
        if (waiting > 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Text(
              'Paused. $waiting new event${waiting == 1 ? '' : 's'} arrived. Press Follow to see them.',
              key: const Key('log-paused-note'),
            ),
          ),
        Expanded(
          child: Container(
            margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLowest,
              border: Border.all(color: scheme.outlineVariant),
              borderRadius: BorderRadius.circular(6),
            ),
            child: shown.isEmpty
                ? Center(
                    child: Text(
                      source.isEmpty ? 'Nothing logged yet.' : 'No events match these filters.',
                      key: const Key('log-empty'),
                    ),
                  )
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    itemCount: shown.length,
                    itemExtent: 22,
                    itemBuilder: (_, i) => _EventRow(event: shown[i]),
                  ),
          ),
        ),
      ],
    );
  }
}

class _EventRow extends StatelessWidget {
  final LogEvent event;
  const _EventRow({required this.event});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = _levelColor(event.level, scheme);
    return InkWell(
      key: Key('event-${event.seq}'),
      onTap: () => showDialog<void>(
        context: context,
        builder: (_) => _EventDialog(event: event),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Row(
          children: [
            SizedBox(
              width: 68,
              child: Text(event.clock, style: _mono.copyWith(color: scheme.outline)),
            ),
            SizedBox(
              width: 52,
              child: Text(
                event.level,
                style: _mono.copyWith(color: color, fontWeight: FontWeight.w700),
              ),
            ),
            SizedBox(
              width: 60,
              child: Text(event.cat, style: _mono.copyWith(color: scheme.primary)),
            ),
            Expanded(
              child: Text(
                event.msg,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _mono.copyWith(color: color),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EventDialog extends StatelessWidget {
  final LogEvent event;
  const _EventDialog({required this.event});

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('${event.level} event', style: Theme.of(context).textTheme.titleMedium),
    content: SizedBox(
      width: 620,
      child: SingleChildScrollView(
        child: SelectableText(event.toDetail(), key: const Key('event-detail'), style: _mono),
      ),
    ),
    actions: [
      TextButton.icon(
        onPressed: () => _copy(context, event.toDetail(), 'Event copied'),
        icon: const Icon(Icons.copy, size: 16),
        label: const Text('Copy'),
      ),
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
    ],
  );
}

// ================================================================== errors
class ErrorsPanel extends StatefulWidget {
  final ServerController controller;
  const ErrorsPanel({super.key, required this.controller});
  @override
  State<ErrorsPanel> createState() => _ErrorsPanelState();
}

class _ErrorsPanelState extends State<ErrorsPanel> {
  final Set<String> _open = {};

  void _toggle(ServerErrorInfo e) {
    setState(() => _open.contains(e.id) ? _open.remove(e.id) : _open.add(e.id));
    if (_open.contains(e.id)) unawaited(widget.controller.loadErrorDetail(e.id));
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller, list = c.consoleErrors.errors;
    final text = Theme.of(context).textTheme;
    if (list.isEmpty) {
      return const EmptyState(
        key: Key('errors-empty'),
        icon: Icons.check_circle_outline,
        title: 'No errors',
        message: 'When something goes wrong on the server it is listed here once, with how often it happened.',
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                c.unackedErrors == 0
                    ? '${list.length} kind${list.length == 1 ? '' : 's'} of error, all seen'
                    : '${c.unackedErrors} new of ${list.length} kind${list.length == 1 ? '' : 's'} of error',
                key: const Key('errors-summary'),
                style: text.titleMedium,
              ),
            ),
            OutlinedButton.icon(
              key: const Key('ack-all'),
              onPressed: c.unackedErrors == 0 || c.whyNot(PanelAction.ackErrors) != null
                  ? null
                  : () => _run(context, c.ackAllErrors),
              icon: const Icon(Icons.done_all),
              label: const Text('Acknowledge all'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        for (final e in list) _errorCard(context, c, e),
      ],
    );
  }

  Widget _errorCard(BuildContext context, ServerController c, ServerErrorInfo e) {
    final scheme = Theme.of(context).colorScheme, open = _open.contains(e.id);
    final detail = c.errorDetails[e.id];
    final when = e.count == 1
        ? 'once, ${timeAgo(e.lastSeen)}'
        : '${e.count} times, first ${timeAgo(e.firstSeen)}, last ${timeAgo(e.lastSeen)}';
    return Card(
      key: Key('error-${e.id}'),
      margin: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            onTap: () => _toggle(e),
            leading: Badge(
              isLabelVisible: e.count > 1,
              label: Text('${e.count}'),
              child: Icon(Icons.error_outline, color: e.acked ? scheme.outline : _levelColor(e.level, scheme)),
            ),
            title: Text(e.message, maxLines: open ? 4 : 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              [
                if (e.route.isNotEmpty) '${e.route}${e.status == null ? '' : ' (${e.status})'}',
                e.cat,
                when,
              ].join('  ·  '),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!e.acked)
                  Chip(
                    visualDensity: VisualDensity.compact,
                    backgroundColor: _red,
                    labelStyle: const TextStyle(color: Colors.white),
                    side: BorderSide.none,
                    label: const Text('New'),
                  ),
                Icon(open ? Icons.expand_less : Icons.expand_more),
              ],
            ),
          ),
          if (open)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    constraints: const BoxConstraints(maxHeight: 320),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerLowest,
                      border: Border.all(color: scheme.outlineVariant),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: detail == null
                        ? const Text('Loading the traceback...')
                        : SingleChildScrollView(
                            child: SelectableText(
                              detail.trace.isEmpty ? 'No traceback was saved for this error.' : detail.trace,
                              key: Key('trace-${e.id}'),
                              style: _mono.copyWith(fontSize: 12),
                            ),
                          ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      FilledButton.tonalIcon(
                        key: Key('copy-report-${e.id}'),
                        onPressed: () => _copy(
                          context,
                          (detail ?? e).report(serverVersion: c.status?.version ?? ''),
                          'Error report copied. Paste it into a chat.',
                        ),
                        icon: const Icon(Icons.copy, size: 16),
                        label: const Text('Copy error report'),
                      ),
                      OutlinedButton.icon(
                        key: Key('ack-${e.id}'),
                        onPressed: e.acked || c.whyNot(PanelAction.ackErrors) != null
                            ? null
                            : () => _run(context, () => c.ackError(e)),
                        icon: const Icon(Icons.done, size: 16),
                        label: Text(e.acked ? 'Seen' : 'Acknowledge'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

// ================================================================ activity
class ActivityPanel extends StatelessWidget {
  final ServerController controller;
  const ActivityPanel({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    final c = controller, a = c.activity ?? const ActivityInfo(), s = c.serverStats;
    final text = Theme.of(context).textTheme;
    String mb(double? v) =>
        v == null ? '-' : (v >= 1024 ? '${(v / 1024).toStringAsFixed(2)} GB' : '${v.toStringAsFixed(1)} MB');
    String pct(double? v) => v == null ? '-' : '${v.toStringAsFixed(1)} %';
    // Everything here can be selected and copied with the mouse.
    return SelectionArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        children: [
          Wrap(
            key: const Key('server-gauges'),
            spacing: 10,
            runSpacing: 10,
            children: [
              _Gauge(label: 'Server CPU', value: pct(s?.cpuPct), fraction: (s?.cpuPct ?? 0) / 100),
              _Gauge(label: 'Server memory', value: mb(s?.rssMb)),
              _Gauge(
                label: 'Computer memory',
                value: s?.hostRamUsedGb == null
                    ? '-'
                    : '${s!.hostRamUsedGb!.toStringAsFixed(1)} of ${s.hostRamTotalGb?.toStringAsFixed(1) ?? '?'} GB',
                fraction: s?.hostRamUsedGb != null && (s?.hostRamTotalGb ?? 0) > 0
                    ? s!.hostRamUsedGb! / s.hostRamTotalGb!
                    : null,
              ),
              _Gauge(label: 'Database', value: mb(s?.dbMb)),
              _Gauge(label: 'Vault (backups)', value: mb(s?.vaultMb)),
              _Gauge(label: 'Media', value: mb(s?.mediaMb)),
              _Gauge(
                label: 'Disk free',
                value: s?.diskFreeGb == null ? '-' : '${s!.diskFreeGb!.toStringAsFixed(1)} GB',
              ),
              _Gauge(label: 'Up for', value: s == null ? '-' : formatUptime(s.uptimeS)),
            ],
          ),
          const SizedBox(height: 14),
          LayoutBuilder(
            builder: (context, box) {
              final working = _WorkingNow(activity: a);
              final rate = _RateCard(activity: a);
              if (box.maxWidth < 760) return Column(children: [working, const SizedBox(height: 10), rate]);
              return IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: working),
                    const SizedBox(width: 10),
                    Expanded(child: rate),
                  ],
                ),
              );
            },
          ),
          const SizedBox(height: 14),
          Text('Last ${a.recent.length} requests (newest first)', style: text.titleMedium),
          const SizedBox(height: 6),
          if (a.recent.isEmpty)
            const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Text('No requests yet.'))
          else
            _RecentTable(recent: a.recent),
        ],
      ),
    );
  }
}

class _Gauge extends StatelessWidget {
  final String label, value;
  final double? fraction;
  const _Gauge({required this.label, required this.value, this.fraction});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 133, // eight fit on one row of a 1200 px window
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: Theme.of(context).textTheme.bodySmall, maxLines: 1, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(value, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
          ),
          if (fraction != null) ...[
            const SizedBox(height: 6),
            LinearProgressIndicator(
              value: fraction!.clamp(0, 1).toDouble(),
              minHeight: 5,
              borderRadius: BorderRadius.circular(3),
            ),
          ],
        ],
      ),
    );
  }
}

class _WorkingNow extends StatelessWidget {
  final ActivityInfo activity;
  const _WorkingNow({required this.activity});

  @override
  Widget build(BuildContext context) {
    final a = activity, text = Theme.of(context).textTheme;
    return Card(
      key: const Key('working-now'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Working now', style: text.titleMedium),
            const SizedBox(height: 6),
            if (a.inFlight.isEmpty)
              const Text('Nothing in progress.')
            else
              for (final r in a.inFlight)
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Text(
                    '${r.method} ${r.route}  ·  ${(r.elapsedMs / 1000).toStringAsFixed(1)} s'
                    '${r.bytesIn > 0 ? '  ·  ${formatBytes(r.bytesIn)} in' : ''}'
                    '${r.clientKind.isEmpty ? '' : '  ·  ${r.clientKind}'}',
                    style: _mono,
                  ),
                ),
            const Divider(height: 18),
            Text(
              'Uploads to the vault in the last hour: ${a.vaultItemsLastHour} '
              '(${formatBytes(a.vaultBytesLastHour)})',
            ),
            Text('App downloads in the last hour: ${a.apkDownloadsLastHour}'),
            Text('Tunnel: ${a.tunnelState}'),
          ],
        ),
      ),
    );
  }
}

class _RateCard extends StatelessWidget {
  final ActivityInfo activity;
  const _RateCard({required this.activity});

  @override
  Widget build(BuildContext context) {
    final a = activity, text = Theme.of(context).textTheme, scheme = Theme.of(context).colorScheme;
    final pm = a.perMinute;
    final peak = pm.isEmpty ? 0 : pm.reduce((x, y) => x > y ? x : y);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Requests per minute (last 30 min)', style: text.titleMedium),
            const SizedBox(height: 8),
            SizedBox(
              height: 56,
              width: double.infinity,
              child: CustomPaint(
                key: const Key('rate-sparkline'),
                painter: SparklinePainter(pm, color: scheme.primary, baseline: scheme.outlineVariant),
              ),
            ),
            const SizedBox(height: 6),
            Text('Now ${pm.isEmpty ? 0 : pm.last} / min, peak $peak / min', style: text.bodySmall),
            const Divider(height: 18),
            Text(
              'Since start: ${a.totalRequests} requests, ${a.totalErrors} errors, '
              '${formatBytes(a.totalBytesIn)} in, ${formatBytes(a.totalBytesOut)} out',
            ),
          ],
        ),
      ),
    );
  }
}

/// Tiny line chart, oldest value on the left. Pure painting, no axes.
class SparklinePainter extends CustomPainter {
  final List<int> values;
  final Color color, baseline;
  SparklinePainter(this.values, {required this.color, required this.baseline});

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawLine(Offset(0, size.height - 0.5), Offset(size.width, size.height - 0.5), Paint()..color = baseline);
    if (values.length < 2) return;
    final peak = values.reduce((a, b) => a > b ? a : b);
    final scale = peak <= 0 ? 0.0 : (size.height - 4) / peak;
    final dx = size.width / (values.length - 1);
    final line = Path(), fill = Path()..moveTo(0, size.height);
    for (var i = 0; i < values.length; i++) {
      final p = Offset(i * dx, size.height - 1 - values[i] * scale);
      i == 0 ? line.moveTo(p.dx, p.dy) : line.lineTo(p.dx, p.dy);
      fill.lineTo(p.dx, p.dy);
    }
    fill
      ..lineTo(size.width, size.height)
      ..close();
    canvas.drawPath(fill, Paint()..color = color.withValues(alpha: 0.15));
    canvas.drawPath(
      line,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(SparklinePainter old) => old.values != values || old.color != color;
}

class _RecentTable extends StatelessWidget {
  final List<RecentRequest> recent;
  const _RecentTable({required this.recent});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Color? statusColor(int s) =>
        s >= 500 ? _levelColor('ERROR', scheme) : (s >= 400 ? _levelColor('WARN', scheme) : null);
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: ConstrainedBox(
          constraints: BoxConstraints(minWidth: box.maxWidth),
          child: DataTable(
            key: const Key('recent-requests'),
            headingRowHeight: 34,
            dataRowMinHeight: 26,
            dataRowMaxHeight: 26,
            columnSpacing: 20,
            columns: const [
              DataColumn(label: Text('Time')),
              DataColumn(label: Text('Request')),
              DataColumn(label: Text('Status'), numeric: true),
              DataColumn(label: Text('ms'), numeric: true),
              DataColumn(label: Text('In'), numeric: true),
              DataColumn(label: Text('Out'), numeric: true),
              DataColumn(label: Text('From')),
            ],
            rows: [
              for (final r in recent)
                DataRow(
                  cells: [
                    DataCell(Text(LogEvent(seq: 0, ts: r.ts).clock, style: _mono)),
                    DataCell(Text('${r.method} ${r.route}', style: _mono)),
                    DataCell(Text('${r.status}', style: _mono.copyWith(color: statusColor(r.status)))),
                    DataCell(Text('${r.ms}', style: _mono)),
                    DataCell(Text(r.bytesIn == 0 ? '-' : formatBytes(r.bytesIn), style: _mono)),
                    DataCell(Text(r.bytesOut == 0 ? '-' : formatBytes(r.bytesOut), style: _mono)),
                    DataCell(Text(r.clientKind, style: _mono)),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}
