import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/api.dart';
import 'package:gymbuddy_server_gui/controller.dart';
import 'package:gymbuddy_server_gui/main.dart';
import 'package:gymbuddy_server_gui/ui.dart';

import 'fake_api.dart';

const _voice = MediaRef(id: 'v1', kind: 'voice', mime: 'audio/mp4', bytes: 2048, durationS: 42);

FakeAdminApi sampleApi() =>
    FakeAdminApi(
        userList: const [
          UserInfo(id: 'u1', username: 'sri', sessions: 12),
          UserInfo(id: 'u2', username: 'anu', sessions: 3),
        ],
      )
      ..feedbackList = [
        const FeedbackItem(
          userId: 'u1',
          id: 'f1',
          kind: 'bug',
          message: 'Timer froze on the plank',
          status: 'new',
          appVersion: '0.6.0',
          screen: 'Session',
          createdAt: '2026-10-06T10:00:00Z',
          voice: [_voice],
        ),
        const FeedbackItem(
          userId: 'u1',
          id: 'f2',
          kind: 'idea',
          message: 'Add a dark purple theme',
          status: 'new',
          createdAt: '2026-10-05T10:00:00Z',
        ),
        const FeedbackItem(
          userId: 'u1',
          id: 'f3',
          kind: 'other',
          message: 'Thanks!',
          status: 'done',
          createdAt: '2026-10-04T10:00:00Z',
        ),
      ]
      ..purgeData = {
        'u1': {'notes': 4, 'workouts': 9, 'sessions': 2, 'gyms': 1, 'day_marks': 3, 'food': 12},
        'u2': {'notes': 1, 'workouts': 2},
      }
      ..purgeMediaFiles = 5;

ServerController make(FakeAdminApi api) => ServerController(
  api: api,
  paths: const RepoPaths(r'C:\nonexistent\GymBuddy'),
  cliRunner: (exe, args, cwd, env) => throw StateError('should not spawn in tests'),
);

Future<ServerController> pumpUsers(WidgetTester t, FakeAdminApi api, {ThemeMode mode = ThemeMode.light}) async {
  t.view.physicalSize = const Size(1100, 760);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  const paths = RepoPaths(r'C:\Repo\GymBuddy');
  final c = make(api);
  await t.pumpWidget(
    MaterialApp(
      theme: appTheme(Brightness.light),
      darkTheme: appTheme(Brightness.dark),
      themeMode: mode,
      home: ServerHome(controller: c, paths: paths, autoStartPolling: false),
    ),
  );
  await t.runAsync(c.poll);
  await t.pump();
  await t.tap(find.text('Users'));
  await t.pumpAndSettle();
  await t.runAsync(c.poll);
  await t.pump();
  return c;
}

