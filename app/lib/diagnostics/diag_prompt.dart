/// The plain prompt after an error when 'Send problem reports' is 'Ask each
/// time' (ADDENDUM D2-A): it shows EXACTLY the text that would be sent.
library;

import 'dart:convert';

import 'package:flutter/material.dart';

import 'diag_report.dart';

enum PromptChoice { sendOnce, always, notNow }

const promptTitle = 'Send a problem report?';
const promptIntro =
    'Gym Buddy hit a problem. This is exactly what would go to your own server. '
    'It holds no food, workouts, notes, names, places, photos, barcodes or passwords.';

const monoStyle = TextStyle(fontFamily: 'monospace', fontFamilyFallback: ['Roboto'], fontSize: 11, height: 1.3);

/// Pretty JSON of what the server would receive for [r].
String exactWireText(DiagReport r) => const JsonEncoder.withIndent('  ').convert(r.toWire());

class ReportPromptDialog extends StatelessWidget {
  const ReportPromptDialog({super.key, required this.report});
  final DiagReport report;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      key: const ValueKey('diag-prompt'),
      title: const Text(promptTitle),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(promptIntro),
            const SizedBox(height: 12),
            Flexible(
              child: Container(
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                padding: const EdgeInsets.all(10),
                child: SingleChildScrollView(
                  child: SelectableText(
                    exactWireText(report),
                    key: const ValueKey('diag-prompt-text'),
                    style: monoStyle,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      actionsOverflowButtonSpacing: 4,
      actions: [
        TextButton(
          key: const ValueKey('diag-prompt-not-now'),
          onPressed: () => Navigator.pop(context, PromptChoice.notNow),
          child: const Text('Not now'),
        ),
        TextButton(
          key: const ValueKey('diag-prompt-always'),
          onPressed: () => Navigator.pop(context, PromptChoice.always),
          child: const Text('Always send'),
        ),
        FilledButton(
          key: const ValueKey('diag-prompt-send'),
          onPressed: () => Navigator.pop(context, PromptChoice.sendOnce),
          child: const Text('Send once'),
        ),
      ],
    );
  }
}

Future<PromptChoice> showReportPrompt(BuildContext context, DiagReport r) async =>
    await showDialog<PromptChoice>(
      context: context,
      routeSettings: const RouteSettings(name: 'ReportPrompt'),
      builder: (_) => ReportPromptDialog(report: r),
    ) ??
    PromptChoice.notNow;
