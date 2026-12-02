// "Prove it is scrambled" (ADDENDUM Z, VISIBLE SENDING b): one real item as
// it reads on this phone, next to the exact kind of bytes the server gets for
// it (sealed the same way a backup run seals it), plus a search of those bytes
// for a word from the readable side.
import 'dart:convert';

import 'package:flutter/material.dart';

import '../vault/crypto.dart';
import '../vault/item_codec.dart';
import 'vault_holder.dart';

class ProofSample {
  const ProofSample({required this.kind, required this.readable, required this.serverId, required this.wire, required this.blobBytes, required this.probe, required this.probeFound});
  final String kind, readable, serverId, wire;

  /// A word of the readable side searched for in the server bytes (null when
  /// the item has no word long enough for a meaningful search).
  final String? probe;
  final int blobBytes;
  final bool probeFound;
}

/// A probe word from the readable data: at least 5 characters, so a chance
/// match inside random base64 is practically impossible (case-sensitive).
String? probeWord(Map<String, Object?> data) {
  String? pick(Object? v) {
    if (v is! String) return null;
    final s = v.trim();
    if (s.length < 5 || s.startsWith('{') || s.startsWith('[')) return null;
    return s.length > 24 ? s.substring(0, 24) : s;
  }

  for (final k in ['name', 'title', 'body', 'reason', 'date']) {
    final w = pick(data[k]);
    if (w != null) return w;
  }
  for (final v in data.values) {
    final w = pick(v);
    if (w != null) return w;
  }
  return null;
}

Future<ProofSample?> makeProof(VaultHolder holder) async {
  final s = await holder.sync();
  if (s == null) return null;
  final keys = await s.keyManager.load(s.userId);
  if (keys == null) return null;
  final settings = await s.store.settings();
  for (final t in vaultTables) {
    if (settings.categories.isNotEmpty && !settings.covers(t.category)) continue;
    final rows = await s.db.query(
      t.table,
      where: 'user_id = ?${t.hasDeleted ? ' AND deleted = 0' : ''}',
      whereArgs: [s.userId],
      orderBy: 'updated_at DESC',
      limit: 1,
    );
    if (rows.isEmpty) continue;
    final codec = ItemCodec(keys, s.userId, random: holder.random);
    final rec = codec.recordFromRow(t, rows.first);
    final readable = const JsonEncoder.withIndent('  ').convert({
      'type': rec.type,
      'updated_at': rec.updatedAt,
      'data': {
        for (final e in rec.data.entries)
          if (e.value != null && e.value != '' && e.key != 'id') e.key: e.value,
      },
    });
    final item = await codec.seal(rec);
    final wire = jsonEncode({'id': item.id, 'blob': b64(item.blob)});
    final probe = probeWord(rec.data);
    return ProofSample(
      kind: t.category.label,
      readable: readable,
      serverId: item.id,
      wire: wire,
      blobBytes: item.blob.length,
      probe: probe,
      probeFound: probe != null && (wire.contains(probe) || latin1.decode(item.blob, allowInvalid: true).contains(probe)),
    );
  }
  return null;
}

class ProveItScreen extends StatefulWidget {
  const ProveItScreen({super.key, required this.holder});
  final VaultHolder holder;

  @override
  State<ProveItScreen> createState() => _ProveItScreenState();
}

class _ProveItScreenState extends State<ProveItScreen> {
  ProofSample? _p;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    makeProof(widget.holder).then((p) {
      if (mounted) {
        setState(() {
          _p = p;
          _loaded = true;
        });
      }
    }, onError: (_) {
      if (mounted) setState(() => _loaded = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final p = _p;
    const mono = TextStyle(fontFamily: 'monospace', fontFamilyFallback: ['Roboto'], fontSize: 12.5, height: 1.35);
    String clip(String s, int max) => s.length <= max ? s : '${s.substring(0, max)} ...';
    String clipLines(String s, int n) {
      final l = s.split('\n');
      return l.length <= n ? s : '${l.take(n).join('\n')}\n  ...';
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Prove it is scrambled')),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : p == null
          ? Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                'Nothing to show yet: there is no backed-up item on this phone, or backup is not set up.',
                style: t.bodyLarge,
              ),
            )
          : ListView(
              key: const ValueKey('prove-it'),
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                Text('A real item from this phone (${p.kind}), shown both ways.', style: t.bodyLarge),
                const SizedBox(height: 12),
                _Panel(
                  icon: Icons.phone_android,
                  title: 'On this phone (readable)',
                  color: cs.primaryContainer,
                  fg: cs.onPrimaryContainer,
                  child: Text(clipLines(p.readable, 16), key: const ValueKey('prove-readable'), style: mono.copyWith(color: cs.onPrimaryContainer)),
                ),
                const SizedBox(height: 12),
                _Panel(
                  icon: Icons.dns_outlined,
                  title: 'What the server receives (${p.blobBytes} bytes)',
                  color: cs.surfaceContainerHighest,
                  fg: cs.onSurface,
                  child: Text(clip(p.wire, 420), key: const ValueKey('prove-wire'), style: mono.copyWith(color: cs.onSurface)),
                ),
                const SizedBox(height: 12),
                if (p.probe != null) Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(p.probeFound ? Icons.error_outline : Icons.verified_outlined, color: p.probeFound ? cs.error : cs.primary),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        p.probeFound
                            ? 'Searched the server bytes for "${p.probe}": FOUND. Please report this.'
                            : 'Searched the server bytes for "${p.probe}": not found.',
                        key: const ValueKey('prove-probe'),
                        style: t.bodyLarge,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  'The id is a keyed fingerprint, so the server cannot even tell what kind of item this is. '
                  'Each send uses a fresh random nonce, so the bytes differ every time.',
                  style: t.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
                ),
              ],
            ),
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({required this.icon, required this.title, required this.color, required this.fg, required this.child});
  final IconData icon;
  final String title;
  final Color color, fg;
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(14)),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 20, color: fg),
            const SizedBox(width: 8),
            Expanded(child: Text(title, style: Theme.of(context).textTheme.titleSmall?.copyWith(color: fg))),
          ],
        ),
        const SizedBox(height: 8),
        child,
      ],
    ),
  );
}
