# GymBuddy Setup Guide (v0.3.0)

## One-Time Prerequisites (Per Laptop)

### Developer Machine
- **Flutter SDK** with Android toolchain
- **Android SDK** (API 30+, NDK)
- **Python 3.11** with pip
- **Visual Studio Build Tools** or MinGW (for native dependencies)

### Phone
- **Android 5.0+** (API 21+)
- **USB debugging enabled** (Developer Options)
- **Same Wi-Fi network as laptop**
- **Unknown sources allowed** (Settings → Security)

### Network
- **Firewall**: Allow inbound TCP port 8000 (script will prompt)
- **LAN IP**: Must be reachable from phone (not 127.0.0.1)

## End-to-End Flow

### 1. Build & Publish APK
```powershell
scripts/publish-apk.ps1
```
Runs `flutter build apk --release`, copies APK to `server/data/apk/gymbuddy.apk`, writes `server/data/version.json`.

### Every Release Needs Notes
Before running `publish-apk.ps1`, create `docs/release-notes/<version>.json` (where `<version>` is from `app/pubspec.yaml`):
```json
{
  "major": ["New feature 1", "New feature 2"],
  "minor": ["Bug fix 1", "Improvement 1"]
}
```
At least one array must have content. The script will fail if the file is missing, invalid JSON, or both arrays are empty. The first major item (or first minor if no major items) becomes the update summary shown to users.

### 2. Start Server
```powershell
scripts/run-server.ps1
```
Starts FastAPI on port 8000, displays LAN IP and server URL, adds firewall rule (with confirmation).

**Output:**
```
LAN IP: 192.168.x.x
Server URL: http://192.168.x.x:8000
```

### 3. Phone: Access Server
- **Option A**: Scan QR code at `http://192.168.x.x:8000/qr.png`
- **Option B**: Open browser, visit `http://192.168.x.x:8000` and tap Download

### 4. Install APK on Phone
- Tap Download button on landing page
- When prompted, allow installation from unknown sources
- App installs as "Gym Buddy"

### 5. First Account & Authentication
- **Create first account**: Choose username and password
- **First account behavior**: Automatically claims pre-existing data on server (if any)
- **Auth method**: Username/password per device; Google sign-in deferred (OAuth 2.0 integration pending)

### 6. Configure App Settings
1. Open Gym Buddy app
2. Go to Settings tab
3. Enter server URL: `http://192.168.x.x:8000`
4. Tap "Test connection" (should show green OK)
5. Return to Sessions, add/edit exercises and routines offline

### 7. Sync & In-App Updates
- **Manual sync**: Tap "Sync now" in Settings
  - App posts dirty exercises → server stores → fetches updates
  - Offline changes merge via last-write-wins on timestamp
- **Auto-update check**: App checks `/api/version` on open
  - If server version is newer, "Update now" button appears
  - Tap to download and install APK (plain HTTP on LAN only; not for public internet)

## Server GUI (Desktop)

Build with `scripts\build-desktop.ps1`:
```powershell
scripts\build-desktop.ps1           # Build release
scripts\build-desktop.ps1 -Shortcut # Build + create Desktop shortcut
```

**Layout**: Top app bar with status. Top-right: status dot + "Running"/"Stopped" + device count + Start/Stop button. Left of that: "Show QR" button. Body: tabs for Devices (live table, 2s polling), MCP (enable/writes toggles, per-tool toggles, recent calls), Users (list, reset password, disable/enable), Logs (tail, auto-scroll). Backup button on Users or Logs tab.

Server process: the GUI starts the server through `gymbuddy start` (detached and hidden), reads the admin token and adopts a server that is already running. Closing the GUI never stops the server (see the next section).

## CLI

`gymbuddy` command (symlink to `server\.venv\Scripts\python.exe server\gymbuddy_cli.py`):
- `gymbuddy start` — detached, writes PID, prints LAN URL
- `gymbuddy stop` — sends shutdown signal
- `gymbuddy status` — health check
- `gymbuddy qr` — saves and opens QR code
- `gymbuddy users list|reset-password <name>|disable <name>|enable <name>`
- `gymbuddy backup [--list]` — database backup to `server/data/backups/` (works even when the server is stopped)
- `gymbuddy where` — code path, data path, database, port, process id
- `gymbuddy autostart on|off|status` — start the server when you sign in to Windows (off by default)
- `gymbuddy mcp status|on|off|config` — MCP control
- `gymbuddy publish [-Notes]` — runs publish-apk.ps1

## Running in the background, autostart, backups, restore

