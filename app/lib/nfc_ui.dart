/// NFC screens, shared pieces (ADDENDUM T, UI phase 2): the per-user
/// preference, the ONE foreground reader (on only while an NFC-aware screen is
/// visible), the "Hold the sticker to the back of your phone" pairing sheet
/// with its animated hint, the tag-count pill of machine cards and the
/// "Checked in at (gym)" chip. The app only reads tag UIDs; it never writes.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'db.dart' show Scope;
import 'gym.dart';
import 'haptics.dart';
import 'machine.dart';
import 'nfc_router.dart';
import 'nfc_service.dart';
import 'nfc_store.dart';
import 'theme.dart';
import 'workout_model.dart' show Exercise, Workout;

// ------------------------------------------------------------ preferences

/// Per-user NFC preference: 'Open the machine when I tap a sticker'.
class NfcPrefs {
  NfcPrefs._();

  /// Default on.
  static final openMachine = ValueNotifier<bool>(true);

  static String get _key => 'nfc_open_machine_${Scope.uid}';

  static Future<void> load() async {
    try {
      openMachine.value = (await SharedPreferences.getInstance()).getBool(_key) ?? true;
    } catch (_) {}
  }

  static Future<void> setOpenMachine(bool v) async {
    openMachine.value = v;
    try {
      await (await SharedPreferences.getInstance()).setBool(_key, v);
    } catch (_) {}
  }

  @visibleForTesting
  static void resetForTests() => openMachine.value = true;
}

// ------------------------------------------------------- foreground reader

/// THE foreground reader: one subscription to [NfcService.tags] while at
/// least one [NfcForeground] is visible (reader mode on), none otherwise (no
/// polling, nothing drains the battery). Tags go to [NfcIntake.instance]
/// unless a pairing screen has [claim]ed the reader for itself.
class NfcReader {
  NfcReader._();

  static final _members = <Object>{};
  static StreamSubscription<String>? _sub;
  static int _claims = 0;

  /// Reader mode is on for the app-wide routing.
  static bool get listening => _sub != null;

  /// A pairing screen reads the tags itself.
  static bool get claimed => _claims > 0;

  static void join(Object member) {
    _members.add(member);
    _sub ??= NfcService.current.tags.listen(_onTag);
  }

  static void leave(Object member) {
    _members.remove(member);
    if (_members.isEmpty) {
      _sub?.cancel();
      _sub = null;
    }
  }

  static void _onTag(String uid) {
    if (_claims > 0) return;
    NfcIntake.instance.submit(uid);
  }

  /// While a pairing sheet / the wizard waits for a sticker, scans are not
  /// routed app-wide. Returns the release (safe to call twice).
  static VoidCallback claim() {
    _claims++;
    var released = false;
    return () {
      if (released) return;
      released = true;
      _claims--;
    };
  }

  @visibleForTesting
  static void resetForTests() {
    _members.clear();
    _sub?.cancel();
    _sub = null;
    _claims = 0;
  }
}

/// Marks [child] as an NFC-aware screen: while its route is the current one
/// and the app is in the foreground, a tapped sticker is handled app-wide.
class NfcForeground extends StatefulWidget {
  const NfcForeground({super.key, required this.child});
  final Widget child;

  @override
  State<NfcForeground> createState() => _NfcForegroundState();
}

