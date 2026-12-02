/// Breadcrumbs for problem reports (ADDENDUM D2-A): the last screens / routes
/// and KINDS of actions, never values. A name is reduced to letters, digits,
/// '_' and '.', max 60 characters, and then redacted; nothing the user typed
/// can get in because callers only pass class or route names.
library;

import 'package:flutter/widgets.dart';

import 'redact.dart';

const maxBreadcrumbs = 30;

class Crumb {
  const Crumb(this.t, this.kind, this.name);

  /// UTC time.
  final DateTime t;

  /// 'route' (push / pop / replace), 'app' (resumed / paused), 'action', 'error'.
  final String kind;
  final String name;

  Map<String, Object?> toJson() => {'t': t.toUtc().toIso8601String(), 'kind': kind, 'name': name};

  static Crumb? fromJson(Object? j) {
    if (j is! Map) return null;
    final t = DateTime.tryParse('${j['t']}');
    if (t == null) return null;
    return Crumb(t.toUtc(), cleanCrumb('${j['kind']}'), cleanCrumb('${j['name']}'));
  }
}

/// Letters, digits, '_', '.', '-', ' ' only, max 60, redacted.
String cleanCrumb(String s) {
  final c = s.replaceAll(RegExp(r'[^A-Za-z0-9_. \-]'), '');
  final cut = c.length > 60 ? c.substring(0, 60) : c;
  return redact(cut.trim());
}

/// The app-wide ring (newest last).
class Breadcrumbs {
  Breadcrumbs({DateTime Function()? clock}) : clock = clock ?? DateTime.now;
  DateTime Function() clock;

  static Breadcrumbs instance = Breadcrumbs();

  final _ring = <Crumb>[];

  /// The screen on top of the navigator ('' before the first route).
  String currentScreen = '';

  List<Crumb> get all => List.unmodifiable(_ring);

  void add(String kind, String name) {
    final n = cleanCrumb(name);
    if (n.isEmpty) return;
    _ring.add(Crumb(clock().toUtc(), cleanCrumb(kind), n));
    if (_ring.length > maxBreadcrumbs) _ring.removeRange(0, _ring.length - maxBreadcrumbs);
  }

  /// Records a KIND of user action ('sync', 'scan', 'save'): never a value.
  static void action(String kind) => instance.add('action', kind);

  void clear() {
    _ring.clear();
    currentScreen = '';
  }

  static void resetForTests() => instance = Breadcrumbs();
}

/// Widget names the observer skips when looking for the screen of a route.
const _framework = {
  'Semantics', 'Builder', 'Material', 'Scaffold', 'DustbinScope', 'PopScope', 'Title', 'Focus', //
  'FocusScope', 'Actions', 'Shortcuts', 'Listener', 'RepaintBoundary', 'IgnorePointer', 'Offstage',
  'PageStorage', 'AnimatedBuilder', 'ListenableBuilder', 'FadeTransition', 'SlideTransition',
  'DecoratedBoxTransition', 'MediaQuery', 'Padding', 'Container', 'SafeArea', 'Center', 'Align',
};

/// Name of the first app widget below [context] that looks like a screen
/// (class name ending in Screen / Page / Compose / Sheet / Flow / Review /
/// Editor / Dialog / View / Shell / Gate), else ''. Bounded walk.
String screenNameBelow(BuildContext? context) {
  if (context == null) return '';
  var found = '';
  var visited = 0;
  final suffix = RegExp(r'(Screen|Page|Compose|Sheet|Flow|Review|Editor|Dialog|View|Shell|Gate|Wizard)$');
  void visit(Element e) {
    if (found.isNotEmpty || visited > 400) return;
    visited++;
    final n = e.widget.runtimeType.toString().split('<').first;
    if (!_framework.contains(n) && suffix.hasMatch(n)) {
      found = n;
      return;
    }
    e.visitChildElements(visit);
  }

  try {
    (context as Element).visitChildElements(visit);
  } catch (_) {}
  return found;
}

/// Installed on the app's navigator: records route changes as breadcrumbs
/// (route names or the screen class name only) and keeps [Breadcrumbs.currentScreen].
class DiagNavigatorObserver extends NavigatorObserver {
  DiagNavigatorObserver({Breadcrumbs Function()? crumbs}) : _crumbs = crumbs ?? (() => Breadcrumbs.instance);
  final Breadcrumbs Function() _crumbs;

  String _nameNow(Route<dynamic>? r) {
    if (r == null) return '';
    final n = r.settings.name;
    if (n != null && n.isNotEmpty && n != '/') return n;
    if (r is ModalRoute) {
      final s = screenNameBelow(r.subtreeContext);
      if (s.isNotEmpty) return s;
    }
    return '';
  }

  String _fallback(Route<dynamic>? r) => switch (r) {
    PopupRoute() => 'popup',
    _ when r?.settings.name == '/' => 'home',
    _ => 'route',
  };

  /// The route's screen is only built after the push: name it next frame.
  void _named(Route<dynamic>? r, void Function(String name) then) {
    final now = _nameNow(r);
    if (now.isNotEmpty) {
      then(now);
      return;
    }
    try {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final later = _nameNow(r);
        then(later.isEmpty ? _fallback(r) : later);
      });
    } catch (_) {
      then(_fallback(r));
    }
  }

  void _top(Route<dynamic>? r) => _named(r, (n) => _crumbs().currentScreen = n);

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _named(route, (n) {
      _crumbs().add('route', 'push $n');
      _crumbs().currentScreen = n;
    });
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _named(route, (n) => _crumbs().add('route', 'pop $n'));
    _top(previousRoute);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _crumbs().add('route', 'remove');
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    _named(newRoute, (n) {
      _crumbs().add('route', 'replace $n');
      _crumbs().currentScreen = n;
    });
  }
}
