# Android native layer (0.11.0, ADDENDUM V)

Small Kotlin + MethodChannels, no Flutter plugins added. Kotlin lives in
`app/src/main/kotlin/com/gymbuddy/gymbuddy/`, the Dart bridge in `lib/native/`
(interfaces + MethodChannel implementations + Fakes; tests in
`test/v110_native_bridge_test.dart`).

## Dependencies
- `androidx.work:work-runtime:2.9.1` (scheduler; ships R8 keep rules for workers)
- `com.google.android.gms:play-services-location:21.2.0` (GeofencingClient; the same
  version geolocator already pulls in)

## Manifest additions (all minimal)
| Item | Why |
|---|---|
| `POST_NOTIFICATIONS` | reminders on Android 13+; requested only when the user turns reminders on |
| `RECEIVE_BOOT_COMPLETED` | re-plan ticks, re-register geofences (the system drops them on reboot), redraw widgets |
| `ACCESS_BACKGROUND_LOCATION` | geofences fire while the app is closed; opt-in only, granted on the system settings page on Android 11+ |
| `StreakWidget`, `WeekWidget`, `NextGymWidget` (exported) | AppWidgetProviders; the launcher host sends APPWIDGET_UPDATE |
| `WidgetRefreshReceiver`, `NotificationActionReceiver`, `GeofenceReceiver` (not exported) | reached only via our explicit PendingIntents |
| `SystemEventsReceiver` (not exported) | BOOT_COMPLETED, MY_PACKAGE_REPLACED, TIMEZONE_CHANGED, TIME_SET (system broadcasts, exempt from the implicit-broadcast limits) |

Not added on purpose: `SCHEDULE_EXACT_ALARM` / `USE_EXACT_ALARM` (reminders tolerate
+-15 min), `FOREGROUND_SERVICE` (no long-running work; no continuous GPS).

PendingIntents are all `FLAG_IMMUTABLE` except the geofence one: Play services
fills in the event extras, so it must be `FLAG_MUTABLE` on Android 12+ (it is
explicit to our non-exported receiver, so it cannot be redirected). Launch
intents carry a distinct action per origin/action/id (extras are not part of
PendingIntent identity) and no data URI (Flutter deep linking would read it as a route).

## Channels
**`gymbuddy/widgets`**: `updateSnapshot(jsonString)`, `refresh()`, `installed() -> {streak, week, next}`,
`requestPin('streak'|'week'|'next') -> bool`.

**`gymbuddy/notifications`**: `permissionStatus() / requestPermission() -> 'granted'|'denied'|'blocked'`,
`openSettings()`, `show(spec) -> bool`, `cancel(id)`, `cancelAll()`, `takePendingActions() -> [action]`.
Native -> Dart: `actionsAvailable` (then Dart drains).
Spec: `{id, channel: reminders|measurements|goals, title, body, actions: [start, snooze, skip],
route: start|checkin_weight|checkin_photo|timeline, key, payload}`.
Action: `{origin: notification|widget, action: tap|start|snooze|skip, route?, id?, key?, payload?, atMs}`.
Start / Skip / taps open MainActivity directly (no trampoline); Snooze is a broadcast that
re-posts the same notification after 30 min (WorkManager), unless the day was skipped.
"Skip today" also silences the native fallback for the rest of the day (`clearSkipDay` undoes it).

**`gymbuddy/scheduler`**: `ensure()`, `updateSchedule(jsonString)`, `setHeadless(bool)`, `planNext(epochMs|null)`,
`tickSoon(reason)`, `drainFired() -> [{key,id,atMs,type}]`, `clearSkipDay()`, `cancelAll()`, `status()`.
Native -> Dart (live app): `tick({reason}) -> {handled, posted, nextDueAtMs}`.
Schedule JSON: `{"entries": [spec + {atMs, expiresAtMs?, type?}], "arrival": {enabled, title, body ('{gym}'), suppressDays: ['yyyy-MM-dd'], ...spec}}`
(a bare list of entries is accepted too).

**`gymbuddy/presence`**: `available()`, `registerGyms([{id, name, lat, lon, radius}]) -> null|'permission'|'background_permission'|'location_off'|'too_many'|'unavailable'|'failed'`,
`clear()`, `reapply()`, `drainEvents() -> [{gymId, type: enter|exit, atMs}]`, `locationStatus()`,
`requestForeground()`, `requestBackground()`, `openAppSettings()`. Native -> Dart: `eventsAvailable`.

