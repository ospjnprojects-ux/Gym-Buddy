import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:uuid/uuid.dart';

import 'checkin_model.dart';
import 'media_store.dart';

const maxVoice = Duration(minutes: 5);

/// Tap to start, tap to stop (auto-stops at 5 min). Shows a live level
/// meter and the elapsed time; the finished AAC .m4a goes to private storage
/// and is handed to [onRecorded].
class VoiceRecorder extends StatefulWidget {
  const VoiceRecorder({
    super.key,
    required this.onRecorded,
    this.label = 'Record voice note',
    this.forFeedback = false,
  });
  final void Function(MediaRef ref) onRecorded;
  final String label;

  /// Feedback voice notes upload; check-in voice notes stay on this phone.
  final bool forFeedback;

  @override
  State<VoiceRecorder> createState() => _VoiceRecorderState();
}

class _VoiceRecorderState extends State<VoiceRecorder> {
  AudioRecorder? _rec;
  StreamSubscription<Amplitude>? _amp;
  Timer? _tick;
  DateTime? _started;
  final _levels = <double>[];
  String? _error;
  bool _busy = false;

  bool get _recording => _started != null;

  @override
  void dispose() {
    _tick?.cancel();
    _amp?.cancel();
    final r = _rec;
    if (r != null) {
      if (_recording) r.cancel().catchError((_) {});
      r.dispose().catchError((_) {});
    }
    super.dispose();
  }

  Future<void> _toggle() async {
    if (_busy) return;
    _busy = true;
    try {
      _recording ? await _stop() : await _start();
    } finally {
      _busy = false;
    }
  }

  Future<void> _start() async {
    final rec = _rec ??= AudioRecorder();
    try {
      // The permission dialog may outlive the sheet: check mounted after
      // every await (setState on a disposed widget crashed in 0.6.x).
      final allowed = await rec.hasPermission();
      if (!mounted) return;
      if (!allowed) {
        setState(
          () => _error =
              'Microphone access was denied. Allow Microphone for Gym Buddy in the '
              'phone settings to record voice notes.',
        );
        return;
      }
      final path = p.join((await getTemporaryDirectory()).path, '${const Uuid().v4()}.m4a');
      if (!mounted) return;
      await rec.start(
        const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 64000, sampleRate: 44100),
        path: path,
      );
      if (!mounted) {
        rec.cancel().catchError((_) {});
        return;
      }
      _amp = rec.onAmplitudeChanged(const Duration(milliseconds: 120)).listen((a) {
        if (!mounted) return;
        // dBFS (-60..0) -> 0..1
        final v = ((a.current + 60) / 60).clamp(0.05, 1.0);
        setState(() {
          _levels.add(v);
          if (_levels.length > 48) _levels.removeAt(0);
        });
      });
      setState(() {
        _error = null;
        _levels.clear();
        _started = DateTime.now();
      });
      _tick = Timer.periodic(const Duration(milliseconds: 500), (_) {
        if (!mounted) return;
        if (DateTime.now().difference(_started!) >= maxVoice) {
          _toggle();
        } else {
          setState(() {});
        }
      });
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not start recording: $e');
    }
  }

  Future<void> _stop() async {
    _tick?.cancel();
    await _amp?.cancel();
    _amp = null;
    final started = _started;
    if (started == null) return;
    final secs = DateTime.now().difference(started).inSeconds;
    if (mounted) setState(() => _started = null);
    try {
      final path = await _rec?.stop();
      if (path == null || !File(path).existsSync()) return;
      if (secs < 1 || !mounted) {
        await File(path).delete();
        return;
      }
      final ref = await MediaStore.instance.adopt(
        path,
        kindVoice,
        durationS: secs,
        forFeedback: widget.forFeedback,
      );
      // Sheet closed while saving: nobody will reference it, drop it.
      if (!mounted) {
        await MediaStore.instance.discard(ref);
        return;
      }
      widget.onRecorded(ref);
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not save the recording: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final secs = _recording ? DateTime.now().difference(_started!).inSeconds : 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FilledButton.icon(
          key: const ValueKey('voice-record'),
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(56),
            backgroundColor: _recording ? scheme.error : null,
          ),
          onPressed: _toggle,
          icon: Icon(_recording ? Icons.stop : Icons.mic),
          label: Text(
            _recording
                ? 'Stop  ${_clock(secs)} / ${_clock(maxVoice.inSeconds)}'
                : widget.label,
          ),
        ),
        if (_recording)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: SizedBox(
              height: 36,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  for (final l in _levels)
                    Expanded(
                      child: Container(
                        margin: const EdgeInsets.symmetric(horizontal: 1),
                        height: 36 * l,
                        decoration: BoxDecoration(
                          color: scheme.primary,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(_error!, style: TextStyle(color: scheme.error)),
          ),
      ],
    );
  }
}

