/// Session colour + icon UI (ADDENDUM L-2 / L-3): the icon badge, the count
/// chip and the colour / icon picker with its uniqueness warning.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'presets/icon_keys.dart';
import 'timeline/color_engine.dart';
import 'timeline/item_count.dart';
import 'workout_model.dart';
import 'yoga_terms.dart';

/// Flutter colour of "#RRGGBB" (neutral grey when invalid / null).
Color sessionColor(String? hex) => Color(argb(parseHex(hex) ?? parseHex(neutralColor)!));

/// Chroma used by the free hue / lightness slider.
const _sliderChroma = 0.14;
const minSliderLightness = 0.30, maxSliderLightness = 0.60;

/// A readable session colour from a hue (OKLCH degrees) and lightness:
/// pulled into the sRGB gamut and darkened until white text reaches 4.5:1.
String colorFromHueLight(double hue, double lightness) {
  var l = lightness.clamp(0.2, 0.8), c = _sliderChroma;
  for (var i = 0; i < 60; i++) {
    final lab = OkLab.lch(l, c, hue % 360);
    final rgb = fromOkLab(lab);
    final back = toOkLab(rgb);
    final off = math.sqrt(
      math.pow(back.l - lab.l, 2) + math.pow(back.a - lab.a, 2) + math.pow(back.b - lab.b, 2),
    );
    if (off > 0.02 && c > 0.05) {
      c -= 0.01; // out of gamut: less colourful, same hue
      continue;
    }
    if (contrastWithWhite(rgb) >= minWhiteContrast) return hexOf(rgb);
    l -= 0.01;
  }
  return hexOf(fromOkLab(OkLab.lch(0.4, 0.1, hue % 360)));
}

/// The swatch grid: 12 hues 30 degrees apart in two lightness rows (all
/// readable with white text, all far from each other).
final List<String> pickerSwatches = [
  for (final l in const [0.56, 0.44])
    for (var k = 0; k < 12; k++) colorFromHueLight(262 + k * 30.0, l),
];

/// Icon in a filled circle of the session colour (white / dark glyph for
/// contrast).
class SessionIconBadge extends StatelessWidget {
  const SessionIconBadge({super.key, required this.color, required this.icon, this.size = 44});
  final String? color, icon;
  final double size;

  @override
  Widget build(BuildContext context) {
    final fill = sessionColor(color);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOut,
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: fill,
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(color: fill.withValues(alpha: 0.35), blurRadius: size / 5, offset: const Offset(0, 2)),
        ],
      ),
      child: Icon(
        iconFor(icon),
        size: size * 0.55,
        color: Color(textColorOn(color ?? neutralColor)),
      ),
    );
  }
}

/// "5 ex", "11 poses", "8 items" as a small pill tinted with the session
/// colour. A yoga count ([count] of a yoga session, or yoga-only items)
/// shows its caption in the yoga language ("5 आसन").
class CountChip extends StatelessWidget {
  const CountChip({super.key, this.items = const [], this.count, this.color});
  final List<Exercise> items;

  /// Overrides [items] (a yoga session / workout: [sessionCount],
  /// [workoutCount]).
  final ItemCount? count;
  final String? color;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<YogaLanguage>(
    valueListenable: YogaPrefs.language,
    builder: (context, lang, _) => _chip(context, lang),
  );

  Widget _chip(BuildContext context, YogaLanguage lang) {
    final b = Theme.of(context).brightness;
    final c = color ?? neutralColor;
    final n = count ?? itemCountOf(items);
    final caption = n.caption == 'poses' ? YogaTerms.of(lang).poses : n.caption;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: Color(tintFor(c, b)),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: '${n.count}',
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
            ),
            TextSpan(text: ' $caption', style: const TextStyle(fontSize: 13)),
          ],
        ),
        style: TextStyle(color: Color(onTintColor(c, b))),
      ),
    );
  }
}

/// Result of the colour / icon picker.
typedef ColorIconChoice = ({String color, String icon});

