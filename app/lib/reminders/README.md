# Reminders, gym time and travel time (v0.11.0, ADDENDUM V)

Pure Dart logic, clock-injected, everything LOCAL (no sync category). The
Android layer and the UI call `ReminderScheduler`; nothing in here reads the
wall clock or the network by itself.

## Files

| File | What |
|---|---|
| `time_math.dart` | minute-of-day helpers, circular median / diff |
| `gym_time_model.dart` | `GymTimeModel.fromWorkouts(...)`: learned start per weekday (>= 4 samples in 8 weeks) else overall, median, circular-safe, confidence, `learnedFor(date)`, `weekdayTable` |
| `target_times.dart` | `TargetTimes` (global + per weekday), `TargetTimesStore` (`MemoryTargetTimesStore`, `DbTargetTimesStore` on table `gym_targets`) |
| `gym_score.dart` | `buildGymReport(...)`: deviation + score (D = clamp(max(60, worst), 60, 240)), bands, weekly / all-time averages, presence arrival preferred |
| `presence.dart` | `PresenceEvent`, `PresenceModel` (visits, arrival, dwell, `atGymNow`), `PresenceStore` (`MemoryPresenceStore`, `DbPresenceStore`, 90 days) |
| `reminder_models.dart` | `ReminderType`, `ReminderEvent`, `ReminderSettings` (+ stores), `LogEntry` / `ReminderLogStore` (table `reminder_log`) |
| `reminder_rules.dart` | `ReminderRules(ReminderInput)`: `due()`, `plan(day)`, `upcoming()`, `nextDueAt()`, `nextExpected()`, `slotsFor(day)` |
| `widget_snapshot.dart` | `buildWidgetSnapshot(...)` -> JSON for the home-screen widgets (shape documented in the file) |
| `reminder_scheduler.dart` | `ReminderScheduler` facade + `ReminderDataSource` (`DbReminderDataSource`, `MemoryReminderDataSource`; 0.12.3: `mealDays`, `plannedDays`) |
| `tick_log.dart` | 0.12.3: tick breadcrumbs (`TickCrumb`, 7 days, local only) + two marks (`scheduled_since`, `prompted_at`) |
| `../travel/*` | `TravelTimeProvider`, `FixedMinutes`, `MapboxDirections`, `TomTomRouting`, `GoogleRoutes`, `TravelService`, call budget, key store |

## Facade (what native code and UI call)

```dart
final s = ReminderScheduler(source: DbReminderDataSource(), travel: travelService, origin: currentLatLon);
await s.computeDue(now);            // List<ReminderEvent>, highest priority first
await s.recordSent(event, now);     // after the notification was shown (dedupe + cap)
await s.recordAction(event.key);    // user tapped it / an action (ends a back-off)
await s.snooze(event.key, now);     // returns when it comes back (default +30 min)
await s.skipToday(now);             // UI then opens the day-reason sheet
await s.nextDueAt(now);             // next wake-up, null = nothing planned
await s.schedule14Days(now);        // JSON map {v, generated_at, days, snooze_min, events[]}
await s.widgetSnapshot(now);        // WidgetSnapshot.toJsonString() -> SharedPreferences
await s.gymTimeReport(now);         // deviation + score for the Progress card / Timeline chip
await s.recordPresence(event);      // geofence enter / exit (ignored unless presence is opted in)
await s.estimateTrip(now, leaveIn: Duration(minutes: 10)); // on demand ETA
```

`ReminderEvent.toJson()` is the contract with native code: `key` (dedupe),
`id` (stable notification id), `type`, `channel` (reminders | measurements |
goals), `at` (UTC ISO), `at_local`, `title`, `body`, `payload` (`action`:
`start_workout` | `open_checkin_weight` | `open_checkin_photo` | `open_app`,
checklist, leave_by ...).

## Rules in one place

* 0.12.3 (ADDENDUM Y): ON by default, daily weigh-in 07:30, daily check
  20:30; photo and presence stay opt-in. `ReminderSettings.explicit` marks
  settings saved by the user with 0.12.3+; settings stored without it (0.11 /
  0.12.2, when off was the default) get the master switch on and an "off"
  weigh-in turned daily (`migrateLegacy`); a deliberate off saved since stays off.
* Nothing is delivered while the current time is in quiet hours (a late tick
  never wakes anyone); the native fallback entries expire at the next quiet start.
* Quiet hours 22:00-07:00: a morning-quiet
  reminder moves to the end of the quiet period (never past the expected
  time), an evening / night one is dropped.
