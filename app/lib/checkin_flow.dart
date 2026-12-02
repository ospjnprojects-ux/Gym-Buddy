import 'package:flutter/material.dart';

import 'checkin_model.dart';
import 'drag_delete.dart';
import 'media_store.dart';
import 'media_view.dart';
import 'steppers.dart' show RepeatButton, typeNumber;
import 'units.dart';
import 'voice.dart';
import 'workout_model.dart' show bodyWeightText;

/// End-of-session check-in (ADDENDUM I-A). [edit] = false: a 4-step flow
/// (photo, body weight, note + voice, video), every step optional, with a
/// prominent Skip and Save. [edit] = true: every section on one page.
/// Returns the check-in (maybe empty) or null when skipped/cancelled; media
/// captured in a cancelled sheet is discarded. Media is removed by holding
/// and dragging it to the bin at the top (single delete rule).
/// [only]: add ONE kind to an existing (e.g. old) workout: the sheet shows
/// just that part; photo / video open the camera right away.
Future<Checkin?> showCheckinSheet(
  BuildContext context, {
  Checkin? initial,
  bool edit = false,
  double? lastWeight,
  CheckinPart? only,
}) => showModalBottomSheet<Checkin>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  builder: (_) => CheckinSheet(initial: initial, edit: edit || only != null, lastWeight: lastWeight, only: only),
);

/// What can be added to a workout after the fact.
enum CheckinPart { photo, video, voice, note, weight }

String checkinPartLabel(CheckinPart p) => switch (p) {
  CheckinPart.photo => 'Photo',
  CheckinPart.video => 'Video',
  CheckinPart.voice => 'Voice note',
  CheckinPart.note => 'Note',
  CheckinPart.weight => 'Weight',
};

/// The capture functions (the camera); tests replace them.
class CheckinCapture {
  static Future<Capture> Function() photo = capturePhoto;
  static Future<Capture> Function() video = captureVideo;
}

class CheckinSheet extends StatefulWidget {
  const CheckinSheet({super.key, this.initial, this.edit = false, this.lastWeight, this.only});
  final Checkin? initial;
  final bool edit;
  final double? lastWeight;
  final CheckinPart? only;

  @override
  State<CheckinSheet> createState() => _CheckinSheetState();
}

const _steps = ['Photo', 'Body weight', 'Note', 'Video'];

class _CheckinSheetState extends State<CheckinSheet> {
  late final Checkin c = widget.initial?.copy() ?? Checkin();
  late final _note = TextEditingController(text: c.note);
  late double _weight = c.bodyWeightKg ?? widget.lastWeight ?? 70;
  late bool _weightSet = c.bodyWeightKg != null;
  final _created = <MediaRef>[], _removed = <MediaRef>[];
  int _step = 0;
  bool _capturing = false;
  String? _error;
  bool _saved = false;

