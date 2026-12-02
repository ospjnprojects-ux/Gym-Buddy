import 'dart:async';
import 'dart:io';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'test_support.dart';

/// Runs before every test file. Test files run in parallel isolates and many of
/// them touch the app's default database (`<databasesPath>/gymbuddy.db`); with a
/// shared path they delete and lock each other's files, which made random tests
/// fail only in full runs. Give each test file its own private databases folder.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  sqfliteFfiInit();
  // Only the path is configured here; the global `databaseFactory` is left alone
  // (files that need a DB assign databaseFactoryFfi themselves) so widget tests
  // without a DB still fail fast instead of hanging in fake-async on real I/O.
  final dir = Directory.systemTemp.createTempSync('gb_test_dbs_');
  await databaseFactoryFfi.setDatabasesPath(dir.path);
  installGlobalTestIsolation(); // reset app-wide state around every test
  try {
    await testMain();
  } finally {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  }
}
