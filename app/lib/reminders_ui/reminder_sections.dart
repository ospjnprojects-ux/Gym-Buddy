/// The self-contained sections of Settings -> Reminders (0.11.0): gym
/// presence (disclosure, opt-in, permission steps, status), travel time
/// (provider, key, mode, test, disclosure) and the home-screen widgets help.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;

import '../gym.dart';
import '../h_chips.dart';
import '../native/native.dart';
import '../reminders/reminder_models.dart';
import '../reminders/time_math.dart';
import '../travel/travel_models.dart';
import '../workout_widgets.dart' show snack;
import 'reminder_hub.dart';
import 'reminder_widgets.dart';

// ------------------------------------------------------------- presence

/// Gym presence: what it does in plain words, the opt-in, the two Android
/// location steps and the current state ("at a gym now").
class PresenceSection extends StatefulWidget {
  const PresenceSection({super.key, required this.hub, required this.settings, required this.onChanged});
  final ReminderHub hub;
  final ReminderSettings settings;
  final ValueChanged<ReminderSettings> onChanged;

  @override
  State<PresenceSection> createState() => _PresenceSectionState();
}

class _PresenceSectionState extends State<PresenceSection> {
  LocationPermissionStatus _loc = const LocationPermissionStatus();
  bool _available = true;
  List<Gym> _gyms = const [];
  String? _atGym;
  DateTime? _since;
  int _visits = 0;

  @override
  void initState() {
    super.initState();
    widget.hub.revision.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    widget.hub.revision.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final now = widget.hub.clock();
    LocationPermissionStatus loc = _loc;
    var available = true;
    var gyms = <Gym>[];
    String? at;
    DateTime? since;
    var visits = 0;
    try {
      loc = await NativePresence.current.locationStatus();
      available = await NativePresence.current.available();
    } catch (_) {}
    try {
      gyms = [
        for (final g in await widget.hub.source.gyms())
          if (!g.deleted && !g.isHome) g,
      ];
    } catch (_) {}
    try {
      final m = await widget.hub.scheduler.presenceModel(now);
      visits = m.visits.length;
      final v = m.current();
      if (v != null) {
        at = gyms.where((g) => g.id == v.gymId).firstOrNull?.title ?? 'a gym';
        since = v.arrival;
      }
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _loc = loc;
      _available = available;
      _gyms = gyms;
      _atGym = at;
      _since = since;
      _visits = visits;
    });
  }

  ReminderSettings get _s => widget.settings;

  Future<void> _toggle(bool on) async {
    if (!on) {
      widget.onChanged(_s.copyWith(presenceEnabled: false));
      return;
    }
    final ok = await showPresenceDisclosure(context, allTheTime: _loc.backgroundOptionLabel);
    if (!ok || !mounted) return;
    widget.onChanged(_s.copyWith(presenceEnabled: true));
    if (_loc.foreground != NativePermission.granted) await _foreground();
  }

  Future<void> _foreground() async {
    try {
      final s = await NativePresence.current.requestForeground();
      if (mounted) setState(() => _loc = s);
      if (s.foreground == NativePermission.blocked) await NativePresence.current.openAppSettings();
    } catch (_) {}
    unawaited(widget.hub.refresh('presence'));
  }

  Future<void> _background() async {
    try {
      final s = await NativePresence.current.requestBackground();
      if (mounted) setState(() => _loc = s);
    } on PlatformException {
      if (mounted) snack(context, 'Allow location while using the app first');
    } catch (_) {}
    unawaited(widget.hub.refresh('presence'));
  }

  String _error(PresenceError e) => switch (e) {
    PresenceError.permission => 'Precise location is needed',
    PresenceError.backgroundPermission => '"${_loc.backgroundOptionLabel}" is needed',
    PresenceError.locationOff => 'Location is off on this phone',
    PresenceError.tooMany => 'Too many gyms (max 90)',
    PresenceError.unavailable => 'Google Play services needed',
    PresenceError.failed => 'Could not start, try again later',
  };

  @override
  Widget build(BuildContext context) {
    final on = _s.presenceEnabled;
    final withCoords = _gyms.where((g) => !(g.lat == 0 && g.lon == 0)).length;
    final fg = _loc.foreground == NativePermission.granted;
    final bg = _loc.background == NativePermission.granted;
    final err = widget.hub.presenceError;
    return ReminderSection(
      shotKey: const ValueKey('rem-presence'),
      icon: Icons.share_location_outlined,
      title: 'Gym presence',
      subtitle: on ? 'On: arrivals at your saved gyms' : 'Off',
      trailing: Switch(key: const ValueKey('presence-switch'), value: on, onChanged: _available || on ? _toggle : null),
      children: [
        const ReminderNote(
          'Notices when you arrive at or leave a saved gym, even with the app closed: '
          'no "time to go" while you are there, a "start your workout?" on arrival, and your '
          'arrival time for the gym-time score. A circle around each gym, no route tracking, '
          'no constant GPS. Visits stay on this phone for 90 days.',
          key: ValueKey('presence-about'),
        ),
        if (!_available) const ReminderNote('Needs Google Play services, which this phone does not have.', icon: Icons.info_outline),
        if (on) ...[
          const Divider(height: 16),
          _Step(
            key: const ValueKey('presence-step-1'),
            n: 1,
            title: 'Location while using the app',
            done: fg && _loc.precise,
            detail: fg && !_loc.precise ? 'Choose "Precise" so the gym circle works' : null,
            action: 'Allow',
            onTap: _foreground,
          ),
          _Step(
            key: const ValueKey('presence-step-2'),
            n: 2,
            title: '"${_loc.backgroundOptionLabel}"',
            done: bg,
            detail: _loc.backgroundViaSettings
                ? 'Android opens the location page: choose "${_loc.backgroundOptionLabel}"'
                : null,
            action: _loc.backgroundViaSettings ? 'Open' : 'Allow',
            onTap: fg ? _background : null,
          ),
          const SizedBox(height: 4),
          StatusLine(
            label: 'Gyms watched',
            value: withCoords == 0
                ? 'Add a location to a gym'
                : err != null
                ? _error(err)
                : '$withCoords gym${withCoords == 1 ? '' : 's'}',
            ok: withCoords > 0 && err == null && fg && bg,
          ),
          StatusLine(
            key: const ValueKey('presence-now'),
            label: 'Now',
            value: _atGym == null ? 'Not at a gym' : 'At $_atGym since ${hhmm(_since!)}',
            ok: _atGym == null ? null : true,
          ),
        ] else if (_visits > 0)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('presence-forget'),
              onPressed: () async {
                await widget.hub.forgetPresence();
                await _load();
                if (context.mounted) snack(context, 'Gym visits forgotten');
              },
              icon: const Icon(Icons.history_toggle_off),
              label: Text('Forget $_visits stored visit${_visits == 1 ? '' : 's'}'),
            ),
          ),
      ],
    );
  }
}

