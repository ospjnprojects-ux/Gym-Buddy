// ADDENDUM F2 "Products tab": the server's label reading (F1.2) on screen. Used by products_tab.dart:
//   LabelQueueStrip     the job queue in one line (runner, waiting/running, recent results, engine/memory warning)
//   LabelReadingPanel   one product: photos (original, cut-out, clean), what the server read (nutrition table,
//                       ingredients, allergens, additives, self-checks, barcode check), stored vs server
//                       (agree/differ), this product's jobs, and the Read / Make clean photo buttons (CONTROL)
//   RemoteLabelsView    another server: no product list or photos over /control, so a barcode list + lookup
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'labels_controller.dart';
import 'labels_model.dart';

export 'labels_controller.dart';
export 'labels_model.dart';

/// How the panel loads a photo that needs the admin key. Replaceable in tests (no network there).
ImageProvider Function(String url, Map<String, String> headers) panelImageProvider =
    (url, headers) => NetworkImage(url, headers: headers);

/// How often the visible Products tab refreshes the label queue.
Duration labelsPollEvery = const Duration(seconds: 3);

// ------------------------------------------------------------------ tones
enum LabelTone { good, warn, bad, neutral }

({Color bg, Color fg}) labelToneColors(BuildContext context, LabelTone t) {
  final scheme = Theme.of(context).colorScheme;
  final dark = Theme.of(context).brightness == Brightness.dark;
  return switch (t) {
    LabelTone.good => dark
        ? (bg: const Color(0xFF1E3A22), fg: const Color(0xFFA5D6A7))
        : (bg: const Color(0xFFE3F1E4), fg: const Color(0xFF1B5E20)),
    LabelTone.warn => dark
        ? (bg: const Color(0xFF3E3200), fg: const Color(0xFFFFE08A))
        : (bg: const Color(0xFFFFF3CD), fg: const Color(0xFF6B4E00)),
    LabelTone.bad => (bg: scheme.errorContainer, fg: scheme.onErrorContainer),
    LabelTone.neutral => (bg: scheme.surfaceContainerHigh, fg: scheme.onSurfaceVariant),
  };
}

class LabelPill extends StatelessWidget {
  final String text;
  final LabelTone tone;
  final IconData? icon;
  const LabelPill(this.text, {super.key, this.tone = LabelTone.neutral, this.icon});
  @override
  Widget build(BuildContext context) {
    final c = labelToneColors(context, tone);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: c.bg, borderRadius: BorderRadius.circular(12)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[Icon(icon, size: 14, color: c.fg), const SizedBox(width: 4)],
          Flexible(
            child: Text(text, overflow: TextOverflow.ellipsis, style: TextStyle(color: c.fg, fontSize: 12, fontWeight: FontWeight.w500)),
          ),
        ],
      ),
    );
  }
}

/// A coloured note with an icon (warnings, failures, the level reason).
class LabelNote extends StatelessWidget {
  final String text;
  final LabelTone tone;
  final IconData icon;
  const LabelNote(this.text, {super.key, this.tone = LabelTone.warn, this.icon = Icons.warning_amber_rounded});
  @override
  Widget build(BuildContext context) {
    final c = labelToneColors(context, tone);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: c.bg, borderRadius: BorderRadius.circular(8)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: c.fg),
          const SizedBox(width: 8),
          Expanded(child: SelectableText(text, style: TextStyle(color: c.fg))),
        ],
      ),
    );
  }
}

/// "3 Nov 10:42" in this PC's time, or ''.
String labelTime(String iso) {
  final t = DateTime.tryParse(iso);
  if (t == null) return '';
  final l = t.toLocal();
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  String two(int v) => v.toString().padLeft(2, '0');
  return '${l.day} ${months[l.month - 1]} ${two(l.hour)}:${two(l.minute)}';
}

void _snack(BuildContext context, String msg) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(msg)));
}

/// Refreshes [labels] every [labelsPollEvery] while the widget that owns it is on screen.
mixin LabelsPolling<T extends StatefulWidget> on State<T> {
  Timer? _labelsTimer;
  LabelsController? get pollingLabels;

  @override
  void initState() {
    super.initState();
    final l = pollingLabels;
    if (l == null) return;
    unawaited(l.poll());
    _labelsTimer = Timer.periodic(labelsPollEvery, (_) => unawaited(l.poll()));
  }

  @override
  void dispose() {
    _labelsTimer?.cancel();
    super.dispose();
  }
}

