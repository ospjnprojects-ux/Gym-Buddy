/// ADDENDUM G1-C: the deep link from the home-screen food widget's camera
/// button into GymBuddy's scan flow (food_flow.dart openScanFlow: barcode
/// scanner, scan tray or guided capture, then the diary).
///
/// The button is an ordinary widget launch intent (Notifier.launchIntent,
/// origin 'widget', action [FoodScanRouter.action]); MainActivity queues it
/// (cold start and warm start alike) and the reminder hub drains the queue
/// once the signed-in home screen is up, handing this action here. Signed
/// out, the hub is not attached: the tap simply opens the app (login), and a
/// request older than [FoodScanRouter.maxAge] is dropped instead of popping a
/// camera long after the tap.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../db.dart' show Scope;
import '../food_flow/food_flow.dart' show openScanFlow;
import '../food_model.dart';

/// The scan flow for [date] from [context] (below the root navigator).
typedef ScanFlow = Future<void> Function(BuildContext context, String date);

/// What the widget's camera button opens: agent B's scan flow (camera ->
/// known product: the scan tray; unknown: the guided label capture of
/// guided_capture.dart), then the entry goes into today's diary.
Future<void> openFoodScanFlow(BuildContext context, String date) async {
  final x = await openScanFlow(context, date: date);
  if (x == null) return;
  x.date = date;
  await FoodDb.instance.save(x);
  if (context.mounted) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text('${x.name} added to today')));
  }
}

/// The first (root) Navigator of the app, found without importing main.dart.
NavigatorState? rootNavigator() {
  NavigatorState? found;
  void visit(Element e) {
    if (found != null) return;
    if (e is StatefulElement && e.state is NavigatorState) {
      found = e.state as NavigatorState;
      return;
    }
    e.visitChildren(visit);
  }

  try {
    WidgetsBinding.instance.rootElement?.visitChildren(visit);
  } catch (_) {}
  return found;
}

class FoodScanRouter {
  FoodScanRouter({ScanFlow? flow, NavigatorState? Function()? navigator, bool Function()? signedIn, DateTime Function()? clock})
    : flow = flow ?? openFoodScanFlow,
      navigator = navigator ?? rootNavigator,
      signedIn = signedIn ?? (() => Scope.uid.isNotEmpty),
      clock = clock ?? DateTime.now;

  /// The widget launch action (also the key the hub diverts on).
  static const action = 'food_scan';

  /// A tap older than this is not acted on (e.g. it waited behind a login).
  static const maxAge = Duration(minutes: 2);

  static FoodScanRouter? _current;
  static FoodScanRouter get instance => _current ??= FoodScanRouter();
  static set instance(FoodScanRouter r) => _current = r;
  static void resetForTests() => _current = null;

  final ScanFlow flow;
  final NavigatorState? Function() navigator;
  final bool Function() signedIn;
  final DateTime Function() clock;

  bool _open = false;

  /// What happened to the last request (diagnostics and tests).
  String lastOutcome = '';

  /// One camera-button tap made at [at] (null = now). Returns true when the
  /// scan flow was opened.
  Future<bool> request({DateTime? at}) async {
    final now = clock();
    if (at != null && now.difference(at) > maxAge) return _done('stale');
    if (!signedIn()) return _done('signed_out');
    if (_open) return _done('already_open');
    // Cold start: the home screen may still be building its first frame.
    NavigatorState? nav;
    for (var i = 0; i < 30; i++) {
      nav = navigator();
      final ctx = nav?.overlay?.context;
      if (ctx != null && ctx.mounted) break;
      nav = null;
      try {
        await WidgetsBinding.instance.endOfFrame;
      } catch (_) {
        break;
      }
    }
    final ctx = nav?.overlay?.context;
    if (ctx == null || !ctx.mounted) return _done('no_navigator');
    _open = true;
    lastOutcome = 'opened';
    unawaited(
      flow(ctx, ymd(clock()))
          .catchError((Object e) => debugPrint('food scan: ${e.runtimeType}'))
          .whenComplete(() => _open = false),
    );
    return true;
  }

  bool _done(String why) {
    lastOutcome = why;
    return false;
  }
}
