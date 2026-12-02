// The vertical set bars editor (ADDENDUM O, UI-B): behaviour tests plus
// goldens with real Roboto / Material Icons fonts (as the Today goldens).
// Regenerate goldens: flutter test --update-goldens test/set_bars_test.dart
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/haptics.dart';
import 'package:gymbuddy/set_bars.dart';
import 'package:gymbuddy/set_bars_feel.dart';
import 'package:gymbuddy/theme.dart';
import 'package:gymbuddy/workout_model.dart';

/// Records every event that actually vibrated; the clock moves 100 ms per
/// question so the debounce never hides an event.
class _Rec extends Haptics {
  _Rec() : super(driver: (_) async {}, clock: _tick);
  final events = <HapticEvent>[];

  @override
  bool fire(HapticEvent e) {
    final ok = super.fire(e);
    if (ok) events.add(e);
    return ok;
  }

  int count(HapticEvent e) => events.where((x) => x == e).length;
}

DateTime _t = DateTime(2026);
DateTime _tick() => _t = _t.add(const Duration(milliseconds: 100));

Future<ByteData> _font(String path) async => ByteData.sublistView(await File(path).readAsBytes());

Future<void> _loadRealFonts() async {
  final root = Platform.environment['FLUTTER_ROOT'] ?? r'C:\src\flutter';
  final dir = '$root/bin/cache/artifacts/material_fonts';
  final roboto = FontLoader('Roboto');
  for (final f in ['regular', 'medium', 'bold', 'black', 'light']) {
    roboto.addFont(_font('$dir/roboto-$f.ttf'));
  }
  await roboto.load();
  await (FontLoader('MaterialIcons')..addFont(_font('$dir/materialicons-regular.otf'))).load();
}

/// Read like stored sets (0.12.0): set 1 and every value that differs from
/// the previous set are manual; equal values follow (set_follow.dart).
List<SetEntry> _sets(List<(int, double?)> v) => flagManual([for (final (r, w) in v) SetEntry(reps: r, weightKg: w)]);

/// A parent that stores what the editor reports and passes it back (as the
/// exercise sheet does).
class _Host extends StatefulWidget {
  const _Host({
    required this.initial,
    this.rules = const WeightRules(),
    this.unit = WeightUnit.kg,
    this.mode = SetBarMode.weight,
  });
  final List<SetEntry> initial;
  final WeightRules rules;
  final WeightUnit unit;
  final SetBarMode mode;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late List<SetEntry> sets = widget.initial;
  int reports = 0;

  void replace(List<SetEntry> s) => setState(() => sets = s);

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text('Chest press', style: Theme.of(context).textTheme.titleLarge),
        ),
      SetBarsEditor(
        sets: sets,
        rules: widget.rules,
        unit: widget.unit,
        initialMode: widget.mode,
        onChanged: (v) => setState(() {
          sets = v;
          reports++;
        }),
      ),
    ],
  );
}

Widget _app(
  Widget child, {
  Brightness brightness = Brightness.light,
  double textScale = 1,
}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: appTheme(brightness),
  home: Builder(
    builder: (context) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
      child: Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: Align(alignment: Alignment.topCenter, child: child),
          ),
        ),
      ),
    ),
  ),
);

const _phone = Size(412, 600);

Future<void> _size(WidgetTester tester, [Size logical = _phone, double dpr = 2.625]) async {
  tester.view.physicalSize = logical * dpr;
  tester.view.devicePixelRatio = dpr;
  addTearDown(tester.view.reset);
}

Future<_HostState> _pump(
  WidgetTester tester,
  List<SetEntry> sets, {
  Size size = _phone,
  WeightRules rules = const WeightRules(),
  WeightUnit unit = WeightUnit.kg,
  SetBarMode mode = SetBarMode.weight,
  Brightness brightness = Brightness.light,
  double textScale = 1,
}) async {
  await _size(tester, size);
  await tester.pumpWidget(
    _app(
      _Host(initial: sets, rules: rules, unit: unit, mode: mode),
      brightness: brightness,
      textScale: textScale,
    ),
  );
  await tester.pumpAndSettle();
  return tester.state<_HostState>(find.byType(_Host));
}

