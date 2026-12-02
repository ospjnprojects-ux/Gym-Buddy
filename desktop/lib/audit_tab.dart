// Audit tab (ADDENDUM C2): every /control call the server recorded (GET /control/audit): when, which panel and
// login, what, the answer. Never bodies or tokens (the server never stores them). Filter, copy, export.
// Polled every 2 s only while visible. Part of ui.dart.
part of 'ui.dart';

class AuditTab extends StatefulWidget {
  final ServerController controller;
  const AuditTab({super.key, required this.controller});
  @override
  State<AuditTab> createState() => _AuditTabState();
}

class _AuditTabState extends State<AuditTab> {
  final _q = TextEditingController();

  /// Reading calls (GET) that succeeded are hidden by default: the panels' own polling makes many of them.
  bool _changesOnly = true;

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  List<AuditEntry> _shown(List<AuditEntry> all) =>
      all.where((a) => (!_changesOnly || !a.isRead || a.refused) && a.matches(_q.text)).toList();

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final nr = _notReady(c);
    if (nr != null) return nr;
    final scheme = Theme.of(context).colorScheme, t = Theme.of(context).textTheme;
    final shown = _shown(c.auditEntries);
    final text = [
      'GymBuddy control audit (${c.login?.serverLabel ?? c.api.baseUrl}), newest first',
      for (final a in shown) a.toLine(),
    ].join('\n');
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
          child: Row(
            children: [
              Text('Audit', style: t.titleMedium),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  'Every control call: who, what, the answer. Never passwords or tokens.',
                  style: t.bodySmall,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: 200,
                child: TextField(
                  key: const Key('audit-search'),
                  controller: _q,
                  decoration: const InputDecoration(
                    isDense: true,
                    prefixIcon: Icon(Icons.search, size: 18),
                    hintText: 'Filter',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: 8),
              FilterChip(
                key: const Key('audit-changes-only'),
                label: const Text('Changes and refusals only'),
                selected: _changesOnly,
                onSelected: (v) => setState(() => _changesOnly = v),
              ),
              const SizedBox(width: 4),
              IconButton(
                key: const Key('audit-copy'),
                tooltip: 'Copy what is shown',
                onPressed: shown.isEmpty ? null : () => _copy(context, text, 'Copied ${shown.length} lines'),
                icon: const Icon(Icons.copy),
              ),
              IconButton(
                key: const Key('audit-export'),
                tooltip: 'Export to a .txt file',
                onPressed: shown.isEmpty ? null : () => _export(context, 'control-audit', text),
                icon: const Icon(Icons.save_alt),
              ),
            ],
          ),
        ),
        if (c.auditError != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(c.auditError!, key: const Key('audit-error'), style: TextStyle(color: scheme.error)),
          ),
        Expanded(
          child: Container(
            margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLowest,
              border: Border.all(color: scheme.outlineVariant),
              borderRadius: BorderRadius.circular(6),
            ),
            child: !c.auditLoaded
                ? const Center(child: CircularProgressIndicator())
                : shown.isEmpty
                ? Center(
                    child: Text(
                      c.auditEntries.isEmpty
                          ? 'Nothing recorded yet.'
                          : 'Nothing matches. ${_changesOnly ? 'Reading calls are hidden; switch off "Changes and refusals only" to see them.' : ''}',
                      key: const Key('audit-empty'),
                    ),
                  )
                : Column(
                    children: [
                      _AuditRow.header(context),
                      Divider(height: 1, color: scheme.outlineVariant),
                      Expanded(
                        child: SelectionArea(
                          child: ListView.builder(
                            itemCount: shown.length,
                            itemBuilder: (_, i) => _AuditRow(shown[i]),
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ],
    );
  }
}

/// "11-03 10:42:07" in local time (the raw text when it is not a date).
String auditTime(String iso) {
  final t = DateTime.tryParse(iso)?.toLocal();
  if (t == null) return iso;
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
}

class _AuditRow extends StatelessWidget {
  final AuditEntry a;
  const _AuditRow(this.a);

  static Widget _cells(List<(double?, Widget)> cells) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
    child: Row(
      children: [
        for (final (w, child) in cells) w == null ? Expanded(child: child) : SizedBox(width: w, child: child),
      ],
    ),
  );

  static Widget header(BuildContext context) {
    final st = Theme.of(context).textTheme.labelMedium;
    return _cells([
      (150, Text('Time', style: st)),
      (64, Text('Call', style: st)),
      (null, Text('Route', style: st)),
      (64, Text('Answer', style: st)),
      (76, Text('From', style: st)),
      (300, Text('Login / panel', style: st)),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bad = a.refused;
    final statusColor = bad ? (scheme.brightness == Brightness.dark ? const Color(0xFFFF8A80) : _red) : null;
    return _cells([
      (150, Text(auditTime(a.ts), style: _mono)),
      (64, Text(a.method, style: _mono)),
      (null, Text(a.route, style: _mono, overflow: TextOverflow.ellipsis)),
      (64, Text('${a.status}', style: _mono.copyWith(color: statusColor, fontWeight: bad ? FontWeight.w700 : null))),
      (76, Text(a.clientKind, style: _mono)),
      (
        300,
        Text(
          '${a.operator.isEmpty ? '-' : a.operator} / ${a.device.isEmpty ? '(no panel)' : a.device}',
          style: _mono,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    ]);
  }
}