**`gymbuddy/background`** (headless engine only): Dart asks `reason`, answers `tickDone(result)`.

## Scheduler
WorkManager unique periodic work `gymbuddy-tick` (15 min, UPDATE since 0.12.3 - keeps the
period and enqueue time but replaces a stale spec - no constraints) + unique
one-time `gymbuddy-next` (REPLACE) for the next due moment. A tick: redraws widgets; if
`setHeadless(true)` runs the Dart tick (live UI engine when the app process is alive, else a
headless FlutterEngine running `reminderTick` in `package:gymbuddy/native/background_entry.dart`,
25 s timeout, engine destroyed afterwards); when Dart did not handle it (no handler, error,
timeout) Kotlin posts due entries of the stored schedule: never twice (fired keys, 15 days),
max 3 per day, nothing past `expiresAtMs` (default +2 h), nothing on a skipped day. A geofence
arrival requests an immediate tick (`arrival:<gymId>`) and the fallback posts the `arrival` template
once per gym per day. Re-planned on app open, boot, app update, timezone/clock change.
**Precision: about +-5-15 min; in deep Doze WorkManager waits for a maintenance window.**

Phase 2 wiring: set `BackgroundTick.handler` in `installBackgroundHandlers()` (background_entry.dart)
and call it at app start; touch `NativeScheduler.current` at startup so live ticks are answered.
main.dart exports `reminderTick` so AOT keeps the entrypoint.

0.12.3: reminders are ON by default, so the app schedules on its first open after the
update (an install updated from 0.12.2 has no schedule until then: the 0.12.2 default
was off, which cancelled everything). Dart rewrites the native schedule right after it
posts (the fallback never re-posts it); entries expire at the next quiet-hours start.
Route `diet_add` (daily check, "a meal" missing) is opaque to Kotlin and comes back
to Dart in the action. No new Kotlin classes, no new reflection, so no new R8 rule.

## Widgets

STREAK 2x2, WEEK 4x2 (week row + goal ring drawn on a Canvas bitmap: joined-run pills with a gradient
between session colours, today ring, rest/missed marks), NEXT GYM 4x2 (title + colour dot, target /
usual time, countdown recomputed natively from `next.atMs`, ETA, Start button -> route `start`).
Gradient card colours switch with the system dark theme (values-night); bitmaps use neutral
white-alpha colours that read on both. Updated on snapshot change, every tick, `updatePeriodMillis`
30 min, a non-wakeup alarm at local midnight, boot. Pickers: `previewLayout` (12+) / `previewImage`.

Snapshot keys: `streakDays, restUsed, restBudget, week[7]{date,label,state: workout|rest|missed|none|today,
color, today}, joinedRuns[{from,to}], weekGoal{done,target}, next{title,color,targetTime,learnedTime,
uses: target|learned, atMs, countdown, eta, gym}, theme{accent}` (snake_case aliases accepted).

## Presence
Geofences (ENTER|EXIT, INITIAL_TRIGGER_ENTER, radius clamped 100..2000 m, 5 min responsiveness, max 90).
Needs FINE location (an 'approximate only' grant returns `permission`) and, on Android 10+, background
location. Android 10: `requestBackground` shows the dialog with 'Allow all the time'; Android 11+: it
opens the app's location permission page; once the system refuses to ask, the app details page.
Fences are re-registered after boot / app update (forced) and on app open only when not registered
since this boot (fingerprint: boot count + gym list) so INITIAL_TRIGGER_ENTER does not replay.

## Not verifiable without a device
Widget rendering on real launchers, notification delivery / Doze timing, headless engine start-up
time with all plugins, geofence triggering, permission-page behaviour per OEM.

## 0.13.3 (ADDENDUM R2): colourful motivation notifications
- Channel `nudges` = "GymBuddy nudges", IMPORTANCE_HIGH (heads-up; the user can mute it alone).
- A spec with `style` {theme, emoji, cta, gem_line?, msg_id, category, source?} is drawn with RemoteViews
  (`res/layout/notif_nudge_collapsed.xml`, `notif_nudge_expanded.xml`; LinearLayout + TextView only) inside
  `NotificationCompat.DecoratedCustomViewStyle` (collapsed, expanded and heads-up views). The gradient
  background is chosen with `setInt(root, "setBackgroundResource", R.drawable.nudge_bg_<theme>)`; colours in
  `res/values/nudge_colors.xml` mirror `NudgeTheme` (a Dart test compares them; white text >= 4.5:1 on both
  gradient stops, so no values-night variant). Accent = small-icon colour. Title/text are also set as the
  plain content (lock screen, accessibility).
