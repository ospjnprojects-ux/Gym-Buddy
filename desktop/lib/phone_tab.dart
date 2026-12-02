// Phone (USB) tab (ADDENDUM L1): device state with plain fixes, GymBuddy's version / pid, its live
// logcat (GymBuddy's own lines only) and a stats card. Part of ui.dart; logic lives in phone.dart.
part of 'ui.dart';

/// Asks for adb.exe. Returns its path, or null when cancelled. Replaceable in tests.
Future<String?> Function() pickAdbFile = () async {
  const group = XTypeGroup(label: 'adb.exe', extensions: ['exe']);
  final f = await openFile(acceptedTypeGroups: const [group]);
  return f?.path;
};

class PhoneTab extends StatelessWidget {
  final PhoneController phone;
  const PhoneTab({super.key, required this.phone});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: phone,
    builder: (context, _) {
      final p = phone;
      if (!p.checked) return const Center(child: CircularProgressIndicator());
      const pad = EdgeInsets.fromLTRB(16, 12, 16, 8);
      if (p.state != PhoneState.connected) {
        return SingleChildScrollView(
          padding: pad,
          child: Align(
            alignment: Alignment.topLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: _DeviceCard(phone: p),
            ),
          ),
        );
      }
      return LayoutBuilder(
        builder: (context, box) {
          final device = _DeviceCard(phone: p), stats = _PhoneStatsCard(phone: p);
          final top = box.maxWidth < 760
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [device, const SizedBox(height: 8), stats],
                )
              : IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(flex: 4, child: device),
                      const SizedBox(width: 10),
                      Expanded(flex: 5, child: stats),
                    ],
                  ),
                );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // The cards never take more than half the height: the log always keeps room.
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: box.maxHeight / 2),
                child: SelectionArea(
                  child: SingleChildScrollView(padding: pad, child: top),
                ),
              ),
              Expanded(child: PhoneLogPanel(phone: p)),
            ],
          );
        },
      );
    },
  );
}

class _DeviceCard extends StatelessWidget {
  final PhoneController phone;
  const _DeviceCard({required this.phone});

