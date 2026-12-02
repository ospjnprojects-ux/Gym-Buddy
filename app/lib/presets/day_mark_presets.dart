/// Reasons offered as chips in the day-mark sheet (ADDENDUM L).
library;

import '../day_marks.dart';

class DayMarkPreset {
  const DayMarkPreset(this.kind, this.label, this.reason);

  /// One of [markKinds].
  final String kind;

  /// Chip text.
  final String label;

  /// Stored reason text (editable by the user).
  final String reason;

  /// Excused by default (does not break a streak).
  bool get excusedByDefault => defaultExcusedKinds.contains(kind);
}

const dayMarkPresets = <DayMarkPreset>[
  DayMarkPreset(markRest, 'Rest day', 'Rest day'),
  DayMarkPreset(markSick, 'Sick', 'Not feeling well'),
  DayMarkPreset(markTravel, 'Travel', 'Travelling'),
  DayMarkPreset(markOverslept, 'Overslept', 'Overslept'),
  DayMarkPreset(markBusy, 'Busy', 'Too busy'),
  DayMarkPreset(markMissed, 'Missed class', 'Missed class'),
  DayMarkPreset(markOther, 'Other', ''),
];