class _Step extends StatelessWidget {
  const _Step({super.key, required this.n, required this.title, required this.done, required this.action, this.onTap, this.detail});
  final int n;
  final String title, action;
  final bool done;
  final String? detail;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          CircleAvatar(
            radius: 13,
            backgroundColor: done ? const Color(0xFF2E9E6A) : scheme.primary.withValues(alpha: 0.14),
            child: done
                ? const Icon(Icons.check, size: 16, color: Colors.white)
                : Text('$n', style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w800, fontSize: 13)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
                if (detail != null && !done)
                  Text(detail!, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              ],
            ),
          ),
          if (!done) FilledButton.tonal(onPressed: onTap, child: Text(action)),
        ],
      ),
    );
  }
}

// --------------------------------------------------------------- travel

/// Where to get a key for each provider (shown as text, not opened).
const travelKeyPages = {
  TravelProviderId.mapbox: 'account.mapbox.com/access-tokens',
  TravelProviderId.tomtom: 'developer.tomtom.com (My dashboard, Keys)',
  TravelProviderId.google: 'console.cloud.google.com (APIs: Routes API, Credentials)',
};

/// Travel time: Fixed minutes or a traffic provider with the user's own key.
class TravelSection extends StatefulWidget {
  const TravelSection({super.key, required this.hub});
  final ReminderHub hub;

  @override
  State<TravelSection> createState() => _TravelSectionState();
}

class _TravelSectionState extends State<TravelSection> {
  TravelSettings _ts = const TravelSettings();
  bool _hasKey = false;
  bool _show = false;
  bool _testing = false;
  String? _result;
  final _key = TextEditingController();

