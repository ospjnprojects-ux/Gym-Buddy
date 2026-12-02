# GymBuddy team guide

For everyone who pulls this repository to build the app, publish it on Google Play, or run the server.
Read `README.md` first for what the pieces are.

## 1. Ground rules (please read)

1. **No real data and no secrets in git, ever.** Real data = anything from a server's data folder
   (database, vault, media, product photos, logs, admin token, backups, pairing QR). Secrets = signing
   keystores, `key.properties`, passwords, API keys, tunnel tokens, Play service-account JSON.
   The `.gitignore` blocks the usual names; still look at `git status` before every commit.
   If something slipped in, do not just delete it in a new commit (it stays in history): tell the owner.
2. **Secrets come from the owner, never through git or chat.** The owner hands them over in person or
   through a password manager share. Keep them outside the repo folder (see section 4).
3. **The repository is PUBLIC** (at the time of writing). Treat every commit, issue and pull request
   as published to the whole internet.
4. Tests and local servers use a **throw-away data folder and a spare port** (8020-8099), never port 8000
   and never a real data folder.
5. The privacy design is fixed: the server can read only feedback and food-name corrections; everything
   else the phone sends is end-to-end encrypted. Never log request bodies, tokens, barcodes, vault ids or
   addresses. See `docs/SECURITY.md`.

## 2. Prerequisites

| Tool | Version | Used for |
|---|---|---|
| Git | any recent | |
| Flutter | stable channel, Dart SDK ^3.13 (see `app/pubspec.yaml`) | phone app, Windows control panel |
| Android SDK + platform tools | via Android Studio or command-line tools | building / installing the app |
| Java (JDK) | 17 | Gradle |
| Python | 3.11 | server, server tests, conformance tests |
| Windows 10/11 + Visual Studio 2022 "Desktop development with C++" | only for `desktop/` | control panel |

Check with `flutter doctor -v`, `java -version`, `python --version`.

## 3. First-time setup

```bash
git clone https://github.com/ospjnprojects-ux/Gym-Buddy.git
cd Gym-Buddy
```

Server (any OS):

```bash
cd server
python3.11 -m venv .venv
.venv/bin/pip install -r requirements.txt          # Windows: .venv\Scripts\pip install -r requirements.txt
```

On Windows the one-step version is `scripts\setup.ps1` (venv + requirements + `flutter pub get` for app and desktop).

App:

```bash
cd app
flutter pub get
flutter analyze
```

Things that are deliberately NOT in the repo and how to get them:

| Missing piece | Needed for | How to get it |
|---|---|---|
| Play upload keystore + `key.properties` | Play AAB | from the owner (section 4) |
| The sideload signing key (the owner laptop's Android debug keystore) | sideload APKs that must update the owner's installed app | from the owner, only if you publish sideload builds; otherwise your APK cannot update theirs |
| `tools/cloudflared/cloudflared.exe` | Windows quick tunnel (optional) | `tools/cloudflared/README.md` |
| Label-reading models (`tools/label_bench/models/`, ~340 MB) | optional server label OCR / cut-out | `docs/DEPLOY_JETSON.md`, "Optional: label reading" |
| Server data folder | nothing: a new server starts empty | real data stays with the owner |

## 4. Secrets: where they come from and where they live

| Secret | Who has it | Where to put it on your machine |
|---|---|---|
| Play **upload** keystore (`.jks`) and its passwords | the owner | outside the repo, e.g. `C:\Users\<you>\GymBuddy-secrets\upload-keystore.jks` |
| `key.properties` (storeFile, storePassword, keyAlias, keyPassword) | you write it with the values the owner gives you | same secrets folder; point to it with the environment variable `GYMBUDDY_KEY_PROPERTIES`, or as a last resort `app/android/key.properties` (git-ignored) |
| Play Console access | the owner invites your Google account | not a file |
| Server admin token | created by each server in its own data folder | stays on that server; never copy it around |

The Gradle build reads `GYMBUDDY_KEY_PROPERTIES` first, then `app/android/key.properties`. A relative
`storeFile` is resolved next to `key.properties`. The full procedure (creating, backing up, Play App
Signing) is in `docs/play-store/` (`SIGNING.md`, `RELEASE_CHECKLIST.md`): follow those, this guide does not
repeat them.

If you think a secret leaked (pushed, pasted, screenshotted): tell the owner at once. Keys must be
replaced; deleting the commit is not enough.

## 5. Build commands

From `app/`:

| What | Command | Output |
|---|---|---|
| Debug run on a connected phone | `flutter run --flavor sideload` | |
| **Sideload APK** (server update channel) | `flutter build apk --release --flavor sideload` | `build/app/outputs/flutter-apk/app-sideload-release.apk` (also copied to `app-release.apk`) |
| **Play AAB** (Google Play) | `flutter build appbundle --release --flavor play` | `build/app/outputs/bundle/playRelease/app-play-release.aab` |

The Play build stops with a clear message if the upload key is missing. Before any Play upload follow
**`docs/play-store/RELEASE_CHECKLIST.md`** (version bump, release notes, R8 launch test, store listing).

Sideload release to the owner's server (Windows, the owner's machine): write
`docs/release-notes/<version>.json`, then `scripts\publish-apk.ps1` (builds, copies the APK into the data
folder, writes `version.json`). Release builds use R8: always launch-test a release build on a real phone;
keep rules in `app/android/app/proguard-rules.pro`.

Windows control panel: `scripts\build-desktop.ps1` (exe under `desktop\build\windows\x64\runner\Release\`).

## 6. Running the tests

Run one heavy test job at a time (Flutter tests and Gradle builds are memory-hungry).

| Suite | Command | Notes |
|---|---|---|
| App unit/widget/golden tests | `cd app && flutter test` | ~1,600 tests. Goldens in `app/test/goldens/`; failures write images to `app/test/failures/` (git-ignored). Update goldens only on purpose: `flutter test --update-goldens <file>` |
| App static check | `cd app && flutter analyze` | must be clean |
| Server tests | `cd server && .venv/bin/python tests/test_vault.py` (one file at a time; Windows: `.venv\Scripts\python.exe tests\test_vault.py`) | plain scripts, print PASS/FAIL, exit non-zero on failure; each makes its own temp data folder and spare port |
| All server tests (bash) | `cd server && for t in tests/test_*.py; do .venv/bin/python "$t" >/dev/null && echo "ok $t" \|\| echo "FAIL $t"; done` | |
| API conformance (black box) | `python tests/conformance/run.py` | see `docs/api/CONFORMANCE.md` for how it starts a server and what it needs |
| Control panel | `cd desktop && flutter test` | Windows only |

## 7. Day-to-day git

- Branch from `main`, open a pull request, keep commits small.
- Never commit: anything under `server/data/`, keystores, `key.properties`, `.env` files, build outputs,
  `app/test/failures/`. `git status` before `git commit`; `git diff --cached --stat` to see what goes in.
- Big binaries (> 10 MB) do not belong in git: models, executables, APK/AAB files. Document where to
  download them instead.
- Line endings: Linux deploy files are forced to LF by `.gitattributes`; do not change that.

## 8. Where to go next

- Server on a Jetson Nano / Linux: `docs/DEPLOY_JETSON.md`
- API contract: `docs/api/SPEC.md`, `docs/api/openapi.json`, `docs/api/schema.sql`
- Design and rules: `docs/ARCHITECTURE.md`, `docs/BUILD_RULES.md`, `docs/CONTRACT.md`
- Project state and open decisions: `docs/HANDOFF.md`