class _NfcForegroundState extends State<NfcForeground> with WidgetsBindingObserver {
  bool _visible = false;
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _foreground = _isForeground(WidgetsBinding.instance.lifecycleState);
  }

  static bool _isForeground(AppLifecycleState? s) =>
      s == null || s == AppLifecycleState.resumed || s == AppLifecycleState.inactive;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = ModalRoute.isCurrentOf(context) ?? true;
    _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = _isForeground(state);
    _sync();
  }

  void _sync() => _visible && _foreground ? NfcReader.join(this) : NfcReader.leave(this);

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    NfcReader.leave(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

// ------------------------------------------------------- the open workout

/// The workout page that is open right now (so a scanned machine is added to
/// the very object on screen instead of a stale copy in the database).
typedef OpenSessionEntry = ({
  Workout workout,
  Future<void> Function(Exercise e) add,
  Future<void> Function(String id) remove,
});

class OpenSession {
  OpenSession._();

  static final _open = <OpenSessionEntry>[];

  /// The top-most open workout page.
  static OpenSessionEntry? get current => _open.isEmpty ? null : _open.last;

  static void opened(OpenSessionEntry e) => _open.add(e);

  static void closed(OpenSessionEntry e) => _open.removeWhere((x) => identical(x, e));

  @visibleForTesting
  static void resetForTests() => _open.clear();
}

// ------------------------------------------------------------ names, cache

/// Location titles for the check-in chip (filled on check-in, else read once).
class NfcPlaces {
  NfcPlaces._();
  static final _names = <String, String>{};
  static final _loading = <String, Future<String?>>{};

  static void remember(Gym g) => _names[g.id] = g.title;

  static String? known(String id) => _names[id];

  static Future<String?> title(String id) {
    final n = _names[id];
    if (n != null) return SynchronousFuture(n);
    return _loading[id] ??= () async {
      try {
        final g = await GymDb.instance.byId(id);
        if (g != null) _names[id] = g.title;
        return g?.title;
      } catch (_) {
        return null;
      } finally {
        _loading.remove(id);
      }
    }();
  }

  @visibleForTesting
  static void resetForTests() {
    _names.clear();
    _loading.clear();
  }
}

/// The live machine / location a tag belongs to (null = gone / deleted).
Future<String?> nfcTargetName(NfcTag t) async {
  try {
    if (t.isMachine) {
      final m = await MachineDb.instance.byId(t.targetId);
      return m == null || m.deleted ? null : m.title;
    }
    return (await GymDb.instance.byId(t.targetId))?.title;
  } catch (_) {
    return null;
  }
}

/// "1 tag" / "3 tags".
String tagCountLabel(int n) => '$n tag${n == 1 ? '' : 's'}';

// ---------------------------------------------------------- small widgets

/// The tag count on a machine card ("2 tags"); nothing for 0.
class NfcTagCountPill extends StatelessWidget {
  const NfcTagCountPill({super.key, required this.count});
  final int count;

  @override
  Widget build(BuildContext context) {
    if (count <= 0) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(10)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.nfc, size: 13, color: scheme.onPrimaryContainer),
          const SizedBox(width: 3),
          Text(
            tagCountLabel(count),
            style: TextStyle(fontSize: 12, height: 1.2, fontWeight: FontWeight.w700, color: scheme.onPrimaryContainer),
          ),
        ],
      ),
    );
  }
}

