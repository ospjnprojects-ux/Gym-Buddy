// Google Play account deletion: Settings > Privacy and backup > 'Delete my
// account' (server account: password + typed DELETE, then this phone is
// erased) and 'Delete all data on this phone' (the phone-only profile).
// Fake test values only.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/account_delete.dart';
import 'package:gymbuddy/api.dart';
import 'package:gymbuddy/auth.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'today_fakes.dart' show goldenTheme;
import 'today_golden_test.dart' show loadRealFonts;

const _pw = 'not-a-real-pw-1';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String? signedOutReason;
  var signedOutCalls = 0;

  setUp(() {
    SharedPreferences.setMockInitialValues({'server_url': 'http://gym.test'});
    signedOutReason = null;
    signedOutCalls = 0;
    Session.onSignedOut = (r) {
      signedOutCalls++;
      signedOutReason = r;
    };
    Session.user = const AppUser('0123456789abcdef0123456789abcdef', 'user.example');
    Session.token = 'tok';
  });
  tearDown(() {
    Session.onSignedOut = null;
    Session.user = null;
    Session.token = null;
  });

  void tall(WidgetTester t) {
    t.view.physicalSize = const Size(1080, 5000);
    t.view.devicePixelRatio = 2.625;
    addTearDown(t.view.reset);
  }

  Widget app(Widget home) => MaterialApp(home: home);

  Future<void> fill(WidgetTester t, {String word = 'DELETE', String? password = _pw}) async {
    await t.enterText(find.byKey(const ValueKey('delete-word')), word);
    if (password != null) await t.enterText(find.byKey(const ValueKey('delete-password')), password);
    await t.pump();
  }

  /// Lets the real platform-channel round trips of the sign-out finish.
  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 5; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await t.pump();
    }
  }

  FilledButton button(WidgetTester t) => t.widget<FilledButton>(find.byKey(const ValueKey('delete-confirm')));

  group('Settings entry', () {
    testWidgets('server account: Delete my account; opens the screen', (t) async {
      tall(t);
      await t.pumpWidget(app(const Scaffold(body: DeleteAccountEntry())));
      expect(find.text('Delete my account'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('settings-delete-account')));
      await t.pumpAndSettle();
      expect(find.byType(DeleteAccountScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('delete-password')), findsOneWidget);
    });

    testWidgets('phone-only profile: Delete all data on this phone', (t) async {
      tall(t);
      Session.user = const AppUser('${localProfilePrefix}00112233', 'me');
      await t.pumpWidget(app(const Scaffold(body: DeleteAccountEntry())));
      expect(find.text('Delete all data on this phone'), findsOneWidget);
      expect(find.text('Delete my account'), findsNothing);
    });
  });

  group('server account', () {
    testWidgets('explains what is erased and what is not', (t) async {
      tall(t);
      await t.pumpWidget(app(const DeleteAccountScreen(localOnly: false)));
      expect(find.text('Deleted from your server'), findsOneWidget);
      expect(find.text('Erased on this phone'), findsOneWidget);
      expect(find.text('Not deleted'), findsOneWidget);
      expect(find.textContaining('encrypted backup'), findsWidgets);
      expect(find.textContaining('stored without your name'), findsOneWidget);
    });

    testWidgets('needs the typed word and the password, then deletes, erases and signs out', (t) async {
      tall(t);
      final calls = <String>[];
      var erased = 0;
      await t.pumpWidget(app(DeleteAccountScreen(
        localOnly: false,
        deleteOnServer: (pw) async {
          calls.add(pw);
          return const AccountDeleteResult(rows: 12, files: 2, backupsCleaned: 1);
        },
        erase: () async {
          erased++;
          return EraseOutcome.erased;
        },
      )));
      expect(button(t).onPressed, isNull);
      await fill(t, word: 'DELET');
      expect(button(t).onPressed, isNull, reason: 'word not complete');
      await fill(t, word: 'DELETE', password: '');
      expect(button(t).onPressed, isNull, reason: 'password missing');
      await fill(t);
      expect(button(t).onPressed, isNotNull);
      await t.tap(find.byKey(const ValueKey('delete-confirm')));
      await t.pumpAndSettle();
      await settle(t);
      expect(calls, [_pw]);
      expect(erased, 1);
      expect(signedOutCalls, 1);
      expect(signedOutReason, 'Your account was deleted and this phone was erased.');
      expect(Session.user, isNull);
      expect(Session.token, isNull);
    });

    testWidgets('shows progress while the server works', (t) async {
      tall(t);
      final server = Completer<AccountDeleteResult>();
      await t.pumpWidget(app(DeleteAccountScreen(
        localOnly: false,
        deleteOnServer: (pw) => server.future,
        erase: () async => EraseOutcome.closing,
      )));
      await fill(t);
      await t.tap(find.byKey(const ValueKey('delete-confirm')));
      await t.pump();
      expect(find.byKey(const ValueKey('delete-progress')), findsOneWidget);
      expect(find.text('Deleting your account on the server...'), findsOneWidget);
      expect(button(t).onPressed, isNull, reason: 'no second tap while busy');
      server.complete(const AccountDeleteResult());
      await t.pump();
      await t.pump();
      expect(find.textContaining('Gym Buddy closes now'), findsOneWidget);
      expect(signedOutCalls, 0, reason: 'Android closes the app itself');
    });

    testWidgets('wrong password: clear message, nothing erased, can try again', (t) async {
      tall(t);
      var erased = 0;
      await t.pumpWidget(app(DeleteAccountScreen(
        localOnly: false,
        deleteOnServer: (pw) async => throw deleteAccountFailure(403, '{"error":"wrong_password"}'),
        erase: () async {
          erased++;
          return EraseOutcome.erased;
        },
      )));
      await fill(t);
      await t.tap(find.byKey(const ValueKey('delete-confirm')));
      await t.pumpAndSettle();
      expect(find.text('That password is not correct. Nothing was deleted.'), findsOneWidget);
      expect(erased, 0);
      expect(signedOutCalls, 0);
      expect(button(t).onPressed, isNotNull);
      expect(find.byKey(const ValueKey('delete-erase-anyway')), findsNothing);
    });

    testWidgets('server says 401 (already gone or signed out): offers to erase this phone anyway', (t) async {
      tall(t);
      var erased = 0;
      await t.pumpWidget(app(DeleteAccountScreen(
        localOnly: false,
        deleteOnServer: (pw) async => throw deleteAccountFailure(401, '{"detail":"missing or invalid token"}'),
        erase: () async {
          erased++;
          return EraseOutcome.erased;
        },
      )));
      await fill(t);
      await t.tap(find.byKey(const ValueKey('delete-confirm')));
      await t.pumpAndSettle();
      expect(find.textContaining('already deleted'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('delete-erase-anyway')));
      await t.pumpAndSettle();
      await settle(t);
      expect(erased, 1);
      expect(signedOutReason, 'This phone was erased.');
    });

    testWidgets('offline and rate limit are explained', (t) async {
      tall(t);
      for (final (err, text) in [
        (const SocketException('down') as Object, 'Could not reach your server'),
        (deleteAccountFailure(429, '{"error":"rate_limited"}') as Object, 'Too many tries'),
        (deleteAccountFailure(404, '{"detail":"Not Found"}') as Object, 'too old'),
      ]) {
        await t.pumpWidget(app(DeleteAccountScreen(localOnly: false, deleteOnServer: (pw) async => throw err,
            erase: () async => EraseOutcome.erased)));
        await fill(t);
        await t.tap(find.byKey(const ValueKey('delete-confirm')));
        await t.pumpAndSettle();
        expect(find.textContaining(text), findsOneWidget, reason: text);
        await t.pumpWidget(const SizedBox());
      }
      expect(signedOutCalls, 0);
    });

    testWidgets('a partly failed erase says how to finish it', (t) async {
      tall(t);
      await t.pumpWidget(app(DeleteAccountScreen(localOnly: false, deleteOnServer: (pw) async => const AccountDeleteResult(),
          erase: () async => EraseOutcome.partly)));
      await fill(t);
      await t.tap(find.byKey(const ValueKey('delete-confirm')));
      await t.pumpAndSettle();
      await settle(t);
      expect(signedOutReason, contains('Clear storage'));
    });
  });

  group('phone-only profile', () {
    testWidgets('no password, never calls a server, erases this phone', (t) async {
      tall(t);
      var server = 0, erased = 0;
      await t.pumpWidget(app(DeleteAccountScreen(
        localOnly: true,
        deleteOnServer: (pw) async {
          server++;
          return const AccountDeleteResult();
        },
        erase: () async {
          erased++;
          return EraseOutcome.erased;
        },
      )));
      expect(find.text('Delete all data on this phone'), findsWidgets);
      expect(find.byKey(const ValueKey('delete-password')), findsNothing);
      expect(find.textContaining('there is no account anywhere'), findsOneWidget);
      await fill(t, word: 'delete', password: null); // any case
      await t.tap(find.byKey(const ValueKey('delete-confirm')));
      await t.pumpAndSettle();
      await settle(t);
      expect(server, 0);
      expect(erased, 1);
      expect(signedOutReason, 'This phone was erased.');
    });
  });

  group('Api.deleteAccount', () {
    test('POST /api/me/delete-account with Bearer, password and DELETE; counts', () async {
      late http.Request req;
      final client = MockClient((r) async {
        req = r;
        return http.Response(
          jsonEncode({
            'ok': true,
            'deleted': {'notes': 3, 'account': 1},
            'files': {'media': 1, 'vault': 2},
            'backups': {'checked': 2, 'cleaned': 2, 'failed': 0},
          }),
          200,
        );
      });
      final res = await http.runWithClient(() => Api.deleteAccount(_pw), () => client);
      expect((req.method, req.url.path), ('POST', '/api/me/delete-account'));
      expect(req.headers['Authorization'], 'Bearer tok');
      expect(jsonDecode(req.body), {'password': _pw, 'confirm': 'DELETE'});
      expect((res.rows, res.files, res.backupsCleaned, res.backupsFailed), (4, 3, 2, 0));
    });

    test('403 -> wrong_password; 401 -> gone and the session is NOT ended by the call', () async {
      for (final (status, body, code) in [
        (403, '{"error":"wrong_password"}', 'wrong_password'),
        (401, '{"detail":"missing or invalid token"}', 'gone'),
        (429, '{"error":"rate_limited"}', 'rate_limited'),
      ]) {
        final client = MockClient((r) async => http.Response(body, status));
        await expectLater(
          http.runWithClient(() => Api.deleteAccount(_pw), () => client),
          throwsA(isA<ApiError>().having((e) => e.code, 'code', code)),
        );
      }
      expect(Session.token, 'tok');
      expect(signedOutCalls, 0);
    });

    test('no token (offline sign-in) -> asks to sign in online first, sends nothing', () async {
      Session.token = null;
      var calls = 0;
      final client = MockClient((r) async {
        calls++;
        return http.Response('{}', 200);
      });
      await expectLater(
        http.runWithClient(() => Api.deleteAccount(_pw), () => client),
        throwsA(isA<ApiError>().having((e) => e.code, 'code', 'no_token')),
      );
      expect(calls, 0);
    });
  });

  group('goldens', () {
    setUpAll(loadRealFonts);
    for (final (local, b) in [(false, Brightness.light), (true, Brightness.dark)]) {
      testWidgets('delete screen (${local ? 'phone only' : 'server'}, ${b.name})', (t) async {
        t.view.physicalSize = const Size(1080, 2340);
        t.view.devicePixelRatio = 2.625;
        addTearDown(t.view.reset);
        await t.pumpWidget(MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: goldenTheme(b),
          home: DeleteAccountScreen(localOnly: local),
        ));
        await t.enterText(find.byKey(const ValueKey('delete-word')), 'DELETE');
        await t.pumpAndSettle();
        await expectLater(find.byType(MaterialApp),
            matchesGoldenFile('goldens/account_delete_${local ? 'local' : 'server'}_${b.name}.png'));
      });
    }
  });

  group('LocalWipe', () {
    tearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(LocalWipe.channel, null));

    test('Android: asks the system to clear the app data', () async {
      final seen = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(LocalWipe.channel, (c) async {
        seen.add(c.method);
        return true;
      });
      expect(await LocalWipe.eraseThisPhone(), EraseOutcome.closing);
      expect(seen, ['clearAppData']);
    });

    test('without the system call the app erases its settings itself', () async {
      SharedPreferences.setMockInitialValues({'server_url': 'http://gym.test', 'current_user': '{}'});
      final out = await LocalWipe.eraseThisPhone(); // no handler: MissingPluginException -> in-app erase
      expect(out, isNot(EraseOutcome.closing));
      expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
    });

    test('a refused system call falls back to the in-app erase', () async {
      SharedPreferences.setMockInitialValues({'x': 1});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          LocalWipe.channel, (c) async => throw PlatformException(code: 'account'));
      expect(await LocalWipe.eraseThisPhone(), isNot(EraseOutcome.closing));
      expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
    });
  });
}