Three separate things, even on one laptop: the **server** (a background process), its **data** (one folder) and the **GUI** (only a window onto the server).

### Background
- The server is always started detached and hidden (no window, its own process group). `gymbuddy start`, the GUI's Start button and the autostart task all use the same code.
- Closing the GUI, closing a terminal or signing the terminal out does **not** stop the server. The first time you close the GUI while the server runs it shows one line saying so; after that it closes silently and never asks about connected devices.
- Only the Stop button, `gymbuddy stop` or shutting the PC down stops it. Opening the GUI later attaches to the running server.
- Check it from anywhere: `gymbuddy status`, `gymbuddy where`, or open the GUI.

### Start when I sign in to Windows (optional, off by default)
```powershell
gymbuddy autostart status
gymbuddy autostart on      # prints what it will do, then creates the task
gymbuddy autostart off     # removes it
```
The same switch is on the GUI Devices tab ("Start the server when I sign in to Windows"; it explains first). It creates one Task Scheduler task named `GymBuddy Server` for your Windows user only: run at your sign-in (30 s delay), hidden, runs on battery, no administrator rights, no password stored. It runs `pythonw.exe gymbuddy_cli.py start`, which does nothing if the server is already running. Nothing system-wide is changed. You can also see or delete it in Task Scheduler.

### Where the data lives
Everything the server stores is under one folder, `server\data` by default, or the folder in the `GYMBUDDY_DATA` environment variable: database `gymbuddy.db`, `vault`, `media`, `products`, `apk`, `logs`, `admin_token`, `backups`. Code never writes outside it. `gymbuddy where` prints the exact paths.

### Backups
- Automatic: the server makes one SQLite online backup per day (`backups\gymbuddy-daily-YYYYMMDD.db`, about 20 s after start and then checked hourly) and keeps the newest 7. It shows in the GUI Console as "daily backup written".
- On demand: `gymbuddy backup` writes `backups\gymbuddy-YYYYMMDD-HHMMSS.db` (never deleted automatically). `gymbuddy backup --list` lists them. Backups cover the database; the `vault`, `media` and `products` folders are plain files, so copy `server\data` for a full copy.

### Restore
1. Stop the server: `gymbuddy stop` (or the GUI Stop button).
2. Keep the current file just in case: rename `server\data\gymbuddy.db` to `gymbuddy.db.before-restore`. Delete `gymbuddy.db-wal` and `gymbuddy.db-shm` if they exist.
3. Copy the backup you want (for example `backups\gymbuddy-daily-20261101.db`) to `server\data\gymbuddy.db`.
4. Start the server: `gymbuddy start`, then `gymbuddy status`. Phones sync again on their next sync; anything they changed after the backup is sent back from the phones.

## MCP (Local Stdio)

Registered locally with Claude Desktop or Claude Code. Launch: `server\.venv\Scripts\python.exe server\gymbuddy_mcp.py .`

**Register in Claude Desktop** (`~/.claude/claude_desktop_config.json`):
```json
"mcpServers": {
  "gymbuddy": {
    "command": "cmd",
    "args": ["/c", "%GYMBUDDY_ROOT%\\gymbuddy.cmd", "mcp", "stdio"]
  }
}
```

Or use: `gymbuddy mcp config` to print the JSON snippet and Claude Desktop setup steps.

**Toggles**: Enable/disable MCP and writes in the GUI or via `gymbuddy mcp on|off`. Per-tool toggles managed in GUI. Default: reads only, writes disabled.

## Server Control Rule

GUI, CLI, and MCP all control the same FastAPI server (port 8000). Changes to config/settings (enable/disable, per-tool toggles) sync across all three interfaces.

## Troubleshooting

**Port 8000 blocked?**
- Check firewall: run-server.ps1 prompts to add rule
- Or manually: `New-NetFirewallRule -DisplayName "GymBuddy" -Direction Inbound -Action Allow -Protocol TCP -LocalPort 8000`

**Can't reach server from phone?**
- Verify LAN IP in run-server.ps1 output
- Ping laptop from phone: `ping 192.168.x.x`
- Check phone is on same Wi-Fi

**APK won't install?**
- Allow unknown sources in Security settings
- Or sideload via Android Studio

## Data Storage
- **Phone**: SQLite at app-specific private storage, offline-first
- **Server**: SQLite at `server/data/gymbuddy.db` (auto-created on first sync)
- **Sync**: Manual ("Sync now" button); server is source of truth for timestamps

## Release Build & Pendrive Workflow

