/// Compatibility layer: "Routines" are SESSIONS in the UI since 0.7.0
/// (ADDENDUM L glossary). The library itself lives in sessions_library.dart.
library;

import 'package:flutter/material.dart';

import 'sessions_library.dart';
import 'timeline/item_count.dart';
import 'workout_model.dart';

export 'sessions_library.dart';

/// "5 ex: Bench, Squat, Row" (count with caption, then the first names).
String routineSubtitle(Routine r) {
  final names = r.exercises.map((e) => e.name).take(4).join(', ');
  return '${countLabel(r.exercises)}${names.isEmpty ? '' : ': $names'}';
}

/// The old Routines tab: now the sessions library.
class RoutinesScreen extends StatelessWidget {
  const RoutinesScreen({super.key});

  @override
  Widget build(BuildContext context) => const SessionsLibraryScreen();
}

/// The old routine editor: now the session editor.
class RoutineEditor extends StatelessWidget {
  const RoutineEditor({super.key, required this.routine});
  final Routine routine;

  @override
  Widget build(BuildContext context) => SessionEditorScreen(routine: routine);
}
