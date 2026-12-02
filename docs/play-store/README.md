# Google Play release kit

Everything the team needs to put Gym Buddy on Google Play. Start with RELEASE_CHECKLIST.md.

| File | What |
|---|---|
| RELEASE_CHECKLIST.md | Step by step: pull, key, build, upload, testing tracks, production |
| SIGNING.md | Upload key, Play App Signing, what the owner hands over (never via git) |
| LISTING.md | App name, short and full description, category, contact |
| ASSETS.md | Graphics sizes; `assets/` has the icon and feature graphic |
| PRIVACY_POLICY.md | Privacy policy text to publish on a web page |
| DATA_SAFETY.md | Answers for the Data safety form |
| CONTENT_RATING.md | Content rating questionnaire and other App content answers |
| PERMISSIONS_DECLARATIONS.md | Permission list, background location declaration |
| ACCOUNT_DELETION.md | What deletes data today, the gap, the web page text |
| REVIEWER_ACCESS.md | How Google's reviewers use the app without a server |

## Two builds from one code base

| | sideload (unchanged) | play (new) |
|---|---|---|
| Command | `flutter build apk --release` (default flavor) | `flutter build appbundle --flavor play --release` |
| Output | `app/build/app/outputs/flutter-apk/app-sideload-release.apk` + copy `app-release.apk` | `app/build/app/outputs/bundle/playRelease/app-play-release.aab` |
| Signed with | the building laptop's debug key (as before) | the upload key from key.properties |
| Self-update from the server | yes | **no** (Play policy): no install permission, no update buttons, no "Update automatically" |
| First page | Login / Create account (server) | same, plus **"Use without a server"** |

Code: `app/android/app/build.gradle.kts` (flavors, signing), `app/android/app/src/play/AndroidManifest.xml`
(removes install permission and components), `app/lib/distribution.dart` (Dart switch, reads the flavor).