// ============================================================ queue strip
class LabelQueueStrip extends StatelessWidget {
  final LabelsController labels;
  const LabelQueueStrip({super.key, required this.labels});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: labels,
    builder: (context, _) {
      final scheme = Theme.of(context).colorScheme, text = Theme.of(context).textTheme;
      final s = labels.status;
      Widget body;
      if (!labels.statusLoaded) {
        body = Text('Checking the label reader...', style: text.bodyMedium);
      } else if (s == null) {
        body = Text(labels.statusError ?? "Couldn't read the label queue.", style: TextStyle(color: scheme.error));
      } else {
        final running = s.queue.where((j) => j.state == 'running').firstOrNull;
        final warning = s.warning;
        body = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(s.summary, key: const Key('label-queue-summary'), style: text.bodyMedium),
            if (running != null)
              Text(
                'Now: ${_lowerKind(running)} of ${running.barcode}',
                key: const Key('label-queue-running'),
                style: text.bodySmall,
              ),
            if (warning != null)
              Text(warning, key: const Key('label-queue-warning'), style: text.bodySmall?.copyWith(color: labelToneColors(context, LabelTone.warn).fg)),
            if (labels.statusError != null)
              Text(labels.statusError!, style: text.bodySmall?.copyWith(color: scheme.error)),
          ],
        );
      }
      final active = (s?.queued ?? 0) + (s?.running ?? 0) > 0;
      return Container(
        key: const Key('label-queue'),
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Row(
          children: [
            active
                ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2.5))
                : Icon(Icons.document_scanner_outlined, color: scheme.primary),
            const SizedBox(width: 12),
            Expanded(child: body),
            if (s?.freeRamMb != null)
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Tooltip(
                  message: 'Free memory on the server. A job starts only with ${s!.minFreeRead} MB free (read) or '
                      '${s.minFreeCutout} MB (clean photo).',
                  child: Text('${_mb(s.freeRamMb!)} free', style: text.bodySmall),
                ),
              ),
          ],
        ),
      );
    },
  );
}

String _mb(int mb) => mb >= 1024 ? '${(mb / 1024).toStringAsFixed(1)} GB' : '$mb MB';
String _lowerKind(LabelJob j) => j.kind == 'cutout' ? 'making the clean photo' : 'reading the label';

// ========================================================== reading panel
class LabelReadingPanel extends StatefulWidget {
  final LabelsController labels;
  final String barcode;

  /// Inside a scrolling parent already (false = the panel scrolls itself).
  final bool embedded;
  const LabelReadingPanel({super.key, required this.labels, required this.barcode, this.embedded = false});
  @override
  State<LabelReadingPanel> createState() => _LabelReadingPanelState();
}

class _LabelReadingPanelState extends State<LabelReadingPanel> {
  LabelsController get labels => widget.labels;

