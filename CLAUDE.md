> NOTE (2026-11-02): this file is out of date (it describes v0.3.0). The app is 0.14.0+39. START with docs/HANDOFF.md, then docs/CONTRACT.md and docs/BUILD_RULES.md.

# GymBuddy - Project Context (v0.3.0)

## Architecture
- **App**: Flutter (Android, offline-first SQLite) | **Server**: FastAPI Python 3.11 (port 8000, sync + APK hosting)
- Manual sync: user taps "Sync now" on phone → posts dirty notes → server applies last-write-wins → returns updates
- **In-app updater**: app auto-checks server version.json on open; if newer, shows "Update now" button

## Folders
- `app/`: Flutter Android project (com.gymbuddy.app, v0.3.0+N)
- `server/`: FastAPI app, SQLite storage at `server/data/gymbuddy.db`, APK at `server/data/apk/gymbuddy.apk`
- `desktop/`: Flutter Windows GUI (gymbuddy_server_gui, built via `scripts\build-desktop.ps1`)
- `scripts/`: PowerShell setup, run, publish, clean, build utilities
- `docs/`: Setup instructions (SETUP.md), release notes (release-notes/)

## Accounts & Authentication (v0.3.0)
- **Username/password**: Basic auth per device; first account claims pre-existing server data
- **Google sign-in**: Deferred; requires OAuth 2.0 integration and redirect URI setup

## Sessions/Routines Terminology
- **Sessions**: User-defined workout groupings (e.g., "Monday Arms", "Friday Cardio")
- **Routines**: Reusable exercise templates within sessions

## In-App Updater Flow
1. Create `docs/release-notes/<version>.json` with major/minor arrays (required per ADDENDUM B)
2. `scripts/publish-apk.ps1` → builds APK, reads release notes, writes version.json (includes sha256, size, major, minor, notes)
3. `scripts/run-server.ps1` → starts server hosting APK + version.json
4. **App on open**: Auto-checks `/api/version` endpoint
5. **Newer version found**: Shows "Update now" button + major/minor lists → downloads + installs APK

## Network Security
- **Plain HTTP on LAN**: Acceptable for local network only; do not expose to public internet

## Server GUI (desktop/), CLI & MCP (ADDENDUM C)

### Server GUI
Build with `scripts\build-desktop.ps1` (or with `-Shortcut` for Desktop link). Exe: `desktop\build\windows\x64\runner\Release\gymbuddy_server_gui.exe`.

Layout: Top-right status bar (dot + "Running"/"Stopped" + device count + Start/Stop button), "Show QR" button left of it. Tabs: Devices (live table, device tracking, activity), MCP (enable/writes/per-tool toggles, recent calls), Users (list, reset password, disable/enable), Logs (tail, auto-scroll). Backup button.

Behavior: Auto-starts server if not running, adopts existing running servers, graceful shutdown on close (confirms if devices connected).

### CLI
Command `gymbuddy` (batch shim: `gymbuddy.cmd` → `server\.venv\Scripts\python.exe server\gymbuddy_cli.py`). Commands:
- `start` — detached server, prints LAN URL
- `stop`, `status`, `qr`, `users`, `backup`, `mcp`, `publish`

### MCP (Local Stdio Only)
Register with Claude Desktop/Code: `server\.venv\Scripts\python.exe server\gymbuddy_mcp.py .`

Tools: read-only default (list_users, list_sessions, get_session, list_routines, get_progress, weekly_stats, list_notes, server_status); write tools disabled by default (add_note, create_routine; enable via GUI/CLI).

Toggles: `gymbuddy mcp on|off|config` (CLI) or GUI MCP tab.

### Server Control Rule
**GUI, CLI, and MCP all control the same server instance**. Config changes (enable/disable, toggles) sync across interfaces.

## Version Policy (ADDENDUM H)
- **min_build**: Optional field in `docs/release-notes/<version>.json`; if set, blocks app builds < min_build from syncing (HTTP 426 "update_required").
- **History**: `publish-apk.ps1` maintains `server/data/release_history.json` (up to 20 releases, newest first) and writes `min_build` + `history` into `version.json` (cumulative notes for update dialog).
- **Old phones**: Can always fetch updates (public endpoints never blocked); blocked from syncing only if build < min_build; skipping versions is safe (APK always latest).
- **Build header**: App sends `X-GymBuddy-Build: <build>` on every API request; server uses it to determine if update is required.
- **Keystore**: APKs built on different laptops with different signing keys cannot install over each other. Use a shared keystore before multi-laptop releases.

## Pendrive Workflow & Keystore TODO
Before moving: `scripts/clean.ps1` (removes build/, .dart_tool/, .venv, __pycache__; keeps server/data).
Commit with git before and after moving.
On arrival: `scripts/setup.ps1` to restore venv/dependencies, then copy from newer side if needed.
⚠️ **OPEN TODO**: Release signing keystore is not yet shared between laptops. APKs signed with different keys cannot update each other—must use same keystore before building on two laptops.

- Multi-agent workflow (who builds what, prompt template, lessons): see docs/TEAM_PLAYBOOK.md

- Feature backlog (add every user request here, batch into releases): docs/BACKLOG.md
