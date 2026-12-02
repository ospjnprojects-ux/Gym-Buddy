# Build Rules: how we build an application

One page you can copy into any new project. Domain-neutral on purpose. Longer detail lives in `ARCHITECTURE.md` (the design), `TEAM_PLAYBOOK.md` (agents) and `REPLICATE_ARCHITECTURE_PROMPT.md` (a prompt to start a clone).

## 1. Shape of the system
1. **Phone app first, offline-first.** The phone owns the data in a local SQLite database. It never needs the server to work.
2. **The server is small and optional.** It stores what the user allows, serves the app download and update, and manages versions. Nothing else.
3. **Privacy is the default.** Nothing leaves the phone unless the user switched that category on (all off by default). Media stays local; nothing is written to the gallery unless the user taps Save. Anything shared with other users is anonymous counters only.
4. **Portable.** The whole project (code, server data, scripts) lives in one folder that can move on a pendrive. Scripts never hard-code absolute paths.
5. **Per-user data model.** Every record has an id, `updated_at`, a deleted tombstone and a dirty flag. Sync is last-write-wins. Unknown fields are preserved and sent back (forward compatibility).

## 2. How a release is run (project-manager loop)
1. Talk to the user until the request is understood. Restate it plainly; ask only what changes the build.
2. Write a **contract addendum** in `docs/CONTRACT.md` for the release: data model, logic, UI, tests, decisions. It is the single source of truth.
3. Split by **folder ownership** so agents never edit the same file: logic and server (Sonnet), hard UI and native (Opus), scripts and docs (Haiku, always reviewed).
4. Phase 1: logic and native in parallel. Phase 2: UI on top of the finished logic. Phase 3: verify and publish.
5. **The manager verifies everything personally**: analyze, a full test run, and looking at the golden images. An agent's report is a claim, not proof.
6. Publish with the publish script, commit, and report plainly: what changed, what was verified, what could not be verified.

## 3. Version and update policy
1. `version.json` carries version, build, sha256, size, notes, `min_build` and history. Bump version and build every release.
2. **Release notes are mandatory** (`docs/release-notes/<version>.json`, with major and minor lists). The publish script checks them before building.
3. A build below `min_build` gets HTTP 426 and must update.
4. The in-app updater verifies the SHA-256 before installing and shows the release notes first.
5. After publishing, install on a real device and confirm it launches before saying it works. A release build can differ from tests (see 7.3).

## 4. Security rules
1. Admin endpoints accept loopback only, plus an admin token file, plus a deny-list for proxy headers. Never expose admin through a tunnel.
2. Registration modes: open, invite, closed. Rate-limit per IP.
3. Destructive actions (purge, delete synced data) are done by the user, with a confirm. An agent never runs them.
4. Secrets, keys and tokens never go in the repo or in chat.
5. Hardware access is least-privilege: NFC reads only (never writes tags), location only on opt-in, haptics only from an allow-list.

## 5. Testing rules
1. Logic is pure and **clock-injected**; native bridges are faked. No real sleeps; use polling helpers.
2. One global reset for shared state (`test_support.dart`). Any new global state registers there.
3. Each test file gets its own database folder.
4. **Run one test process at a time.** Concurrent runs lock the tester and cause false failures.
5. Golden images use real fonts and are looked at by a person or the manager, not only diffed.
6. Server tests use temp data and spare ports. Never the real server's port or data folder.
7. A fix needs a test that would have failed before it.

## 6. Rules for agents
1. Never kill processes by image name (`taskkill /IM`, `Stop-Process -Name`). It once killed the user's running server.
2. Never touch the real server data or port, never run purge, never publish, never commit unless told.
3. State the exact files an agent owns and the exact commands it may run.
4. Ask each agent for a report: files changed, test counts, ambiguities resolved, what it could not verify.
5. When an agent hits a usage limit, its saved work is resumed by message, not restarted.
6. Lessons from incidents go into `TEAM_PLAYBOOK.md`, so the same mistake is not repeated.

## 7. Platform pitfalls (Windows + Android + Flutter)
1. Windows PowerShell 5.1: no `&&`, `Join-Path` takes two arguments, write files without a BOM (a BOM broke a Gradle file), `ConvertFrom-Json` needs array flattening, `.cmd` files avoid delayed expansion.
2. Run scripts from their own folder or with full paths; shell state does not carry between calls.
3. **Release builds shrink code (R8).** Classes loaded by reflection need keep rules, or the app crashes at launch even though all tests pass. Always launch the release build on a real device.
4. Some Android plugins fail to build with the installed SDK. Prefer a small MethodChannel over a heavy plugin.
5. There is no emulator: anything device-only (widgets, geofencing, NFC, notifications) is tested by the user, and reports must say so.

## 8. UX rules
1. Haptics only through the allow-list module; a test audits it.
2. Horizontal chip rows use the shared helper (no `Wrap`), enforced by a test.
3. One delete pattern: hold, drag to the bin, Undo.
4. Thumb-zone layouts, dark mode, reduced motion respected.
5. Text always faces the screen; gestures on scrolling lists are vertical only.

## 9. Definition of done
Analyze clean, full tests pass, goldens viewed, published through the script, installed and launched on a real phone, committed with the co-author line, release notes written, and the user told plainly what was and was not verified.
