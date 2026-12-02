# GymBuddy: project status and working notes for contributors

This page tells a new contributor (human or AI-assisted) where the project stands and how to work on it
safely. Detailed specifications live in `docs/CONTRACT.md` (addenda), `docs/ARCHITECTURE.md` and
`docs/api/`. Release history is in `docs/release-notes/*.json`.

## 1. Working rules

1. **Never touch a running production server or its data.** Everything a server writes is under
   `server/data/` (database, encrypted vault, media, logs, admin token). Tests use temporary data
   directories and spare ports (the 8021-8028 range is used by the test suites; 8000 is the default
   production port).
2. **Privacy design is fixed:** only feedback, diagnostics reports (redacted) and food-name corrections are
   readable by the server; everything else is end-to-end encrypted (the vault). Never log request bodies,
   tokens, barcodes, vault ids, PIN material or tunnel addresses.
3. **Phone debugging over adb:** read only GymBuddy's own logs (`adb logcat -d --pid=$(adb shell pidof
   com.gymbuddy.app)`, `-b crash`). Do not capture other apps' data or screenshots of a user's phone.
4. **One heavy job at a time:** Flutter tests and Gradle builds are memory-hungry. On a shared machine use
   `scripts\with-flutter-lock.ps1`. Never kill processes by image name; only stop processes you started.
5. **Windows PowerShell 5.1:** write files as UTF-8 **without** BOM (a BOM in Gradle or pubspec files
   breaks builds).
6. **Release builds use R8:** keep rules in `app/android/app/proguard-rules.pro` and launch-test a release
   build on a real phone before publishing.
7. Never commit anything under `server/data/`, signing keys or `key.properties` (see `.gitignore`).
8. Device-only behaviour (notifications look, haptics, widgets, geofence, NFC, Android Keystore, Telugu
   keyboard input, PIN key-derivation speed) is only verified when someone has tested it on a real phone.

## 2. The system (three roles that stay separate)

- **Server** (headless, Python 3.11, FastAPI + uvicorn, SQLite file `server/data/gymbuddy.db`, default
  port 8000): `server/main.py` plus `admin.py`, `vault.py`, `food_ref.py`, `food_review.py`,
  `products.py`, `media.py`, `tunnel.py`, `tailscale.py`, `logbook.py`, `service.py`, `mcp_tools.py`,
  `gymbuddy_mcp.py`. CLI: `gymbuddy.cmd` (start, stop, status, qr, backup, where, autostart, tunnel, logs,
  errors, stats, review). `start` runs the server detached.
- **Control panel** (Flutter Windows, `desktop/`): tabs Devices, MCP, Users, Logs, Console, Phone (USB),
  Public, Products. It talks to the server only through the `/admin` API (loopback + admin token file;
  proxied requests are refused). Closing the panel never stops the server.
- **Phone app** (Flutter Android, `app/`, package `com.gymbuddy.app`, offline-first SQLite): talks to the
  server over LAN, Tailscale or tunnel addresses. Two flavors: `sideload` (self-updating APK hosted by the
  server) and `play` (Google Play build).
- **Data:** the server makes a daily database backup (keeps 7). Vault, media and product folders are not
  backed up automatically; see `docs/DEPLOY_JETSON.md` for a backup timer on Linux.

## 3. Feature overview (newest first; details in `docs/release-notes/` and `docs/CONTRACT.md`)

Food quiz and knowledge (check names, quiz, facts with sources), motivation notifications, gems and
rewards, Cloudflare quick-tunnel addresses, PIN + object recovery, end-to-end encrypted vault backup,
set-by-set workout runner, reminders and widgets, sessions, routines, yoga, equipment, NFC check-ins,
diet log, product database (barcodes, Open Food Facts lookups, label reading), progress charts.
Streak rule: workout done + at the gym (GPS) + at least 20 minutes.

## 4. Food data

- `docs/food/ingredients_natural.json`: 184 ingredients (Telugu names, transliteration, aliases, group,
  origin, availability, matching IFCT 2017 row code). Names and origin/availability notes are drafts
  until reviewed; `confidence` says how sure each row is.
- `docs/food/dishes_to_define.json`: dishes with names only (recipes not yet defined).
- Name corrections come from the app (Check names) to the server (`food_review` table). Apply them with
  `python scripts/apply_food_review.py` (dry run writes `docs/food/review_changes.md`; only `--apply`
  updates the JSON and regenerates `app/assets/food/*.json`). Review the change list before applying.
- Known issue: every `ifct_url` points to a CSV download, not a readable page.
- Not built yet (see addenda D1/X2/X3/D2): nutrient engine derived from ingredients, Menu with meal slots,
  household portion presets, RDA reference percentages (information only), nutrition cards.

## 5. Open design questions

- Control panel on Android / web, server login and pairing for remote control (partly built: see the
  control API in `docs/api/`).
- Database layer: keep SQLite behind a swappable access layer; PostgreSQL only if the server moves to its
  own machine and needs it. The API contract and conformance tests (`tests/conformance/`) are the portable
  specification for any future rewrite (see `docs/api/RUST_PORT_PLAN.md`).
- Background auto-updates on Wi-Fi, and a "rendezvous" so phone and server find each other when both are up.
- Contribution points for shared exercises (opt-in, anonymous).
- A fixed public address (Cloudflare named tunnel with your own domain) instead of quick tunnels.
- Scheduled backups of vault/media/product folders on Windows.

## 6. Not verified on real hardware (say so if asked)

Telugu keyboard input in Check names, Android Telugu font look, notification look, reward vibration and
animation, backup + PIN + object setup end to end, PIN key-derivation time on a phone (estimated 3-5 s),
widgets, geofence, NFC, Windows autostart at sign-in, and the Phone (USB) tab against a real device.

## 7. Where things are

- `docs/CONTRACT.md` (all addenda), `docs/BUILD_RULES.md`, `docs/SECURITY.md` (vault and recovery threat
  model), `docs/SETUP.md`, `docs/TEAM_GUIDE.md`, `docs/TEAM_PLAYBOOK.md`, `docs/CONFIGURATION.md`,
  `docs/release-notes/<version>.json` (required before publishing).
- `app/lib`: `food/` (logic), `food_ui/` (screens), `gems/`, `reminders/` + `reminders_ui/`, `vault/` +
  `vault_ui/`, `diet_screen.dart`, `db.dart`. Assets: `app/assets/food/` (generated by
  `scripts/build_food_asset.py`), `app/assets/reminders/messages.json`, `app/assets/vault/`.
- Tests: `app/test` (goldens in `app/test/goldens`), `desktop/test`, `server/tests` (plain scripts:
  `server/.venv/Scripts/python.exe server/tests/test_x.py`), `tests/conformance` (HTTP contract tests).
- Release (sideload channel): bump `app/pubspec.yaml`, write `docs/release-notes/<version>.json`, run
  `scripts\publish-apk.ps1` (builds, copies the APK, writes `version.json`), then the server offers the
  update. Install on a connected test phone with `adb install -r <apk>`.
- Golden tests load real fonts from `FLUTTER_ROOT` (default `C:\src\flutter`); see `docs/CONFIGURATION.md`.
