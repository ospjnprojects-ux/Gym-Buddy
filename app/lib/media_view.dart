import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:video_player/video_player.dart';

import 'checkin_model.dart';
import 'gallery_saver.dart';
import 'media_store.dart';

/// Result of a capture: the stored media, or a plain-language problem.
typedef Capture = ({MediaRef? ref, String? error});

String _pickerError(Object e, String what) {
  final code = e is PlatformException ? e.code : '';
  if (code.contains('denied') || code.contains('access')) {
    return 'Camera access was denied. Allow Camera for Gym Buddy in the phone '
        'settings to add a $what.';
  }
  return 'Could not take the $what: ${e is PlatformException ? e.message ?? e.code : e}';
}

/// Camera photo: max 1600 px long edge, JPEG quality 80, max 8 MB. Returns
/// the temp file path (null path + null error = cancelled). Shared by the
/// check-in and the label capture (which keeps the full metadata).
Future<({String? path, String? error})> takeCameraPhoto({
  bool fullMetadata = false,
  String what = 'photo',
}) async {
  try {
    final x = await ImagePicker().pickImage(
      source: ImageSource.camera,
      maxWidth: 1600,
      maxHeight: 1600,
      imageQuality: 80,
      requestFullMetadata: fullMetadata,
    );
    if (x == null) return (path: null, error: null);
    if (await x.length() > mediaLimits[kindPhoto]!) {
      return (path: null, error: 'That photo is too large (max 8 MB).');
    }
    return (path: x.path, error: null);
  } catch (e) {
    return (path: null, error: _pickerError(e, what));
  }
}

/// Progress photo for the check-in, stored privately on this phone (never uploaded).
Future<Capture> capturePhoto() async {
  final r = await takeCameraPhoto();
  if (r.path == null) return (ref: null, error: r.error);
  try {
    return (ref: await MediaStore.instance.adopt(r.path!, kindPhoto), error: null);
  } catch (e) {
    return (ref: null, error: _pickerError(e, 'photo'));
  }
}

/// Video with the system camera: max 60 s, max 80 MB.
Future<Capture> captureVideo() async {
  try {
    final x = await ImagePicker().pickVideo(
      source: ImageSource.camera,
      maxDuration: const Duration(seconds: 60),
    );
    if (x == null) return (ref: null, error: null);
    if (await x.length() > mediaLimits[kindVideo]!) {
      try {
        await File(x.path).delete();
      } catch (_) {}
      return (ref: null, error: 'That video is larger than 80 MB - try a shorter one.');
    }
    int? secs;
    try {
      final c = VideoPlayerController.file(File(x.path));
      await c.initialize();
      secs = c.value.duration.inSeconds;
      await c.dispose();
    } catch (_) {}
    final mime = x.path.toLowerCase().endsWith('.3gp') ? 'video/3gpp' : 'video/mp4';
    return (
      ref: await MediaStore.instance.adopt(x.path, kindVideo, durationS: secs, mime: mime),
      error: null,
    );
  } catch (e) {
    return (ref: null, error: _pickerError(e, 'video'));
  }
}

/// Builds [builder] with the local file of [media] (never downloaded: check-in
/// media is local only); shows a placeholder when the file is not on this phone.
class MediaFile extends StatelessWidget {
  const MediaFile({super.key, required this.media, required this.builder, this.placeholder});
  final MediaRef media;
  final Widget Function(BuildContext, File) builder;
  final Widget? placeholder;

  @override
  Widget build(BuildContext context) => FutureBuilder<File?>(
    future: MediaStore.instance.local(media),
    builder: (context, s) {
      if (s.data != null) return builder(context, s.data!);
      return placeholder ??
          ColoredBox(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: Center(
              child: s.connectionState == ConnectionState.done
                  ? const Icon(Icons.broken_image_outlined)
                  : const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
            ),
          );
    },
  );
}

