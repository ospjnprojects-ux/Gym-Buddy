/// PROGRESS PHOTOS per day (ADDENDUM R item 5): a grid with one tile per
/// day (local files only, nothing is downloaded or uploaded); tap opens that
/// day's photos; Compare picks two days and shows them side by side.
library;

import 'package:flutter/material.dart';

import '../media_view.dart';
import '../progress/body_data.dart';
import '../theme.dart';
import '../workout_model.dart' show MediaRef, bodyWeightText;
import 'graph_card.dart';

/// Builds a photo (thumbnail or full); replaceable in tests / goldens.
typedef PhotoBuilder = Widget Function(BuildContext context, MediaRef photo, {required bool thumb});

Widget defaultPhotoBuilder(BuildContext context, MediaRef photo, {required bool thumb}) => MediaFile(
  media: photo,
  builder: (_, f) => thumb
      ? Image.file(f, fit: BoxFit.cover, cacheWidth: 360)
      : InteractiveViewer(maxScale: 4, child: Image.file(f, fit: BoxFit.contain)),
);

class PhotosCard extends StatefulWidget {
  const PhotosCard({
    super.key,
    required this.days,
    this.photo = defaultPhotoBuilder,
    this.collapsedCount = 6,
    this.emphasis = 0.5,
  });
  final List<PhotoDay> days;
  final PhotoBuilder photo;
  final int collapsedCount;

  /// Section richness 0..1 (card frame).
  final double emphasis;

  @override
  State<PhotosCard> createState() => _PhotosCardState();
}

class _PhotosCardState extends State<PhotosCard> {
  bool _compare = false, _all = false;
  final _picked = <PhotoDay>[];

  void _tap(PhotoDay d) {
    if (!_compare) {
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => DayPhotosPage(day: d, photo: widget.photo)));
      return;
    }
    setState(() {
      _picked.any((p) => p.date == d.date) ? _picked.removeWhere((p) => p.date == d.date) : _picked.add(d);
    });
    if (_picked.length == 2) {
      final pair = List.of(_picked)..sort((a, b) => a.date.compareTo(b.date));
      setState(() {
        _picked.clear();
        _compare = false;
      });
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => CompareDaysPage(a: pair[0], b: pair[1], photo: widget.photo)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final days = widget.days;
    final shown = _all ? days : days.take(widget.collapsedCount).toList();
    return GraphCard(
      key: const ValueKey('graph-photos'),
      icon: Icons.photo_library_outlined,
      title: 'Photos',
      emphasis: widget.emphasis,
      trailing: days.length < 2
          ? null
          : FilterChip(
              key: const ValueKey('compare-toggle'),
              avatar: Icon(Icons.compare, size: 16, color: _compare ? Colors.white : scheme.primary),
              label: Text(_compare ? '${2 - _picked.length}' : 'Compare'),
              labelStyle: TextStyle(color: _compare ? Colors.white : null, fontWeight: FontWeight.w700),
              selectedColor: brandViolet,
              visualDensity: VisualDensity.compact,
              selected: _compare,
              onSelected: (v) => setState(() {
                _compare = v;
                _picked.clear();
              }),
            ),
      child: days.isEmpty
          ? const GraphEmpty(Icons.photo_camera_outlined, 'Add a photo in a check-in')
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                GridView.count(
                  crossAxisCount: 3,
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: 6,
                  crossAxisSpacing: 6,
                  children: [for (final d in shown) _tile(d, scheme)],
                ),
                if (days.length > widget.collapsedCount)
                  Center(
                    child: IconButton(
                      key: const ValueKey('photos-more'),
                      tooltip: _all ? 'Fewer days' : 'All days',
                      onPressed: () => setState(() => _all = !_all),
                      icon: AnimatedRotation(
                        turns: _all ? 0.5 : 0,
                        duration: const Duration(milliseconds: 200),
                        child: const Icon(Icons.keyboard_arrow_down_rounded),
                      ),
                    ),
                  ),
              ],
            ),
    );
  }

  Widget _tile(PhotoDay d, ColorScheme scheme) {
    final picked = _picked.any((p) => p.date == d.date);
    return Semantics(
      button: true,
      selected: picked,
      label: 'Photos of ${shortDate(d.date)}, ${d.photos.length} photo${d.photos.length == 1 ? '' : 's'}',
      excludeSemantics: true,
      child: ClipRRect(
        key: ValueKey('photo-day-${d.date}'),
        borderRadius: BorderRadius.circular(14),
        child: Stack(
          fit: StackFit.expand,
          children: [
            widget.photo(context, d.photos.first.photo, thumb: true),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0x00000000), Color(0x00000000), Color(0x99000000)],
                ),
              ),
            ),
            Positioned(
              left: 8,
              bottom: 6,
              child: Text(
                shortDate(d.date),
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 12),
              ),
            ),
            if (d.photos.length > 1)
              Positioned(
                right: 6,
                top: 6,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(8)),
                  child: Text('${d.photos.length}', style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700)),
                ),
              ),
            Material(
              type: MaterialType.transparency,
              child: InkWell(onTap: () => _tap(d), enableFeedback: false),
            ),
            if (picked)
              IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border.all(color: brandViolet, width: 4),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Align(
                    alignment: Alignment.topLeft,
                    child: Padding(
                      padding: EdgeInsets.all(4),
                      child: Icon(Icons.check_circle, color: Colors.white),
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

/// All photos of one day, swipe between them.
class DayPhotosPage extends StatelessWidget {
  const DayPhotosPage({super.key, required this.day, this.photo = defaultPhotoBuilder});
  final PhotoDay day;
  final PhotoBuilder photo;

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    appBar: AppBar(
      backgroundColor: Colors.black,
      foregroundColor: Colors.white,
      title: Text(
        '${shortDate(day.date)}${day.weightKg == null ? '' : '  ·  ${bodyWeightText(day.weightKg!)}'}',
      ),
    ),
    body: PageView(
      children: [for (final p in day.photos) Center(child: photo(context, p.photo, thumb: false))],
    ),
  );
}

/// Two days side by side (older left).
class CompareDaysPage extends StatelessWidget {
  const CompareDaysPage({super.key, required this.a, required this.b, this.photo = defaultPhotoBuilder});
  final PhotoDay a, b;
  final PhotoBuilder photo;

  Widget _side(BuildContext context, PhotoDay d) => Expanded(
    child: Column(
      children: [
        Expanded(child: photo(context, d.photos.first.photo, thumb: false)),
        Padding(
          padding: const EdgeInsets.all(8),
          child: Text(
            '${shortDate(d.date)}${d.weightKg == null ? '' : '\n${bodyWeightText(d.weightKg!)}'}',
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    key: const ValueKey('compare-page'),
    backgroundColor: Colors.black,
    appBar: AppBar(backgroundColor: Colors.black, foregroundColor: Colors.white, title: const Icon(Icons.compare)),
    body: Row(children: [_side(context, a), const SizedBox(width: 4), _side(context, b)]),
  );
}