/// "Checked in at (gym)" while a check-in is active (the Timeline header).
class CheckedInChip extends StatelessWidget {
  const CheckedInChip({super.key, this.onTap});
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: CurrentLocation.state,
    builder: (context, s, _) {
      if (s == null || CurrentLocation.active == null) return const SizedBox.shrink();
      return FutureBuilder<String?>(
        key: ValueKey('checked-in-${s.locationId}'),
        future: NfcPlaces.title(s.locationId),
        initialData: NfcPlaces.known(s.locationId),
        builder: (context, snap) => _chip(context, snap.data),
      );
    },
  );

  Widget _chip(BuildContext context, String? name) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: Semantics(
        button: onTap != null,
        label: 'Checked in at ${name ?? 'your gym'}',
        excludeSemantics: true,
        child: Material(
          key: const ValueKey('checked-in-chip'),
          color: scheme.tertiaryContainer,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(6, 3, 9, 3),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.where_to_vote_rounded, size: 15, color: scheme.onTertiaryContainer),
                  const SizedBox(width: 4),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 150),
                    child: Text(
                      'Checked in at ${name ?? '...'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.labelMedium?.copyWith(color: scheme.onTertiaryContainer, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The animated "hold a sticker to the back of the phone" picture: a phone,
/// a sticker gliding to its back and soft rings. Still when animations are
/// off (accessibility, golden images).
class NfcHoldHint extends StatefulWidget {
  const NfcHoldHint({super.key, this.size = 168, this.active = true});
  final double size;

  /// False: dimmed and still (NFC off / missing).
  final bool active;

  @override
  State<NfcHoldHint> createState() => _NfcHoldHintState();
}

class _NfcHoldHintState extends State<NfcHoldHint> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 2200));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _run();
  }

  @override
  void didUpdateWidget(NfcHoldHint old) {
    super.didUpdateWidget(old);
    _run();
  }

  void _run() {
    final still = MediaQuery.disableAnimationsOf(context) || !widget.active;
    if (still) {
      _c.stop();
      _c.value = 0.62; // the sticker resting on the phone, rings mid-way
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      label: 'Hold the sticker to the back of your phone',
      image: true,
      child: SizedBox.square(
        dimension: widget.size,
        child: AnimatedOpacity(
          opacity: widget.active ? 1 : 0.45,
          duration: const Duration(milliseconds: 200),
          child: CustomPaint(
            painter: _HintPainter(
              _c,
              phone: scheme.surfaceContainerHigh,
              outline: scheme.onSurfaceVariant,
              ring: scheme.primary,
              dark: Theme.of(context).brightness == Brightness.dark,
            ),
          ),
        ),
      ),
    );
  }
}

class _HintPainter extends CustomPainter {
  _HintPainter(this.a, {required this.phone, required this.outline, required this.ring, required this.dark})
    : super(repaint: a);
  final Animation<double> a;
  final Color phone, outline, ring;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final c = size.center(Offset.zero);
    final t = a.value;

    // The sticker glides in (0..0.45), rests (..0.8), glides out (..1).
    final glide = t < 0.45
        ? Curves.easeOutCubic.transform(t / 0.45)
        : t < 0.8
        ? 1.0
        : 1 - Curves.easeInCubic.transform((t - 0.8) / 0.2);
    // Rings only while the sticker rests on the phone.
    final read = t < 0.45
        ? 0.0
        : t < 0.8
        ? (t - 0.45) / 0.35
        : 1.0;

    final phoneRect = RRect.fromRectAndRadius(
      Rect.fromCenter(center: c.translate(-s * 0.06, 0), width: s * 0.40, height: s * 0.70),
      Radius.circular(s * 0.07),
    );

    // Rings around the phone's back (the reading spot).
    final spot = phoneRect.center.translate(0, -s * 0.08);
    for (final phase in [0.0, 0.5]) {
      final p = ((read + phase) % 1.0);
      if (read <= 0) break;
      final r = s * (0.14 + 0.30 * p);
      canvas.drawCircle(
        spot,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = s * 0.012
          ..color = ring.withValues(alpha: (1 - p) * 0.6),
      );
    }

    // Phone (seen from the back).
    canvas.drawRRect(phoneRect, Paint()..color = phone);
    canvas.drawRRect(
      phoneRect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = s * 0.018
        ..color = outline.withValues(alpha: 0.75),
    );
    // Camera bump.
    final cam = RRect.fromRectAndRadius(
      Rect.fromLTWH(phoneRect.left + s * 0.05, phoneRect.top + s * 0.05, s * 0.11, s * 0.11),
      Radius.circular(s * 0.03),
    );
    canvas.drawRRect(cam, Paint()..color = outline.withValues(alpha: 0.35));

