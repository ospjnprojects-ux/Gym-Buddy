/// Loads the motivation message bank from the app bundle once per isolate
/// (the live app and the headless reminder tick each read it).
library;

import 'package:flutter/services.dart' show rootBundle;

import 'motivation.dart';

const motivationAsset = 'assets/reminders/messages.json';

Future<MessageBank>? _loading;

/// The app's bank ([MessageBank.loaded]); null when the asset cannot be
/// read (the motivation notifications then simply do not appear).
Future<MessageBank?> ensureMessageBank() async {
  final have = MessageBank.loaded;
  if (have != null) return have;
  try {
    final bank = await (_loading ??= rootBundle.loadString(motivationAsset).then(MessageBank.parse));
    MessageBank.loaded = bank;
    return bank;
  } catch (_) {
    _loading = null;
    return null;
  }
}

/// Tests: forget the cached load as well.
void resetMessageBankForTests() {
  _loading = null;
  MessageBank.resetForTests();
}
