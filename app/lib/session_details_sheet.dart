import 'package:flutter/material.dart';

import 'past_session_screen.dart' show pastSpan;
import 'plan_fields.dart';
import 'workout_model.dart';

/// The chosen gym of [w] among [saved]; a gym that was since deleted from
/// the saved list is kept as a stand-in so the choice is not lost.
Gym? currentGym(Workout w, List<Gym> saved) {
  final id = w.gymId;
  if (id == null) return null;
  return saved.where((g) => g.id == id).firstOrNull ??
      Gym(id: id, name: w.gymName ?? 'Gym', lat: w.gymLat ?? 0, lon: w.gymLon ?? 0);
}

/// Edit name, date, start/end time, estimate and gym of a FINISHED session
/// (history). Applies the change to [w] via [editFinishedSession] and
/// returns true; the caller saves. Null/false = cancelled.
Future<bool> showSessionDetailsSheet(
  BuildContext context,
  Workout w, {
  List<Gym> gyms = const [],
}) async =>
    await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (_) => SessionDetailsSheet(workout: w, gyms: gyms),
    ) ==
    true;

class SessionDetailsSheet extends StatefulWidget {
  const SessionDetailsSheet({super.key, required this.workout, this.gyms = const []});
  final Workout workout;
  final List<Gym> gyms;

  @override
  State<SessionDetailsSheet> createState() => _SessionDetailsSheetState();
}

class _SessionDetailsSheetState extends State<SessionDetailsSheet> {
  Workout get w => widget.workout;
  late final _name = TextEditingController(text: w.name);
  late DateTime _date = DateTime.tryParse(w.date) ?? DateTime.now();
  late TimeOfDay _start = _tod(localMinuteOf(w.startAt) ?? 18 * 60);
  late TimeOfDay _end = _tod(localMinuteOf(w.endAt) ?? (localMinuteOf(w.startAt) ?? 18 * 60) + 60);
  late int? _estimate = w.estimatedMin;
  late List<Gym> _gyms = [
    ...widget.gyms,
    if (currentGym(w, widget.gyms) case final g? when !widget.gyms.any((x) => x.id == g.id)) g,
  ];
  late Gym? _gym = currentGym(w, widget.gyms);
  String? _error;

  static TimeOfDay _tod(int m) => TimeOfDay(hour: (m ~/ 60) % 24, minute: m % 60);
  static int _min(TimeOfDay t) => t.hour * 60 + t.minute;
  static String _hm(TimeOfDay t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: _date.isAfter(now) ? now : _date,
      firstDate: DateTime(now.year - 10),
      lastDate: now,
    );
    if (d != null && mounted) setState(() => _date = d);
  }

  Future<void> _pickTime(bool start) async {
    final t = await showTimePicker(context: context, initialTime: start ? _start : _end);
    if (t == null || !mounted) return;
    setState(() {
      start ? _start = t : _end = t;
      _error = null;
    });
  }

  void _save() {
    if (_min(_start) == _min(_end)) {
      setState(() => _error = 'The end time must differ from the start time');
      return;
    }
    editFinishedSession(
      w,
      name: _name.text,
      date: _date,
      startMinute: _min(_start),
      endMinute: _min(_end),
      estimatedMin: _estimate,
      gym: _gym,
      savedGyms: widget.gyms,
    );
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final nextDay = _min(_end) <= _min(_start);
    Widget label(String s) => Padding(
      padding: const EdgeInsets.fromLTRB(0, 14, 0, 6),
      child: Text(s, style: t.titleSmall),
    );
    Widget timeButton(String l, TimeOfDay v, bool start) => Expanded(
      child: OutlinedButton(
        key: ValueKey(start ? 'edit-start' : 'edit-end'),
        style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(56)),
        onPressed: () => _pickTime(start),
        child: Text('$l  ${_hm(v)}', style: const TextStyle(fontSize: 18)),
      ),
    );
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Text('Edit workout', style: t.titleLarge),
          ),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
              children: [
                TextField(
                  key: const ValueKey('edit-name'),
                  controller: _name,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Workout name',
                    border: OutlineInputBorder(),
                  ),
                ),
                label('When'),
                OutlinedButton.icon(
                  key: const ValueKey('edit-date'),
                  style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                  onPressed: _pickDate,
                  icon: const Icon(Icons.calendar_month),
                  label: Text(
                    '${weekdays[_date.weekday - 1]}, ${localDate(_date)}',
                    style: const TextStyle(fontSize: 18),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    timeButton('Start', _start, true),
                    const SizedBox(width: 8),
                    timeButton('End', _end, false),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    '${formatSpan(pastSpan(_start, _end))}${nextDay ? '  (ends the next day)' : ''}',
                    key: const ValueKey('edit-span'),
                    textAlign: TextAlign.center,
                    style: t.titleMedium,
                  ),
                ),
                if (_error != null)
                  Text(
                    _error!,
                    key: const ValueKey('edit-error'),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Theme.of(context).colorScheme.error),
                  ),
                label('Estimated (optional)'),
                EstimatePicker(
                  minutes: _estimate,
                  optional: true,
                  onChanged: (v) => setState(() => _estimate = v),
                ),
                label('Gym'),
                GymPicker(
                  gyms: _gyms,
                  selected: _gym,
                  onChanged: (g) => setState(() {
                    if (g != null && !_gyms.any((x) => x.id == g.id)) _gyms = [..._gyms, g];
                    _gym = g;
                  }),
                ),
              ],
            ),
          ),
          SafeArea(
            top: false,
            minimum: const EdgeInsets.fromLTRB(20, 4, 20, 12),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('Cancel'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: FilledButton.icon(
                    key: const ValueKey('edit-save'),
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                    onPressed: _save,
                    icon: const Icon(Icons.check),
                    label: const Text('Save changes', style: TextStyle(fontSize: 17)),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