  // setFocus notifies listeners at once: never during a build, so after this frame.
  void _focusLater() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) unawaited(labels.setFocus(widget.barcode));
  });

  @override
  void initState() {
    super.initState();
    _focusLater();
  }

  @override
  void didUpdateWidget(LabelReadingPanel old) {
    super.didUpdateWidget(old);
    if (old.barcode != widget.barcode) _focusLater();
  }

  @override
  void dispose() {
    if (labels.focus == widget.barcode) labels.focus = null; // nothing on screen: stop refreshing it
    super.dispose();
  }

  Future<void> _queue(String kind) async {
    try {
      final msg = await labels.queue(kind, widget.barcode);
      if (mounted) _snack(context, msg);
    } on Exception catch (e) {
      if (mounted) _snack(context, '$e');
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: labels,
    builder: (context, _) {
      final bc = widget.barcode;
      final r = labels.results[bc];
      final err = labels.resultErrors[bc];
      final children = <Widget>[];
      if (r == null) {
        if (err != null) {
          children.add(
            Padding(
              key: const Key('label-error'),
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  LabelNote(err, tone: LabelTone.bad, icon: Icons.error_outline),
                  OutlinedButton.icon(
                    onPressed: () => labels.loadResult(bc),
                    icon: const Icon(Icons.refresh),
                    label: const Text('Try again'),
                  ),
                ],
              ),
            ),
          );
        } else {
          children.add(
            const Padding(
              key: Key('label-loading'),
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Center(child: CircularProgressIndicator()),
            ),
          );
        }
      } else {
        children.addAll(_content(context, r, err));
      }
      if (widget.embedded) return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
      return ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 16), children: children);
    },
  );

  List<Widget> _content(BuildContext context, LabelResult r, String? err) {
    final text = Theme.of(context).textTheme;
    final l = r.label;
    final out = <Widget>[];
    Widget heading(String s, {Key? key}) =>
        Padding(key: key, padding: const EdgeInsets.only(top: 14, bottom: 6), child: Text(s, style: text.titleSmall));

    // ---- state + actions
    out.add(_stateRow(context, r));
    if (err != null) out.add(LabelNote(err, tone: LabelTone.bad, icon: Icons.error_outline));
    out.add(_actions(context, r));
    final failedRead = l != null && l.failed && r.activeJob('read') == null;
    if (failedRead) {
      out.add(
        LabelNote(
          'The last reading failed: ${l.reason.isEmpty ? 'no reason given' : l.reason}.',
          key: const Key('label-failed'),
          tone: LabelTone.bad,
          icon: Icons.error_outline,
        ),
      );
    }
    final mismatch = l?.barcodeCheck?.warning;
    if (mismatch != null) out.add(LabelNote(mismatch, key: const Key('label-mismatch')));

    // ---- photos
    out.add(heading('Photos'));
    out.add(_photos(context, r));

    // ---- what the server read
    if (l != null && (l.ready || l.hasNutrition)) {
      if (l.secondOpinion) {
        out.add(heading('Stored values vs the server reading', key: const Key('label-compare-title')));
        out.add(_comparison(context, l));
      }
      out.add(heading('What the server read${l.basis.isEmpty ? ' (per 100 g / ml)' : ' (${l.basis})'}'));
      out.add(_nutrition(context, l));
      if (l.servingText.isNotEmpty) {
        out.add(Padding(padding: const EdgeInsets.only(top: 6), child: Text(l.servingText, style: text.bodySmall)));
      }
      for (final c in l.conflicts) {
        out.add(Padding(padding: const EdgeInsets.only(top: 8), child: LabelNote(c.text, icon: Icons.call_split)));
      }
      for (final rp in l.repairs) {
        out.add(
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text('Corrected by the server: $rp', style: text.bodySmall),
          ),
        );
      }
      out.add(heading('Self-checks'));
      out.add(_checks(context, l));
      out.add(heading('Ingredients'));
      out.add(_ingredients(context, l));
      final bcOk = l.barcodeCheck;
      if (bcOk != null && bcOk.matchesLabel == true && !bcOk.mismatch) {
        out.add(
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: LabelPill('The barcode printed on the label matches', tone: LabelTone.good, icon: Icons.check),
          ),
        );
      }
      if (l.engineText.isNotEmpty || l.readAt.isNotEmpty) {
        out.add(
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              [
                if (l.readAt.isNotEmpty) 'Read ${labelTime(l.readAt)}',
                if (l.engineText.isNotEmpty) 'with ${l.engineText}',
              ].join(' '),
              style: text.bodySmall?.copyWith(color: Theme.of(context).colorScheme.outline),
            ),
          ),
        );
      }
    } else if (r.activeJob('read') == null && !failedRead) {
      out.add(
        Padding(
          key: const Key('label-not-read'),
          padding: const EdgeInsets.only(top: 12),
          child: Text(
            r.hasLabelPhoto
                ? 'The server has not read this label yet. Press "Read the label" to queue it.'
                : 'There is no label photo of this product on the server yet. It arrives when a phone that scanned '
                      'it shares its photos.',
            style: text.bodyMedium,
          ),
        ),
      );
    }

    // ---- jobs
    if (r.jobs.isNotEmpty) {
      out.add(heading('Jobs for this product'));
      out.add(_jobs(context, r));
    }
    return out;
  }

  Widget _stateRow(BuildContext context, LabelResult r) {
    final l = r.label;
    final tone = switch (r.readStateText) {
      'Read' || 'Read: agrees with the stored values' => LabelTone.good,
      'Read failed' => LabelTone.bad,
      'Read: differs from the stored values' => LabelTone.warn,
      _ => LabelTone.neutral,
    };
    final pills = <Widget>[
      LabelPill(r.readStateText, key: const Key('label-state'), tone: tone, icon: Icons.document_scanner_outlined),
      if (l != null && l.suspectChecks > 0)
        LabelPill('${l.suspectChecks} suspect value${l.suspectChecks == 1 ? '' : 's'}', tone: LabelTone.warn, icon: Icons.flag_outlined),
      if (l?.barcodeCheck?.mismatch == true)
        const LabelPill('Barcode mismatch', key: Key('label-mismatch-pill'), tone: LabelTone.warn, icon: Icons.qr_code_2),
    ];
    return Wrap(spacing: 6, runSpacing: 6, children: pills);
  }

  Widget _actions(BuildContext context, LabelResult r) {
    final why = labels.jobBlockReason;
    final text = Theme.of(context).textTheme;
    Widget button(String kind, String label, IconData icon, String? blocked, {required bool filled}) {
      final sending = labels.isSending(kind, r.barcode);
      final reason = why ?? blocked;
      final onPressed = reason == null && !sending ? () => _queue(kind) : null;
      final ic = sending ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)) : Icon(icon);
      final b = filled
          ? FilledButton.icon(key: Key('label-$kind'), onPressed: onPressed, icon: ic, label: Text(label))
          : OutlinedButton.icon(key: Key('label-$kind'), onPressed: onPressed, icon: ic, label: Text(label));
      return reason == null ? b : Tooltip(message: reason, child: b);
    }

    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              button('read', r.label == null || r.label!.state.isEmpty || r.label!.state == 'none' ? 'Read the label' : 'Read again',
                  Icons.document_scanner_outlined, r.readBlocked(), filled: true),
              button('cutout', r.hasCutout ? 'Make clean photo again' : 'Make clean photo', Icons.auto_fix_high_outlined,
                  r.cutoutBlocked(), filled: false),
            ],
          ),
          if (why != null)
            Padding(
              key: const Key('label-level-note'),
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.lock_outline, size: 16, color: Theme.of(context).colorScheme.outline),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '$why Reading labels and making clean photos can be started by a CONTROL or FULL login; '
                      'you can still look at everything.',
                      style: text.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- photos
  Widget _photos(BuildContext context, LabelResult r) {
    final text = Theme.of(context).textTheme;
    if (!labels.canShowPhotos) {
      final have = [
        for (final role in const ['nutrition', 'ingredients', 'product'])
          if (r.photos[role] == true) role == 'nutrition' ? 'nutrition table' : role,
        if (r.hasCutout) 'cut-out',
        if (r.hasClean) 'clean photo',
      ];
      return Text(
        'Photos are shown only in the panel on the server\'s own PC: the server has no /control route for product '
        'photos yet. ${have.isEmpty ? 'The server has no photos of this product.' : 'On the server: ${have.join(', ')}.'}',
        key: const Key('label-photos-remote'),
        style: text.bodyMedium,
      );
    }
    final cut = r.label?.cutout ?? const CutoutInfo();
    final cutJob = r.activeJob('cutout');
    String? cutoutEmpty() {
      if (cutJob != null) return cutJob.state == 'running' ? 'Being made now...' : 'Waiting in the queue';
      if (cut.state == 'failed') return 'Failed: ${cut.reason.isEmpty ? 'no reason given' : cut.reason}';
      if (!r.hasProductPhoto) return 'Needs a product photo';
      return 'Not made yet';
    }

    Widget tile(String which, String title, bool has, {String? empty, bool checker = false}) => Expanded(
      child: LabelPhotoTile(
        key: Key('label-photo-$which'),
        title: title,
        url: has ? labels.photoUrl(r.barcode, which) : null,
        headers: labels.photoHeaders,
        empty: empty ?? 'No photo',
        checker: checker,
        caption: '$title · barcode ${r.barcode} · scroll to zoom',
      ),
    );

    return Column(
      key: const Key('label-photos'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            tile('nutrition', 'Nutrition table', r.photos['nutrition'] == true),
            const SizedBox(width: 8),
            tile('ingredients', 'Ingredients', r.photos['ingredients'] == true),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            tile('product', 'Original', r.hasProductPhoto),
            const SizedBox(width: 8),
            tile('cutout', 'Cut-out', r.hasCutout && cutJob?.state != 'running', empty: cutoutEmpty(), checker: true),
            const SizedBox(width: 8),
            tile('clean', 'Clean', r.hasClean && cutJob?.state != 'running', empty: cutoutEmpty()),
          ],
        ),
      ],
    );
  }

  // ------------------------------------------------------------- tables
  Widget _comparison(BuildContext context, LabelReading l) {
    final text = Theme.of(context).textTheme, scheme = Theme.of(context).colorScheme;
    final agree = l.comparison.where((c) => c.verdict == 'agree').length;
    final head = text.labelMedium?.copyWith(color: scheme.onSurfaceVariant);
    TableRow row(LabelComparison c) => TableRow(
      key: ValueKey('cmp-${c.key}'),
      children: [
        _cell(Text(_nutrientName(c.key))),
        _cell(Text(_cmpValue(c.key, c.stored), textAlign: TextAlign.right)),
        _cell(Text(_cmpValue(c.key, c.server), textAlign: TextAlign.right)),
        _cell(
          Align(
            alignment: Alignment.centerLeft,
            child: LabelPill(
              c.verdictText,
              tone: switch (c.verdict) {
                'agree' => LabelTone.good,
                'differ' => LabelTone.warn,
                _ => LabelTone.neutral,
              },
              icon: switch (c.verdict) {
                'agree' => Icons.check,
                'differ' => Icons.compare_arrows,
                _ => null,
              },
            ),
          ),
        ),
      ],
    );
    return Column(
      key: const Key('label-compare'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Compared with ${confirmedSourceText(l.confirmedSource)}: $agree agree, ${l.differences} differ. '
          'The stored values stay the truth; the server never changes them.',
          style: text.bodySmall,
        ),
        const SizedBox(height: 6),
        Table(
          columnWidths: const {0: FlexColumnWidth(1.25), 1: FlexColumnWidth(0.9), 2: FlexColumnWidth(0.9), 3: FlexColumnWidth(1.5)},
          defaultVerticalAlignment: TableCellVerticalAlignment.middle,
          children: [
            TableRow(
              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: scheme.outlineVariant))),
              children: [
                _cell(Text('Per 100 g', style: head)),
                _cell(Text('Stored', textAlign: TextAlign.right, style: head)),
                _cell(Text('Server', textAlign: TextAlign.right, style: head)),
                _cell(Text('', style: head)),
              ],
            ),
            for (final c in l.comparison) row(c),
          ],
        ),
      ],
    );
  }

  Widget _nutrition(BuildContext context, LabelReading l) {
    final text = Theme.of(context).textTheme, scheme = Theme.of(context).colorScheme;
    final fields = l.nutritionFields;
    if (fields.isEmpty) {
      return Text('No nutrition values could be read from the photos.', key: const Key('label-nutrition'), style: text.bodyMedium);
    }
    final suspect = <String>{
      for (final c in l.checks.where((c) => c.ok == false))
        if (c.check.startsWith('range_')) c.check.substring(6),
    };
    return Table(
      key: const Key('label-nutrition'),
      columnWidths: const {0: FlexColumnWidth(1.3), 1: FlexColumnWidth(0.9), 2: FlexColumnWidth(1.3)},
      defaultVerticalAlignment: TableCellVerticalAlignment.middle,
      children: [
        for (final f in fields)
          TableRow(
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)))),
            children: [
              _cell(Text(labelFieldName(f))),
              _cell(
                Text(
                  fmtValue(f, l.nutrition[f]),
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontFeatures: const [FontFeature.tabularFigures()],
                    fontWeight: FontWeight.w500,
                    color: suspect.contains(f) ? labelToneColors(context, LabelTone.warn).fg : null,
                  ),
                ),
              ),
              _cell(
                Text(
                  sourcesText(l.sources[f] ?? const []),
                  style: text.bodySmall?.copyWith(color: scheme.outline),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
      ],
    );
  }

  Widget _checks(BuildContext context, LabelReading l) {
    final text = Theme.of(context).textTheme, scheme = Theme.of(context).colorScheme;
    if (l.checks.isEmpty) return Text('No checks could be made.', style: text.bodyMedium);
    return Column(
      key: const Key('label-checks'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final c in l.checks)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  switch (c.ok) {
                    true => Icons.check_circle_outline,
                    false => Icons.flag_outlined,
                    null => Icons.remove_circle_outline,
                  },
                  size: 18,
                  color: switch (c.ok) {
                    true => labelToneColors(context, LabelTone.good).fg,
                    false => labelToneColors(context, LabelTone.warn).fg,
                    null => scheme.outline,
                  },
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(c.title),
                      Text(c.resultText, style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _ingredients(BuildContext context, LabelReading l) {
    final text = Theme.of(context).textTheme;
    final list = l.ingredients.isNotEmpty ? l.ingredients.join(', ') : l.ingredientsRaw;
    return Column(
      key: const Key('label-ingredients'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        list.isEmpty
            ? Text('The ingredient list could not be read.', style: text.bodyMedium)
            : SelectableText(list),
        const SizedBox(height: 8),
        Text('Allergens ("Contains ...")', style: text.labelMedium),
        const SizedBox(height: 4),
        l.allergens.isEmpty
            ? Text('None found on the label.', style: text.bodySmall)
            : Wrap(
                key: const Key('label-allergens'),
                spacing: 6,
                runSpacing: 6,
                children: [for (final a in l.allergens) LabelPill(a, tone: LabelTone.warn)],
              ),
        const SizedBox(height: 8),
        Text('Additives (INS / E numbers)', style: text.labelMedium),
        const SizedBox(height: 4),
        l.additives.isEmpty
            ? Text('None found.', style: text.bodySmall)
            : Wrap(
                key: const Key('label-additives'),
                spacing: 6,
                runSpacing: 6,
                children: [for (final a in l.additives) LabelPill(a)],
              ),
      ],
    );
  }

  Widget _jobs(BuildContext context, LabelResult r) {
    final text = Theme.of(context).textTheme, scheme = Theme.of(context).colorScheme;
    // waiting / running first, then the finished ones newest first (the server lists queue, then history)
    final jobs = [...r.activeJobs, ...r.jobs.where((j) => !j.active).toList().reversed].take(6).toList();
    return Column(
      key: const Key('label-jobs'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final j in jobs)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  switch (j.state) {
                    'queued' => Icons.hourglass_top,
                    'running' => Icons.play_circle_outline,
                    'done' => Icons.check_circle_outline,
                    'failed' => Icons.error_outline,
                    _ => Icons.circle_outlined,
                  },
                  size: 18,
                  color: switch (j.state) {
                    'done' => labelToneColors(context, LabelTone.good).fg,
                    'failed' => scheme.error,
                    _ => scheme.primary,
                  },
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(j.kindLabel),
                      Text(
                        j.stateText,
                        style: text.bodySmall?.copyWith(color: j.failed ? scheme.error : scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                Text(
                  labelTime(j.finishedAt.isNotEmpty ? j.finishedAt : (j.startedAt.isNotEmpty ? j.startedAt : j.createdAt)),
                  style: text.bodySmall,
                ),
              ],
            ),
          ),
      ],
    );
  }
}