SetBarsEditorState _editor(WidgetTester tester) => tester.state<SetBarsEditorState>(find.byType(SetBarsEditor));

Finder _bar(int i) => find.byKey(ValueKey('set-bar-$i'));

/// A slow, deliberate vertical swipe (no fling): [dy] < 0 is up.
Future<void> _swipe(WidgetTester tester, Finder f, double dy) async {
  final g = await tester.startGesture(tester.getCenter(f));
  final n = (dy.abs() / 5.5).round();
  for (var i = 0; i < n; i++) {
    await g.moveBy(Offset(0, dy / n));
    await tester.pump(const Duration(milliseconds: 40));
  }
  await tester.pump(const Duration(milliseconds: 300)); // finger rests: no fling
  await g.up();
  await tester.pumpAndSettle();
}

List<double?> _weights(_HostState h) => [for (final s in h.sets) s.weightKg];
List<int> _reps(_HostState h) => [for (final s in h.sets) s.reps];

void main() {
  late _Rec rec;
  late Haptics old;
  setUp(() {
    rec = _Rec();
    old = Haptics.debugReplace(rec);
  });
  tearDown(() => Haptics.debugReplace(old));

  group('feel helpers', () {
    test('fling steps: none below the threshold, gentle growth, capped', () {
      expect(flingExtraSteps(0), 0);
      expect(flingExtraSteps(setFlingMinVelocity - 1), 0);
      expect(flingExtraSteps(setFlingMinVelocity), 1);
      expect(flingExtraSteps(-(setFlingMinVelocity + velocityPerExtraStep)), 2);
      expect(flingExtraSteps(100000), maxFlingSteps);
      expect(flingExtraSteps(double.nan), 0);
    });

    test('bar fraction: relative to the reference, clamped', () {
      expect(barFraction(50, 100), 0.5);
      expect(barFraction(150, 100), 1);
      expect(barFraction(null, 100), 0);
      expect(barFraction(10, null), 0);
      expect(barFraction(0, 10), 0);
    });

    test('row snap: nearest bar, a fling moves at least one, end reachable', () {
      expect(barSnapTarget(30, 0, 74, 0, 500), 0);
      expect(barSnapTarget(40, 0, 74, 0, 500), 74);
      expect(barSnapTarget(10, barFlingVelocity, 74, 0, 500), 74);
      expect(barSnapTarget(80, -barFlingVelocity, 74, 0, 500), 74);
      expect(barSnapTarget(80, -barFlingVelocity - 1, 74, 0, 500), 74);
      expect(barSnapTarget(76, -barFlingVelocity, 74, 0, 500), 74);
      expect(barSnapTarget(0, 1e6, 74, 0, 500), 74.0 * maxFlingBars);
      expect(barSnapTarget(498, 0, 74, 0, 500), 500); // the true end
      expect(barSnapTarget(440, 500, 74, 0, 500), 444);
      expect(barSnapTarget(470, 500, 74, 0, 500), 500);
      expect(barSnapTarget(10, -5000, 74, 0, 500), 0);
    });
  });

  group('values', () {
    testWidgets('swipe up / down changes the weight by the machine step, one HEAVY step haptic each', (tester) async {
      final h = await _pump(tester, _sets([(10, 60), (10, 60), (10, 60)]));
      rec.events.clear();
      await _swipe(tester, _bar(0), -3 * setBarStepPx); // three steps up
      expect(_weights(h), [67.5, 67.5, 67.5]); // 0.12.0: the later sets follow
      expect(rec.count(HapticEvent.setStep), 3);
      expect(rec.count(HapticEvent.setMove), 0); // bar 0 was already selected
      await _swipe(tester, _bar(1), 2 * setBarStepPx); // two steps down on another bar
      expect(_weights(h), [67.5, 62.5, 62.5]); // set 1 never moves
      expect(_editor(tester).selected, 1);
      expect(rec.count(HapticEvent.setMove), 1);
      expect(rec.count(HapticEvent.setStep), 5);
      expect(h.reports, 5);
      expect(find.text('67.5'), findsOneWidget);
    });

    testWidgets('less than a step does nothing', (tester) async {
      final h = await _pump(tester, _sets([(10, 60)]));
      rec.events.clear();
      await _swipe(tester, _bar(0), -(setBarStepPx - 4));
      expect(_weights(h), [60]);
      expect(rec.events, isEmpty);
      expect(h.reports, 0);
    });

    testWidgets('reps mode: radio switches, step 1, never below 0', (tester) async {
      final h = await _pump(tester, _sets([(2, 40), (8, 40)]));
      await tester.tap(find.text('Reps'));
      await tester.pumpAndSettle();
      expect(_editor(tester).mode, SetBarMode.reps);
      await _swipe(tester, _bar(0), -2 * setBarStepPx);
      expect(_reps(h), [4, 8]);
      rec.events.clear();
      await _swipe(tester, _bar(0), 6 * setBarStepPx);
      expect(_reps(h), [0, 8]);
      expect(rec.count(HapticEvent.setStep), 4); // the clamped steps are silent
      expect(_weights(h), [40, 40]);
      // caption shows the weight while editing reps
      expect(find.text('40 kg'), findsNWidgets(2));
    });

    testWidgets('custom weight list: steps through the list and stops at its end', (tester) async {
      final h = await _pump(
        tester,
        _sets([(10, 8)]),
        rules: const WeightRules(customKg: [4, 8, 12, 20, 32], stepKg: 99),
      );
      await _swipe(tester, _bar(0), -2 * setBarStepPx);
      expect(_weights(h), [20]);
      rec.events.clear();
      await _swipe(tester, _bar(0), -5 * setBarStepPx);
      expect(_weights(h), [32]);
      expect(rec.count(HapticEvent.setStep), 1);
      await _swipe(tester, _bar(0), 4 * setBarStepPx);
      expect(_weights(h), [4]);
      await _swipe(tester, _bar(0), 3 * setBarStepPx); // below the list without a min: no weight
      expect(_weights(h), [null]);
      expect(find.text('Ramp +1 step'), findsOneWidget);
    });

    testWidgets('min / max clamp; without a min the bottom is "no weight"', (tester) async {
      final h = await _pump(tester, _sets([(10, 15)]), rules: const WeightRules(stepKg: 5, minKg: 5, maxKg: 20));
      await _swipe(tester, _bar(0), -3 * setBarStepPx);
      expect(_weights(h), [20]);
      await _swipe(tester, _bar(0), 10 * setBarStepPx);
      expect(_weights(h), [5]);

      final h2 = await _pump(tester, _sets([(10, 5)]), rules: const WeightRules(stepKg: 2.5));
      await _swipe(tester, _bar(0), 4 * setBarStepPx);
      expect(_weights(h2), [null]);
      expect(find.text('BW'), findsOneWidget);
      await _swipe(tester, _bar(0), -1 * setBarStepPx);
      expect(_weights(h2), [2.5]);
    });

    testWidgets('a flick rolls on a few extra steps (gently), each with its haptic', (tester) async {
      final h = await _pump(tester, _sets([(10, 50)]));
      rec.events.clear();
      await tester.flingFrom(tester.getCenter(_bar(0)), const Offset(0, -110), 2500);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 1));
      final steps = ((h.sets.first.weightKg! - 50) / 2.5).round();
      final extra = flingExtraSteps(2500);
      expect(extra, inInclusiveRange(1, maxFlingSteps));
      expect(steps, greaterThan(5)); // more than the finger travel alone
      expect(steps, lessThanOrEqualTo(5 + extra));
      expect(rec.count(HapticEvent.setStep), steps);
    });

    testWidgets('kg display', (tester) async {
      await _pump(tester, _sets([(10, 60), (12, 62.5)]));
      expect(find.text('Weight kg'), findsOneWidget);
      expect(find.text('60'), findsOneWidget);
      expect(find.text('62.5'), findsOneWidget);
      expect(find.text('kg'), findsNWidgets(2));
      expect(find.text('\u00d7 12'), findsOneWidget);
      expect(find.text('Ramp +2.5 kg'), findsOneWidget);
    });

    testWidgets('lb display: stored kg shown in pounds; steps stay on the kg grid', (tester) async {
      final h = await _pump(tester, _sets([(10, 60)]), unit: WeightUnit.lb);
      expect(find.text('Weight lb'), findsOneWidget);
      expect(find.text('132.3'), findsOneWidget);
      expect(find.text('lb'), findsOneWidget);
      expect(find.text('Ramp +5.5 lb'), findsOneWidget);
      await _swipe(tester, _bar(0), -setBarStepPx);
      expect(_weights(h), [62.5]); // storage stays kg
      expect(find.text('137.8'), findsOneWidget);
    });

    testWidgets('tap the selected bar = type an exact value (snapped to the machine)', (tester) async {
      final h = await _pump(tester, _sets([(10, 60), (10, 60)]), rules: const WeightRules(stepKg: 5));
      rec.events.clear();
      await tester.tap(_bar(1));
      await tester.pumpAndSettle();
      expect(rec.events, [HapticEvent.setMove]);
      expect(find.byType(AlertDialog), findsNothing); // first tap only selects
      await tester.tap(_bar(1));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('set-bars-number')), '73');
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(_weights(h), [60, 75]);
      await tester.tap(find.text('Reps'));
      await tester.pumpAndSettle();
      await tester.tap(_bar(1));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('set-bars-number')), '6');
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(_reps(h), [10, 6]);
      expect(rec.count(HapticEvent.setStep), 0); // typing is silent
    });
  });

  group('sets', () {
    testWidgets("'+' bar adds a copy of the last set and selects it", (tester) async {
      final h = await _pump(tester, _sets([(10, 60), (8, 70)]));
      rec.events.clear();
      await tester.tap(find.byKey(const ValueKey('set-bar-add')));
      await tester.pumpAndSettle();
      expect(_weights(h), [60, 70, 70]);
      expect(_reps(h), [10, 8, 8]);
      expect(_editor(tester).selected, 2);
      expect(rec.events, [HapticEvent.setMove]);
      expect(h.sets.length, 3);
    });

    testWidgets('hold-drag a bar up to the bin removes it; Undo puts it back; never the last set', (tester) async {
      // (wider: the square test font makes the bin's caption long)
      final h = await _pump(tester, _sets([(10, 60), (9, 65), (8, 70)]), size: const Size(460, 600));
      final from = tester.getCenter(_bar(1));
      final g = await tester.startGesture(from);
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      expect(find.byKey(const ValueKey('dustbin')), findsOneWidget);
      await tester.pumpAndSettle();
      final bin = tester.getCenter(find.byKey(const ValueKey('dustbin')));
      for (var i = 1; i <= 8; i++) {
        await g.moveTo(Offset.lerp(from, bin, i / 8)!);
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(rec.events, contains(HapticEvent.binHover));
      await g.up();
      await tester.pumpAndSettle();
      expect(_weights(h), [60, 70]);
      expect(rec.events, contains(HapticEvent.binDrop));
      expect(find.byKey(const ValueKey('set-bars-undo-bar')), findsOneWidget);
      expect(find.text('Removed set 2 (65kg \u00d7 9)'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('set-bars-undo')));
      await tester.pumpAndSettle();
      expect(_weights(h), [60, 65, 70]);
      expect(_reps(h), [10, 9, 8]);
      expect(_editor(tester).selected, 1);
      expect(find.byKey(const ValueKey('set-bars-undo-bar')), findsNothing);
    });

    testWidgets('Undo disappears after its window', (tester) async {
      final h = await _pump(tester, _sets([(10, 60), (9, 65)]));
      tester.semantics.customAction(
        find.semantics.byLabel('Set 2'),
        const CustomSemanticsAction(label: 'Remove set'),
      );
      await tester.pumpAndSettle();
      expect(_weights(h), [60]);
      expect(find.byKey(const ValueKey('set-bars-undo-bar')), findsOneWidget);
      await tester.pump(setBarsUndoWindow + const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('set-bars-undo-bar')), findsNothing);
      // One set left: holding it never shows the bin.
      final g = await tester.startGesture(tester.getCenter(_bar(0)));
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      expect(find.byKey(const ValueKey('dustbin')), findsNothing);
      await g.up();
      await tester.pumpAndSettle();
      expect(_weights(h), [60]);
    });

    testWidgets('Ramp / Drop from the selected set, Same as previous', (tester) async {
      final h = await _pump(tester, _sets([(10, 60), (10, 60), (10, 60), (10, 60)]));
      await tester.tap(find.byKey(const ValueKey('set-ramp')));
      await tester.pumpAndSettle();
      expect(_weights(h), [60, 62.5, 65, 67.5]);
      await tester.tap(_bar(1));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('set-drop')));
      await tester.pumpAndSettle();
      expect(_weights(h), [60, 62.5, 60, 57.5]);
      await tester.ensureVisible(find.byKey(const ValueKey('set-same')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('set-same')));
      await tester.pumpAndSettle();
      expect(_weights(h), [60, 60, 60, 57.5]);
      // reps mode ramps reps
      await tester.tap(find.text('Reps'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('set-drop')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('set-drop')));
      await tester.pumpAndSettle();
      expect(_reps(h), [10, 10, 9, 8]);
      expect(rec.count(HapticEvent.setStep), 0); // buttons are silent
    });

    testWidgets('a different list from the parent replaces the bars; an empty one becomes one set', (tester) async {
      final h = await _pump(tester, _sets([(10, 60), (10, 60)]));
      h.replace(_sets([(5, 100)]));
      await tester.pumpAndSettle();
      expect(find.text('100'), findsOneWidget);
      expect(find.byKey(const ValueKey('set-bar-1')), findsNothing);
      h.replace([]);
      await tester.pumpAndSettle();
      expect(h.sets.length, 1);
    });
  });

  group('row and sheet', () {
    testWidgets('8 bars scroll horizontally, snap to a bar edge, values untouched', (tester) async {
      final h = await _pump(tester, _sets([for (var i = 0; i < 8; i++) (10, 40.0 + i * 5)]));
      final c = _editor(tester).scrollController;
      expect(c.position.maxScrollExtent, greaterThan(0));
      await tester.timedDrag(find.byKey(const ValueKey('set-bars-row')), const Offset(-130, 0), const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      final ext = c.position.pixels;
      expect(ext, greaterThan(0));
      final w = tester.getSize(_bar(0).hitTestable().evaluate().isEmpty ? _bar(7) : _bar(0)).width;
      final grid = w + barGap;
      final onGrid = (ext / grid - (ext / grid).round()).abs() < 0.01;
      expect(onGrid || (ext - c.position.maxScrollExtent).abs() < 0.5, isTrue, reason: 'landed at $ext');
      expect(_weights(h), [for (var i = 0; i < 8; i++) 40.0 + i * 5]);
      expect(rec.count(HapticEvent.setStep), 0);
      // all the way to the end: the rewarding section haptic
      rec.events.clear();
      await tester.fling(find.byKey(const ValueKey('set-bars-row')), const Offset(-600, 0), 3000);
      await tester.pumpAndSettle();
      await tester.fling(find.byKey(const ValueKey('set-bars-row')), const Offset(-600, 0), 3000);
      await tester.pumpAndSettle();
      expect(c.position.pixels, c.position.maxScrollExtent);
      expect(rec.count(HapticEvent.sectionChange), 1);
      expect(find.byKey(const ValueKey('set-bar-add')).hitTestable(), findsOneWidget);
    });

    testWidgets('inside a scrolling bottom sheet a vertical swipe on a bar edits, the sheet does not scroll', (tester) async {
      await _size(tester);
      List<SetEntry> sets = _sets([(10, 60), (10, 70)]);
      final sheetScroll = ScrollController();
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme(Brightness.light),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => showModalBottomSheet<void>(
                    context: context,
                    isScrollControlled: true,
                    builder: (_) => StatefulBuilder(
                      builder: (context, setS) => SingleChildScrollView(
                        controller: sheetScroll,
                        child: Column(
                          children: [
                            SetBarsEditor(sets: sets, onChanged: (v) => setS(() => sets = v)),
                            const SizedBox(height: 900),
                          ],
                        ),
                      ),
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await _swipe(tester, _bar(0), -3 * setBarStepPx);
      expect([for (final s in sets) s.weightKg], [67.5, 70]);
      expect(sheetScroll.offset, 0);
      await _swipe(tester, _bar(0), 2 * setBarStepPx);
      expect([for (final s in sets) s.weightKg], [62.5, 70]);
      expect(find.byType(SetBarsEditor), findsOneWidget); // the sheet did not close
      expect(sheetScroll.offset, 0);
    });
  });

  group('accessibility', () {
    testWidgets('semantics: set N, weight, reps, increase / decrease actions', (tester) async {
      final handle = tester.ensureSemantics();
      final h = await _pump(tester, _sets([(10, 60), (8, 70)]));
      expect(
        tester.getSemantics(_bar(0)),
        isSemantics(
          label: 'Set 1',
          value: '60 kilograms, 10 reps',
          increasedValue: '62.5 kilograms, 10 reps',
          decreasedValue: '57.5 kilograms, 10 reps',
          isSelected: true,
          hasIncreaseAction: true,
          hasDecreaseAction: true,
          hasTapAction: true,
        ),
      );

      tester.semantics.increase(find.semantics.byLabel('Set 2'));
      await tester.pumpAndSettle();
      expect(_weights(h), [60, 72.5]);
      tester.semantics.customAction(
        find.semantics.byLabel('Set 1'),
        const CustomSemanticsAction(label: 'Increase reps'),
      );
      await tester.pumpAndSettle();
      expect(_reps(h), [11, 8]);
      tester.semantics.customAction(
        find.semantics.byLabel('Set 1'),
        const CustomSemanticsAction(label: 'Decrease weight'),
      );
      await tester.pumpAndSettle();
      expect(_weights(h), [57.5, 72.5]);
      expect(find.semantics.byLabel('Add set'), findsOne);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      handle.dispose();
    });

    testWidgets('large text (2x) lays out without overflow', (tester) async {
      await _pump(tester, _sets([(12, 102.5), (10, 105), (8, 107.5)]), textScale: 2);
      expect(tester.takeException(), isNull);
      expect(find.text('102.5'), findsOneWidget);
    });
  });

  group('goldens', () {
    setUpAll(_loadRealFonts);

    Future<void> golden(
      WidgetTester tester,
      String name,
      List<SetEntry> sets, {
      WeightRules rules = const WeightRules(),
      WeightUnit unit = WeightUnit.kg,
      SetBarMode mode = SetBarMode.weight,
      Brightness brightness = Brightness.light,
      double textScale = 1,
      int select = 0,
      Size size = const Size(412, 470),
    }) async {
      await _size(tester, size, 1.25);
      await tester.pumpWidget(
        _app(
          _Host(initial: sets, rules: rules, unit: unit, mode: mode),
          brightness: brightness,
          textScale: textScale,
        ),
      );
      await tester.pumpAndSettle();
      if (select != 0) {
        _editor(tester).select(select);
        await tester.pumpAndSettle();
      }
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/$name.png'));
    }

    testWidgets('3 bars kg', (tester) async {
      await golden(tester, 'set_bars_3_kg', _sets([(12, 40), (10, 45), (8, 50)]), select: 1);
    });

    testWidgets('5 bars lb, machine max', (tester) async {
      await golden(
        tester,
        'set_bars_5_lb',
        _sets([(12, 20), (10, 25), (10, 30), (8, 35), (6, 40)]),
        rules: const WeightRules(stepKg: 5, minKg: 5, maxKg: 50),
        unit: WeightUnit.lb,
      );
    });

    testWidgets('8 bars kg with bodyweight set', (tester) async {
      await golden(
        tester,
        'set_bars_8_kg',
        _sets([(15, null), (12, 20), (12, 22.5), (10, 25), (10, 27.5), (8, 30), (6, 32.5), (4, 35)]),
        select: 2,
      );
    });

    testWidgets('reps mode', (tester) async {
      await golden(tester, 'set_bars_reps', _sets([(15, 60), (12, 62.5), (10, 65), (8, 67.5)]), mode: SetBarMode.reps);
    });

    testWidgets('dark', (tester) async {
      await golden(
        tester,
        'set_bars_dark',
        _sets([(12, 40), (10, 45), (8, 50), (6, 55), (6, 55)]),
        brightness: Brightness.dark,
        select: 3,
      );
    });

    testWidgets('large text', (tester) async {
      await golden(
        tester,
        'set_bars_large_text',
        _sets([(12, 102.5), (10, 105), (8, 107.5)]),
        textScale: 1.8,
        size: const Size(412, 620),
      );
    });
  });
}