- Fallback: if building the custom notification throws, or notify() rejects it, the standard BigText
  notification is posted (emoji in the title, gem line in the text, theme accent).
- Buttons: `go` -> "Let's go" (opens MainActivity with action 'start', route 'start'); `later` -> "Later"
  (NotificationActionReceiver snooze with `spec.laterMin`, default 120 min; the recorded action carries
  `snoozeMin`). Fired-log entries carry `msg` (the message id) for Dart's no-repeat list.
- Native fallback daily cap 3 -> 4. No new classes loaded by reflection, so no new R8 rule
  (`setBackgroundResource` is a framework @RemotableViewMethod).
- Not verifiable here: the real look on the user's launcher / OEM skin, heads-up behaviour, delivery timing.

## 0.15.0 label camera flow (ADDENDUM F2 / F1.3): `LabelChannel.kt`, channel `gymbuddy/label`
- Dependencies: `com.google.mlkit:text-recognition:16.0.1` (BUNDLED Latin model inside the APK: offline, no
  download; same ML Kit common 18.11.0 that mobile_scanner's bundled barcode model already uses) and
  `com.google.android.gms:play-services-mlkit-subject-segmentation:16.0.0-beta1` (the model is NOT in the APK;
  Google Play services downloads it). No Flutter plugin was added: a MethodChannel was enough (BUILD_RULES 7.4).
- `recognize({path}) -> {width, height, lines: [{text, points: [x0,y0..x3,y3], confidence?, angle}]}`: the photo
  is decoded upright (EXIF) at <= 2048 px; coordinates are in that frame (Dart scales by width/height).
- `segmenterStatus() -> ready|missing|unavailable`, `requestSegmenter({urgent})`: deferred install (Play services
  downloads when the phone is idle) after a failed attempt; urgent install only when the user taps Retry.
- `cutout({src, dst}) -> {status: ok|poor|unavailable|failed, coverage}`: multi-subject segmentation, picks the
  biggest subject near the middle (a hand at the edge loses), rejects masks under 2 % / over 92 % of the photo
  or with solidity < 0.30 ("poor"), composites on a TRANSPARENT 1024x1024 canvas (gentle white glow, soft
  contact-shadow ellipse, faint drop shadow) and writes WebP with alpha (WEBP_LOSSY q88 on Android 11+,
  legacy WEBP before). The original photo is never modified.
- Paths must be inside the app's data dir (same rule as the gallery channel). One background thread; ML Kit
  clients are closed after each call (RAM).
- R8: explicit keeps for `com.google.mlkit.**`, the two `gms.internal.mlkit_vision_*` packages and native
  methods (ML Kit finds its component registrars by class name from manifest meta-data). Release build
  compiles; NOT launched on a device.
- Not verifiable here: OCR quality of ML Kit on the owner's labels, speed and RAM on the phone, the model
  download through Play services, the cut-out look on real photos.

## 0.17.0 'GymBuddy food' widget (ADDENDUM G1-C): `FoodWidget.kt`
- Provider `FoodWidget` (4x2, `res/xml/widget_food_info.xml`, `res/layout/widget_food.xml`), exported
  receiver like the other three. Drawn by `FoodWidgets.views`; P/C/F bars are a Canvas bitmap (`FoodRenderer`).
- Data: `gymbuddy/widgets` `updateFood(jsonString)` -> NativeStore key `food_widget` (NOT the shared
  snapshot, which the reminder hub rewrites whole). `installed()` also returns `food`; `requestPin('food')`.
  JSON: `{date, kcal, goal?, protein?, carbs?, fat?, shares: {protein, carbs, fat} (percent of macro energy) | null, count, updatedMs}`.
  A `date` other than today is drawn as an empty day; `{}` (signed out) shows "Open Gym Buddy".
- Redraws: `WidgetUpdater.updateAll` (midnight alarm, reminder tick, boot/package replaced, refresh) + updatePeriodMillis 30 min + every Dart write. No new alarms or work.
- Camera button: `Notifier.launchIntent(origin 'widget', action 'food_scan')` -> MainActivity queues it
  (cold and warm start, as the other widget buttons) -> ReminderHub.handleAction diverts it to
  `lib/nutrition_dash/food_scan_router.dart` (scanner -> guided capture -> diary). Taps older than 2 min are dropped.
- UNVERIFIED on a device (no emulator): the widget look, resizing, the camera deep link, the preview image.