Widget _cell(Widget child) => Padding(padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 5), child: child);

String _nutrientName(String k) => switch (k) {
  'kcal' => 'Energy',
  'protein' => 'Protein',
  'carbs' => 'Carbohydrate',
  'fat' => 'Fat',
  'sugars' => 'Sugars',
  'fiber' => 'Fibre',
  'salt' => 'Salt',
  'sat_fat' => 'Saturated fat',
  _ => k,
};

String _cmpValue(String k, double? v) => v == null ? '-' : '${fmtNum(v)} ${k == 'kcal' ? 'kcal' : 'g'}';

// ============================================================ photo tile
class LabelPhotoTile extends StatelessWidget {
  final String title, empty, caption;
  final String? url;
  final Map<String, String> headers;

  /// Draw a checkerboard behind the photo (the cut-out has a transparent background).
  final bool checker;
  final double height;
  const LabelPhotoTile({
    super.key,
    required this.title,
    required this.url,
    required this.headers,
    this.empty = 'No photo',
    this.caption = '',
    this.checker = false,
    this.height = 104,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme, text = Theme.of(context).textTheme;
    final u = url;
    Widget placeholder(String msg) => Container(
      color: scheme.surfaceContainerHighest,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(6),
      child: Text(msg, textAlign: TextAlign.center, style: text.bodySmall?.copyWith(color: scheme.outline)),
    );
    Widget body;
    if (u == null) {
      body = placeholder(empty);
    } else {
      final provider = panelImageProvider(u, headers);
      final img = Image(
        image: ResizeImage.resizeIfNeeded(320, null, provider),
        fit: BoxFit.contain,
        errorBuilder: (_, _, _) => placeholder("Couldn't load this photo."),
        loadingBuilder: (_, child, pr) => pr == null
            ? child
            : const Center(child: SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))),
      );
      body = Tooltip(
        message: 'Click to view full size',
        child: InkWell(
          onTap: () => showLabelPhotoDialog(context, provider: provider, caption: caption, checker: checker),
          child: checker
              ? CustomPaint(painter: CheckerPainter(scheme.surfaceContainerHighest, scheme.surfaceContainerLow), child: img)
              : ColoredBox(color: scheme.surfaceContainerHighest, child: img),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(title, style: text.labelMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
        const SizedBox(height: 4),
        ClipRRect(borderRadius: BorderRadius.circular(8), child: SizedBox(height: height, child: body)),
      ],
    );
  }
}

/// A checkerboard, the usual sign of a transparent background.
class CheckerPainter extends CustomPainter {
  final Color a, b;
  const CheckerPainter(this.a, this.b);
  @override
  void paint(Canvas canvas, Size size) {
    const s = 10.0;
    final pa = Paint()..color = a, pb = Paint()..color = b;
    for (var y = 0; y * s < size.height; y++) {
      for (var x = 0; x * s < size.width; x++) {
        canvas.drawRect(Rect.fromLTWH(x * s, y * s, s, s), (x + y).isEven ? pa : pb);
      }
    }
  }

