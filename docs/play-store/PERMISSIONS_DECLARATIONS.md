# Permissions of the Google Play build, and the Play Console declarations

Source: merged manifest of the **play release** built 2026-12-02
(`app/build/app/intermediates/merged_manifest/playRelease/.../AndroidManifest.xml`).

## Final permission list (play flavor) and why each one is there

| Permission | From | Why | Kind |
|---|---|---|---|
| INTERNET | app | Optional own-server sync, barcode lookup (Open Food Facts), optional travel time | normal |
| ACCESS_NETWORK_STATE | app | "Photos only on Wi-Fi" for the encrypted backup; knowing if offline | normal |
| CAMERA | app | QR (connect a server), barcode and label scanning, product and check-in photos | runtime, asked when used |
| RECORD_AUDIO | app | Voice notes (check-ins, feedback) | runtime, asked when used |
| ACCESS_FINE_LOCATION / ACCESS_COARSE_LOCATION | app | Streak rule "at the gym", workout start/end point, gym distance | runtime, asked when used |
| ACCESS_BACKGROUND_LOCATION | app | Optional gym presence (geofence arrive/leave) | runtime, only after the in-app explanation and opt-in; **needs a declaration (below)** |
| POST_NOTIFICATIONS | app | Reminders and motivation (max 4 a day) | runtime (Android 13+) |
| RECEIVE_BOOT_COMPLETED | app | Re-plan reminders and geofences after a restart | normal |
| WAKE_LOCK | app | Keep the screen awake during a timed exercise | normal |
| NFC | app | Read the id of paired gym stickers | normal |
| FOREGROUND_SERVICE | androidx.work library | WorkManager's internal foreground worker (not used by our code) | normal |
| com.gymbuddy.app.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION | androidx.core library | Internal, protects the app's own broadcasts | signature |

**Removed in the play flavor** (only in the sideload APK): `REQUEST_INSTALL_PACKAGES`,
`UPDATE_PACKAGES_WITHOUT_USER_ACTION`, the update FileProvider and the install result receiver
(`app/android/app/src/play/AndroidManifest.xml`). Verified: the merger report lists both
permissions as "REJECTED" for playRelease and they are absent from the merged manifest.

Hardware features are all `required="false"` (camera, microphone, NFC), so phones without them
can still install. 64-bit: the bundle contains `arm64-v8a` and `x86_64` native code next to
`armeabi-v7a` (checked in the .aab). 16 KB memory pages (Play rule for targetSdk 35+): every
64-bit native library in the bundle has LOAD segments aligned to 16 KB or more (checked
2026-12-02). targetSdk 36 / compileSdk 36 / minSdk 24 (Play needs targetSdk 36 since
2026-08-31). `bundletool validate` passes.

## Declarations Play Console will ask for

### 1. Location permissions (background location) - REQUIRED

Play Console > Policy and programs > App content > Sensitive permissions > Location permissions.
Google reviews this strictly; a short video is required.

- **Core feature that needs it:** "Gym presence: when the user turns it on, Gym Buddy is told by
  Android when they arrive at or leave a gym they saved, to count gym visits for their workout
  streak and to time gym reminders. It uses geofences only (no route tracking, no continuous
  GPS). Visits are kept on the phone only, 90 days."
- **Why background is needed:** the user is not looking at the app when they walk into the gym;
  geofence events arrive while the app is closed.
- **Prominent disclosure:** shown in the app before the system prompt (Reminders > Gym presence
  > explanation screen "PresenceDisclosure" with the system's "Allow all the time" label).
- **Video (30 s, unlisted YouTube link):** show Reminders > turn on Gym presence > the
  explanation screen > Agree > Android's location page > "Allow all the time" > back in the app
  the gym shows as watched. Record on a phone with the play build.

If the team prefers to avoid this review: remove `ACCESS_BACKGROUND_LOCATION` in
`app/android/app/src/play/AndroidManifest.xml` (`tools:node="remove"`) and hide the Gym presence
switch in the play build (needs a small app change; then the streak uses only the
while-in-use location check). Not done: it would change a feature the owner uses.

### 2. Foreground service types - probably NOT required

Play asks for a foreground service declaration only for `FOREGROUND_SERVICE_<TYPE>`
permissions. This build declares none. Note: the geolocator plugin's own
`GeolocatorLocationService` has `foregroundServiceType="location"` in its manifest, but without
`FOREGROUND_SERVICE_LOCATION` it can never run as a foreground service and the app never asks it
to. If Play Console still shows the "Foreground service permissions" form, answer: no foreground
service is used by the app.

### 3. Request install packages - NOT required

Not in the play build (see above).

### 4. Health Connect / body sensors / activity recognition - NOT used

No such permissions.

## Cleartext (plain HTTP) traffic

`android:usesCleartextTraffic="true"` stays on in both flavors: the optional home server is
reached over plain HTTP on the user's own Wi-Fi (an "Anywhere" address uses HTTPS). Google Play
allows this; it is not a policy violation. All other services (Open Food Facts, ML Kit, travel
providers) are HTTPS. There is no separate network security config file; Android's defaults
(system CAs only, no user CAs) apply.