  @override
  Widget build(BuildContext context) {
    final p = phone, text = Theme.of(context).textTheme, scheme = Theme.of(context).colorScheme;
    final (IconData icon, Color color, String title, String fix) = switch (p.state) {
      PhoneState.noAdb => (
        Icons.usb_off,
        scheme.outline,
        "adb (Android's USB tool) was not found",
        r'Install Android platform-tools to C:\Android\platform-tools, or choose adb.exe yourself.',
      ),
      PhoneState.none => (
        Icons.phonelink_off,
        scheme.outline,
        'No phone connected',
        'Plug the phone in with a USB cable. USB debugging must be on '
            '(Settings > Developer options > USB debugging).',
      ),
      PhoneState.unauthorized => (
        Icons.lock_outline,
        _amber,
        'The phone has not allowed this computer yet',
        'Unlock the phone and tap Allow on the "Allow USB debugging?" message. '
            'If no message shows, unplug and plug the cable in again.',
      ),
      PhoneState.offline => (
        Icons.sync_problem,
        _amber,
        'The phone is offline',
        'Unplug the cable and plug it in again. If that does not help, turn USB debugging off and on.',
      ),
      PhoneState.connected => (
        Icons.phone_android,
        _green,
        p.model.isEmpty ? 'Phone connected' : p.model,
        p.android.isEmpty ? 'Connected by USB' : 'Android ${p.android}, connected by USB',
      ),
    };
    return Card(
      key: const Key('phone-device'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(icon, color: color),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(title, key: const Key('phone-state'), style: text.titleMedium),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(fix, key: const Key('phone-fix')),
            if (p.message != null) ...[
              const SizedBox(height: 4),
              Text(p.message!, style: TextStyle(color: scheme.error)),
            ],
            if (p.state == PhoneState.noAdb) ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                key: const Key('choose-adb'),
                onPressed: () async {
                  final path = await pickAdbFile();
                  if (path != null) await p.useAdb(path);
                },
                icon: const Icon(Icons.folder_open),
                label: const Text('Choose adb.exe...'),
              ),
            ],
            if (p.state == PhoneState.connected) ...[
              const Divider(height: 18),
              Text(
                p.version == null ? 'GymBuddy is not installed on this phone' : 'GymBuddy ${p.version}',
                key: const Key('phone-app-version'),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 2),
              Row(
                children: [
                  Icon(Icons.circle, size: 11, color: p.running ? _green : scheme.outline),
                  const SizedBox(width: 6),
                  Text(p.running ? 'Running (pid ${p.pid})' : 'Not running', key: const Key('phone-running')),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  FilledButton.tonalIcon(
                    key: const Key('launch-app'),
                    onPressed: p.version == null ? null : () => _run(context, p.launchApp),
                    icon: const Icon(Icons.open_in_new, size: 16),
                    label: Text(p.running ? 'Bring to front' : 'Launch app'),
                  ),
                  OutlinedButton.icon(
                    key: const Key('copy-phone-report'),
                    onPressed: () => _copy(context, p.report(), 'Phone report copied. Paste it into a chat.'),
                    icon: const Icon(Icons.copy, size: 16),
                    label: const Text('Copy phone report'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PhoneStatsCard extends StatelessWidget {
  final PhoneController phone;
  const _PhoneStatsCard({required this.phone});

  @override
  Widget build(BuildContext context) {
    final s = phone.stats, text = Theme.of(context).textTheme;
    String mb(int? kb) => kb == null ? '-' : '${(kb / 1024).toStringAsFixed(0)} MB';
    String gb(int? kb) => kb == null ? '-' : (kb / (1024 * 1024)).toStringAsFixed(1);
    String pct(double? v) => v == null ? '-' : '${v.toStringAsFixed(1)} %';
    Widget cell(String label, String value, {Key? key}) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: text.bodySmall, maxLines: 1, overflow: TextOverflow.ellipsis),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              key: key,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
    return Card(
      key: const Key('phone-stats'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('GymBuddy on the phone', style: text.titleSmall),
            const SizedBox(height: 6),
            Row(
              spacing: 8,
              children: [
                cell('CPU', s.appCpuPct == null ? '-' : '${pct(s.appCpuPct)} of phone', key: const Key('stat-app-cpu')),
                cell('Memory (PSS)', mb(s.appPssKb), key: const Key('stat-app-pss')),
                cell('Memory (RSS)', mb(s.appRssKb)),
                cell('Threads', s.appThreads == null ? '-' : '${s.appThreads}'),
              ],
            ),
            const Divider(height: 18),
            Text('Whole phone (totals only)', style: text.titleSmall),
            const SizedBox(height: 6),
            Row(
              spacing: 8,
              children: [
                cell('CPU idle', pct(s.phoneIdlePct), key: const Key('stat-phone-idle')),
                cell(
                  'Free memory',
                  s.memAvailableKb == null ? '-' : '${gb(s.memAvailableKb)} of ${gb(s.memTotalKb)} GB',
                ),
                cell('Swap used', s.swapUsedKb == null ? '-' : mb(s.swapUsedKb)),
                cell(
                  'Battery',
                  s.batteryTempC == null
                      ? '-'
                      : '${s.batteryTempC!.toStringAsFixed(1)} °C${s.batteryLevel == null ? '' : ', ${s.batteryLevel}%'}',
                  key: const Key('stat-battery'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ============================================================== phone log
class PhoneLogPanel extends StatefulWidget {
  final PhoneController phone;
  const PhoneLogPanel({super.key, required this.phone});
  @override
  State<PhoneLogPanel> createState() => _PhoneLogPanelState();
}

class _PhoneLogPanelState extends State<PhoneLogPanel> {
  final _scroll = ScrollController();
  final _search = TextEditingController();
  String _minLevel = 'V';
  bool _errorsOnly = false, _hideNoise = true;
  List<LogcatLine>? _frozen;

  @override
  void dispose() {
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  void _pause(bool paused) => setState(() => _frozen = paused ? List.of(widget.phone.lines) : null);

  @override
  Widget build(BuildContext context) {
    final p = widget.phone, scheme = Theme.of(context).colorScheme;
    final view = LogcatView(minLevel: _minLevel, errorsOnly: _errorsOnly, hideNoise: _hideNoise, search: _search.text);
    final source = _frozen ?? p.lines;
    final shown = view.apply(source);
    final hiddenNoise = _hideNoise ? source.where(isKnownNoise).length : 0;
    final paused = _frozen != null;
    if (!paused) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
      });
    }
    final text = shown.map((l) => l.toLine()).join('\n');
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
          child: LayoutBuilder(
            builder: (context, box) {
              final filters = <Widget>[
                FilledButton.tonalIcon(
                  key: const Key('phone-follow'),
                  onPressed: () => _pause(!paused),
                  icon: Icon(paused ? Icons.play_arrow : Icons.pause),
                  label: Text(paused ? 'Follow' : 'Pause'),
                ),
                const SizedBox(width: 10),
                DropdownButton<String>(
                  key: const Key('phone-level'),
                  value: _minLevel,
                  items: const [
                    DropdownMenuItem(value: 'V', child: Text('All levels')),
                    DropdownMenuItem(value: 'D', child: Text('Debug and up')),
                    DropdownMenuItem(value: 'I', child: Text('Info and up')),
                    DropdownMenuItem(value: 'W', child: Text('Warnings and up')),
                  ],
                  onChanged: (v) => setState(() => _minLevel = v ?? 'V'),
                ),
                const SizedBox(width: 10),
                FilterChip(
                  key: const Key('phone-errors-only'),
                  label: const Text('Errors only'),
                  selected: _errorsOnly,
                  onSelected: (v) => setState(() => _errorsOnly = v),
                ),
                const SizedBox(width: 6),
                Tooltip(
                  message: 'Repeating graphics/vendor lines (gralloc, AHardwareBuffer, vendor.perf)',
                  child: FilterChip(
                    key: const Key('phone-hide-noise'),
                    label: Text(
                      '${box.maxWidth < 1100 ? 'Hide noise' : 'Hide known noise'}'
                      '${hiddenNoise > 0 ? ' ($hiddenNoise)' : ''}',
                    ),
                    selected: _hideNoise,
                    onSelected: (v) => setState(() => _hideNoise = v),
                  ),
                ),
              ];
              final search = TextField(
                key: const Key('phone-search'),
                controller: _search,
                decoration: const InputDecoration(
                  isDense: true,
                  prefixIcon: Icon(Icons.search, size: 18),
                  hintText: 'Search',
                  border: OutlineInputBorder(),
                ),
                onChanged: (_) => setState(() {}),
              );
              final actions = <Widget>[
                IconButton(
                  key: const Key('phone-clear'),
                  tooltip: 'Clear this window (the phone keeps its log)',
                  icon: const Icon(Icons.clear_all),
                  onPressed: () {
                    p.clearLines();
                    if (paused) _pause(true);
                  },
                ),
                IconButton(
                  key: const Key('phone-copy'),
                  tooltip: 'Copy what is on screen',
                  icon: const Icon(Icons.copy),
                  onPressed: shown.isEmpty ? null : () => _copy(context, text, 'Copied ${shown.length} lines'),
                ),
                IconButton(
                  key: const Key('phone-export'),
                  tooltip: 'Export what is on screen to a .txt file',
                  icon: const Icon(Icons.save_alt),
                  onPressed: shown.isEmpty ? null : () => _export(context, 'phone-log', text),
                ),
              ];
              // Narrow window: one row still (the log needs the height); filters + a fixed-width search
              // scroll sideways if they do not fit, the buttons stay at the right edge.
              if (box.maxWidth < 1100) {
                return Row(
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            ...filters,
                            const SizedBox(width: 10),
                            SizedBox(width: 170, child: search),
                          ],
                        ),
                      ),
                    ),
                    ...actions,
                  ],
                );
              }
              return Row(
                children: [
                  ...filters,
                  const SizedBox(width: 10),
                  Expanded(child: search),
                  ...actions,
                ],
              );
            },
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
                      !p.running && source.isEmpty
                          ? 'GymBuddy is not running on the phone. Press Launch app to see its log.'
                          : source.isEmpty
                          ? 'Waiting for GymBuddy to write to its log...'
                          : 'No lines match these filters.',
                      key: const Key('phone-log-empty'),
                      textAlign: TextAlign.center,
                    ),
                  )
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    itemCount: shown.length,
                    itemExtent: 22,
                    itemBuilder: (_, i) => _LogcatRow(line: shown[i]),
                  ),
          ),
        ),
      ],
    );
  }
}

class _LogcatRow extends StatelessWidget {
  final LogcatLine line;
  const _LogcatRow({required this.line});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme, color = _levelColor(line.level, scheme);
    return InkWell(
      onTap: () => showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('${logcatLevelName(line.level)} from ${line.tag}', style: Theme.of(ctx).textTheme.titleMedium),
          content: SizedBox(
            width: 620,
            child: SingleChildScrollView(child: SelectableText(line.toLine(), style: _mono)),
          ),
          actions: [
            TextButton.icon(
              onPressed: () => _copy(ctx, line.toLine(), 'Line copied'),
              icon: const Icon(Icons.copy, size: 16),
              label: const Text('Copy'),
            ),
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
          ],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Row(
          children: [
            SizedBox(
              width: 100,
              child: Text(line.time, style: _mono.copyWith(color: scheme.outline)),
            ),
            SizedBox(
              width: 20,
              child: Text(
                line.level,
                style: _mono.copyWith(color: color, fontWeight: FontWeight.w700),
              ),
            ),
            SizedBox(
              width: 150,
              child: Text(
                line.tag,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _mono.copyWith(color: scheme.primary),
              ),
            ),
            Expanded(
              child: Text(
                line.message,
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