  @override
  bool shouldRepaint(CheckerPainter old) => old.a != a || old.b != b;
}

Future<void> showLabelPhotoDialog(BuildContext context, {required ImageProvider provider, String caption = '', bool checker = false}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) {
      final size = MediaQuery.sizeOf(ctx);
      final scheme = Theme.of(ctx).colorScheme;
      final img = Image(
        image: provider,
        fit: BoxFit.contain,
        errorBuilder: (_, _, _) => const Padding(
          padding: EdgeInsets.all(24),
          child: Text("Couldn't load this photo. It may have been replaced, or the server is stopped.", textAlign: TextAlign.center),
        ),
      );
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
                    Expanded(child: Text(caption, style: Theme.of(ctx).textTheme.bodySmall)),
                    IconButton(tooltip: 'Close', onPressed: () => Navigator.pop(ctx), icon: const Icon(Icons.close)),
                  ],
                ),
              ),
              Expanded(
                child: InteractiveViewer(
                  maxScale: 6,
                  child: Center(
                    child: checker
                        ? CustomPaint(painter: CheckerPainter(scheme.surfaceContainerHighest, scheme.surfaceContainerLow), child: img)
                        : img,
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

// =============================================================== remote
/// Another server: /control has no product list and no photos, so this view lists the barcodes the label queue
/// knows and lets the person look one up. Everything else is the same panel as on the server's PC.
class RemoteLabelsView extends StatefulWidget {
  final LabelsController labels;
  final String serverLabel;
  const RemoteLabelsView({super.key, required this.labels, this.serverLabel = 'that server'});
  @override
  State<RemoteLabelsView> createState() => _RemoteLabelsViewState();
}

class _RemoteLabelsViewState extends State<RemoteLabelsView> with LabelsPolling {
  final _lookup = TextEditingController();
  String? _lookupError;

  @override
  LabelsController get pollingLabels => widget.labels;
  LabelsController get labels => widget.labels;

  @override
  void dispose() {
    _lookup.dispose();
    super.dispose();
  }

  void _find() {
    final t = _lookup.text.replaceAll(RegExp(r'\s'), '');
    if (!validLabelBarcode(t)) {
      setState(() => _lookupError = 'A barcode is 8 to 14 digits.');
      return;
    }
    setState(() => _lookupError = null);
    unawaited(labels.setFocus(t));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme, text = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: labels,
      builder: (context, _) {
        final s = labels.status;
        final known = [...?s?.knownBarcodes];
        final f = labels.focus;
        if (f != null && !known.contains(f)) known.insert(0, f);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              key: const Key('products-remote'),
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Row(
                children: [
                  Icon(Icons.info_outline, color: scheme.outline),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      "The product list and the photos are only in the panel on the server's own PC. Here you see "
                      'what the server read from the labels, and the job queue.',
                      style: text.bodyMedium,
                    ),
                  ),
                ],
              ),
            ),
            LabelQueueStrip(labels: labels),
            Divider(height: 1, color: scheme.outlineVariant),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: 300,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
                          child: TextField(
                            key: const Key('label-lookup'),
                            controller: _lookup,
                            keyboardType: TextInputType.number,
                            inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9 ]'))],
                            onSubmitted: (_) => _find(),
                            decoration: InputDecoration(
                              isDense: true,
                              border: const OutlineInputBorder(),
                              labelText: 'Look up a barcode',
                              errorText: _lookupError,
                              suffixIcon: IconButton(
                                key: const Key('label-lookup-go'),
                                tooltip: 'Show',
                                icon: const Icon(Icons.arrow_forward),
                                onPressed: _find,
                              ),
                            ),
                          ),
                        ),
                        Expanded(
                          child: known.isEmpty
                              ? Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: Text(
                                    labels.statusLoaded
                                        ? 'No label jobs on ${widget.serverLabel} yet. Type a barcode above to see what '
                                              'the server read for it.'
                                        : 'Loading...',
                                    style: text.bodyMedium,
                                  ),
                                )
                              : ListView(
                                  children: [
                                    for (final bc in known) _barcodeTile(context, bc, s, bc == f),
                                  ],
                                ),
                        ),
                      ],
                    ),
                  ),
                  VerticalDivider(width: 1, color: scheme.outlineVariant),
                  Expanded(
                    child: f == null
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Text(
                                'Choose a barcode on the left to see its label reading.',
                                style: text.bodyLarge,
                                textAlign: TextAlign.center,
                              ),
                            ),
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Padding(
                                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                                child: SelectableText('Barcode $f', style: text.titleLarge),
                              ),
                              Expanded(child: LabelReadingPanel(key: ValueKey('remote-$f'), labels: labels, barcode: f)),
                            ],
                          ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _barcodeTile(BuildContext context, String bc, LabelStatus? s, bool selected) {
    final scheme = Theme.of(context).colorScheme;
    final active = s?.activeFor(bc) ?? const [];
    final lastFailed = s?.recent.where((j) => j.barcode == bc).firstOrNull?.failed ?? false;
    final mismatch = s?.barcodeMismatch.contains(bc) ?? false;
    final sub = [
      if (active.isNotEmpty) active.first.state == 'running' ? 'Running now' : 'Waiting in the queue',
      if (active.isEmpty && lastFailed) 'Last job failed',
      if (mismatch) 'Label shows another barcode',
    ].join(' · ');
    return Material(
      color: selected ? scheme.secondaryContainer : Colors.transparent,
      child: ListTile(
        key: Key('label-barcode-$bc'),
        dense: true,
        leading: Icon(
          active.isNotEmpty
              ? Icons.hourglass_top
              : lastFailed
              ? Icons.error_outline
              : mismatch
              ? Icons.warning_amber_rounded
              : Icons.qr_code_2,
          color: lastFailed && active.isEmpty ? scheme.error : (mismatch ? labelToneColors(context, LabelTone.warn).fg : null),
        ),
        title: Text(bc, style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()])),
        subtitle: sub.isEmpty ? null : Text(sub),
        onTap: () => labels.setFocus(bc),
      ),
    );
  }
}