* Max 3 per day (sent ones count). When more are planned the highest priority
  stays: time to go > at gym > prepare > weigh-in > daily check > photo > streak > goal.
* DAILY CHECK (`ReminderType.dailyLog`, key `dailylog:DAY`, today only, default
  20:30): lists ONLY what is missing (`missingToday()`): the weight (daily
  weigh-in only), a meal (only when the food diary was used in the last 30
  days), a workout (only when one is planned today or the week is behind the
  goal's pace `floor(goal * weekday / 7)`; never on rest / sick / travel marks,
  the free weekly rest day, or once a workout is done / running). Nothing
  missing = nothing sent. Tap opens the first missing item: weight check-in,
  Diet add sheet (`open_diet_add` -> route `diet_add`), the Timeline.
* WEIGH-IN stays deliverable 12 h (so it fires the same day when the phone /
  app wakes late); `resolvedToday()` gives the weigh-in / daily check keys whose
  reason is gone and the hub cancels those notifications (and their snoozes).
* `todayOverview()`: the plain "what fires today and why" lines of the
  Reminders page (sent / planned / held with the reason / nothing to send).

* Expected time = target of the weekday (else global) if set, else the learned
  time (needs >= 3 workouts). Both are used, as two spaced slots, when they
  differ by more than 20 minutes.
* PREPARE = expected - 45 min. TIME TO GO fires at expected - travel minutes
  - 5 and says "Leave by 18:38 to be at Iron Temple by 19:00 (about 22 min
  with traffic)". PREPARE is dropped once TIME TO GO of the same slot is due.
* Silenced: workout nudges on rest / sick / travel marked days, on the
  unmarked weekly rest day (unless a target or learned workouts exist for
  that weekday), once a workout is done or running today; ALL but the
  at-gym reminder while the user is at a gym (presence opt-in).
* A reminder is delivered at most 30-120 minutes late (`staleAfter`), never
  twice (`reminder_log`), and a snooze returns it as `<key>~sN`.
* Back-off: 3 consecutive reminder days with no tap / snooze / skip / workout
  -> at most 1 reminder a day and none the day after one; any response ends it.
* GOAL: only in the evening, when `goal - done >= days left (today included) - 1`.
  STREAK: evening, streak >= 2 and one more counted off day breaks it.
* goal / streak / at-gym reminders are only planned for today (they depend on
  what happens); `schedule14Days` therefore leaves them out.

## Travel time

`TravelService.estimate(...)` never throws. Provider "fixed" does no network.
A real provider is called only with `TravelSettings.consent` (explicit
opt-in + disclosure in the UI), a key from `flutter_secure_storage`
(`SecureApiKeyStore`) and a start point; only the two coordinates (and the key)
leave the phone, to that provider. Max 3 scheduled calls per day
(`TravelCallBudget`), on-demand calls are separate. Timeout 6 s. On any failure
(401, quota, timeout, bad answer, no route) the result is the smoothed learned
minutes, else the fixed minutes, with `fallback: true` and the reason.

Request shapes (see `travel_providers.dart`): Mapbox Directions v5 GET
`.../mapbox/{driving-traffic|walking|cycling}/{lon},{lat};{lon},{lat}?access_token=`;
TomTom GET `/routing/1/calculateRoute/{lat},{lon}:{lat},{lon}/json?key=&traffic=&travelMode=&departAt=`;
Google Routes POST `routes.googleapis.com/directions/v2:computeRoutes` with
`X-Goog-Api-Key`, `X-Goog-FieldMask`, `routingPreference: TRAFFIC_AWARE` and
`departureTime` (future only, DRIVE only).

## Database (v12)

New local-only tables: `gym_targets`, `reminder_log`, `presence_events`
(created by `onCreate`, and by `onUpgrade` for any older version).

## Tests

`test/v110_time_test.dart`, `v110_rules_test.dart`, `v110_travel_test.dart`,
`v110_scheduler_test.dart` (shared builders in `test/reminder_fakes.dart`).

## Phase 2: integration and screens (`lib/reminders_ui/`)

