// YogaRunner (ADDENDUM P): deterministic, injected clock, no real time.
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/yoga_block.dart';
import 'package:gymbuddy/yoga_runner.dart';

final t0 = DateTime(2026, 10, 7, 7);
DateTime at(num s) => t0.add(Duration(milliseconds: (s * 1000).round()));

YogaBlock block({List<int> holds = const [10, 20], int sets = 2, int gap = 5}) => YogaBlock(
  poses: [for (var i = 0; i < holds.length; i++) YogaPose(names: {'en': 'P$i'}, holdS: holds[i])],
  sets: sets,
  transitionS: gap,
);

List<String> names(List<YogaEvent> l) => [
  for (final e in l) '${e.type.name}:${e.set}.${e.pose}@${e.at.difference(t0).inSeconds}',
];

void main() {
  group('timeline (2 poses 10/20 s, gap 5, 2 sets)', () {
    test('start state', () {
      final r = YogaRunner(block(), startAt: t0);
      expect((r.phase, r.setIndex, r.poseIndex, r.paused, r.isDone), (YogaPhase.hold, 0, 0, false, false));
      expect(r.remainingS(t0), 10);
      expect(r.barFills(t0), [0.0, 0.0]);
      expect(r.tick(t0), isEmpty);
    });

    test('countdown rounds up and bar fills bottom-up', () {
      final r = YogaRunner(block(), startAt: t0);
      expect(r.remainingS(at(0.2)), 10);
      expect(r.remainingS(at(9.1)), 1);
      expect(r.barFill(0, at(5)), closeTo(0.5, 1e-9));
      expect(r.barFill(1, at(5)), 0);
      expect(r.phaseFraction(at(2.5)), closeTo(0.25, 1e-9));
    });

    test('hold end -> drum, transition (bar stays full), next hold', () {
      final r = YogaRunner(block(), startAt: t0);
      expect(r.tick(at(9.999)), isEmpty);
      expect(names(r.tick(at(10))), ['holdEnded:0.0@10']);
      expect(r.phase, YogaPhase.transition);
      expect(r.remainingS(at(10)), 5);
      expect(r.remainingS(at(12.5)), 3);
      expect(r.barFills(at(12)), [1.0, 0.0]);
      expect(r.recorded(0, 0), 10);
      expect(r.tick(at(14.9)), isEmpty);
      expect(r.tick(at(15)), isEmpty); // transition over: pose 1 holds
      expect((r.phase, r.poseIndex), (YogaPhase.hold, 1));
      expect(r.remainingS(at(15)), 20);
      expect(r.barFills(at(25)), [1.0, 0.5]);
    });

    test('whole run in one catch-up: every event in order with exact times', () {
      final b = block();
      final r = YogaRunner(b, startAt: t0);
      final ev = r.tick(at(1000));
      expect(names(ev), [
        'holdEnded:0.0@10',
        'holdEnded:0.1@35',
        'setEnded:0.1@40',
        'holdEnded:1.0@50',
        'holdEnded:1.1@75',
        'setEnded:1.1@80',
        'finished:1.1@80',
      ]);
      expect(r.isFinished, isTrue);
      expect(b.results, [
        [10, 20],
        [10, 20],
      ]);
      expect(b.allDone, isTrue);
      expect(r.barFills(at(1000)), [1.0, 1.0]);
      expect(r.remainingS(at(1000)), 0);
      expect(r.tick(at(2000)), isEmpty);
    });

    test('set boundary: bell then the next set starts at once', () {
      final r = YogaRunner(block(), startAt: t0);
      final ev = r.tick(at(40));
      expect(ev.last.type, YogaEventType.setEnded);
      expect((r.setIndex, r.poseIndex, r.phase), (1, 0, YogaPhase.hold));
      expect(r.remainingS(at(40)), 10);
      expect(r.barFills(at(40)), [0.0, 0.0]); // bars show the current set
    });

    test('step by step ticks give the same events as one catch-up', () {
      final r = YogaRunner(block(), startAt: t0);
      final all = <YogaEvent>[];
      for (var s = 0; s <= 90; s++) {
        all.addAll(r.tick(at(s)));
      }
      final r2 = YogaRunner(block(), startAt: t0);
      expect(names(all), names(r2.tick(at(90))));
    });

    test('zero transition: drum and next hold at once; last pose gives drum then bell', () {
      final b = block(gap: 0, sets: 1);
      final r = YogaRunner(b, startAt: t0);
      expect(names(r.tick(at(10))), ['holdEnded:0.0@10']);
      expect((r.phase, r.poseIndex), (YogaPhase.hold, 1));
      expect(names(r.tick(at(30))), ['holdEnded:0.1@30', 'setEnded:0.1@30', 'finished:0.1@30']);
      expect(b.allDone, isTrue);
    });

    test('single pose, single set', () {
      final b = block(holds: [3], sets: 1, gap: 1);
      final r = YogaRunner(b, startAt: t0);
      expect(names(r.tick(at(4))), ['holdEnded:0.0@3', 'setEnded:0.0@4', 'finished:0.0@4']);
    });

    test('empty block finishes at once', () {
      final r = YogaRunner(YogaBlock(), startAt: t0);
      expect(r.isFinished, isTrue);
      expect(names(r.tick(t0)), ['finished:0.0@0']);
      expect(r.tick(at(1)), isEmpty);
      expect(r.addSet(at(2)), isFalse);
    });

    test('a clock that goes backwards does not move anything', () {
      final r = YogaRunner(block(), startAt: t0);
      expect(r.tick(at(-50)), isEmpty);
      expect(r.remainingS(at(-50)), 10);
      expect(r.barFill(0, at(-50)), 0);
    });
  });

  group('pause / resume', () {
    test('paused time never counts', () {
      final r = YogaRunner(block(), startAt: t0);
      expect(r.pause(at(4)), isEmpty);
      expect(r.paused, isTrue);
      expect(r.remainingS(at(400)), 6);
      expect(r.tick(at(400)), isEmpty);
      r.resume(at(400));
      expect(r.paused, isFalse);
      expect(r.remainingS(at(400)), 6);
      expect(r.tick(at(405)), isEmpty);
      expect(names(r.tick(at(406))), ['holdEnded:0.0@406']);
    });

    test('pause catches up first (boundary passed while backgrounded)', () {
      final r = YogaRunner(block(), startAt: t0);
      final ev = r.pause(at(12));
      expect(names(ev), ['holdEnded:0.0@10']);
      expect(r.phase, YogaPhase.transition);
      expect(r.remainingS(at(100)), 3);
      r.resume(at(100));
      expect(r.tick(at(103)), isEmpty); // gap over -> pose 1 hold starts at 103
      expect((r.phase, r.poseIndex), (YogaPhase.hold, 1));
    });

    test('pause during a transition and resume twice are harmless', () {
      final r = YogaRunner(block(), startAt: t0)..tick(at(11));
      r.pause(at(11));
      r.pause(at(50));
      r.resume(at(60));
      expect(r.resume(at(70)), isEmpty);
      expect(r.remainingS(at(60)), 4);
    });

    test('pause after finish does nothing', () {
      final r = YogaRunner(block(), startAt: t0)..tick(at(500));
      r.pause(at(600));
      expect(r.paused, isFalse);
    });
  });

  group('stop', () {
    test('mid hold records the whole seconds held', () {
      final b = block();
      final r = YogaRunner(b, startAt: t0);
      expect(r.stop(at(6.9)), isEmpty);
      expect(r.isStopped, isTrue);
      expect(b.results![0][0], 6);
      expect(b.posesDone, 1);
      expect(r.remainingS(at(7)), 0);
      expect(r.barFill(0, at(7)), closeTo(0.6, 1e-9));
      expect(r.barFill(1, at(7)), 0);
      expect(r.tick(at(100)), isEmpty);
      expect(r.addSet(at(100)), isFalse);
    });

    test('before one second elapsed records nothing', () {
      final b = block();
      YogaRunner(b, startAt: t0).stop(at(0.6));
      expect(b.results, isNull);
    });

    test('in a transition keeps the finished hold only', () {
      final b = block();
      YogaRunner(b, startAt: t0).stop(at(12));
      expect(b.results![0], [10, null]);
    });

    test('catches up before stopping; paused stop uses the paused time', () {
      final b = block();
      final r = YogaRunner(b, startAt: t0);
      final ev = r.stop(at(20)); // pose 1 held 5 s
      expect(names(ev), ['holdEnded:0.0@10']);
      expect(b.results![0], [10, 5]);
      final b2 = block();
      final r2 = YogaRunner(b2, startAt: t0)..pause(at(3));
      r2.stop(at(900));
      expect(b2.results![0][0], 3);
    });

    test('second set early stop leaves earlier sets intact', () {
      final b = block();
      final r = YogaRunner(b, startAt: t0)..tick(at(40));
      r.stop(at(47));
      expect(b.results, [
        [10, 20],
        [7, null],
      ]);
      expect(b.allDone, isFalse);
      expect(b.nextSet, 1);
    });

    test('stop after finish is a no-op', () {
      final b = block();
      final r = YogaRunner(b, startAt: t0)..tick(at(500));
      expect(r.stop(at(600)), isEmpty);
      expect(r.isFinished, isTrue);
    });
  });

  group('addSet (the + bar)', () {
    test('after finishing: a new set starts at once and is recorded', () {
      final b = block(sets: 1);
      final r = YogaRunner(b, startAt: t0)..tick(at(40));
      expect(r.isFinished, isTrue);
      expect(r.addSet(at(100)), isTrue);
      expect((b.sets, r.setIndex, r.poseIndex, r.phase, r.isDone), (2, 1, 0, YogaPhase.hold, false));
      expect(r.remainingS(at(100)), 10);
      final ev = r.tick(at(140));
      expect(ev.map((e) => e.type), [
        YogaEventType.holdEnded,
        YogaEventType.holdEnded,
        YogaEventType.setEnded,
        YogaEventType.finished,
      ]);
      expect(b.results, [
        [10, 20],
        [10, 20],
      ]);
      expect(r.addSet(at(200)), isTrue); // and again
      expect(b.sets, 3);
    });

    test('while running it extends the run', () {
      final b = block(sets: 1);
      final r = YogaRunner(b, startAt: t0);
      expect(r.addSet(at(1)), isTrue);
      final ev = r.tick(at(1000));
      expect(ev.where((e) => e.type == YogaEventType.setEnded).length, 2);
      expect(b.allDone, isTrue);
    });

    test('capped at the maximum number of sets', () {
      final b = block(holds: [1], sets: maxYogaSets, gap: 0);
      final r = YogaRunner(b, startAt: t0)..tick(at(1000000));
      expect(r.isFinished, isTrue);
      expect(r.addSet(at(1000001)), isFalse);
    });
  });

  group('results and callbacks', () {
    test('onRecord fires once per recorded hold', () {
      var n = 0;
      final r = YogaRunner(block(), startAt: t0)..onRecord = () => n++;
      r.tick(at(1000));
      expect(n, 4);
    });

    test('a new run resets earlier results (unless asked not to)', () {
      final b = block()..recordHold(1, 1, 99);
      YogaRunner(b, startAt: t0);
      expect(b.results, isNull);
      final b2 = block()..recordHold(1, 1, 99);
      YogaRunner(b2, startAt: t0, resetResults: false);
      expect(b2.results![1][1], 99);
    });

    test('totals', () {
      final b = block();
      final r = YogaRunner(b, startAt: t0)..tick(at(1000));
      expect((r.totalHeldS, b.posesDone, b.longestHoldS, b.plannedTotalS), (60, 4, 20, 2 * (30 + 2 * 5)));
    });

    test('long run: 3 poses x 5 sets survives an hour-long gap', () {
      final b = block(holds: [30, 45, 60], sets: 5, gap: 5);
      final r = YogaRunner(b, startAt: t0);
      final ev = r.tick(at(3600));
      expect(ev.where((e) => e.type == YogaEventType.holdEnded).length, 15);
      expect(ev.where((e) => e.type == YogaEventType.setEnded).length, 5);
      expect(ev.last.type, YogaEventType.finished);
      expect(ev.last.at, at(5 * (135 + 15)));
      expect(ev.last.age(at(3600)), const Duration(seconds: 3600 - 750));
    });
  });
}