/// Bottom sheet: colour (swatch grid + free hue / lightness sliders) and icon
/// for a session. [others] = the user's other sessions' colours: an exact
/// duplicate cannot be chosen; a near one (OKLab distance below the
/// threshold) shows an inline warning naming that session with "Pick a
/// different colour", and is still allowed after confirming.
Future<ColorIconChoice?> showColorIconPicker(
  BuildContext context, {
  required String color,
  required String icon,
  required List<SessionColor> others,
  String name = '',
}) => showModalBottomSheet<ColorIconChoice>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  useSafeArea: true,
  builder: (_) => ColorIconPicker(color: color, icon: icon, others: others, name: name),
);

class ColorIconPicker extends StatefulWidget {
  const ColorIconPicker({
    super.key,
    required this.color,
    required this.icon,
    required this.others,
    this.name = '',
  });
  final String color, icon, name;
  final List<SessionColor> others;

  @override
  State<ColorIconPicker> createState() => _ColorIconPickerState();
}

class _ColorIconPickerState extends State<ColorIconPicker> {
  late String _color = cleanColor(widget.color) ?? assignColor(widget.others.map((o) => o.color));
  late String _icon = isKnownIconKey(widget.icon) ? widget.icon : defaultIconKey;
  late double _hue, _light;

  @override
  void initState() {
    super.initState();
    _syncSliders();
  }

  void _syncSliders() {
    final lab = toOkLab(parseHex(_color)!);
    _hue = lab.hue;
    _light = lab.l.clamp(minSliderLightness, maxSliderLightness);
  }

  ColorConflict? get _conflict => isTooClose(_color, widget.others);

  /// Exact owner of [hex] among the other sessions.
  SessionColor? _owner(String hex) {
    final rgb = parseHex(hex);
    for (final o in widget.others) {
      if (parseHex(o.color) == rgb) return o;
    }
    return null;
  }

  void _pick(String hex, {bool sync = true}) {
    setState(() {
      _color = hex;
      if (sync) _syncSliders();
    });
  }

  void _suggest() => _pick(suggestAlternative(_color, widget.others));

