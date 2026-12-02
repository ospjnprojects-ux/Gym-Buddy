import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/api.dart';
import 'package:gymbuddy/drag_delete.dart';
import 'package:gymbuddy/workout_history.dart';
import 'package:gymbuddy/workout_model.dart';
import 'package:gymbuddy/workout_widgets.dart';

/// A list of draggable rows inside a DustbinScope; dropping on the bin
/// removes the row from [items].
class _Harness extends StatefulWidget {
  const _Harness(this.items);
  final List<String> items;

  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  @override
  Widget build(BuildContext context) => MaterialApp(
    home: DustbinScope(
      child: Scaffold(
        appBar: AppBar(title: const Text('List')),
        body: ListView(
          children: [
            for (final s in widget.items)
              DeleteDraggable(
                key: ValueKey(s),
                intent: DeleteIntent(s, () => setState(() => widget.items.remove(s))),
                child: ListTile(title: Text(s)),
              ),
          ],
        ),
      ),
    ),
  );
}

void main() {
  test('identification headers', () {
    expect(identHeaders('0.3.1', 'dev-123'), {
      'User-Agent': 'GymBuddy/0.3.1 Android',
      'X-GymBuddy-Device': 'dev-123',
    });
    expect(identHeaders(' ', 'd')['User-Agent'], 'GymBuddy/$kAppVersion Android');
    expect(identHeaders('0.3.1', 'd').keys, hasLength(2)); // nothing else about the device
    // ADDENDUM H: the build number rides along on every request.
    expect(identHeaders('0.5.0', 'd', 8), {
      'User-Agent': 'GymBuddy/0.5.0 Android',
      'X-GymBuddy-Device': 'd',
      'X-GymBuddy-Build': '8',
    });
  });

  test('auto-scroll step near the edges of the list', () {
    // viewport 100..700, zone 72
    expect(autoScrollStep(400, 100, 700), 0); // middle: no scroll
    expect(autoScrollStep(50, 100, 700), 0); // over the bin: never scroll
    expect(autoScrollStep(100, 100, 700), -18); // top edge: full speed up
    expect(autoScrollStep(136, 100, 700), closeTo(-9, 0.001));
    expect(autoScrollStep(700, 100, 700), 18); // bottom edge / bottom bars
    expect(autoScrollStep(800, 100, 700), 18);
    expect(autoScrollStep(664, 100, 700), closeTo(9, 0.001));
    expect(autoScrollStep(150, 100, 100), 0); // empty viewport
  });

  test('drag controller: bin hover haptic once, drop elsewhere is a no-op', () async {
    final c = DragDeleteController();
    expect(c.enter(), isFalse); // not dragging
    c.begin();
    expect(c.dragging, isTrue);
    expect(c.enter(), isTrue); // fire the haptic
    expect(c.enter(), isFalse); // ...only once
    c.leave();
    expect(c.overBin, isFalse);
    c.end(); // released somewhere else
    expect(c.dragging, isFalse);
    var deleted = 0;
    c.begin();
    c.enter();
    await c.accept(DeleteIntent('x', () => deleted++));
    c.end();
    expect(deleted, 1);
    expect(c.dragging, isFalse);
    expect(c.overBin, isFalse);
  });

  test('only the in-progress session needs a confirm', () {
    final running = Workout.start(DateTime(2026, 10, 5, 7), 'Yoga');
    expect(sessionDeleteNeedsConfirm(running), isTrue);
    running.finish(DateTime(2026, 10, 5, 8));
    expect(sessionDeleteNeedsConfirm(running), isFalse);
  });

  testWidgets('dustbin appears only while dragging; drop on it deletes, elsewhere not', (
    tester,
  ) async {
    final haptics = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (
      call,
    ) async {
      if (call.method == 'HapticFeedback.vibrate') haptics.add('${call.arguments}');
      return null;
    });
    final items = ['Bench', 'Squat', 'Row'];
    await tester.pumpWidget(_Harness(items));
    expect(find.text('Drop here to delete'), findsNothing);

    // Long-press + drag, release in the middle of the list -> nothing deleted.
    var g = await tester.startGesture(tester.getCenter(find.text('Squat')));
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    await g.moveBy(const Offset(0, 40));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Drop here to delete'), findsOneWidget);
    await g.up();
    await tester.pumpAndSettle();
    expect(find.text('Drop here to delete'), findsNothing);
    expect(items, ['Bench', 'Squat', 'Row']);

    // Drag onto the bin -> highlight + light haptic, release -> deleted.
    g = await tester.startGesture(tester.getCenter(find.text('Squat')));
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    await g.moveBy(const Offset(0, 10));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await g.moveTo(tester.getCenter(find.byKey(const ValueKey('dustbin'))));
    await tester.pump();
    expect(find.text('Release to delete'), findsOneWidget);
    expect(haptics, contains('HapticFeedbackType.lightImpact'));
    await g.up();
    await tester.pumpAndSettle();
    expect(items, ['Bench', 'Row']);
    expect(find.text('Squat'), findsNothing);
    expect(find.text('Drop here to delete'), findsNothing);

    // A plain tap / short press never shows the bin.
    await tester.tap(find.text('Bench'));
    await tester.pump();
    expect(find.text('Drop here to delete'), findsNothing);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  testWidgets('exercise card (reorderable + swipeable) drags to the bin, Undo restores', (
    tester,
  ) async {
    final items = [Exercise(name: 'Bench'), Exercise(name: 'Squat')];
    var saves = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: DustbinScope(
          child: Scaffold(
            appBar: AppBar(title: const Text('Session')),
            body: ExerciseList(items: items, save: () async => saves++),
          ),
        ),
      ),
    );
    final g = await tester.startGesture(tester.getCenter(find.textContaining('Squat')));
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    await g.moveBy(const Offset(0, -10));
    await tester.pump(const Duration(milliseconds: 300));
    await g.moveTo(tester.getCenter(find.byKey(const ValueKey('dustbin'))));
    await tester.pump();
    await g.up();
    await tester.pumpAndSettle();
    expect(items.map((e) => e.name), ['Bench']);
    expect(saves, 1);
    await tester.tap(find.text('UNDO'));
    await tester.pumpAndSettle();
    expect(items.map((e) => e.name), ['Bench', 'Squat']);
    await tester.pump(const Duration(seconds: 6)); // snackbar auto-dismisses
    await tester.pumpAndSettle();
    expect(find.text('UNDO'), findsNothing);
  });
}
