// 0.11.0 (ADDENDUM V) Android native bridge: the MethodChannel wrappers in
// lib/native/ against a mocked platform side, and the Fakes used by UI tests.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/native/native.dart';

const _widgets = MethodChannel('gymbuddy/widgets');
const _notifications = MethodChannel('gymbuddy/notifications');
const _scheduler = MethodChannel('gymbuddy/scheduler');
const _presence = MethodChannel('gymbuddy/presence');

TestDefaultBinaryMessenger get _messenger => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

/// Records outgoing calls of [channel] and answers them with [answer].
List<MethodCall> _mock(MethodChannel channel, Object? Function(MethodCall call) answer) {
  final calls = <MethodCall>[];
  _messenger.setMockMethodCallHandler(channel, (call) async {
    calls.add(call);
    final r = answer(call);
    if (r is PlatformException) throw r;
    return r;
  });
  return calls;
}

/// Simulates Kotlin invoking [method] on [channel]; returns Dart's decoded reply.
Future<Object?> _fromNative(MethodChannel channel, String method, [Object? args]) async {
  final reply = Completer<ByteData?>();
  await _messenger.handlePlatformMessage(
    channel.name,
    const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
    reply.complete,
  );
  final data = await reply.future;
  return data == null ? null : const StandardMethodCodec().decodeEnvelope(data);
}