### Shared Keystore TODO (⚠️ Open)
**Important**: Release signing keystore is **not yet shared** between laptops.
- APKs signed with different keys **cannot update each other**
- Before building releases on two laptops, establish a shared keystore (e.g., in version control or shared storage)
- Workaround: One laptop builds all releases; the other syncs from server

### Version Policy
The server maintains a cumulative changelog and minimum-build enforcement:
- **Per-release notes** (`docs/release-notes/<version>.json`): Optional `min_build` field blocks older app builds from syncing (HTTP 426).
- **History**: `server/data/release_history.json` stores up to 20 releases (newest first) with cumulative notes; `version.json` includes the full history.
- **Old phones**: Always fetch updates (public endpoints never blocked); can be blocked if they fall below `min_build`; skipping versions is safe (APK is always latest).
- **APK signing**: Different signing keys prevent in-place updates. Use a shared keystore across laptops before multi-machine releases.

### Pendrive Workflow
1. Before moving: `scripts/clean.ps1` (removes build artifacts; keeps server/data)
2. Commit git state before and after transport
3. On arrival: `scripts/setup.ps1` (restores venv + dependencies)
4. Sync data from the newer side if running on different laptops

## Control layer (ADDENDUM C1: operators, paired control panels, remote control)

The control layer lets a separate control panel (Windows now; Android and a web page later) watch and manage the server without the admin token. `/admin` is unchanged: loopback only, admin token, no proxy headers. The panel uses `/control/*` with its own device token.

**One-time setup (on the server PC, with the server running):**
1. `gymbuddy operator add <name>` asks for a password (at least 10 characters). Operators can only be created here, never remotely. Passwords are stored as scrypt hashes (N=2^15, r=8, p=1, unique salt); there is no way to read one back.
2. `gymbuddy devices pair [--qr]` prints a one-time pairing code (valid 5 minutes, single use) and the server addresses; `--qr` also saves `pairing-qr.png` in the data folder (it contains the code, delete it afterwards).
3. In the control panel enter the code, the operator name and password, a device name and the power level it asks for.
   - Pairing from this PC is approved on the spot.
   - Pairing from anywhere else shows up as pending: `gymbuddy devices list`, then `gymbuddy devices approve <id> [--level watch|control|full]`. The panel then collects its token once. `gymbuddy devices revoke <id>` locks a device out at once.

**Power levels** (checked on every call): WATCH reads status, logs, errors, activity, stats, the users list and the audit log. CONTROL adds acknowledging errors, backup now, tunnel start/stop, registration mode and invites. FULL adds disabling a user, resetting a password, shutdown and purge.