  @override
  void initState() {
    super.initState();
    // Adding a photo / video to a workout: straight to the camera.
    final only = widget.only;
    if (only == CheckinPart.photo || only == CheckinPart.video) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _capture(only == CheckinPart.photo ? CheckinCapture.photo : CheckinCapture.video);
      });
    }
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Checkin _result() {
    c
      ..note = _note.text.trim()
      ..bodyWeightKg = _weightSet ? _weight : null;
    return c;
  }

  Future<void> _save() async {
    _saved = true;
    for (final m in _removed) {
      try {
        _created.any((x) => x.id == m.id)
            ? await MediaStore.instance.discard(m)
            : await MediaStore.instance.markDeleted(m);
      } catch (_) {} // never trap the user in the sheet
    }
    if (mounted) Navigator.pop(context, _result());
  }

  /// Leaving without saving: nothing captured here is kept.
  void _discardNew() {
    if (_saved) return;
    for (final m in _created) {
      MediaStore.instance.discard(m).catchError((_) {});
    }
  }

  void _add(MediaRef m) => setState(() {
    _created.add(m);
    c.listFor(m.kind).add(m);
  });

  void _remove(MediaRef m) => setState(() {
    c.remove(m.id);
    _removed.add(m);
  });

  Future<void> _capture(Future<Capture> Function() f) async {
    if (_capturing) return;
    setState(() {
      _capturing = true;
      _error = null;
    });
    final r = await f();
    if (!mounted) {
      // Sheet gone while the camera was open: the capture has no owner.
      if (r.ref != null) MediaStore.instance.discard(r.ref!).catchError((_) {});
      return;
    }
    setState(() {
      _capturing = false;
      _error = r.error;
    });
    if (r.ref != null) _add(r.ref!);
  }

  void _setWeight(double kg) => setState(() {
    _weight = kg;
    _weightSet = true;
  });

  Widget _drag(MediaRef m, Widget child) => DeleteDraggable(
    key: ValueKey('drag-${m.id}'),
    intent: DeleteIntent('media', () => _remove(m)),
    stretch: m.kind != kindPhoto,
    child: child,
  );

  Widget _bigButton(IconData icon, String label, VoidCallback? onTap, {Key? key}) =>
      FilledButton.tonalIcon(
        key: key,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(64)),
        onPressed: _capturing ? null : onTap,
        icon: Icon(icon, size: 28),
        label: Text(label, style: const TextStyle(fontSize: 17)),
      );

  Widget _hint(String s) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Text(s, style: Theme.of(context).textTheme.bodySmall),
  );

  List<Widget> _photo() => [
    if (c.photos.isNotEmpty)
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [for (final m in c.photos) _drag(m, PhotoThumb(media: m, size: 96))],
      ),
    const SizedBox(height: 8),
    _bigButton(
      Icons.photo_camera,
      c.photos.isEmpty ? 'Take progress photo' : 'Take another photo',
      () => _capture(CheckinCapture.photo),
      key: const ValueKey('checkin-photo'),
    ),
    _hint('Photos, voice and video stay on this phone only (not in the gallery, never uploaded).'),
  ];

  /// One 0.1 step in the Settings unit (storage stays kg).
  double _stepIn(double kg, int dir) {
    if (UnitSetting.unit.value == WeightUnit.kg) return stepBodyWeight(kg, dir * 0.1);
    final lb = ((kgToLb(kg) * 10).round() + dir) / 10;
    return storedKg(lb, WeightUnit.lb).clamp(20.0, 400.0);
  }

  List<Widget> _weightSection() {
    final t = Theme.of(context).textTheme;
    final unit = UnitSetting.unit.value;
    return [
      Row(
        children: [
          RepeatButton(icon: Icons.remove, onStep: () => _setWeight(_stepIn(_weight, -1))),
          Expanded(
            child: InkWell(
              onTap: () async {
                final shown = double.parse((unit == WeightUnit.kg ? _weight : kgToLb(_weight)).toStringAsFixed(1));
                final v = await typeNumber(context, 'Body weight (${unitLabel(unit)})', shown, decimal: true);
                if (v == null || !mounted) return;
                final kg = storedKg(v.toDouble(), unit);
                _setWeight(unit == WeightUnit.kg ? stepBodyWeight(kg, 0) : kg.clamp(20.0, 400.0));
              },
              child: Text(
                bodyWeightText(_weight),
                key: const ValueKey('checkin-weight'),
                textAlign: TextAlign.center,
                style: t.displaySmall?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: _weightSet ? null : Theme.of(context).colorScheme.outline,
                ),
              ),
            ),
          ),
          RepeatButton(icon: Icons.add, onStep: () => _setWeight(_stepIn(_weight, 1))),
        ],
      ),
      if (!_weightSet)
        Center(
          child: TextButton(
            onPressed: () => _setWeight(_weight),
            child: Text(
              widget.lastWeight == null
                  ? 'Tap -/+ or here to log your weight'
                  : 'Same as last time (${bodyWeightText(widget.lastWeight!)})',
            ),
          ),
        )
      else
        _hint('Logged. Shown on the Progress weight chart.'),
    ];
  }

  List<Widget> _noteSection({bool text = true, bool voice = true}) => [
    if (text)
    TextField(
      key: const ValueKey('checkin-note'),
      autofocus: widget.only == CheckinPart.note,
      controller: _note,
      minLines: 2,
      maxLines: 5,
      textCapitalization: TextCapitalization.sentences,
      decoration: const InputDecoration(
        labelText: 'How did it go?',
        border: OutlineInputBorder(),
      ),
    ),
    if (text && voice) const SizedBox(height: 12),
    if (voice) ...[
      for (final m in c.voice)
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: _drag(m, Card(margin: EdgeInsets.zero, child: VoicePlayer(media: m))),
        ),
      VoiceRecorder(onRecorded: _add),
    ],
  ];

  List<Widget> _onlySection(CheckinPart p) => switch (p) {
    CheckinPart.photo => _photo(),
    CheckinPart.video => _video(),
    CheckinPart.voice => _noteSection(text: false),
    CheckinPart.note => _noteSection(voice: false),
    CheckinPart.weight => _weightSection(),
  };

  List<Widget> _video() => [
    for (final m in c.videos)
      _drag(
        m,
        Card(
          margin: const EdgeInsets.only(bottom: 6),
          child: ListTile(
            leading: const Icon(Icons.movie_outlined),
            title: Text('Video${m.durationS == null ? '' : '  ${m.durationS}s'}'),
            subtitle: Text('${(m.bytes / (1 << 20)).toStringAsFixed(1)} MB'),
            onTap: () => Navigator.of(
              context,
            ).push(MaterialPageRoute(builder: (_) => VideoPage(media: m))),
          ),
        ),
      ),
    _bigButton(
      Icons.videocam,
      'Record video (max 60 s)',
      () => _capture(CheckinCapture.video),
      key: const ValueKey('checkin-video'),
    ),
  ];

  List<Widget> _section(int i) => switch (i) {
    0 => _photo(),
    1 => _weightSection(),
    2 => _noteSection(),
    _ => _video(),
  };

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final edit = widget.edit;
    final last = _step == _steps.length - 1;
    final only = widget.only;
    final body = <Widget>[
      if (only != null)
        ..._onlySection(only)
      else if (edit)
        for (var i = 0; i < _steps.length; i++) ...[
          Padding(
            padding: const EdgeInsets.only(top: 16, bottom: 8),
            child: Text(_steps[i], style: t.titleMedium),
          ),
          ..._section(i),
        ]
      else ...[
        Row(
          children: [
            for (var i = 0; i < _steps.length; i++)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: ChoiceChip(
                    showCheckmark: false,
                    label: Text('${i + 1}', textAlign: TextAlign.center),
                    selected: i == _step,
                    onSelected: (_) => setState(() => _step = i),
                  ),
                ),
              ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(top: 12, bottom: 12),
          child: Text(_steps[_step], style: t.headlineSmall),
        ),
        ..._section(_step),
      ],
      if (_capturing) const Padding(padding: EdgeInsets.only(top: 8), child: LinearProgressIndicator()),
      if (_error != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ),
    ];
    final big = const Size.fromHeight(56);
    return PopScope(
      onPopInvokedWithResult: (didPop, result) {
        if (didPop && result == null) _discardNew();
      },
      child: DustbinScope(
        child: Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Text(
                  only != null
                      ? 'Add ${checkinPartLabel(only).toLowerCase()}'
                      : edit
                      ? 'Edit check-in'
                      : 'Check-in',
                  style: t.titleLarge,
                ),
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                  children: body,
                ),
              ),
              SafeArea(
                top: false,
                minimum: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        key: const ValueKey('checkin-skip'),
                        style: OutlinedButton.styleFrom(minimumSize: big),
                        onPressed: () => Navigator.pop(context),
                        child: Text(edit ? 'Cancel' : 'Skip'),
                      ),
                    ),
                    if (!edit && !last) ...[
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.tonal(
                          key: const ValueKey('checkin-next'),
                          style: FilledButton.styleFrom(minimumSize: big),
                          onPressed: () => setState(() => _step++),
                          child: const Text('Next'),
                        ),
                      ),
                    ],
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton(
                        key: const ValueKey('checkin-save'),
                        style: FilledButton.styleFrom(minimumSize: big),
                        onPressed: _save,
                        child: const Text('Save'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