    // The sticker: from the lower right onto the reading spot.
    final from = c.translate(s * 0.34, s * 0.30);
    final pos = Offset.lerp(from, spot, glide)!;
    final rr = s * 0.115;
    final sticker = Rect.fromCircle(center: pos, radius: rr);
    canvas.drawCircle(
      pos.translate(0, s * 0.012),
      rr,
      Paint()
        ..color = Colors.black.withValues(alpha: dark ? 0.35 : 0.18)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, s * 0.02),
    );
    canvas.drawCircle(pos, rr, Paint()..shader = brandGradient.createShader(sticker));
    // The "N" waves on the sticker.
    final wave = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = s * 0.014
      ..color = Colors.white;
    for (var i = 1; i <= 3; i++) {
      final r = rr * 0.22 * i;
      canvas.drawArc(
        Rect.fromCircle(center: pos.translate(-rr * 0.32, 0), radius: r),
        -math.pi / 4,
        math.pi / 2,
        false,
        wave,
      );
    }
  }

  @override
  bool shouldRepaint(_HintPainter old) =>
      old.phone != phone || old.outline != outline || old.ring != ring || old.dark != dark;
}

/// A round brand-gradient badge with an icon (success states).
class NfcBadge extends StatelessWidget {
  const NfcBadge({super.key, this.icon = Icons.check_rounded, this.size = 96});
  final IconData icon;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      gradient: brandGradient,
      boxShadow: [BoxShadow(color: brandPurple.withValues(alpha: 0.32), blurRadius: 18, offset: const Offset(0, 6))],
    ),
    child: Icon(icon, color: Colors.white, size: size * 0.55),
  );
}

