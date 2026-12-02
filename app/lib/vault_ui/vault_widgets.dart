// Small shared pieces of the backup screens.
import 'package:flutter/material.dart';

import '../vault/item_codec.dart';
import '../vault/vault_sync.dart';

/// "1.2 MB", "830 B".
String formatBytes(int b) {
  if (b < 1024) return '$b B';
  if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(b < 10 * 1024 ? 1 : 0)} KB';
  if (b < 1024 * 1024 * 1024) return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
  return '${(b / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// Category name -> plain label ("workouts" -> "Workouts").
String categoryLabel(String name) {
  for (final c in VaultCategory.values) {
    if (c.name == name) return c.label;
  }
  return switch (name) {
    'items' => 'Items',
    _ => name,
  };
}

String categoryCountText(VaultCategory c, int n) {
  String p(String one, String many) => '$n ${n == 1 ? one : many}';
  return switch (c) {
    VaultCategory.workouts => p('workout', 'workouts'),
    VaultCategory.sessions => p('session', 'sessions'),
    VaultCategory.library => p('exercise', 'exercises'),
    VaultCategory.places => p('machine or place', 'machines and places'),
    VaultCategory.streaks => p('day mark', 'day marks'),
    VaultCategory.food => p('food entry', 'food entries'),
    VaultCategory.notes => p('note', 'notes'),
    VaultCategory.reminders => p('gym time', 'gym times'),
    VaultCategory.media => p('file', 'files'),
  };
}

/// "12 workouts, 1 note" from counts per category name.
String countsText(Map<String, int> counts) {
  final parts = <String>[];
  for (final e in counts.entries) {
    if (e.value <= 0) continue;
    final c = VaultCategory.values.where((c) => c.name == e.key).firstOrNull;
    parts.add(c == null ? '${e.value} ${e.key}' : categoryCountText(c, e.value));
  }
  return parts.join(', ');
}

class BulletText extends StatelessWidget {
  const BulletText({super.key, required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 22, color: Theme.of(context).colorScheme.primary),
        const SizedBox(width: 12),
        Expanded(child: Text(text, style: Theme.of(context).textTheme.bodyLarge)),
      ],
    ),
  );
}

/// The clear red copy of the contract.
class RedWarning extends StatelessWidget {
  const RedWarning({super.key, this.text = 'If you lose your phone AND these words, nobody can recover your data, including us.'});
  final String text;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('red-warning'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: cs.errorContainer, borderRadius: BorderRadius.circular(12)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.warning_amber_rounded, color: cs.onErrorContainer),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(color: cs.onErrorContainer, fontWeight: FontWeight.w700, fontSize: 15),
            ),
          ),
        ],
      ),
    );
  }
}

/// Phone encrypts -> server stores scrambled data -> your PIN + object open it
/// on a new phone (0.13.1; the 24 words are optional now).
class EncryptionDiagram extends StatelessWidget {
  const EncryptionDiagram({super.key});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    Widget node(IconData icon, String title, String sub, Color bg, Color fg) => Expanded(
      child: Column(
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
            child: Icon(icon, color: fg, size: 30),
          ),
          const SizedBox(height: 8),
          Text(title, textAlign: TextAlign.center, style: t.titleSmall),
          Text(sub, textAlign: TextAlign.center, style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
        ],
      ),
    );
    Widget arrow() => Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Icon(Icons.arrow_forward, color: cs.outline),
    );
    return Card(
      key: const ValueKey('encryption-diagram'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 16, 8, 16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            node(Icons.phone_android, 'Your phone', 'encrypts', cs.primaryContainer, cs.onPrimaryContainer),
            arrow(),
            node(Icons.dns_outlined, 'Your server', 'stores scrambled data', cs.surfaceContainerHighest, cs.onSurfaceVariant),
            arrow(),
            node(Icons.pin_outlined, 'Your PIN + object', 'open it on a new phone', cs.tertiaryContainer, cs.onTertiaryContainer),
          ],
        ),
      ),
    );
  }
}

/// The 24 words, numbered, two columns, not selectable (no copy by default).
class PhraseGrid extends StatelessWidget {
  const PhraseGrid({super.key, required this.words});
  final List<String> words;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final half = (words.length / 2).ceil();
    Widget cell(int i) => Container(
      height: 44,
      margin: const EdgeInsets.symmetric(vertical: 3, horizontal: 4),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(color: cs.surfaceContainerHigh, borderRadius: BorderRadius.circular(10)),
      child: Row(
        children: [
          SizedBox(
            width: 28,
            child: Text('${i + 1}', style: TextStyle(color: cs.onSurfaceVariant, fontWeight: FontWeight.w600)),
          ),
          Expanded(
            child: Text(
              words[i],
              key: ValueKey('phrase-word-$i'),
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, letterSpacing: 0.3),
            ),
          ),
        ],
      ),
    );
    return Card(
      key: const ValueKey('phrase-grid'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: Column(children: [for (var i = 0; i < half; i++) cell(i)])),
            Expanded(child: Column(children: [for (var i = half; i < words.length; i++) cell(i)])),
          ],
        ),
      ),
    );
  }
}

/// "Ask me before each send": the sheet. True = Send.
Future<bool> showAskBeforeSendSheet(BuildContext context, SendPlan plan, {String? address}) async {
  final r = await showModalBottomSheet<bool>(
    context: context,
    isDismissible: false,
    enableDrag: false,
    showDragHandle: true,
    builder: (ctx) => AskBeforeSendSheet(plan: plan, address: address),
  );
  return r ?? false;
}

class AskBeforeSendSheet extends StatelessWidget {
  const AskBeforeSendSheet({super.key, required this.plan, this.address});
  final SendPlan plan;

  /// Full address with scheme when known (else the host of the plan).
  final String? address;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final to = (address == null || address!.isEmpty) ? plan.host : address!;
    final what = countsText(plan.counts);
    return SafeArea(
      key: const ValueKey('ask-before-send'),
      minimum: const EdgeInsets.fromLTRB(20, 0, 20, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.lock, color: cs.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'About to send ${plan.items} item${plan.items == 1 ? '' : 's'} (encrypted)',
                  style: t.titleLarge,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (what.isNotEmpty) Text(what, style: t.bodyLarge),
          if (plan.mediaFiles > 0) Text('${plan.mediaFiles} photo, voice or video file${plan.mediaFiles == 1 ? '' : 's'}', style: t.bodyLarge),
          const SizedBox(height: 8),
          Text('To $to', style: t.bodyLarge?.copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          Text('Only scrambled data leaves the phone. The server cannot read it.', style: t.bodyMedium?.copyWith(color: cs.onSurfaceVariant)),
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  key: const ValueKey('ask-not-now'),
                  style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                  onPressed: () => Navigator.of(context).pop(false),
                  child: const Text('Not now'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  key: const ValueKey('ask-send'),
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                  onPressed: () => Navigator.of(context).pop(true),
                  child: const Text('Send'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
