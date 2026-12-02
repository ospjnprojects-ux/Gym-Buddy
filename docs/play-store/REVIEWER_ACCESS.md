# Reviewer access (Play Console > App content > App access)

Google's reviewers install the app on a phone with no GymBuddy server. Before 2026-12-02 the
app could not get past its login page without a server, which Google would reject ("can't
access the app"). The Google Play build now has a **"Use without a server"** button on the first
page: no account, no password, everything on the phone.

## What to choose in Play Console

App access: **"All or some functionality in my app is restricted"**, then add one instruction
set (no credentials needed). Paste:

```
Name: Use without a server (no login)

Gym Buddy works fully offline. No username or password is needed.

1. Open the app. On the first page tap "Use without a server" (below the Login buttons).
2. You are in. Try: Today tab > start a session and log a set; Food tab > add a food or scan a
   barcode; Progress tab > streak and rubies; More > Settings.

Restricted part: "Login" / "Create account" connect the app to a GymBuddy server that the
user runs on their own computer at home (self-hosted, optional, for sync and an encrypted
backup). We cannot give public access to a private home server. Every feature works without
it; only sync and backup need it.

Optional permissions you may be asked for: camera (barcode/label/QR scanning), microphone
(voice notes), location (gym streak; "Allow all the time" only for the optional gym presence
feature, after an explanation screen), notifications (reminders).
```

## What works without a server (Play build, "Use without a server")

Works fully offline:
- Workouts: sessions, set-by-set runs, rest timers, exercise library, variants, machines, yoga.
- Check-ins with notes, photos, voice notes, videos.
- Streaks, day marks, rubies/rewards, motivation notifications, reminders, home-screen widgets.
- Gyms (saved positions), gym presence (geofence), NFC stickers.
- Food diary, portions, nutrition dashboard, food widget, Quiz & Knowledge, Check names.
- Label reading (on-device ML Kit, bundled model).

Needs the internet but **no** server:
- Barcode lookup of packaged food (Open Food Facts).
- Product cut-out of a photo (Google Play services downloads its model once; the app falls back
  without it).
- Travel time (only with the user's own Mapbox/TomTom/Google key; off by default).

Needs a GymBuddy server (shows a plain "This profile is on this phone only" / "connect a server"
message instead):
- Sync, encrypted backup, devices list, feedback sending, problem report sending, sending food
  name answers, product sharing, delete synced data.

## Limitation to know

The phone-only profile and a server account are separate profiles. If a user later logs in to a
server, they start with that account's data; the phone-only data stays under the phone-only
profile (choose "Use without a server" again to see it). Moving phone-only data into a server
account is not built yet.

## Not verified

The "Use without a server" path is covered by an automated test (`app/test/play_flavor_test.dart`)
but was **not** tried on a real phone (no phone was connected on 2026-12-02). Before sending to
review, install the play build on a phone (internal testing track) and walk through the steps
above once.
