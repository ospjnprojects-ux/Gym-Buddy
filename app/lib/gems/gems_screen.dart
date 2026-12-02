/// The Gems screen (ADDENDUM G1): the balance, how gems are earned and the
/// ledger, newest first. Opened from the header chip.
library;

import 'package:flutter/material.dart';

import 'gem_engine.dart';
import 'gem_store.dart';
import 'gem_widgets.dart';

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
String _two(int n) => n.toString().padLeft(2, '0');

/// "29 Oct, 18:05" (local time).
String gemWhen(DateTime at) {
  final l = at.toLocal();
  return '${l.day} ${_months[l.month - 1]}, ${_two(l.hour)}:${_two(l.minute)}';
}

String signed(int n) => n > 0 ? '+$n' : '$n';

class GemsScreen extends StatefulWidget {
  const GemsScreen({super.key, this.gems});
  final Gems? gems;

  @override
  State<GemsScreen> createState() => _GemsScreenState();
}

class _GemsScreenState extends State<GemsScreen> {
  Gems get _gems => widget.gems ?? Gems.instance;
  List<GemEntry>? _entries;
  bool _intro = false;

  @override
  void initState() {
    super.initState();
    _gems.changes.addListener(_load);
    _load();
    _gems.takeIntro().then((v) {
      if (mounted && v) setState(() => _intro = true);
    });
  }

  @override
  void dispose() {
    _gems.changes.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    List<GemEntry> l;
    try {
      l = await _gems.store.entries();
    } catch (_) {
      l = const [];
    }
    if (!mounted) return;
    setState(() => _entries = l);
    _gems.refresh();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final tone = gemTone(context);
    final entries = _entries;
    final balance = entries == null ? null : gemBalance(entries);

    Widget section(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
      child: Text(text, style: t.titleSmall?.copyWith(color: cs.primary, fontWeight: FontWeight.w700)),
    );

    return Scaffold(
      appBar: AppBar(title: const Text(gemName)),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          Card(
            key: const ValueKey('gems-balance'),
            margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            color: tone.bg,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),
              child: Row(
                children: [
                  const GemStone(size: 72),
                  const SizedBox(width: 18),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          balance == null ? '-' : '$balance',
                          key: const ValueKey('gems-balance-value'),
                          style: TextStyle(fontSize: 44, height: 1.05, fontWeight: FontWeight.w900, color: tone.fg),
                        ),
                        Text(gemName, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: tone.fg)),
                        const SizedBox(height: 4),
                        Text('More $gemName, more health.', style: TextStyle(color: tone.fg)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_intro || (entries != null && entries.isEmpty))
            Card(
              key: const ValueKey('gems-intro'),
              margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: const ListTile(
                leading: Icon(Icons.info_outline),
                title: Text('$gemName start at 0 today'),
                subtitle: Text(
                  'Workouts from before this update are not counted. Every session you finish from now on earns $gemName.',
                ),
              ),
            ),
          section('How you earn'),
          // ADDENDUM Q1: the food name check and quiz earn too.
          for (final r in [...gemEarnRules, ...foodEarnRules])
            ListTile(
              dense: true,
              minTileHeight: 52,
              leading: const GemStone(size: 24, sparkle: false),
              title: Text(r.label, style: t.bodyLarge),
              subtitle: Text(r.note),
              trailing: Text(
                '+${r.amount}',
                style: t.titleMedium?.copyWith(fontWeight: FontWeight.w800, color: tone.fg),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 2, 20, 0),
            child: Text(
              'Each reward is paid once: opening or editing a session again never pays twice.',
              style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ),
          section('History'),
          if (entries == null)
            const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
          else if (entries.isEmpty)
            Padding(
              key: const ValueKey('gems-empty'),
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Text(
                'Nothing yet. Finish a session to earn your first $gemName.',
                style: t.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
              ),
            )
          else
            for (final (i, e) in entries.indexed)
              ListTile(
                key: ValueKey('gem-entry-$i'),
                minTileHeight: 52,
                title: Text(e.label),
                subtitle: Text(gemWhen(e.at)),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      signed(e.delta),
                      style: t.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: e.delta < 0 ? cs.error : tone.fg,
                      ),
                    ),
                    const SizedBox(width: 6),
                    const GemStone(size: 18, sparkle: false),
                  ],
                ),
              ),
        ],
      ),
    );
  }
}