**Remote access is OFF by default.** From this PC the control API always works with a valid device token. From other machines:
- `gymbuddy remote on` (or `off`, `status`) accepts devices that are not this PC. Only changeable from this PC.
- Through a tunnel or proxy the request must be https (the proxy's `X-Forwarded-Proto` / `Cf-Visitor`), otherwise 403.
- Plain http on the home network is allowed by default so the panel works on home Wi-Fi; `gymbuddy remote lan-http off` switches it off.
- Settings live in `settings.json` in the data folder (`remote_control_enabled`, `allow_lan_http`).

`gymbuddy audit [-n 50]` lists what control devices did (time, device, operator, call, status, where from). Bodies, passwords and tokens are never stored. The control API never exposes `/admin`, vault contents or files from the data folder.

**Database access** now goes through one module, `server/db.py` (no other server file imports sqlite3; a test enforces it). The database file format is unchanged. Control tables added: `operators`, `control_pairings`, `control_devices`, `control_audit`.

**Tests:** `server\.venv\Scripts\python.exe server\tests\test_control_layer.py` (temp data folder, spare port 8030).

## Windows control panel on the server login (ADDENDUM C2)

The desktop app (`desktop\build\windows\x64\runner\Release\gymbuddy_server_gui.exe`) now opens on a connection screen:
- **This PC**: the server on this computer. The first time, it asks you to **create your server login** (same as `gymbuddy operator add`); after that you sign in with name + password. This PC makes its own pairing code with the local admin key and is approved at once (FULL). If the server is off, the screen has a Start button (same detached start as `gymbuddy start`).
- **Another server**: type its address (`192.168.1.20:8000` or its https tunnel address), a pairing code made on that server's PC (Access tab > "Make a pairing code", or `gymbuddy devices pair`), your login and the level you ask for. The panel waits until the owner approves it there (Access tab > Approve, or `gymbuddy devices approve <id>`); it checks about once a minute (the server allows 10 pairing attempts per 10 minutes). Remote control must be switched on first (Access tab switch, or `gymbuddy remote on`).

After sign-in every tab uses `/control/*`; the level (WATCH / CONTROL / FULL) disables what the login may not do, with the reason as a tooltip. Connected to another server, the Phone (USB) tab and Start/Stop are hidden, and MCP, Products, the connected-phones list and feedback stay on the server's own PC. New tabs: **Access** (this panel's login; on the server's PC also logins, paired panels with approve/refuse/revoke, the pairing code + QR with a 5-minute countdown, and the remote-control and plain-http switches) and **Audit** (every control call; filter, copy, export).

**Where the sign-in is kept:** `%LOCALAPPDATA%\GymBuddy\ControlPanel\session.dat`, encrypted with Windows Data Protection (DPAPI) for your Windows user only; another user or another PC cannot read it. Passwords are never stored. **Sign out** (Access tab or the login button top right) deletes it; on this PC it also revokes the panel on the server. Server addresses used before are in `servers.json` next to it (no secrets). Note: the panel polls every 2 s and every `/control` call writes one audit row, so the Audit tab hides successful reading calls by default ("Changes and refusals only").

## Label reading and clean product photos on the server (ADDENDUM F1.2)

The server can read the nutrition table and ingredients from the label photos phones uploaded (consented products only, `server\data\products\<barcode>\`) and make a cut-out + a clean studio photo of the product. It writes next to the photos, never changing them: `label.json` (state processing/ready/failed with a plain reason, results per photo and merged, self-checks, engine and timings, a barcode check), `cutout.webp` and `clean.webp`.

- **Engine:** a separate Python venv, by default `tools\label_bench\.venv` (RapidOCR 3.x PP-OCRv6 small + rembg u2net, already installed; models in that venv and `tools\label_bench\models`). The server's own `requirements.txt` is unchanged. Nothing is ever downloaded: a missing model is reported as a failed job.
- **How it runs:** one job at a time in a separate low-priority process, only when the laptop has enough free RAM (default 1500 MB to read, 1200 MB for a cut-out) and no phone is syncing; otherwise the job waits and retries later (30 s, doubling up to 15 min). Each job has a timeout (default 600 s). The queue is kept in `server\data\labels_queue.json`, so a restart continues where it stopped. Jobs run only while the server runs.
- **Commands** (the server must be running for read/cutout; status/show also work when it is stopped):
  - `gymbuddy labels status` queue, recent jobs, free RAM, totals, barcode warnings
  - `gymbuddy labels read <barcode>` or `gymbuddy labels read --all` read label photos
  - `gymbuddy labels cutout <barcode>` or `gymbuddy labels cutout --all` make the clean product photos
  - `gymbuddy labels show <barcode>` the merged table next to each photo's reading, checks, ingredients, additives, allergens, barcode check, second opinion
- **API:** `/admin/labels` (status), `/admin/labels/<barcode>` (result), `POST /admin/labels/read|cutout` with `{"barcode": "..."}` or `{"all": true}`, `/admin/labels/<barcode>/image/cutout|clean`. Paired control panels: `/control/labels` and `/control/labels/<barcode>` (WATCH), `POST /control/labels/read|cutout` (CONTROL; audit-logged). MCP: read-only tool `label_status`.
- **Values the phone already stored are never overwritten.** When the product already has nutrition values, the server's reading is saved in `label.json` as `server_read` with a per-field comparison (agree/differ). The server never writes label results into the database.
- **Barcode check:** if the label shows a different printed barcode than the one the product is stored under (a mis-scan, e.g. 034340570480 stored, 8906144570480 printed), `labels status`/`show` warn. Nothing is renamed. Separately, the server now treats a 12-digit UPC-A and the same number as a 13-digit EAN-13 with a leading 0 as one product (check digits verified).
- **Settings** (optional, `server\data\settings.json`, key `"labels"`): `python` (path to the engine's python.exe), `model_home`, `min_free_mb_read`, `min_free_mb_cutout`, `timeout_s`, `threads` (default 2), `priority` (`below_normal`, `idle`, `normal`), `auto_queue` (true = queue a job when a phone uploads a photo; default false), `start_delay_s`. They are read before every job (`start_delay_s` only when the server starts).
- **Tests:** `server\.venv\Scripts\python.exe server\tests\test_labels.py` (fake worker, temp data, spare port 8044). With `GYMBUDDY_REAL_OCR=1` it also runs the real engine on `tools\label_bench\photos` (needs about 1.5 GB free RAM).