/// Polls (no fixed sleeps) until [done] holds.
Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await pumpEventQueue();
  }
  expect(done(), isTrue, reason: 'condition not reached');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    for (final ch in [_widgets, _notifications, _scheduler, _presence]) {
      _messenger.setMockMethodCallHandler(ch, null);
      ch.setMethodCallHandler(null);
    }
  });

  group('widgets', () {
    test('updateSnapshot sends the snapshot as a JSON string', () async {
      final calls = _mock(_widgets, (_) => null);
      await PlatformNativeWidgets().updateSnapshot({
        'streakDays': 9,
        'week': [
          {'state': 'workout', 'color': '#7C6CFF'},
        ],
        'next': {'title': 'Push day', 'atMs': 1760202000000},
      });
      expect(calls.single.method, 'updateSnapshot');
      final decoded = jsonDecode(calls.single.arguments as String) as Map<String, dynamic>;
      expect(decoded['streakDays'], 9);
      expect((decoded['next'] as Map)['title'], 'Push day');
    });

    test('installed counts and pin requests', () async {
      final calls = _mock(_widgets, (c) => c.method == 'installed' ? {'streak': 1, 'week': 0, 'next': 2} : true);
      final w = PlatformNativeWidgets();
      final counts = await w.installed();
      expect([counts.streak, counts.week, counts.next, counts.total], [1, 0, 2, 3]);
      expect(await w.requestPin(WidgetKind.week), isTrue);
      expect(calls.last.arguments, 'week');
    });

    test('without the native side (desktop / tests) calls are harmless', () async {
      final w = PlatformNativeWidgets(channel: const MethodChannel('gymbuddy/widgets_missing'));
      await w.updateSnapshot({'streakDays': 1});
      expect((await w.installed()).total, 0);
      expect(await w.requestPin(WidgetKind.streak), isFalse);
    });
  });

  group('notifications', () {
    test('show sends the spec map; permission states parse', () async {
      final calls = _mock(_notifications, (c) {
        switch (c.method) {
          case 'show':
            return true;
          case 'permissionStatus':
            return 'blocked';
          case 'requestPermission':
            return 'granted';
        }
        return null;
      });
      final n = PlatformNativeNotifications();
      final ok = await n.show(
        const NotificationSpec(
          id: 12,
          title: 'Time to go',
          body: 'Leave by 18:38',
          buttons: [NotificationButton.start, NotificationButton.snooze, NotificationButton.skip],
          route: NotificationRoute.start,
          key: 'go:2026-10-11',
        ),
      );
      expect(ok, isTrue);
      final args = calls.single.arguments as Map;
      expect(args['id'], 12);
      expect(args['channel'], 'reminders');
      expect(args['actions'], ['start', 'snooze', 'skip']);
      expect(args['route'], 'start');
      expect(args['key'], 'go:2026-10-11');
      expect(await n.permissionStatus(), NativePermission.blocked);
      expect(await n.requestPermission(), NativePermission.granted);
    });

    test('measurement spec uses its channel and check-in route', () {
      final m = const NotificationSpec(
        id: 3,
        title: 'Weigh-in',
        body: 'Step on the scale',
        channel: NotificationChannelId.measurements,
        route: NotificationRoute.checkinWeight,
      ).toMap();
      expect(m['channel'], 'measurements');
      expect(m['route'], 'checkin_weight');
      expect(m['actions'], isEmpty);
    });

    test('cold-start actions are drained once and parsed', () async {
      var queue = <Map<String, Object?>>[
        {'origin': 'notification', 'action': 'skip', 'id': 12, 'key': 'go', 'atMs': 1760202000000},
        {'origin': 'widget', 'action': 'tap', 'route': 'start'},
      ];
      _mock(_notifications, (c) {
        final out = queue;
        queue = [];
        return out;
      });
      final n = PlatformNativeNotifications();
      final first = await n.takePendingActions();
      expect(first, hasLength(2));
      expect(first[0].isSkip, isTrue);
      expect(first[0].id, 12);
      expect(first[0].at, DateTime.fromMillisecondsSinceEpoch(1760202000000));
      expect(first[1].origin, 'widget');
      expect(first[1].route, NotificationRoute.start);
      expect(first[1].isStart, isTrue);
      expect(await n.takePendingActions(), isEmpty);
    });

    test('actions stream drains on listen and on every native poke', () async {
      final queue = <Map<String, Object?>>[
        {'origin': 'notification', 'action': 'start', 'route': 'start'},
      ];
      _mock(_notifications, (c) {
        final out = List.of(queue);
        queue.clear();
        return out;
      });
      final n = PlatformNativeNotifications();
      final got = <NotificationAction>[];
      final sub = n.actions.listen(got.add);
      await _until(() => got.length == 1);
      expect(got.single.isStart, isTrue);

      queue.add({'origin': 'notification', 'action': 'snooze', 'id': 5});
      await _fromNative(_notifications, 'actionsAvailable');
      await _until(() => got.length == 2);
      expect(got.last.isSnooze, isTrue);
      await sub.cancel();
    });

    test('fake: queues while nobody listens, emits while listened', () async {
      final f = FakeNativeNotifications();
      expect(await f.show(const NotificationSpec(id: 1, title: 't', body: 'b')), isFalse);
      expect(await f.requestPermission(), NativePermission.granted);
      expect(await f.show(const NotificationSpec(id: 1, title: 't', body: 'b')), isTrue);
      f.deliver(const NotificationAction(origin: 'notification', action: 'skip'));
      expect((await f.takePendingActions()).single.isSkip, isTrue);
      final got = <NotificationAction>[];
      final sub = f.actions.listen(got.add);
      f.deliver(const NotificationAction(origin: 'widget', action: 'tap', route: NotificationRoute.start));
      await _until(() => got.isNotEmpty);
      expect(await f.takePendingActions(), isEmpty);
      await sub.cancel();
    });
  });

  group('scheduler', () {
    test('updateSchedule writes sorted entries and the arrival template', () async {
      final calls = _mock(_scheduler, (_) => null);
      final s = PlatformNativeScheduler();
      final t0 = DateTime(2026, 10, 11, 18, 15);
      await s.updateSchedule(
        [
          ScheduledReminder(
            at: t0.add(const Duration(minutes: 23)),
            type: 'go',
            notification: const NotificationSpec(id: 2, title: 'Time to go', body: 'b', key: 'go'),
          ),
          ScheduledReminder(
            at: t0,
            expiresAt: t0.add(const Duration(hours: 1)),
            type: 'prepare',
            notification: const NotificationSpec(id: 1, title: 'Get ready', body: 'b', key: 'prep'),
          ),
        ],
        arrival: const ArrivalTemplate(suppressDays: ['2026-10-11']),
      );
      final call = calls.single;
      expect(call.method, 'updateSchedule');
      final json = jsonDecode(call.arguments as String) as Map<String, dynamic>;
      final entries = (json['entries'] as List).cast<Map<String, dynamic>>();
      expect(entries.map((e) => e['key']), ['prep', 'go']);
      expect(entries.first['atMs'], t0.millisecondsSinceEpoch);
      expect(entries.first['expiresAtMs'], t0.add(const Duration(hours: 1)).millisecondsSinceEpoch);
      expect(entries.first['type'], 'prepare');
      expect(entries.first['title'], 'Get ready');
      final arrival = json['arrival'] as Map<String, dynamic>;
      expect(arrival['suppressDays'], ['2026-10-11']);
      expect(arrival['body'], contains('{gym}'));
    });

    test('planNext / setHeadless / drainFired / status', () async {
      final calls = _mock(_scheduler, (c) {
        switch (c.method) {
          case 'drainFired':
            return [
              {'key': 'go', 'id': 2, 'atMs': 1760202000000, 'type': 'go'},
            ];
          case 'status':
            return {'lastTickMs': 1760202000000, 'headless': true, 'hasSchedule': true};
        }
        return null;
      });
      final s = PlatformNativeScheduler();
      await s.setHeadless(true);
      await s.planNext(DateTime.fromMillisecondsSinceEpoch(1760203000000));
      await s.planNext(null);
      final fired = await s.drainFired();
      final st = await s.status();
      expect(calls.map((c) => c.method), ['setHeadless', 'planNext', 'planNext', 'drainFired', 'status']);
      expect(calls[0].arguments, true);
      expect(calls[1].arguments, 1760203000000);
      expect(calls[2].arguments, isNull);
      expect(fired.single.key, 'go');
      expect(fired.single.type, 'go');
      expect(st.headless, isTrue);
      expect(st.lastTick, DateTime.fromMillisecondsSinceEpoch(1760202000000));
    });

    test('a native tick runs the Dart handler in the live app', () async {
      _mock(_scheduler, (_) => null);
      PlatformNativeScheduler();
      expect(await _fromNative(_scheduler, 'tick', {'reason': 'due'}), {'handled': false, 'posted': 0});

      final reasons = <String>[];
      final due = DateTime.fromMillisecondsSinceEpoch(1760203000000);
      BackgroundTick.handler = (reason) async {
        reasons.add(reason);
        return TickResult(handled: true, posted: 2, nextDueAt: due);
      };
      final r = await _fromNative(_scheduler, 'tick', {'reason': 'arrival:gym1'}) as Map;
      expect(reasons, ['arrival:gym1']);
      expect(r['handled'], isTrue);
      expect(r['posted'], 2);
      expect(r['nextDueAtMs'], 1760203000000);
    });

    test('a failing Dart tick falls back to the native schedule', () async {
      BackgroundTick.handler = (_) async => throw StateError('db locked');
      expect((await runTick('periodic')).handled, isFalse);
    });
  });

  group('presence', () {
    test('registerGyms sends the fences; native error codes parse', () async {
      final calls = _mock(_presence, (_) => 'background_permission');
      final p = PlatformNativePresence();
      final err = await p.registerGyms(const [
        GymFence(id: 'g1', lat: 52.52, lon: 13.40, radiusM: 120, name: 'Iron Temple'),
      ]);
      expect(err, PresenceError.backgroundPermission);
      final list = calls.single.arguments as List;
      expect(list.single, {'id': 'g1', 'lat': 52.52, 'lon': 13.40, 'radius': 120.0, 'name': 'Iron Temple'});
      expect(PresenceError.parse(null), isNull);
      expect(PresenceError.parse('location_off'), PresenceError.locationOff);
      expect(PresenceError.parse('weird'), PresenceError.failed);
    });

    test('drainEvents parses and skips malformed entries', () async {
      _mock(_presence, (_) => [
        {'gymId': 'g1', 'type': 'enter', 'atMs': 1760202000000},
        {'gymId': 'g1', 'type': 'dwell', 'atMs': 1760202000000},
        {'type': 'exit', 'atMs': 1760202000000},
        {'gymId': 'g1', 'type': 'exit', 'atMs': 1760205600000},
      ]);
      final events = await PlatformNativePresence().drainEvents();
      expect(events.map((e) => e.type), [PresenceEventType.enter, PresenceEventType.exit]);
      expect(events.last.at.difference(events.first.at), const Duration(hours: 1));
    });

    test('location status and the background step', () async {
      final calls = _mock(_presence, (c) {
        if (c.method == 'requestBackground') {
          return PlatformException(code: 'foreground_first', message: 'Allow location while using the app first');
        }
        return {
          'foreground': 'granted',
          'precise': true,
          'background': 'blocked',
          'sdk': 34,
          'backgroundViaSettings': true,
          'backgroundOptionLabel': 'Allow all the time',
        };
      });
      final p = PlatformNativePresence();
      final st = await p.locationStatus();
      expect(st.foreground, NativePermission.granted);
      expect(st.background, NativePermission.blocked);
      expect(st.backgroundViaSettings, isTrue);
      expect(st.ready, isFalse);
      await expectLater(
        p.requestBackground(),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'foreground_first')),
      );
      expect(calls.map((c) => c.method), ['locationStatus', 'requestBackground']);
    });

    test('eventsAvailable fires on the native poke', () async {
      _mock(_presence, (_) => null);
      final p = PlatformNativePresence();
      var pokes = 0;
      final sub = p.eventsAvailable.listen((_) => pokes++);
      await _fromNative(_presence, 'eventsAvailable');
      await _until(() => pokes == 1);
      await sub.cancel();
    });

    test('fake: permission steps in order and simulated events', () async {
      final f = FakeNativePresence();
      await expectLater(f.requestBackground(), throwsA(isA<PlatformException>()));
      await f.requestForeground();
      final st = await f.requestBackground();
      expect(st.ready, isTrue);
      var pokes = 0;
      final sub = f.eventsAvailable.listen((_) => pokes++);
      f.emit(PresenceEvent(gymId: 'g1', type: PresenceEventType.enter, at: DateTime(2026, 10, 11, 18)));
      await _until(() => pokes == 1);
      expect((await f.drainEvents()).single.gymId, 'g1');
      expect(await f.drainEvents(), isEmpty);
      await sub.cancel();
    });
  });

  test('test isolation puts Fakes in place for every service', () {
    expect(NativeWidgets.current, isA<FakeNativeWidgets>());
    expect(NativeNotifications.current, isA<FakeNativeNotifications>());
    expect(NativeScheduler.current, isA<FakeNativeScheduler>());
    expect(NativePresence.current, isA<FakeNativePresence>());
    expect(BackgroundTick.handler, isNull);
  });
}
