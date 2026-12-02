# Google Play release checklist (for the team)

Follow top to bottom. Tick each line. Windows PowerShell commands, run from the repo folder
unless said otherwise.

## 0. One-time: tools

- [ ] Flutter stable 3.47 or newer (`flutter --version`), Android SDK with platform 36, JDK 17+
      (Android Studio's bundled JDK is fine).
- [ ] A Google Play developer account (personal or organisation). Note which: it changes step 6.

## 1. Pull

- [ ] `git clone <repo>` (or `git pull`), then `cd app` and `flutter pub get`.

## 2. Signing key (never commit it)

- [ ] Get `gymbuddy-upload.jks` and its passwords from the owner through a secure channel
      (see SIGNING.md, section 4).
- [ ] Put both OUTSIDE the repo, for example `C:\GymBuddy-secrets\`, and create
      `C:\GymBuddy-secrets\key.properties`:
      ```
      storeFile=C:/GymBuddy-secrets/gymbuddy-upload.jks
      storePassword=<store password>
      keyAlias=upload
      keyPassword=<key password>
      ```
- [ ] Point the build at it (each new terminal):
      `$env:GYMBUDDY_KEY_PROPERTIES = 'C:\GymBuddy-secrets\key.properties'`
      (Alternative: copy key.properties to `app\android\key.properties`; git ignores it.
      Never `git add -f` it.)
- [ ] `git status` shows no key file.

## 3. Version

- [ ] `app\pubspec.yaml` line `version: X.Y.Z+N`. **N (versionCode) must be higher than every
      build ever uploaded to Play** (and normally matches the server's sideload numbering:
      0.17.0+43 today). Change it when needed; write `docs\release-notes\<X.Y.Z>.json` as the
      project's rule says.

## 4. Build the bundle

```
cd app
flutter build appbundle --flavor play --release
```
(On the owner's laptop use the lock script so only one Flutter build runs:
`powershell -NoProfile -ExecutionPolicy Bypass -File scripts\with-flutter-lock.ps1 -WorkDir app flutter build appbundle --flavor play --release`
from the repo folder.)

- [ ] Output: `app\build\app\outputs\bundle\playRelease\app-play-release.aab` (about 90 MB).
- [ ] Signed with the upload key, not the debug key:
      `jarsigner -verify -verbose -certs app\build\app\outputs\bundle\playRelease\app-play-release.aab | Select-String "X.509|jar verified"`
      shows `CN=Gym Buddy upload key` and `jar verified`.
- [ ] No install permission:
      `Select-String -Path app\build\app\intermediates\merged_manifest\playRelease\*\AndroidManifest.xml -Pattern REQUEST_INSTALL_PACKAGES`
      prints nothing.
- [ ] Do not commit anything under `build\`.

The sideload APK for the owner's server is unchanged: `flutter build apk --release` (or
`scripts\publish-apk.ps1`) still builds it, now named `app-sideload-release.apk`, with a copy at
the old path `app-release.apk`.

## 5. Play Console: create the app (first time only)

- [ ] Create app: name "Gym Buddy" (LISTING.md), default language English, App, Free.
- [ ] App content (Policy and programs > App content), all from this folder:
  - [ ] Privacy policy URL (publish PRIVACY_POLICY.md on a public page first)
  - [ ] App access: REVIEWER_ACCESS.md
  - [ ] Ads: No
  - [ ] Content rating: CONTENT_RATING.md
  - [ ] Target audience: 18+ (CONTENT_RATING.md)
  - [ ] Data safety: DATA_SAFETY.md, plus the delete-account URL (ACCOUNT_DELETION.md)
  - [ ] Health apps declaration: fitness + nutrition tracking
  - [ ] Location permission declaration with video: PERMISSIONS_DECLARATIONS.md
- [ ] Store listing: LISTING.md text, ASSETS.md graphics (2+ screenshots still to be taken).
- [ ] App integrity > App signing: keep **Play App Signing with a Google-generated key**
      (SIGNING.md option B).

## 6. Testing tracks

- [ ] **Internal testing** first: upload the .aab, add your own Google accounts as testers,
      install from the opt-in link, walk through REVIEWER_ACCESS.md on a real phone.
- [ ] **New personal developer accounts** (created after 13 Nov 2023, checked on Google's help
      page 2026-12-02): a **closed test with at least 12 testers who stay opted in for 14 days
      in a row** is required before you can apply for production. Create a Closed testing track,
      add 12+ testers (email list or Google Group), upload the same .aab, keep them opted in 14
      days, then Dashboard > "Apply for production" and answer the questions about the test.
      Organisation accounts do not have this rule.
- [ ] Read the pre-launch report (Release > Testing > Pre-launch report) for crashes.

## 7. Production

- [ ] Production > Create new release > add the .aab > release notes (from
      `docs\release-notes\<version>.json`, shortened) > Review > roll out (start with a staged
      rollout, for example 20%).
- [ ] First review can take several days.

## 8. Each later update

- [ ] Raise `+N` in pubspec, build (step 4), upload to the same track(s), roll out.
- [ ] Re-check DATA_SAFETY.md and PERMISSIONS_DECLARATIONS.md if features changed.

## Known gaps before the first production release

1. In-app account deletion does not exist yet (ACCOUNT_DELETION.md). Needed because the app can
   create accounts on a server.
2. Phone screenshots not taken (ASSETS.md).
3. The play build was not launched on a real phone yet (only built and unit-tested).
4. Background location needs Google's approval (video), or remove the feature from the play
   build (PERMISSIONS_DECLARATIONS.md).
5. Placeholders in [square brackets] (contact email, privacy policy URL, developer name).