  ReminderHub get _hub => widget.hub;
  String get _uid => _hub.uid();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final ts = await _hub.travelSettings.load(_uid);
    var has = false;
    if (ts.provider.needsKey) {
      try {
        has = (await _hub.keys.read(_uid, ts.provider)) != null;
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _ts = ts;
      _hasKey = has;
    });
  }

  Future<void> _save(TravelSettings s) async {
    setState(() {
      _ts = s;
      _result = null;
    });
    await _hub.travelSettings.save(_uid, s);
    await _load();
    unawaited(_hub.refresh('travel'));
  }

  Future<void> _saveKey() async {
    final k = _key.text.trim();
    if (k.isEmpty) return;
    await _hub.keys.write(_uid, _ts.provider, k);
    _key.clear();
    FocusManager.instance.primaryFocus?.unfocus();
    await _load();
    if (mounted) snack(context, '${_ts.provider.label} key saved on this phone');
  }

  Future<void> _deleteKey() async {
    await _hub.keys.delete(_uid, _ts.provider);
    await _load();
  }

  String _describe(TravelEstimate? e) {
    if (e == null) return 'Add a gym with a location first';
    final why = switch (e.failure) {
      null => '',
      TravelFailure.noConsent => ' (provider not allowed yet)',
      TravelFailure.noKey => ' (no key saved)',
      TravelFailure.noOrigin => ' (your position is unknown)',
      TravelFailure.unauthorized => ' (the key was refused)',
      TravelFailure.quota => ' (provider quota used up)',
      TravelFailure.budget => ' (daily limit reached)',
      TravelFailure.timeout || TravelFailure.network => ' (no connection)',
      _ => ' (provider error)',
    };
    final src = switch (e.source) {
      'fixed' => 'fixed',
      'learned' => 'from earlier answers',
      _ => _ts.provider.label,
    };
    return '${e.minutes} min${e.trafficAware ? ' with traffic' : ''}, $src$why';
  }

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _result = null;
    });
    final now = _hub.clock();
    String text;
    try {
      final a = await _hub.scheduler.estimateTrip(now);
      final b = a == null ? null : await _hub.scheduler.estimateTrip(now, leaveIn: const Duration(minutes: 10));
      text = a == null
          ? _describe(null)
          : 'Leaving now: ${_describe(a)}\nIf I leave in 10 minutes: ${_describe(b)}';
    } catch (e) {
      text = 'Could not estimate: $e';
    }
    if (!mounted) return;
    setState(() {
      _testing = false;
      _result = text;
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = _ts.provider;
    final scheme = Theme.of(context).colorScheme;
    return ReminderSection(
      shotKey: const ValueKey('rem-travel'),
      icon: Icons.directions_car_outlined,
      title: 'Travel time',
      subtitle: p == TravelProviderId.fixed ? 'Fixed ${_ts.fixedMinutes} min' : '${p.label}${_ts.consent ? '' : ' (not allowed yet)'}',
      children: [
        const ReminderNote('Used for "time to go" and the "leave in" line on the Timeline.'),
        const SizedBox(height: 4),
        HChips(
          children: [
            for (final x in TravelProviderId.values)
              ChoiceChip(
                key: ValueKey('travel-provider-${x.name}'),
                label: Text(x.label),
                selected: p == x,
                onSelected: (_) => _save(_ts.copyWith(provider: x, consent: x == p ? _ts.consent : false)),
              ),
          ],
        ),
        const SizedBox(height: 6),
        if (p == TravelProviderId.fixed)
          MinutesRow(
            key: const ValueKey('travel-fixed'),
            label: 'Trip to the gym',
            value: _ts.fixedMinutes,
            min: 1,
            max: 120,
            step: 1,
            onChanged: (v) => _save(_ts.copyWith(fixedMinutes: v)),
          )
        else ...[
          Container(
            key: const ValueKey('travel-disclosure'),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.07),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: scheme.primary.withValues(alpha: 0.25)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.privacy_tip_outlined, size: 18, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'With ${p.label}, your phone\'s current position and your gym\'s coordinates are sent '
                    'to ${p.label} only, with your own key: up to 3 times a day before a "time to go" '
                    'reminder and when you tap Test. Nothing else is sent, and nothing goes anywhere else. '
                    'Without your OK the fixed ${_ts.fixedMinutes} min are used.',
                    style: TextStyle(fontSize: 12.5, height: 1.35, color: scheme.onSurface),
                  ),
                ),
              ],
            ),
          ),
          SwitchListTile(
            key: const ValueKey('travel-consent'),
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            title: Text('Send my position to ${p.label}'),
            value: _ts.consent,
            onChanged: (v) => _save(_ts.copyWith(consent: v)),
          ),
          if (_hasKey)
            ListTile(
              key: const ValueKey('travel-key-saved'),
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              leading: const Icon(Icons.key, color: Color(0xFF2E9E6A)),
              title: const Text('Key saved on this phone'),
              trailing: TextButton(onPressed: _deleteKey, child: const Text('Remove')),
            )
          else
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('travel-key'),
                      controller: _key,
                      obscureText: !_show,
                      autocorrect: false,
                      enableSuggestions: false,
                      decoration: InputDecoration(
                        isDense: true,
                        labelText: '${p.label} API key',
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                          tooltip: _show ? 'Hide' : 'Show',
                          icon: Icon(_show ? Icons.visibility_off : Icons.visibility),
                          onPressed: () => setState(() => _show = !_show),
                        ),
                      ),
                      onSubmitted: (_) => _saveKey(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.tonal(key: const ValueKey('travel-key-save'), onPressed: _saveKey, child: const Text('Save')),
                ],
              ),
            ),
          ReminderNote('Get a key: ${travelKeyPages[p]}', icon: Icons.link),
          const SizedBox(height: 6),
          Row(
            children: [
              const Expanded(child: Text('Getting there')),
              SegmentedButton<TravelMode>(
                key: const ValueKey('travel-mode'),
                showSelectedIcon: false,
                segments: [
                  const ButtonSegment(value: TravelMode.driving, icon: Icon(Icons.directions_car, size: 18)),
                  if (p != TravelProviderId.google) ...const [
                    ButtonSegment(value: TravelMode.walking, icon: Icon(Icons.directions_walk, size: 18)),
                    ButtonSegment(value: TravelMode.cycling, icon: Icon(Icons.directions_bike, size: 18)),
                  ],
                ],
                selected: {p == TravelProviderId.google ? TravelMode.driving : _ts.mode},
                onSelectionChanged: (s) => _save(_ts.copyWith(mode: s.first)),
              ),
            ],
          ),
        ],
        const SizedBox(height: 8),
        Row(
          children: [
            OutlinedButton.icon(
              key: const ValueKey('travel-test'),
              onPressed: _testing ? null : _test,
              icon: const Icon(Icons.route_outlined),
              label: const Text('Test'),
            ),
            if (_testing) ...const [SizedBox(width: 12), SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))],
          ],
        ),
        if (_result != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              _result!,
              key: const ValueKey('travel-result'),
              style: const TextStyle(fontWeight: FontWeight.w600, height: 1.4),
            ),
          ),
      ],
    );
  }
}