  Future<void> _done() async {
    final c = _conflict;
    if (c != null && c.exact) return;
    if (c != null) {
      final go = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Very similar colour'),
          content: Text(
            'This colour is very close to "${c.session.name}". On Today the two '
            'sessions will be hard to tell apart.',
          ),
          actions: [
            TextButton(
              key: const ValueKey('color-confirm-different'),
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Pick a different colour'),
            ),
            FilledButton(
              key: const ValueKey('color-confirm-anyway'),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Use it anyway'),
            ),
          ],
        ),
      );
      if (!mounted) return;
      if (go != true) {
        _suggest();
        return;
      }
    }
    Navigator.pop(context, (color: _color, icon: _icon));
  }

  Widget _swatch(String hex) {
    final selected = parseHex(hex) == parseHex(_color);
    final owner = _owner(hex);
    final c = sessionColor(hex);
    return Tooltip(
      message: owner == null ? hex : 'Used by ${owner.name}',
      child: Semantics(
        selected: selected,
        button: true,
        label: owner == null ? 'Colour $hex' : 'Colour $hex, used by ${owner.name}',
        child: InkResponse(
          key: ValueKey('swatch-$hex'),
          radius: 28,
          onTap: owner == null ? () => _pick(hex) : null,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: owner == null ? c : c.withValues(alpha: 0.35),
              border: Border.all(
                color: selected ? Theme.of(context).colorScheme.onSurface : Colors.transparent,
                width: 3,
              ),
            ),
            child: selected
                ? const Icon(Icons.check, color: Colors.white)
                : owner == null
                ? null
                : Center(
                    child: Text(
                      owner.name.isEmpty ? '-' : owner.name.characters.first.toUpperCase(),
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _hueTrack() => Container(
    height: 12,
    margin: const EdgeInsets.symmetric(horizontal: 24),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(6),
      gradient: LinearGradient(
        colors: [for (var h = 0; h <= 360; h += 30) sessionColor(colorFromHueLight(h + 0.0, _light))],
      ),
    ),
  );

  Widget _lightTrack() => Container(
    height: 12,
    margin: const EdgeInsets.symmetric(horizontal: 24),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(6),
      gradient: LinearGradient(
        colors: [
          for (var i = 0; i <= 4; i++)
            sessionColor(
              colorFromHueLight(
                _hue,
                minSliderLightness + (maxSliderLightness - minSliderLightness) * i / 4,
              ),
            ),
        ],
      ),
    ),
  );

  Widget _slider(Widget track, double value, double min, double max, ValueChanged<double> f, Key key) =>
      Stack(
        alignment: Alignment.center,
        children: [
          track,
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: Colors.transparent,
              inactiveTrackColor: Colors.transparent,
              thumbColor: Colors.white,
              overlayColor: Colors.white24,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 12, elevation: 3),
            ),
            child: Slider(key: key, value: value.clamp(min, max), min: min, max: max, onChanged: f),
          ),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final conflict = _conflict;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      SessionIconBadge(color: _color, icon: _icon, size: 56),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              widget.name.trim().isEmpty ? 'Colour & icon' : widget.name.trim(),
                              style: t.titleLarge,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              'Each session has its own colour on the Timeline',
                              style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Text('Colour', style: t.titleSmall),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    alignment: WrapAlignment.center,
                    children: [for (final s in pickerSwatches) _swatch(s)],
                  ),
                  const SizedBox(height: 14),
                  Text('Or fine-tune', style: t.titleSmall),
                  _slider(
                    _hueTrack(),
                    _hue,
                    0,
                    360,
                    (v) {
                      _hue = v;
                      _pick(colorFromHueLight(_hue, _light), sync: false);
                    },
                    const ValueKey('hue-slider'),
                  ),
                  _slider(
                    _lightTrack(),
                    _light,
                    minSliderLightness,
                    maxSliderLightness,
                    (v) {
                      _light = v;
                      _pick(colorFromHueLight(_hue, _light), sync: false);
                    },
                    const ValueKey('light-slider'),
                  ),
                  AnimatedSize(
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOutCubic,
                    child: conflict == null
                        ? const SizedBox(width: double.infinity)
                        : Container(
                            key: const ValueKey('color-warning'),
                            margin: const EdgeInsets.only(top: 8),
                            padding: const EdgeInsets.fromLTRB(12, 10, 8, 6),
                            decoration: BoxDecoration(
                              color: scheme.errorContainer,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Icon(Icons.warning_amber_rounded, color: scheme.onErrorContainer),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        conflict.exact
                                            ? '"${conflict.session.name}" already uses this colour. '
                                                  'Each session needs its own.'
                                            : 'Very close to "${conflict.session.name}" - the two '
                                                  'will be hard to tell apart on the Timeline.',
                                        style: TextStyle(color: scheme.onErrorContainer),
                                      ),
                                    ),
                                  ],
                                ),
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: TextButton.icon(
                                    key: const ValueKey('color-suggest'),
                                    onPressed: _suggest,
                                    icon: const Icon(Icons.auto_fix_high),
                                    label: const Text('Pick a different colour'),
                                  ),
                                ),
                              ],
                            ),
                          ),
                  ),
                  const SizedBox(height: 16),
                  Text('Icon', style: t.titleSmall),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    alignment: WrapAlignment.center,
                    children: [
                      for (final e in iconKeys.entries)
                        Semantics(
                          selected: e.key == _icon,
                          label: e.key.replaceAll('_', ' '),
                          child: InkResponse(
                            key: ValueKey('icon-${e.key}'),
                            radius: 26,
                            onTap: () => setState(() => _icon = e.key),
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 160),
                              width: 46,
                              height: 46,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: e.key == _icon
                                    ? sessionColor(_color)
                                    : scheme.surfaceContainerHighest,
                              ),
                              child: Icon(
                                e.value,
                                color: e.key == _icon
                                    ? Color(textColorOn(_color))
                                    : scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          SafeArea(
            top: false,
            minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: FilledButton(
              key: const ValueKey('color-done'),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(56),
                backgroundColor: sessionColor(_color),
                foregroundColor: Color(textColorOn(_color)),
              ),
              onPressed: conflict != null && conflict.exact ? null : _done,
              child: Text(
                conflict == null ? 'Done' : 'Use this colour',
                style: const TextStyle(fontSize: 18),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
