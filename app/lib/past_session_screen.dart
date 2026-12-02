import 'package:flutter/material.dart';

import 'drag_delete.dart';
import 'plan_fields.dart';
import 'workout_db.dart';
import 'workout_model.dart';
import 'workout_widgets.dart';

int _minutes(TimeOfDay t) => t.hour * 60 + t.minute;

String _hm(TimeOfDay t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// Length of a past session from local start/end times; an end at or
/// before the start crosses midnight.
Duration pastSpan(TimeOfDay start, TimeOfDay end) {
  var m = _minutes(end) - _minutes(start);
  if (m <= 0) m += 24 * 60;
  return Duration(minutes: m);
}

/// "Add past workout" (ADDENDUM H): name, date, start/end time (may cross
/// midnight), optional estimate, gym, exercises via the usual sheet. Saved
/// as done + manual; at the gym when a saved gym is chosen. Pops true.
class PastSessionScreen extends StatefulWidget {
  const PastSessionScreen({super.key, this.date, this.now, this.session, this.saver});

  /// A saved session to log (prefills name, items, estimate; copies colour/icon).
  final Routine? session;

  /// Persists the workout (default: the local database).
  final Future<void> Function(Workout w)? saver;

  /// The day to log (Today: "Log a workout for this day"); default today.
  final DateTime? date;

  /// Clock override for tests; defaults to the real time.
  final DateTime? now;

  @override
  State<PastSessionScreen> createState() => _PastSessionScreenState();
}

class _PastSessionScreenState extends State<PastSessionScreen> {
  final _name = TextEditingController();
  final _exercises = <Exercise>[];
  late DateTime _date = widget.now ?? DateTime.now();
  TimeOfDay _start = const TimeOfDay(hour: 18, minute: 0);
  TimeOfDay _end = const TimeOfDay(hour: 19, minute: 0);
  int? _estimate;
  Gym? _gym;
  List<Gym> _gyms = const [];
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final now = widget.now ?? DateTime.now();
    _end = TimeOfDay(hour: now.hour, minute: now.minute - now.minute % 5);
    _start = TimeOfDay(hour: (now.hour + 23) % 24, minute: _end.minute);
    if (now.hour == 0) _date = now.subtract(const Duration(days: 1));
    final d = widget.date;
    if (d != null && !DateTime(d.year, d.month, d.day).isAfter(now)) _date = d;
    final r = widget.session;
    if (r != null) {
      _name.text = r.name;
      _estimate = r.estimatedMin;
      _exercises.addAll(r.exercises.map((e) => e.fresh()));
      _start = const TimeOfDay(hour: 18, minute: 0);
      final m = (18 * 60 + (r.estimatedMin ?? 60)) % (24 * 60);
      _end = TimeOfDay(hour: m ~/ 60, minute: m % 60);
    }
    GymDb.instance.all().then((g) {
      if (mounted) setState(() => _gyms = g);
    }, onError: (_) {});
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final now = widget.now ?? DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(now.year - 5),
      lastDate: now,
    );
    if (d != null && mounted) setState(() => _date = d);
  }

  Future<void> _pickTime(bool start) async {
    final t = await showTimePicker(context: context, initialTime: start ? _start : _end);
    if (t == null || !mounted) return;
    setState(() => start ? _start = t : _end = t);
  }

  Future<void> _save() async {
    if (_minutes(_start) == _minutes(_end)) {
      snack(context, 'The end time must differ from the start time');
      return;
    }
    setState(() => _saving = true);
    final w = pastSession(
      name: _name.text,
      date: _date,
      startMinute: _minutes(_start),
      endMinute: _minutes(_end),
      estimatedMin: _estimate,
      gym: _gym,
      exercises: _exercises,
      session: widget.session,
    );
    try {
      await (widget.saver ?? WorkoutDb.instance.save)(w);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        snack(context, 'Could not save: $e');
      }
    }
  }

  Widget _form(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final span = pastSpan(_start, _end);
    final nextDay = _minutes(_end) <= _minutes(_start);
    Widget label(String s) => Padding(
      padding: const EdgeInsets.fromLTRB(0, 14, 0, 6),
      child: Text(s, style: t.titleSmall),
    );
    Widget timeButton(String l, TimeOfDay v, bool start) => Expanded(
      child: OutlinedButton(
        key: ValueKey(start ? 'past-start' : 'past-end'),
        style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(56)),
        onPressed: () => _pickTime(start),
        child: Text('$l  ${_hm(v)}', style: const TextStyle(fontSize: 18)),
      ),
    );
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _name,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Workout name',
                hintText: 'e.g. Evening workout',
                border: OutlineInputBorder(),
              ),
            ),
            label('When'),
            OutlinedButton.icon(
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
                '${formatSpan(span)}${nextDay ? '  (ends the next day)' : ''}',
                key: const ValueKey('past-span'),
                textAlign: TextAlign.center,
                style: t.titleMedium,
              ),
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
            label('Exercises'),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => DustbinScope(
    child: Scaffold(
      appBar: AppBar(title: const Text('Log a workout')),
      body: ExerciseList(
        items: _exercises,
        save: () async {}, // saved with the session
        onChanged: () => setState(() {}),
        header: _form(context),
      ),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: FilledButton.icon(
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
          onPressed: _saving ? null : _save,
          icon: const Icon(Icons.check),
          label: const Text('Save workout', style: TextStyle(fontSize: 18)),
        ),
      ),
    ),
  );
}