// -------------------------------------------------------------- widgets

/// How to add the three home-screen widgets, and a Pin button where the
/// launcher supports it.
class WidgetsSection extends StatefulWidget {
  const WidgetsSection({super.key});

  @override
  State<WidgetsSection> createState() => _WidgetsSectionState();
}

class _WidgetsSectionState extends State<WidgetsSection> {
  WidgetCounts _n = const WidgetCounts();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final n = await NativeWidgets.current.installed();
      if (mounted) setState(() => _n = n);
    } catch (_) {}
  }

  Future<void> _pin(WidgetKind k) async {
    var ok = false;
    try {
      ok = await NativeWidgets.current.requestPin(k);
    } catch (_) {}
    if (!mounted) return;
    snack(
      context,
      ok
          ? 'Confirm on the home screen to add it'
          : 'Your launcher cannot add it from here: long-press the home screen, tap Widgets, find Gym Buddy',
    );
    unawaited(_load());
  }

  @override
  Widget build(BuildContext context) {
    Widget row(WidgetKind k, IconData i, String name, String size, String what, int count) => ListTile(
      key: ValueKey('widget-${k.name}'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      leading: Icon(i),
      title: Text('$name  ($size)'),
      subtitle: Text(count > 0 ? '$what - on your home screen' : what),
      trailing: TextButton(key: ValueKey('pin-${k.name}'), onPressed: () => _pin(k), child: const Text('Pin')),
    );
    return ReminderSection(
      shotKey: const ValueKey('rem-widgets'),
      icon: Icons.widgets_outlined,
      title: 'Home-screen widgets',
      subtitle: _n.total == 0 ? 'None added yet' : '${_n.total} on your home screen',
      children: [
        const ReminderNote(
          'Long-press an empty spot on your home screen, tap Widgets, find Gym Buddy and drag one onto the '
          'screen. They update by themselves; tapping one opens the app.',
        ),
        row(WidgetKind.streak, Icons.local_fire_department_outlined, 'Streak', '2x2', 'Streak days and rest days left', _n.streak),
        row(WidgetKind.week, Icons.view_week_outlined, 'Week', '4x2', 'This week in session colours and your goal', _n.week),
        row(WidgetKind.next, Icons.alarm_outlined, 'Next gym', '4x2', 'Next workout, time, countdown, Start', _n.next),
      ],
    );
  }
}