/// "Tag ...a1b2c3d4" in a quiet pill (tabular figures).
class TagIdPill extends StatelessWidget {
  const TagIdPill(this.uid, {super.key});
  final String uid;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('tag-id'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(20)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.nfc, size: 16, color: scheme.onSurfaceVariant),
          const SizedBox(width: 6),
          Text(
            'Tag ${shortUid(uid)}',
            style: TextStyle(
              fontFeatures: const [FontFeature.tabularFigures()],
              letterSpacing: 0.6,
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------- pairing (logic)

/// Result of pairing a scanned sticker with a target.
typedef PairOutcome = ({PairResult result, String? ownerName});

/// Pairs [uid] with the target. A tag of a DELETED target is simply taken
/// over; a tag of a live other target comes back as needsMove with its
/// [PairOutcome.ownerName] so the screen can ask "Move this tag here?".
Future<PairOutcome> pairScanned(String uid, {required String kind, required String targetId}) async {
  final r = await NfcTagDb.instance.pair(uid, kind: kind, targetId: targetId);
  if (r.status != PairStatus.needsMove) return (result: r, ownerName: null);
  final owner = await nfcTargetName(r.previous!);
  if (owner == null) {
    return (result: await NfcTagDb.instance.move(uid, kind: kind, targetId: targetId), ownerName: null);
  }
  return (result: r, ownerName: owner);
}

// ------------------------------------------------------- pairing (sheet)

enum PairPhase { checking, off, missing, waiting, saving, ask, done, already }

/// "Pair NFC tag": hold a sticker to the phone, it is paired with the
/// machine / location ([kind], [targetId], shown as [targetName]). Returns the
/// tag when one was paired or moved (null when cancelled).
Future<NfcTag?> showPairTagSheet(
  BuildContext context, {
  required String kind,
  required String targetId,
  required String targetName,
}) => showModalBottomSheet<NfcTag>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  useSafeArea: true,
  builder: (_) => PairTagSheet(kind: kind, targetId: targetId, targetName: targetName),
);

class PairTagSheet extends StatefulWidget {
  const PairTagSheet({super.key, required this.kind, required this.targetId, required this.targetName});
  final String kind, targetId, targetName;

  @override
  State<PairTagSheet> createState() => _PairTagSheetState();
}

class _PairTagSheetState extends State<PairTagSheet> with WidgetsBindingObserver {
  PairPhase _phase = PairPhase.checking;
  StreamSubscription<String>? _sub;
  VoidCallback? _release;
  String? _uid;
  String? _owner;
  NfcTag? _paired;
  bool _moved = false;
  int _count = 0; // tags paired in this sheet

  NfcService get _nfc => NfcService.current;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _release = NfcReader.claim();
    _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sub?.cancel();
    _release?.call();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back from the system NFC settings: look again.
    if (state == AppLifecycleState.resumed && (_phase == PairPhase.off || _phase == PairPhase.missing)) _check();
  }

  Future<void> _check() async {
    final a = await _nfc.availability();
    if (!mounted) return;
    switch (a) {
      case NfcAvailability.enabled:
        _listen();
        setState(() => _phase = PairPhase.waiting);
      case NfcAvailability.supported:
        setState(() => _phase = PairPhase.off);
      case NfcAvailability.unavailable:
        setState(() => _phase = PairPhase.missing);
    }
  }

  void _listen() => _sub ??= _nfc.tags.listen(_onTag);

  Future<void> _onTag(String uid) async {
    if (_phase != PairPhase.waiting) return;
    Haptics.play(HapticEvent.nfcRead);
    setState(() {
      _phase = PairPhase.saving;
      _uid = uid;
    });
    PairOutcome o;
    try {
      o = await pairScanned(uid, kind: widget.kind, targetId: widget.targetId);
    } catch (e) {
      if (!mounted) return;
      setState(() => _phase = PairPhase.waiting);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text('Could not pair: $e'), persist: false));
      return;
    }
    if (!mounted) return;
    setState(() {
      _owner = o.ownerName;
      switch (o.result.status) {
        case PairStatus.needsMove:
          _phase = PairPhase.ask;
        case PairStatus.alreadyHere:
          _phase = PairPhase.already;
        case PairStatus.paired || PairStatus.moved:
          _paired = o.result.tag;
          _moved = o.result.status == PairStatus.moved;
          _count++;
          _phase = PairPhase.done;
      }
    });
  }

  Future<void> _move() async {
    final uid = _uid;
    if (uid == null) return;
    setState(() => _phase = PairPhase.saving);
    try {
      final r = await NfcTagDb.instance.move(uid, kind: widget.kind, targetId: widget.targetId);
      if (!mounted) return;
      setState(() {
        _paired = r.tag;
        _moved = true;
        _count++;
        _phase = PairPhase.done;
      });
    } catch (_) {
      if (mounted) setState(() => _phase = PairPhase.waiting);
    }
  }

  void _again() => setState(() {
    _uid = null;
    _owner = null;
    _moved = false;
    _phase = PairPhase.waiting;
  });

  void _close() => Navigator.pop(context, _paired);

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final kindWord = widget.kind == nfcKindLocation ? 'gym tag' : 'NFC tag';
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Pair $kindWord',
              key: const ValueKey('pair-sheet'),
              textAlign: TextAlign.center,
              style: t.labelLarge?.copyWith(color: scheme.primary, fontWeight: FontWeight.w700, letterSpacing: 0.4),
            ),
            const SizedBox(height: 4),
            Text(
              widget.targetName,
              key: const ValueKey('pair-target'),
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 16),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              child: KeyedSubtree(key: ValueKey(_phase), child: _body(context)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _body(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final muted = t.bodyMedium?.copyWith(color: scheme.onSurfaceVariant);
    Widget primary(String label, VoidCallback? onTap, {Key? key, IconData? icon}) => FilledButton.icon(
      key: key,
      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
      onPressed: onTap,
      icon: Icon(icon ?? Icons.check),
      label: Text(label, style: const TextStyle(fontSize: 17)),
    );
    Widget secondary(String label, VoidCallback onTap, {Key? key}) => TextButton(
      key: key,
      style: TextButton.styleFrom(minimumSize: const Size.fromHeight(48)),
      onPressed: onTap,
      child: Text(label, style: const TextStyle(fontSize: 16)),
    );
    final cancel = OutlinedButton(
      key: const ValueKey('pair-cancel'),
      style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
      onPressed: _close,
      child: Text(_count > 0 ? 'Done' : 'Cancel', style: const TextStyle(fontSize: 16)),
    );

    Column col(List<Widget> children) =>
        Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: children);

    switch (_phase) {
      case PairPhase.checking || PairPhase.waiting || PairPhase.saving:
        final waiting = _phase == PairPhase.waiting;
        return col([
          const Center(child: NfcHoldHint()),
          const SizedBox(height: 16),
          Text(
            'Hold the sticker to the back of your phone',
            key: const ValueKey('pair-waiting'),
            textAlign: TextAlign.center,
            style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          Text(
            _phase == PairPhase.saving
                ? 'Got it - saving...'
                : waiting
                ? 'Most phones read it near the middle of the back. Keep it still for a moment.'
                : 'Getting NFC ready...',
            textAlign: TextAlign.center,
            style: muted,
          ),
          const SizedBox(height: 24),
          cancel,
        ]);
      case PairPhase.off:
        return col([
          const Center(child: NfcHoldHint(active: false)),
          const SizedBox(height: 12),
          Text(
            'NFC is off',
            key: const ValueKey('pair-off'),
            textAlign: TextAlign.center,
            style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          Text('Switch it on in the phone settings, then come back here.', textAlign: TextAlign.center, style: muted),
          const SizedBox(height: 20),
          primary(
            'Open NFC settings',
            () => _nfc.openSettings(),
            key: const ValueKey('pair-open-settings'),
            icon: Icons.settings,
          ),
          const SizedBox(height: 8),
          cancel,
        ]);
      case PairPhase.missing:
        return col([
          Icon(Icons.nfc, size: 56, color: scheme.outline),
          const SizedBox(height: 12),
          Text(
            'This phone cannot read NFC',
            key: const ValueKey('pair-missing'),
            textAlign: TextAlign.center,
            style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          Text(
            'Stickers need a phone with NFC. Everything else works as before.',
            textAlign: TextAlign.center,
            style: muted,
          ),
          const SizedBox(height: 20),
          cancel,
        ]);
      case PairPhase.ask:
        return col([
          const Center(child: NfcBadge(icon: Icons.swap_horiz_rounded, size: 80)),
          const SizedBox(height: 16),
          Text(
            'Move this tag here?',
            key: const ValueKey('pair-ask'),
            textAlign: TextAlign.center,
            style: t.titleLarge?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          Text(
            'It is paired with ${_owner ?? 'something else'} now. A tag belongs to one place: moving it pairs it with ${widget.targetName} instead.',
            textAlign: TextAlign.center,
            style: muted,
          ),
          const SizedBox(height: 10),
          if (_uid != null) Center(child: TagIdPill(_uid!)),
          const SizedBox(height: 20),
          primary('Move tag here', _move, key: const ValueKey('pair-move'), icon: Icons.swap_horiz_rounded),
          const SizedBox(height: 4),
          secondary('Keep it on ${_owner ?? 'the other one'}', _again, key: const ValueKey('pair-keep')),
        ]);
      case PairPhase.done || PairPhase.already:
        final done = _phase == PairPhase.done;
        return col([
          Center(child: NfcBadge(icon: done ? Icons.check_rounded : Icons.nfc)),
          const SizedBox(height: 16),
          Text(
            done ? 'Paired' : 'Already paired',
            key: ValueKey(done ? 'pair-done' : 'pair-already'),
            textAlign: TextAlign.center,
            style: t.titleLarge?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          Text(
            done
                ? (_moved && _owner != null
                      ? 'Moved from $_owner. Tap it any time to open ${widget.targetName}.'
                      : 'Tap it any time to open ${widget.targetName}.')
                : 'This sticker already opens ${widget.targetName}.',
            textAlign: TextAlign.center,
            style: muted,
          ),
          const SizedBox(height: 10),
          if (_uid != null) Center(child: TagIdPill(_uid!)),
          const SizedBox(height: 20),
          primary('Done', _close, key: const ValueKey('pair-finish')),
          const SizedBox(height: 4),
          secondary('Pair another tag', _again, key: const ValueKey('pair-another')),
        ]);
    }
  }
}