/// Square photo thumbnail; tap opens it full screen.
class PhotoThumb extends StatelessWidget {
  const PhotoThumb({super.key, required this.media, this.size = 88, this.onTap, this.selected});
  final MediaRef media;
  final double size;
  final VoidCallback? onTap;
  final bool? selected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: size,
      height: size,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Stack(
          fit: StackFit.expand,
          children: [
            MediaFile(
              media: media,
              builder: (_, f) => Image.file(f, fit: BoxFit.cover, cacheWidth: 360),
            ),
            Material(
              type: MaterialType.transparency,
              child: InkWell(onTap: onTap ?? () => openPhoto(context, media)),
            ),
            if (selected == true)
              IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border.all(color: scheme.primary, width: 4),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Align(
                    alignment: Alignment.topRight,
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(Icons.check_circle, color: scheme.primary),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

void openPhoto(BuildContext context, MediaRef m, {String? title}) => Navigator.of(
  context,
).push(MaterialPageRoute(builder: (_) => PhotoPage(media: m, title: title)));

/// Full-screen photo. The only gallery action of the app lives here: an
/// explicit 'Save to gallery' button for this one photo.
class PhotoPage extends StatefulWidget {
  const PhotoPage({super.key, required this.media, this.title});
  final MediaRef media;
  final String? title;

  @override
  State<PhotoPage> createState() => _PhotoPageState();
}

class _PhotoPageState extends State<PhotoPage> {
  bool _saving = false;

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    final r = await GallerySaver.savePhoto(widget.media);
    if (!mounted) return;
    setState(() => _saving = false);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(r.message)));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    appBar: AppBar(
      backgroundColor: Colors.black,
      foregroundColor: Colors.white,
      title: Text(widget.title ?? _date(widget.media)),
      actions: [
        IconButton(
          key: const ValueKey('save-to-gallery'),
          tooltip: 'Save to gallery',
          onPressed: _saving ? null : _save,
          icon: const Icon(Icons.save_alt),
        ),
      ],
    ),
    body: InteractiveViewer(
      maxScale: 5,
      child: Center(
        child: MediaFile(media: widget.media, builder: (_, f) => Image.file(f, fit: BoxFit.contain)),
      ),
    ),
  );
}

String _date(MediaRef m) {
  final d = m.created;
  return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

/// Full-screen player for a check-in video.
class VideoPage extends StatefulWidget {
  const VideoPage({super.key, required this.media});
  final MediaRef media;

  @override
  State<VideoPage> createState() => _VideoPageState();
}

class _VideoPageState extends State<VideoPage> {
  VideoPlayerController? _c;
  String? _error;

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    final f = await MediaStore.instance.local(widget.media);
    if (!mounted) return;
    if (f == null) {
      setState(() => _error = 'This video is not on this phone.');
      return;
    }
    final c = VideoPlayerController.file(f);
    try {
      await c.initialize();
      if (!mounted) {
        await c.dispose();
        return;
      }
      c.addListener(() {
        if (mounted) setState(() {});
      });
      setState(() => _c = c);
      await c.play();
    } catch (e) {
      await c.dispose();
      if (mounted) setState(() => _error = 'Could not play this video.');
    }
  }

  @override
  void dispose() {
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(backgroundColor: Colors.black, foregroundColor: Colors.white),
      body: Center(
        child: _error != null
            ? Text(_error!, style: const TextStyle(color: Colors.white))
            : c == null
            ? const CircularProgressIndicator()
            : AspectRatio(aspectRatio: c.value.aspectRatio, child: VideoPlayer(c)),
      ),
      bottomNavigationBar: c == null
          ? null
          : SafeArea(
              minimum: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Row(
                children: [
                  IconButton.filled(
                    iconSize: 32,
                    onPressed: () => c.value.isPlaying ? c.pause() : c.play(),
                    icon: Icon(c.value.isPlaying ? Icons.pause : Icons.play_arrow),
                  ),
                  Expanded(
                    child: VideoProgressIndicator(
                      c,
                      allowScrubbing: true,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 20),
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}
