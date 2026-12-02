# Reusable prompt: laptop server (GUI + CLI + MCP + QR) + self-updating Android app

Copy everything inside the fence into a new Claude Code session, fill the <PLACEHOLDERS>.

```
I want to build <APP_NAME>: <ONE-PARAGRAPH DESCRIPTION OF THE APP>.
Before writing any code, tell me what you understood, the architecture, and the plan, then wait for my approval.

ARCHITECTURE (proven pattern, follow it)
Monorepo at <PROJECT_PATH>, portable on a pendrive between two Windows laptops (git init; scripts\clean.ps1 removes machine-specific folders; scripts\setup.ps1 rebuilds them; CLAUDE.md + docs keep context):
  app/      Flutter Android app. OFFLINE-FIRST: local SQLite is the source of truth; rows have updated_at (UTC ISO), deleted tombstone, dirty flag, user_id. Manual "Sync now" to the server; last-write-wins. Works fully with the server off.
  server/   Python FastAPI + SQLite on the laptop (port 8000, 0.0.0.0). Storage + sync + APK hosting + version info. Not needed for daily use.
  desktop/  Flutter Windows GUI that controls the server (see below).
  scripts/  PowerShell 5.1-compatible: setup, publish-apk, build-desktop, clean.
  docs/     CONTRACT.md (shared source of truth), BACKLOG.md, TEAM_PLAYBOOK.md, release-notes/<version>.json
  gymbuddy.cmd (rename for my app)  CLI shim -> server\.venv python -> server\<app>_cli.py

SERVER REQUIREMENTS
- Public: GET / landing page (app name, version, big Download button, QR image, LAN URL as text), GET /qr.png (QR of the landing URL; LAN IP detection must prefer the Wi-Fi adapter and skip virtual/169.254 adapters), GET /api/health, GET /api/version {version, build, apk_url, sha256, size, notes, major[], minor[]}, GET /download/<app>.apk.
- Accounts: username+password (scrypt, per-user salt, constant-time compare), hashed bearer tokens with expiry, login rate limit, per-user data scoping with composite keys (user_id,id). Google sign-in deferred (needs shared signing key SHA-1).
- POST /api/sync: push dirty rows + since, returns changes (LWW, tombstones, server_modified so late-pushed old edits still propagate).
- /admin/* control API: allowed ONLY from loopback (127.0.0.1/::1) AND header X-Admin-Token matching a token file in server/data (constant-time compare). Endpoints: status, clients (who is connected: app vs browser, user, IP, activity, last seen - in-memory middleware, active in last 5 min), shutdown, mcp config/log, users (list/reset-password/disable), backup (sqlite backup API), logs (ring buffer).
- Env override for data dir and port so tests never touch real data.

GUI (desktop/, Flutter Windows, Material 3, light/dark)
- Top-right: a rectangular status bar = status dot + Running/Stopped + "N devices connected" + Stop button (same slot is Start when stopped). A "Show QR" button immediately to its left opens a small dialog with the QR and the URL. No oversized button. Tabs: Devices (live), MCP, Users, Logs/Backup.
- Spawns uvicorn from the venv hidden, adopts an already-running server, stops gracefully via /admin/shutdown then kills ONLY its own child PID. Plain-language errors (I dislike CLIs).

CLI (<app>_cli.py, stdlib only)
start (detached, waits for health) | stop | status | qr | users list/reset-password/disable/enable | backup | mcp status/on/off/config | publish | serve. GUI, CLI and MCP all control the SAME server, in any combination.

MCP (local stdio only, official Python `mcp` SDK / FastMCP)
Launched by the MCP client as: server\.venv\Scripts\python.exe server\<app>_mcp.py . Works even when the HTTP server is stopped (reads the DB directly, read-only connection). Config file server/data/mcp_config.json read on EVERY call: enabled, writes_enabled (default OFF), per-tool toggles; managed from the GUI and `cli mcp`. Read tools for the app's data (+ server_status); write tools only when writes_enabled. Every call logged to mcp_log.jsonl (never secrets). Print ready-to-paste Claude Desktop JSON and the `claude mcp add` command.

IN-APP UPDATER
App checks /api/version on open (3 s timeout, never blocks), shows an update screen with Major changes and Minor changes lists BEFORE the Update now button, downloads the APK with progress, verifies SHA-256 (refuse if missing/mismatch), opens the Android installer via FileProvider (REQUEST_INSTALL_PACKAGES, deep-link to "install unknown apps"). publish-apk.ps1 REFUSES to build unless docs/release-notes/<version>.json has major/minor items (check BEFORE the slow build), then writes version.json (sha256, size, notes, major, minor). First install is manual via QR + browser; later updates are in-app.
App sends User-Agent "<App>/<ver> Android" and X-<App>-Device (random UUID) so the GUI can show connected devices. Collect no other device info.

HOW TO RUN THE WORK (orchestration)
You are project manager + reviewer. Write docs/CONTRACT.md first (data shapes, endpoints, UX, versions) and have every agent code against it. Split by folder, run in PARALLEL, each agent owns its folder only:
- Opus: Flutter app and Flutter desktop GUI (hard UI/state, no device to test on).
- Sonnet: FastAPI server, auth, admin API, CLI, MCP, tests against temp DB on a non-8000 port.
- Haiku: scripts, shims, .gitignore, docs - then YOU REVIEW its output.
Prompts to agents: scope folder, "do not touch other folders", exact verify commands (flutter analyze clean, flutter test, flutter build apk --debug / windows --debug), "final report under 150 words", and ALWAYS "never kill processes by image name; only stop PIDs you started; do not run git; never touch real data/port 8000". Review key code yourself, run the real end-to-end (setup, publish, server, endpoints), then commit. Only then ask me to do the phone step.

KNOWN PITFALLS (avoid)
- Windows PowerShell 5.1: no multi-arg Join-Path, no && || ternary; write UTF-8 for JSON.
- .cmd shims: do not use enabledelayedexpansion (swallows "!" in args).
- Never `taskkill /IM python.exe`; kill only recorded PIDs and verify they own the port.
- Release APKs signed with a per-laptop debug key cannot update each other: create ONE shared release keystore early if building on two laptops.
- First Flutter Android build downloads NDK etc. (~20 min); release builds ~5 min.
- Gestures need a visible alternative; keep main controls in the bottom half (thumb zone); destructive drag targets at the top.
- Plain HTTP on the LAN is acceptable for now; note it, plan HTTPS later.

Start by asking me only the questions that truly block the design (target phone OS, framework preference, app-specific data model), then give your understanding and plan and wait for my approval.
```
