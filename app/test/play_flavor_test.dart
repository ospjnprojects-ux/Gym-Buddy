// Google Play build ('play' flavor): no self-update path, no update UI, and a
// phone-only profile so the app works without any server. The sideload build
// (no flavor / 'sideload') must behave exactly as before.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/api.dart';
import 'package:gymbuddy/auth.dart';
import 'package:gymbuddy/auto_update/auto_update.dart';
import 'package:gymbuddy/auto_update/auto_update_policy.dart';
import 'package:gymbuddy/db.dart';
import 'package:gymbuddy/distribution.dart';
import 'package:gymbuddy/login_screen.dart';
import 'package:gymbuddy/qr_connect.dart' show QrConnect;
import 'package:gymbuddy/updater.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => Distribution.flavorOverride = null);

  test('no flavor and sideload keep self-updates; play turns them off', () {
    Distribution.flavorOverride = null;
    expect(Distribution.selfUpdate, isTrue, reason: 'tests / flutter run without a flavor');
    Distribution.flavorOverride = 'sideload';
    expect(Distribution.isPlay, isFalse);
    expect(Distribution.selfUpdate, isTrue);
    Distribution.flavorOverride = 'play';
    expect(Distribution.isPlay, isTrue);
    expect(Distribution.selfUpdate, isFalse);
  });

  test('play: AutoUpdate never checks, downloads or installs', () async {
    Distribution.flavorOverride = 'play';
    var checks = 0;
    final a = AutoUpdate(
      check: () async {
        checks++;
        return null;
      },
      hasServer: () async => true,
      installedBuild: () async => 1,
    );
    expect(await a.run(UpdateTrigger.appStart), UpdateSkip.off);
    expect(await a.run(UpdateTrigger.periodic), UpdateSkip.off);
    await a.observeServer({'latest_build': 999, 'min_build': 1});
    await a.load();
    expect(a.enabled.value, isFalse);
    expect(await a.takeNotesAfterUpdate(), isNull);
    expect(checks, 0);
  });

  test('play: the APK downloader and installer refuse', () async {
    Distribution.flavorOverride = 'play';
    const u = UpdateInfo('9.9.9', 999, '/download/gymbuddy.apk', 'ab', 1, '');
    await expectLater(Updater.download(u, (_, _) {}), throwsA(isA<Exception>()));
  });

  test('phone-only profile: stable id, stays signed in without a server', () async {
    await databaseFactory.deleteDatabase('${await getDatabasesPath()}/gymbuddy.db');
    final status = await Session.startLocal();
    expect(status, contains('this phone only'));
    final id = Session.user!.id;
    expect(id, startsWith(localProfilePrefix));
    expect(Session.localOnly, isTrue);
    expect(Session.offline, isTrue);
    expect(Session.token, isNull);
    expect(Scope.uid, id);

    // A server call fails plainly and does NOT sign the profile out.
    var signedOut = false;
    final old = Session.onSignedOut;
    Session.onSignedOut = (_) => signedOut = true;
    addTearDown(() => Session.onSignedOut = old);
    await expectLater(Api.purgeMyData(), throwsA(isA<Object>()));
    expect(signedOut, isFalse);
    expect(Session.user?.id, id);

    // Restored at the next start; the same profile comes back after logout.
    Session.user = null;
    expect(await Session.restore(), isTrue);
    expect(Session.user!.id, id);
    expect(Session.localOnly, isTrue);
    await Session.logout();
    expect(Session.user, isNull);
    await Session.startLocal();
    expect(Session.user!.id, id);
  });

  testWidgets('login: play shows "Use without a server", sideload does not', (tester) async {
    tester.view.physicalSize = const Size(1080, 4000);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    QrConnect.autoScanned = true; // no camera scanner in a test

    Distribution.flavorOverride = 'sideload';
    await tester.pumpWidget(MaterialApp(home: LoginScreen(onSignedIn: (_) {})));
    await tester.pump();
    expect(find.byKey(const ValueKey('use-local')), findsNothing);
    expect(find.text('Continue with Google (coming soon)'), findsOneWidget);

    Distribution.flavorOverride = 'play';
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(MaterialApp(home: LoginScreen(onSignedIn: (_) {})));
    await tester.pump();
    expect(find.byKey(const ValueKey('use-local')), findsOneWidget);
    expect(find.text('Continue with Google (coming soon)'), findsNothing);
  });
}