void main() {
  group('models', () {
    test('feedback / purge / media parse leniently', () {
      final f = FeedbackItem.fromJson({
        'user_id': 'u1',
        'username': 'sri',
        'id': 'f1',
        'kind': 'BUG',
        'message': 'x',
        'voice': [
          {'id': 'v1', 'kind': 'voice', 'mime': 'audio/mp4', 'bytes': 10, 'duration_s': 4, 'created_at': ''},
          {'kind': 'voice'}, // no id -> dropped
        ],
        'status': 'weird',
      });
      expect(f.kind, 'bug');
      expect(f.status, 'new');
      expect(f.voice.single.durationS, 4);
      expect(f.voice.single.extension, 'm4a');
      expect(f.withStatus('done').status, 'done');

      final pp = PurgePreview.fromJson({
        'deleted': {'notes': 2, 'workouts': 0},
        'media_files': 3,
      });
      expect(pp.counts['notes'], 2);
      expect(pp.mediaFiles, 3);
      expect(pp.total, 5);
      expect(pp.summary, '2 notes, 3 media files');
      expect(PurgePreview.fromJson({'counts': {'notes': 1}, 'media_files': 0}).total, 1);
      expect(const MediaRef(id: 'p', kind: 'photo', mime: 'image/png').extension, 'png');
      expect(const MediaRef(id: 'v', kind: 'video', mime: 'video/quicktime').extension, 'mov');
      expect(const MediaRef(id: 'x', kind: 'video').extension, 'mp4');

      final s = ServerStatus.fromJson({'feedback_new': 3, 'media_bytes': 1048576});
      expect(s.feedbackNew, 3);
      expect(formatBytes(s.mediaBytes), '1.0 MB');
      expect(formatDuration(const Duration(seconds: 65)), '1:05');
      expect(formatDuration(const Duration(hours: 1, seconds: 9)), '1:00:09');
    });

    test('temp media path stays in the temp folder and is sanitised', () {
      final p = mediaTempPath(r'..\evil', const MediaRef(id: '../x', kind: 'voice'));
      expect(p, contains('gymbuddy_server_gui'));
      expect(p, isNot(contains('..')));
      expect(p, endsWith('.m4a'));
    });
  });

  group('controller', () {
    test('badges count NEW feedback per user and detail loads on select', () async {
      final api = sampleApi();
      final c = make(api)..activeTab = 2;
      await c.poll();
      expect(c.newFeedback, {'u1': 2});
      expect(c.feedbackNewTotal, 2);
      await c.selectUser('u1');
      expect(c.userFeedback.map((f) => f.id), ['f1', 'f2', 'f3']); // newest first
      c.dispose();
    });

    test('status change is optimistic and updates the badge', () async {
      final api = sampleApi();
      final c = make(api)..activeTab = 2;
      await c.poll();
      await c.selectUser('u1');
      final msg = await c.setFeedbackStatus(c.userFeedback.first, 'seen');
      expect(msg, 'Marked as Seen.');
      expect(api.statusCalls, ['u1/f1=seen']);
      expect(c.newFeedback['u1'], 1);
      expect(c.feedbackNewTotal, 1);
      c.dispose();
    });

    test('failed status change reverts', () async {
      final api = sampleApi()..failStatusChange = true;
      final c = make(api)..activeTab = 2;
      await c.poll();
      await c.selectUser('u1');
      await expectLater(c.setFeedbackStatus(c.userFeedback.first, 'done'), throwsA(isA<ApiException>()));
      expect(c.userFeedback.first.status, 'new');
      expect(c.newFeedback['u1'], 2);
      c.dispose();
    });

    test('older server without feedback: no crash, plain message, no global error', () async {
      final api = sampleApi()..feedbackMissing = true;
      final c = make(api)..activeTab = 2;
      await c.poll();
      expect(c.error, isNull);
      expect(c.newFeedback, isEmpty);
      await c.selectUser('u1');
      expect(c.feedbackError, contains("doesn't support that feature yet"));
      c.dispose();
    });
  });

  group('Users tab UI', () {
    testWidgets('master-detail with red badges, feedback cards and status dropdown', (t) async {
      final api = sampleApi();
      final c = await pumpUsers(t, api);
      expect(find.text('Pick a person on the left'), findsOneWidget);
      // red badge on the tab label and on the user
      final tabBadge = t.widget<Badge>(find.byKey(const Key('users-tab-badge')));
      expect(tabBadge.isLabelVisible, isTrue);
      final userBadge = t.widget<Badge>(find.byKey(const Key('badge-u1')));
      expect(userBadge.isLabelVisible, isTrue);
      expect(find.descendant(of: find.byKey(const Key('badge-u1')), matching: find.text('2')), findsOneWidget);
      expect(t.widget<Badge>(find.byKey(const Key('badge-u2'))).isLabelVisible, isFalse);

      // master on the left, detail on the right
      await t.tap(find.byKey(const Key('user-u1')));
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pumpAndSettle();
      expect(
        t.getRect(find.byKey(const Key('user-u1'))).right,
        lessThan(t.getRect(find.text('Timer froze on the plank')).left),
      );
      expect(find.text('Add a dark purple theme'), findsOneWidget);
      expect(find.text('App 0.6.0 · sent from the Session screen'), findsOneWidget);
      expect(find.byKey(const Key('play-v1')), findsOneWidget);
      expect(find.text('0:00 / 0:42'), findsOneWidget);
      expect(find.text('Reset password'), findsOneWidget); // actions kept

      // filter
      await t.tap(find.text('Done (1)'));
      await t.pumpAndSettle();
      expect(find.text('Thanks!'), findsOneWidget);
      expect(find.text('Add a dark purple theme'), findsNothing);
      await t.tap(find.text('All (3)'));
      await t.pumpAndSettle();

      // status dropdown -> admin API
      await t.ensureVisible(find.byKey(const Key('status-f2')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('status-f2')));
      await t.pumpAndSettle();
      await t.tap(find.text('Done').last);
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pumpAndSettle();
      expect(api.statusCalls, ['u1/f2=done']);
      expect(c.newFeedback['u1'], 1);
      expect(find.text('Marked as Done.'), findsOneWidget);
    });

    testWidgets('empty and error states are plain language', (t) async {
      final api = sampleApi()
        ..feedbackList = [];
      final c = await pumpUsers(t, api);
      await t.runAsync(() => c.selectUser('u2'));
      await t.pumpAndSettle();
      expect(find.text('No feedback from anu yet'), findsOneWidget);

      api.feedbackMissing = true;
      await t.runAsync(c.refreshDetail);
      await t.pumpAndSettle();
      expect(find.text("Couldn't load feedback"), findsOneWidget);
      expect(find.textContaining("doesn't support that feature yet"), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
    });

    testWidgets('dark mode renders the detail without errors', (t) async {
      final c = await pumpUsers(t, sampleApi(), mode: ThemeMode.dark);
      await t.runAsync(() => c.selectUser('u1'));
      await t.pumpAndSettle();
      expect(Theme.of(t.element(find.text('Timer froze on the plank'))).brightness, Brightness.dark);
      expect(find.byKey(const Key('danger-section')), findsOneWidget);
    });

    testWidgets('fits the 900x600 minimum window', (t) async {
      final c = await pumpUsers(t, sampleApi());
      t.view.physicalSize = const Size(900, 600);
      await t.runAsync(() => c.selectUser('u1'));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('purge-user-open')), findsOneWidget); // layout overflow would fail the test
    });

    testWidgets('no Check-ins pane any more', (t) async {
      final c = await pumpUsers(t, sampleApi());
      await t.runAsync(() => c.selectUser('u1'));
      await t.pumpAndSettle();
      expect(find.text('Check-ins'), findsNothing);
      expect(find.byKey(const Key('feedback-subtab')), findsOneWidget);
    });

    testWidgets('per-user purge: preview counts, DELETE required, result shown', (t) async {
      final api = sampleApi();
      final c = await pumpUsers(t, api);
      await t.runAsync(() => c.selectUser('u1'));
      await t.pumpAndSettle();
      expect(find.text('Delete synced data (keeps feedback)'), findsOneWidget);
      await t.tap(find.byKey(const Key('purge-user-open')));
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('purge-dialog')), findsOneWidget);
      expect(find.text('  Notes: 4'), findsOneWidget);
      expect(find.text('  Workouts: 9'), findsOneWidget);
      expect(find.text('  Sessions: 2'), findsOneWidget);
      expect(find.text('  Gyms: 1'), findsOneWidget);
      expect(find.text('  Day marks: 3'), findsOneWidget);
      expect(find.text('  Food entries: 12'), findsOneWidget);
      expect(find.text('  Media files: 5'), findsOneWidget);
      FilledButton confirm() => t.widget<FilledButton>(find.byKey(const Key('purge-confirm')));
      expect(confirm().onPressed, isNull);
      await t.enterText(find.byKey(const Key('purge-confirm-field')), 'delete');
      await t.pump();
      expect(confirm().onPressed, isNull); // case sensitive
      expect(api.purgeCalls, isEmpty);
      await t.enterText(find.byKey(const Key('purge-confirm-field')), 'DELETE');
      await t.pump();
      expect(confirm().onPressed, isNotNull);
      await t.tap(find.byKey(const Key('purge-confirm')));
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pumpAndSettle();
      expect(api.purgeCalls, ['u1']);
      expect(find.byKey(const Key('purge-result')), findsOneWidget);
      expect(find.textContaining('Deleted for sri: 4 notes, 9 workouts'), findsOneWidget);
      expect(api.purgeData.containsKey('u2'), isTrue);
      expect(api.feedbackList, hasLength(3)); // feedback kept
    });

    testWidgets('purge for all users, cancel does nothing', (t) async {
      final api = sampleApi();
      await pumpUsers(t, api);
      await t.tap(find.byKey(const Key('purge-all-open')));
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pumpAndSettle();
      expect(find.text('Delete synced data for all users?'), findsOneWidget);
      expect(find.text('  Notes: 5'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(api.purgeCalls, isEmpty);

      await t.tap(find.byKey(const Key('purge-all-open')));
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('purge-confirm-field')), 'DELETE');
      await t.pump();
      await t.tap(find.byKey(const Key('purge-confirm')));
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pumpAndSettle();
      expect(api.purgeCalls, ['all']);
      expect(api.purgeData, isEmpty);
    });

    testWidgets('purge: nothing to delete and error states are plain language', (t) async {
      final api = sampleApi()
        ..purgeData = {}
        ..purgeMediaFiles = 0;
      await pumpUsers(t, api);
      await t.tap(find.byKey(const Key('purge-all-open')));
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('purge-empty')), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();

      api.feedbackMissing = true; // older server: preview endpoint missing
      await t.tap(find.byKey(const Key('purge-all-open')));
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pumpAndSettle();
      expect(find.text("Couldn't check what would be deleted"), findsOneWidget);
      expect(find.textContaining("doesn't support that feature yet"), findsOneWidget);
      await t.tap(find.text('OK'));
      await t.pumpAndSettle();

      api
        ..feedbackMissing = false
        ..purgeFails = true;
      await t.tap(find.byKey(const Key('purge-all-open')));
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('purge-confirm-field')), 'DELETE');
      await t.pump();
      await t.tap(find.byKey(const Key('purge-confirm')));
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pumpAndSettle();
      expect(find.text('Nothing was deleted'), findsOneWidget);
      expect(api.purgeCalls, isEmpty);
    });
  });
}