| File | What |
|---|---|
| `reminder_hub.dart` | `ReminderHub`: `attach()` at HomeShell start (tick handler, data / lifecycle listeners, notification actions, presence events), `refresh()` (widget snapshot -> `NativeWidgets`, 14-day schedule -> `NativeScheduler`, gym fences), `tick()` (live + headless `reminderTick`), `handleAction()` (start / snooze / skip / deep links -> `ReminderHub.intents`), `glance()` (Timeline chips + hero line), `nativeWidgetMap()` (Dart snapshot -> the flat Kotlin keys) |
| `reminders_screen.dart` | Settings -> Reminders (master switch + permission flow, your gym time, before the gym, quiet hours, checklist, measurements, goal / streak, status) |
| `reminder_sections.dart` | presence, travel time, widgets help |
| `reminder_widgets.dart` | section card, clock picker, rows, the two explanation dialogs |
| `reminder_routes.dart` | weigh-in / photo deep links into the check-in |

Progress: `lib/progress_ui/gym_time_card.dart` (section `ProgressSection.gymTime`,
shown when `ProgressData.gymTime` is set). Timeline: `TodaySource.gymGlance`,
`TimelineCtx.gym`. Tests: `test/v110_ui_test.dart`, goldens `test/v110_golden_test.dart`.

## 0.12.3 (ADDENDUM Y)

`reminders_ui/reminder_permission.dart`: the friendly sheet ("Allow reminders?
Weigh-in, gym time, streak", Allow / Not now; "Open settings" when Android will
not ask again), `maybeAutoPrompt` (HomeShell after the first frame: reminders on,
permission missing, not in a workout, at most once a week; `AutoPrompt.enabled`
is switched off for unrelated tests in `test_support.dart`) and
`askForNotifications` (banner "Notifications are off - Turn on", test button).
The hub writes a breadcrumb for every tick decision (`sent` / `skip` / `none` /
`off`, with the reason), the test button and every cleared notification; the
Reminders page shows them under "Background log", the "Today" card, the
"Daily check" section and a battery hint when no background tick ran for 24 h.
Tests: `test/v123_reminders_test.dart`, goldens `test/v123_golden_test.dart`.

## 0.13.3 (ADDENDUM R2): motivation notifications

| File | What |
|---|---|
| `../../assets/reminders/messages.json` | the message bank: 208 messages `{id, category, tone, title, body, emoji, theme, cta, source?}`; 13 categories, tones cheeky / gentle / quote; classics carry `source` (author, work, public-domain translation + year) |
| `motivation.dart` | `MessageBank`, `MotivationMessage`, `MotivationStyle` (Cheeky / Gentle / Quotes only), `NudgeTheme` (5 bright themes, contrast-checked), `pickMessage` (seeded mulberry32 shuffle indexed by day; never one of the last 14 sent ids while another is left, else least recently used; only messages whose placeholders can be filled), `comebackCategory` (1, 2, 3-6, 7+ missed days), `MotivationSettings` (nested under `motivation` in the reminder settings JSON; missing = defaults, ON), `MotivationHistoryStore` (prefs `motivation_recent_UID`) |
| `motivation_asset.dart` | `ensureMessageBank()` reads the asset once per isolate (live app + headless tick) |

Rules (`reminder_rules.dart`, only when `ReminderInput.motivation` is set and Motivation is on):
MORNING 08:30 (`mot:quote:DAY`; a rest-day note on rest / sick / travel marks and the free weekly rest day),
WORKOUT NUDGE 16:30 (`mot:nudge:DAY`; only when a workout is planned, has a usual / target time, or the week is
behind the goal pace; weekend days use `weekend_push`, every third day `gems_hint` when there are gems),
COMEBACK (`mot:comeback:DAY`, today; replaces the nudge after 1+ missed streak days, at the usual time else 16:30),
STREAK NUDGE 19:30 (`mot:streak:DAY`, today; streak >= 1 and today not counted; replaces the classic streak reminder),
MILESTONE (`mot:milestone:DAY:N`, at the session's end; posted at once by `ReminderHub.postInstant` on refresh;
dropped inside quiet hours). Nothing nags on excused days, once a workout is done / running, or at the gym.
Weigh-in / photo take bank texts too. Caps: classic reminders <= `maxPerDay` (3); all together <=
`motivation.maxPerDay` (4); back-off 1. Priorities: milestone 95 > ... > streak nudge 52 > comeback 48 >
workout nudge 46 > goal 40 > morning 30. Channel `nudges`; buttons go ("Let's go" = start) / later (snooze 120 min).
Tests: `test/v133_motivation_test.dart` (bank lint, themes, pick, scheduling, migration, hub, screens), goldens
`test/v133_golden_test.dart`. UI: `reminders_ui/motivation_screen.dart`, `reminders_ui/nudge_card.dart`.