String _clock(int s) => '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';

/// Play/pause + seek for one voice note. Only a feedback voice note that is
/// missing on this phone is fetched from the server ([feedback]).
class VoicePlayer extends StatefulWidget {
  const VoicePlayer({super.key, required this.media, this.trailing, this.feedback = false});
  final MediaRef media;
  final bool feedback;
  final Widget? trailing;

  @override
  State<VoicePlayer> createState() => _VoicePlayerState();
}

class _VoicePlayerState extends State<VoicePlayer> {
  AudioPlayer? _p;
  final _subs = <StreamSubscription<Object?>>[];
  Duration _pos = Duration.zero, _len = Duration.zero;
  bool _playing = false, _loading = false;
  String? _error;

  /// Created on the first play: a list of voice notes holds no players.
  AudioPlayer get _player => _p ??= () {
    final p = AudioPlayer();
    void set(VoidCallback f) {
      if (mounted) setState(f);
    }

    _subs
      ..add(p.onPositionChanged.listen((d) => set(() => _pos = d)))
      ..add(p.onDurationChanged.listen((d) => set(() => _len = d)))
      ..add(p.onPlayerStateChanged.listen((st) => set(() => _playing = st == PlayerState.playing)))
      ..add(p.onPlayerComplete.listen((_) => set(() => _pos = Duration.zero)));
    return p;
  }();

  @override
  void initState() {
    super.initState();
    final s = widget.media.durationS;
    if (s != null) _len = Duration(seconds: s);
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _p?.dispose();
    super.dispose();
  }

  Future<void> _toggle() async {
    if (_playing) {
      await _player.pause();
      return;
    }
    if (_player.source == null) {
      setState(() => _loading = true);
      final f = await MediaStore.instance.local(widget.media, download: widget.feedback);
      if (!mounted) return;
      setState(() => _loading = false);
      if (f == null) {
        setState(() => _error = widget.feedback ? 'Not on this phone yet - sync to fetch it' : 'This recording is not on this phone');
        return;
      }
      try {
        await _player.setSource(DeviceFileSource(f.path));
      } catch (_) {
        if (mounted) setState(() => _error = 'Could not play this voice note');
        return;
      }
    }
    try {
      await _player.resume();
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not play this voice note');
    }
  }

  @override
  Widget build(BuildContext context) {
    final max = _len.inMilliseconds <= 0 ? 1.0 : _len.inMilliseconds.toDouble();
    return Row(
      children: [
        IconButton.filledTonal(
          iconSize: 28,
          tooltip: _playing ? 'Pause' : 'Play',
          onPressed: _loading ? null : _toggle,
          icon: _loading
              ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
              : Icon(_playing ? Icons.pause : Icons.play_arrow),
        ),
        Expanded(
          child: _error != null
              ? Text(_error!, style: Theme.of(context).textTheme.bodySmall)
              : Slider(
                  value: _pos.inMilliseconds.clamp(0, max).toDouble(),
                  max: max,
                  onChanged: _p?.source == null
                      ? null
                      : (v) => _player.seek(Duration(milliseconds: v.round())),
                ),
        ),
        Text(_clock((_playing || _pos > Duration.zero ? _pos : _len).inSeconds)),
        ?widget.trailing,
      ],
    );
  }
}
