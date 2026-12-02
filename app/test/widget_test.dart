import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/api.dart';
import 'package:gymbuddy/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('No stored session -> login page', (tester) async {
    SharedPreferences.setMockInitialValues({'server_url': 'http://10.0.0.2:8000'});
    await tester.pumpWidget(const GymBuddyApp());
    await tester.pumpAndSettle();
    expect(find.text('Login'), findsOneWidget);
    expect(find.text('Create account'), findsOneWidget);
    expect(find.text('Connected to 10.0.0.2:8000'), findsOneWidget);
    expect(find.text('Change'), findsOneWidget);
    expect(find.text('Enter address manually'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Continue with Google (coming soon)'),
      100,
      scrollable: find.byType(Scrollable).first,
    );
    final google = find.widgetWithText(OutlinedButton, 'Continue with Google (coming soon)');
    expect(tester.widget<OutlinedButton>(google).onPressed, isNull);
  });

  testWidgets('Stored session -> four tabs, Pick a session in the bottom half, More menu', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'current_user': '{"id":"7","username":"sam"}'});
    await tester.pumpWidget(const GymBuddyApp());
    await tester.pumpAndSettle();
    expect(find.byType(Drawer), findsNothing);
    expect(find.byType(NavigationBar), findsOneWidget);
    for (final t in ['Timeline', 'Progress', 'Diet', 'More']) {
      expect(
        find.descendant(of: find.byType(NavigationBar), matching: find.text(t)),
        findsOneWidget,
      );
    }
    for (final t in ['Routines', 'History', 'Today']) {
      expect(find.descendant(of: find.byType(NavigationBar), matching: find.text(t)), findsNothing);
    }
    // Primary action lives in the bottom half of the screen.
    final start = find.text('Pick a session');
    expect(start, findsOneWidget);
    final screen = tester.view.physicalSize / tester.view.devicePixelRatio;
    expect(tester.getCenter(start).dy, greaterThan(screen.height / 2));
    // Nothing important in the top app bar.
    expect(
      find.descendant(of: find.byType(AppBar), matching: find.byType(IconButton)),
      findsNothing,
    );

    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
    expect(find.text('sam'), findsOneWidget);
    for (final t in ['Sessions', 'Locations', 'Machines', 'Notes', 'Feedback', 'Settings']) {
      expect(find.text(t), findsOneWidget);
    }
    expect(find.text('Session history'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('Logout'),
      100,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.byIcon(Icons.nfc), findsOneWidget);
    expect(find.text('Activity / GPS'), findsOneWidget);
    expect(find.text('Check for update'), findsOneWidget); // below Locations + Machines now

    await tester.tap(find.text('Diet'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('diet-summary')), findsOneWidget);
    expect(find.text('Nothing logged for this day'), findsOneWidget);
    final add = find.byKey(const ValueKey('diet-add'));
    expect(tester.getCenter(add).dy, greaterThan(screen.height / 2)); // thumb zone

    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sessions'));
    await tester.pumpAndSettle();
    expect(find.text('New session'), findsOneWidget); // the sessions library
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Timeline'));
    await tester.pumpAndSettle();
    expect(find.text('Pick a session'), findsOneWidget);
  });

  test('normalizeUrl', () {
    expect(normalizeUrl(' 192.168.1.5:8000/ '), 'http://192.168.1.5:8000');
    expect(normalizeUrl('https://x/'), 'https://x');
  });
}
