# Architecture Guide (domain-neutral)

Purpose: explain HOW the application is built so the same architecture can be reused for a new product with a different interface and a different subject. The original subject is deliberately not described. Everything is written with neutral terms:

| Neutral term | Meaning |
|---|---|
| **Entity A** | the main time-based record the user creates (has a start, an end, optional coordinates, a list of embedded items) |
| **Entity B** | a reusable template from which Entity A is created |
| **Entity C** | a user-defined "place" with coordinates and a radius |
| **Entity D / E** | user-defined catalog items (a thing the user owns or uses, and a named definition that refers to it) |
| **Entity F** | a per-calendar-day annotation (keyed by date, not by id) |
| **Entity G** | free-text notes |
| **Entity H** | feedback messages with optional audio attachments |
| **Shared store** | an anonymous reference table keyed by an external code, contributed to by all users, with per-user counters only |
| **Hardware tags** | optional short-range tags read by the phone (read-only UID) |
| `<PRODUCT>` / `<product>` | the product name in display / identifier form |

---

## 1. Overview

### 1.1 The three deliverables

1. **End-user mobile app** (Flutter, Android). Offline-first. A local SQLite database is the single source of truth. It works completely with the server switched off.
2. **Server control application** on the owner's PC: a Python FastAPI + SQLite server, plus three ways to control the *same* running instance: a **GUI** (Flutter Windows), a **CLI**, and an **MCP server** (so an LLM client can inspect data).
3. **Distribution and update channel**: the server hosts the installable package, a landing page with a QR code, and a `version.json`. The app updates itself from the server (download, checksum, installer hand-off).

### 1.2 System diagram

```mermaid
flowchart LR
  subgraph Phone["Mobile app (Android, offline-first)"]
    UI[UI + state] --> Repo[Repositories]
    Repo --> LDB[(Local SQLite<br/>versioned migrations)]
    Repo --> SyncC[Sync client]
    SyncC --> Addr[Address manager<br/>failover]
    UI --> Upd[Updater]
    UI --> Native[Native layer<br/>widgets, notifications,<br/>scheduler, geofence, tag reader]
  end
  subgraph PC["Owner's PC"]
    Srv[FastAPI server<br/>port 8000]
    SDB[(Server SQLite<br/>+ media + shared store)]
    Files[(version.json + installer)]
    GUI[Desktop GUI]
    CLI[CLI]
    MCP[MCP stdio server]
    Cfg[(mcp_config.json<br/>admin_token<br/>settings.json)]
    Srv --- SDB
    Srv --- Files
    GUI -- "/admin (loopback+token)" --> Srv
    CLI -- "/admin" --> Srv
    MCP -- "read-only SQLite" --> SDB
    GUI --- Cfg
    CLI --- Cfg
    MCP --- Cfg
  end
  Addr -- "LAN / private mesh VPN / public tunnel" --> Srv
  Upd -- "GET /api/version, download" --> Srv
  Browser[Phone browser] -- "landing page + QR + download" --> Srv
```

ASCII fallback:

```
 +------------------ PHONE -------------------+            +------------------- PC --------------------+
 | UI/state -> repositories -> local SQLite    |            |  FastAPI server :8000 --- SQLite + media  |
 | sync client -> address manager (failover) --+--LAN------>|        |  version.json + installer       |
 | updater ------------------------------------+--mesh VPN->|        |  landing page + /qr.png         |
 | native: widgets/notifs/scheduler/geofence   +--tunnel--->|   /admin (loopback + token only)          |
 +---------------------------------------------+            |    ^        ^         ^                   |
                                                            |   GUI      CLI     MCP(stdio, read DB)    |
                                                            |    \________|_________/ shared config files|
                                                            +-------------------------------------------+
```

### 1.3 Guiding principles

| Principle | Consequence in the design |
|---|---|
| **Offline-first** | Every feature must work with no network. The server is never on the critical path of a user action. Sync is a background reconciliation, started by the user. |
| **Local-first privacy** | Nothing leaves the phone unless the user switched on that category. Sync categories default to OFF. Media and sensitive local data are never uploaded. |
| **Server = optional sync/update hub** | The server stores, reconciles, hosts the installer and exposes admin tools. Deleting the server loses nothing the phone does not also hold. |
| **Additive, forward-compatible data** | New fields are optional; old readers ignore them; the server preserves unknown keys. Releases can be skipped. |
| **One control plane** | GUI, CLI and MCP drive the same server through the same API and the same config files. |
| **Contract-first, multi-agent development** | A written contract (versioned addenda) is the source of truth; work is split by folder ownership; every phase has verification gates. |
| **Pure logic, injected edges** | Rules engines are pure functions with an injected clock; every native/network edge is an interface with a fake. |
| **Secure by default for exposure** | The admin plane is unreachable from anywhere except a local process, even if the server is later published to the internet. |

---

## 2. Components and responsibilities

### 2.1 Mobile app

Layers (top to bottom):

| Layer | Responsibility | Notes |
|---|---|---|
| UI | screens, sheets, widgets, theme tokens | thin; no business rules |
| State | `ValueNotifier`/`ChangeNotifier` singletons for session, settings, update availability, version gate | all resettable for tests (section 10) |
| Pure engines | scoring, series counters, learned-time model, reminder rules, runner state engines | no Flutter imports, clock injected |
| Repositories | one per entity: `dirty()`, `markClean()`, `applyRemote()`, queries | the only code that touches SQL |
| Local SQLite | tables per entity with the envelope columns (section 3) | version integer + `onUpgrade` jump migrations |
| Sync client | `Api.sync()`: push dirty rows of enabled categories, pull changes since a cursor | one function, one endpoint |
| Address manager | saved addresses, ordering, probing, learning | section 7 |
| Updater | version check, download, checksum, installer hand-off | section 6 |
| Permission/privacy store | per-user, per-category switches | `PermissionStore` interface with in-memory fake |
| Native layer (Kotlin) | widgets, notifications, scheduler, geofencing, tag reader | MethodChannel bridges with Dart fakes (section 8) |

Key files worth copying as patterns: `api.dart` (HTTP, headers, failover, 401/426 handling, sync), `db.dart` (schema + migrations), `server_addresses.dart`, `server_target.dart` (pure URL validation), `sync_permissions.dart`, `updater.dart`, `version_policy.dart`, `auth.dart` (session + offline verifier), `qr_connect.dart`, `haptics.dart`, `drag_delete.dart`, `h_chips.dart`, `lib/native/*`, `lib/reminders/*`, `lib/travel/*`.

Every request carries identification headers: `User-Agent: <Product>/<version> Android`, `X-<Product>-Device: <random UUID>`, `X-<Product>-Build: <int>`. Nothing else about the device is sent.

### 2.2 Server

Single FastAPI app (`main.py`), plus routers in separate modules (`admin.py`, `media.py`, `products.py`-style shared store), shared helpers (`mcp_tools.py`, standard library only, used by server, CLI and MCP), `tailscale.py`-style exposure detector. Python 3.11, SQLite, uvicorn. Data directory and database path come from environment variables so tests never touch real data.

API surface, grouped:

| Group | Auth | Examples |
|---|---|---|
| **Public** | none | `GET /` landing page; `GET /qr.png?via=lan|mesh|public`; `GET /api/<liveness>`; `GET /api/version`; `GET /api/addresses`; `GET /download/<product>.apk` |
| **Auth** | none (rate-limited) | `POST /api/auth/register`, `/login`, `/logout`; `GET /api/auth/me` |
| **Authenticated** | `Authorization: Bearer` | `POST /api/sync`; list endpoints per entity (inspection); `PUT/GET/DELETE /api/media/{id}`; shared-store routes; `POST /api/me/purge` |
| **Admin** | loopback + admin token + no proxy headers | `/admin/status`, `/clients`, `/shutdown`, `/mcp`, `/mcp/log`, `/users`, `/registration`, `/invites`, `/backup`, `/logs`, `/purge`, shared-store management |

Storage:
- One SQLite file. Each synced table has composite primary key `(user_id, id)` and the envelope columns. Tables are created by an idempotent `init_db()`; additive columns use guarded `ALTER TABLE ... ADD COLUMN` (check `PRAGMA table_info` first); a one-time file copy backup (`<db>.bak-vNN`) is taken before any structural migration.
- Media: files in `<data>/media/<user_id>/<id>`; ids validated as uuid-like before touching a path; ranged downloads; per-user quota; MIME checked.
- Shared anonymous store: one table keyed by an external code plus files in `<data>/<store>/<code>/<role>.<ext>`. No user id, device id, IP or per-user history; per-user **counters** only (section 5.8).
- Config and state files in the data directory: `admin_token`, `mcp_config.json`, `mcp_log.jsonl`, `settings.json` (registration mode), `version.json`, `release_history.json`, `server.pid`, installer file, `backups/`.

Landing page: product name, version, big download button, QR codes (one per reachable address kind with a caption), the URL as text. Served with security headers.

Version/update endpoint: `GET /api/version` returns the content of `version.json` (section 6).

Address discovery: the server knows its own URLs (LAN address chosen by scoring adapters and skipping virtual and link-local ones; private-mesh address and public-tunnel address detected by running the VPN CLI hidden with a timeout and an injectable runner). `GET /api/addresses` returns only those URLs, no secrets. The phone learns alternate addresses from it.

### 2.3 Server control GUI (Flutter Windows)

| Area | Behaviour |
|---|---|
| Process management | Locates the repo root (env var, else walk up until `server/main.py`). Spawns uvicorn from the venv, hidden, keeps the child handle. **Adopts** an already-running server (liveness ok and token works). Stop = `POST /admin/shutdown`, then kill only its own child PID (tree) after a grace period. **Never kills by image name.** Confirms on close if devices are connected. |
| Status bar | Top right: dot + Running/Stopped + "N devices connected" + Start/Stop in the same slot. "Show QR" button immediately left of it. |
| Tabs | Devices (live table, 2 s polling, kind, user, IP, activity, last seen), MCP (enable, writes, per-tool toggles, recent calls, copy-config buttons), Users (list, reset password, disable/enable, contribution totals, purge synced data with typed confirmation), Logs (tail), shared-store browser, Feedback. |
| Address area | All addresses with Copy buttons, a state-specific help card when the VPN is missing, never runs commands itself. |
| Public-access card | Step-by-step plain-language setup, the command to copy, the public URL with QR, a clear warning, and the **registration** controls: Open / Invite / Closed plus invite-code list (code shown once on creation). |
| QR dialog | Segmented switch between address kinds, loads `/qr.png?via=...`, shows the URL as copyable text. |
| Testing | A fake admin-API layer (`fake_api.dart`) lets widget tests run every panel; one live smoke test is opt-in. |

All errors become plain-language text; nothing throws into the UI.

### 2.4 CLI

Standard-library-only Python script plus a `.cmd` shim in the repo root that calls the venv interpreter. Commands: `start` (detached, hidden, writes pid file, waits for liveness, prints URLs, no-op if running), `stop` (admin shutdown; fallback kill of the recorded PID only), `status` (all addresses), `qr [--via kind]`, `users list|reset-password|disable|enable`, `backup`, `purge [--user] --yes` (prints preview first), `mcp status|on|off|config`, `publish`, `serve` (foreground). Works whether the server was started by CLI or GUI. Avoid `enabledelayedexpansion` in the shim (it swallows `!` in arguments).

### 2.5 MCP server

- Local **stdio** only, official Python `mcp` SDK (FastMCP). Launched by the MCP client as `server\.venv\Scripts\python.exe server\<product>_mcp.py .`. Never network-exposed.
- Works even when the HTTP server is stopped: read tools open the SQLite file directly (read-only, `busy_timeout`).
- **Read-mostly**: every tool call re-reads `mcp_config.json` (`enabled`, `writes_enabled` default OFF, per-tool booleans). Write tools run only when writes are enabled AND the tool is toggled on; written rows get fresh `updated_at`/`server_modified` so phones receive them on next sync.
- Every call is appended to `mcp_log.jsonl` (tool, argument summary, ok, ms; never secrets).
- The config file is the shared control surface: GUI MCP tab, `cli mcp ...` and the MCP process all read/write the same file.
- Read tools return compact JSON for an LLM; they reproduce the app's derived-data rules (section 3.6) and a cross-check test keeps both implementations equal. Data tools return empty when the user left the sync category off.

---

## 3. Data model patterns

### 3.1 Entity envelope

Every synced entity carries the same envelope:

| Field | Type | Purpose |
|---|---|---|
| `id` | UUID string (or date for date-keyed entities) | identity; unique per user |
| `updated_at` | ISO-8601 UTC | last-write-wins clock, set by the editing device |
| `deleted` | bool | **tombstone**: deletion is an update, never a row removal |
| `dirty` (phone only) | bool | "changed since last push" |
| `user_id` | string | ownership; composite key `(user_id, id)` on server and phone |
| `device_id`, `server_modified` (server only) | | origin device, server receipt time (section 4) |

### 3.2 Per-entity schemas are additive JSON

- Scalar columns for fields used in queries; an `extra` JSON column for everything else.
- Embedded child lists (items inside Entity A / Entity B) are stored as JSON text inside the parent row; sync and LWW happen at the **parent** level.
- **Unknown-key preservation**: the server's Pydantic models allow extra keys; known fields are cleaned, unknown keys are carried through `extra` (after a lenient clean) and returned verbatim. An old app that does not understand a new field round-trips it untouched.
- Wire format: snake_case keys, optional everything, defaults on read. Older wire shapes are normalised on read, not rejected.

### 3.3 Lenient cleaning

The server never rejects a sync because one field is odd; it **cleans**: clamp numbers to sane ranges, drop non-finite values, truncate strings, map unknown enum values to a default (`other`), restrict colours and icons to allow-lists, validate calendar dates (a bad-date row is skipped, not an error). Validation errors are reserved for structural problems.

### 3.4 Per-category sync permissions (default OFF)

`SyncPermissions` is a per-user, locally stored set of enabled categories (one per entity family plus a separate consent for the shared store). Rules:
- `Api.sync` pushes **and applies** only enabled categories; a disabled category's key is omitted from the request entirely.
- Feedback is not a category: it is sent deliberately by the user, so it is always allowed.
- Turning a category off never deletes local data. Turning one on clears the pull cursor so existing server rows are pulled in full.
- Unreadable store means off.
- A Privacy screen lists, in plain words, every category, what can leave the phone, and a red "delete my synced data from the server" action (`POST /api/me/purge`).
- Some data is **local-only by design** (hardware-tag pairings, presence samples, reminder logs, media): no category exists for it, and the Privacy screen lists it as "stays on this phone".

### 3.5 Composite keys and scoping

Every authenticated query includes `user_id`. A user never sees another's rows, even with a guessed id. Rows that existed before accounts existed (`user_id = ''`) are claimed by the first account ever registered.

### 3.6 Derived data is computed on-device from raw data

Do not sync counters, scores, levels or series lengths. Store raw records; compute derived values in pure engines (consecutive-day series with configurable tolerance, points/level engine, learned typical time, deviation score, chart data). Benefits: no merge conflicts on aggregates, rule changes apply retroactively, deletes and back-dated edits are naturally correct. The server's MCP tools implement the same rules; tests cross-check phone and server results.

### 3.7 Local database migrations

- Integer schema version; `onUpgrade(db, oldV)` applies **cumulative** steps (`if (oldV < 5) ...`), so any old version jumps to the latest. Each step is idempotent (guarded column adds, `CREATE TABLE IF NOT EXISTS`).
- Data migrations (re-shaping old free text into proper rows) are idempotent and run once.
- Every release adds a test that opens a database created at an older version and migrates it, including **jump migrations from the oldest supported version**.
- The server mirrors this with `init_db()` and one-time `.bak-vNN` copies.

---

## 4. Sync protocol

One endpoint, one request, one response.

```mermaid
sequenceDiagram
  participant U as User
  participant A as App
  participant R as Repositories
  participant S as Server
  U->>A: tap "Sync now"
  A->>A: load enabled categories (SyncPermissions)
  A->>R: dirty() for each enabled category
  A->>S: POST /api/sync {device_id, since, <category>: [dirty rows]}<br/>Bearer token, build header
  alt build < min_build
    S-->>A: 426 update_required {min_build}
    A->>A: block sync, show "Update required" (local data untouched)
  else token invalid
    S-->>A: 401
    A->>A: end session, keep local data, show login
  else ok
    S->>S: for each row: clean, LWW upsert, server_modified = now
    S-->>A: {accepted, server_time, <category>: [rows changed since]}
    A->>R: markClean(pushed rows)
    A->>R: applyRemote(rows) for enabled categories (LWW again)
    A->>A: store since = server_time
    A->>A: media step (only permitted purposes), shared-store step (only with consent)
    A-->>U: "Sent N ..., server accepted M, received K"
  end
```

Steps in detail:
1. Select enabled categories; collect dirty rows for each.
2. `POST /api/sync` with `since` (previous `server_time`, null on first sync) and the rows. Body cap 8 MB.
3. Server, inside one lock + transaction and with one `srv_now`: for each pushed row, **last-write-wins on `updated_at`** (older than stored is ignored; ties go to the newest push so re-sends are harmless), writes `server_modified = srv_now`.
4. Server returns, per category, every row where `updated_at > since OR server_modified > since`. The second clause is essential: a device that was offline pushes an edit whose `updated_at` is old; without `server_modified` other devices would never receive it. Tombstones are included.
5. Client clears dirty flags for what it pushed, applies remote rows with the same LWW rule, and stores `server_time` as the new cursor (the server clock, so device clock skew cannot lose rows).
6. Follow-up steps never fail the sync: media uploads (feedback attachments only), shared-store contributions (consent required; handles 429/413/network by retrying next sync).

Properties: idempotent, resumable, order-independent, safe to retry; deletes propagate as tombstones; adding a new category adds one array key on both sides.

---

## 5. Identity and security

### 5.1 Accounts and tokens

- Username (3-32 chars `[a-z0-9_.]`, case-insensitive unique) + password (>= 6). Passwords hashed with scrypt, per-user random salt, constant-time compare; never logged. Unknown user and wrong password return the same message.
- Bearer tokens: 32 random bytes urlsafe, **stored only as SHA-256 hashes**, 90-day expiry, revoked on logout/disable.
- Phone: token in secure storage; after one successful online login a salted PBKDF2 verifier is stored locally so the user can unlock offline. Multiple profiles on one phone are separated by `user_id` in every local table.
- Admin can reset passwords and disable users (login 403, tokens revoked).

### 5.2 Rate limits

In-memory sliding windows keyed by `(name, client IP)`: register 5/hour, login 20/min (plus a per-username+IP failed-login limit giving 429), sync, shared-store, QR and public routes. Wrong invite codes also have a global brake. Requests from a genuine local process are never throttled. The clock is a patchable monotonic function so tests never depend on wall time. The map is bounded against key spraying.

### 5.3 Registration modes and invites

`settings.json` holds `registration = open | invite | closed`. Default `open` while no public address exists; the server switches the **default** to `invite` the first time a public address is detected, unless the owner already chose (the owner's explicit choice always wins). The first-ever account is always allowed. Invite codes: 8 chars from an unambiguous alphabet, stored as hashes, single use, optional expiry, revocable, created via admin API (shown once).

### 5.4 Admin guard

`/admin` is enforced twice: by a pure-ASGI middleware (so 404s and wrong methods also get 403) and by a router dependency. A request is allowed only if ALL hold:
1. the socket peer is loopback (`127.0.0.1`/`::1`);
2. NO proxy/forwarding header is present (`X-Forwarded-*`, `Forwarded`, `X-Real-IP`, `CF-Connecting-IP`, `True-Client-IP`, `Via`, any `Tailscale-*`-style header). This matters because a public tunnel terminates on the same computer and reaches the server *from loopback*;
3. `X-Admin-Token` equals the contents of `data/admin_token` (auto-created, constant-time compare, never served).
One answer (403, same body) for every failure. Tests simulate a tunnelled request (peer 127.0.0.1 plus forwarding headers) against every admin route.

### 5.5 Exposure options

| Option | Reach | Protection |
|---|---|---|
| LAN, plain HTTP | same network | acceptable at home; documented |
| Private mesh VPN (WireGuard-based) | any device with the VPN app | encrypted by the VPN; plain HTTP inside is acceptable; admin still loopback-only because mesh traffic arrives on a non-loopback interface |
| Public tunnel (HTTPS URL published by the VPN's funnel feature, VPN app only on the PC) | whole internet | hardening first: admin deny-list, registration default `invite`, per-IP limits, body caps, security headers, generic errors |

The client IP behind the tunnel is the **rightmost** `X-Forwarded-For` entry (appended by the trusted local proxy, never by the client) when the peer is loopback and proxy headers are present.

### 5.6 Transport and response hardening

Interactive docs/OpenAPI disabled. Security middleware: header count/size caps (431), `Content-Length` validation, per-route body caps (JSON 2 MB, sync 8 MB, media by kind), early 401 for unauthenticated writes (bodies never read), `nosniff`, `Referrer-Policy: no-referrer`, `X-Frame-Options: DENY`, a basic CSP on the landing page, generic 500 body (no paths or stack traces), validation errors normalised.

### 5.7 Media and file handling

Ids validated by regex before any path is built; path resolved and asserted inside the media root; per-user quota; size limit per kind; MIME prefix check; streaming upload to disk; ranged download. A purpose parameter gates what the server accepts (only the permitted purpose is uploaded; everything else returns 403 `media_is_local_only`). Images in the shared store are MIME-sniffed from magic bytes, not trusted from the header. The app never writes into the system gallery on its own; "save to gallery" is an explicit per-item tap.

### 5.8 Anonymous shared data with counters only

Pattern for a community-contributed reference table: keyed by an external code; **no** user id, device id, IP, or per-user history on rows or files; users cannot overwrite existing non-empty data (only the admin can); the only per-user data is totals (`contrib_a`, `contrib_b`, `last_contrib_at`) incremented only when the server accepts NEW information, once per request at most. Access-log lines, the in-memory log ring and client-activity tracking **redact** the code and role in these routes (`/api/store/*`) so IP and code can never be linked. Contribution needs explicit consent text in the app (what is shared, what is not, Allow / Not now / Never).

### 5.9 Client-side trust

A scanned QR is untrusted input: only plain http(s) URLs are parsed (pure function, no credentials in URL, valid port, length cap), private/mesh/tunnel hosts are accepted silently, other hosts need explicit confirmation, the liveness answer must name the product, and a confirm dialog shows `host:port` BEFORE saving (the password will be sent there).

---

## 6. Distribution and updates

### 6.1 Release notes are a hard gate

`docs/release-notes/<version>.json`:

```json
{ "major": ["headline change"], "minor": ["small change"], "min_build": 16 }
```

`min_build` is optional. The publish script **refuses to build** if the file for the `pubspec.yaml` version is missing, invalid JSON, or has no items; the check runs *before* the slow build.

### 6.2 Publish script (PowerShell 5.1 safe)

1. Parse `version+build` from `pubspec.yaml`.
2. Validate notes (above). Resolve `min_build` (notes file, else keep previous, else 1).
3. `flutter build apk --release`.
4. Copy to `server/data/apk/<product>.apk`, compute SHA-256 and size.
5. Maintain `release_history.json` (this release replaces any same-build entry; newest first; cap 20).
6. Write `version.json` as UTF-8: `version, build, apk_url, sha256, size, notes, major[], minor[], min_build, history[]`.

### 6.3 `version.json` fields

| Field | Use |
|---|---|
| `version` | display string |
| `build` | integer compared with the installed build |
| `apk_url` | relative path |
| `sha256`, `size` | integrity and progress |
| `notes` | one-line summary (back-compat) |
| `major`, `minor` | lists shown BEFORE the update button |
| `min_build` | oldest build allowed to sync |
| `history` | up to 20 `{version, build, major, minor}`, newest first (cumulative notes) |

### 6.4 In-app updater

On app open (and from Settings): `GET /api/version` with a 3 s timeout that never blocks the UI. If `build` is newer: an update screen shows version, size, then the notes of EVERY release newer than the installed build (from `history`; falls back to major/minor/notes), then "Update now". Download with progress to the cache directory; compute SHA-256 by streaming; refuse if the digest is missing or different; hand the file to the OS installer through a FileProvider (permission for installing packages; deep-link to the "install unknown apps" page if not granted). Clear messages for cancel/retry. The first install is manual (QR + browser).

### 6.5 Minimum-build enforcement (HTTP 426)

The app sends `X-<Product>-Build` on every request. For authenticated sync routes the server resolves the client build (header, else build inferred from the User-Agent version via history, else unknown). Known and `< min_build` returns `426 {"error":"update_required","min_build":N,"message":...}` without touching data. Unknown builds are allowed. The liveness, version, download, address and auth routes are **never** blocked, so any old app can always fetch the update. The app remembers the block across restarts (`VersionGate`), shows a blocking screen with "Update now", stops syncing, and clears the block automatically once the installed build is new enough. Skipping versions is safe because the installer is always the full latest app and migrations are cumulative.

### 6.6 Signing-key caveat

Release packages built on different computers with different signing keys cannot update each other. Create ONE shared release keystore before building on a second computer (an open TODO in the original project: release builds were still signed with a per-computer debug key). Plan this on day one if the project is portable.

### 6.7 QR connect

The landing page and the GUI show a QR that encodes the plain landing URL (no new format). The app scans it in-app (camera permission requested at runtime; manual entry fallback always available), validates (section 5.9), calls the liveness route, confirms with the user, saves via the address manager, then learns the server's other addresses from `/api/addresses`. First launch with no saved server opens the scanner once automatically. After a later connection failure the error offers "Scan QR again".

---

## 7. Connectivity model

| Address kind | Example | Notes |
|---|---|---|
| LAN | `http://192.168.x.x:8000` | chosen server-side by scoring adapters (prefer the Wi-Fi adapter, skip virtual and link-local) |
| Private-network (mesh VPN) | `http://100.x.y.z:8000` or `*.ts.net` name | needs the VPN app on the phone |
| Public | `https://host.tailnet.ts.net` | no app on the phone; hardened server |
| Manual | anything the user typed | fallback |

Address manager behaviour (`ServerAddresses`):
- A saved list plus `lastWorking`. Legacy single-URL installs migrate into the first list entry.
- **Automatic ordering**: last working, then LAN, then public, then private-network IP, then manual; stable inside a kind.
- Each probe uses a 3 s timeout against the liveness route; the first success wins and is cached.
- `Api._failover`: any network error invalidates the cached choice and retries once when more than one address is saved; a final failure becomes a single plain-language `NoServerReachable` (with hints such as "open the VPN app" when on mobile data).
- **Address learning**: after connecting, `GET /api/addresses` adds the server's other URLs, each passing the same kind check.
- Every server call (sync, update check, download, media) asks the manager for its base URL, so all features benefit.
- Tests use `MemoryAddressStore` and `ServerAddresses.resetForTests()`.

---

## 8. Optional device capabilities

All of these are opt-in, local, and follow one pattern: **pure rules in Dart, an interface for the platform edge, a real implementation over a MethodChannel, a fake for tests, permission requested only when the user turns the feature on, honest documentation of what cannot be guaranteed**.

### 8.1 Bridge pattern

```
Dart interface (e.g. NativeScheduler) --- real impl: MethodChannel("<product>/scheduler")
                                       \-- Fake impl: records calls, scripted results
invokeOr(channel, method, fallback)  -> MissingPluginException (desktop, tests) yields fallback
Native -> Dart callbacks are signals ("actionsAvailable"); Dart then DRAINS a queue
```

- Channels (one per capability): widgets, notifications, scheduler, presence, background. Small Kotlin classes; no extra Flutter plugins where a plugin was fragile with the installed SDK.
- Native code never holds business rules; it receives a JSON schedule or snapshot and executes it. Queues are drained by Dart so events survive app death.
- Intent/PendingIntent hygiene: immutable flags except where the OS must add extras; explicit receivers, not exported; distinct action strings per origin; no data URI on launch intents (the framework router would read it as a route).
- Not requested on purpose: exact-alarm and foreground-service permissions (precision +-5-15 min is documented as acceptable).

### 8.2 Reminders engine

- `ReminderRules(now, state) -> [ReminderEvent]`: pure, with dedupe keys, a master switch, quiet hours, a daily cap, suppression when the activity is already done/running or the user is already at the place, snooze and "skip today", back-off after ignored days, a sent-log table to prevent repeats.
- `ReminderScheduler` facade: `computeDue(now)`, `recordSent`, `recordAction`, `snooze`, `skipToday`, `nextDueAt`, `schedule14Days`, `widgetSnapshot`.
- Native scheduler: WorkManager unique periodic tick (15 min) + one-time work at the next due moment; each tick redraws widgets and either asks Dart to run the rules (live engine, or a headless engine with a timeout) or, if Dart did not handle it, posts due entries from a pre-computed 14-day JSON schedule (never twice, per-day cap, expiry). Re-planned on app open, boot, app update, timezone/clock change.
- Learned typical time: median of local start times (circular-safe around midnight), per weekday when enough samples, else overall; a user target time with a deviation score.

### 8.3 Home-screen widgets via a JSON snapshot

Dart builds a small JSON snapshot (`buildWidgetSnapshot`) on every relevant data change and passes it to native storage. Widgets are `AppWidgetProvider`s that read the snapshot, draw graphics on a Canvas bitmap (no Flutter engine needed), recompute countdowns natively from absolute timestamps, and update on snapshot change, every tick, a periodic interval, local midnight and boot. Snake_case aliases accepted; light/dark switch by resource qualifiers.

### 8.4 Geofencing presence

`GeofencingClient` fences per saved place (radius clamped 100-2000 m, cap 90), enter/exit events appended to a native queue that Dart drains into a local table (90-day retention, opt-in). Needs foreground location then background location via the system page, with a plain-language disclosure screen. Re-registered after boot/update; on app open only when not already registered since boot (fingerprint) so the initial-trigger does not replay. A fence arrival can request an immediate scheduler tick.

### 8.5 Hardware tag pairing

Read-only tag UID through an `NfcService` interface (availability states, `readOnce`, foreground stream, cold-start tag from the launch intent queued until after login). One tag belongs to exactly one target; a target may have many tags; re-pairing asks "move this tag?". A router maps UID to `TargetScanned(kind, entity)` or `UnknownTag`. A pairing wizard walks through unpaired targets. Tags are never written to; data is local-only.

### 8.6 External provider adapters

Interface + several implementations (a fixed user-set value and optional third-party routing/estimate providers), HTTP injected for tests, user-supplied API key in secure storage, 6 s timeouts, a daily call budget plus on-demand calls, fallback to the learned/fixed value on any failure. **Data leaves the phone only to the chosen provider, only after explicit opt-in and disclosure.**

---

## 9. Reusable UI architecture patterns

| Pattern | Rule |
|---|---|
| **Design tokens / theme** | One `theme.dart` with brand colours and gradient, `ColorScheme.fromSeed`, light and dark; contrast >= 4.5:1 on gradients; per-entity colour and icon chosen from an allow-list keys file. |
| **Thumb-zone layout** | Bottom navigation, primary actions in a bottom bar, pickers as bottom sheets, destructive drop target at the TOP, min touch target 48 dp. |
| **Single-delete gesture rule** | One way to delete anywhere: long-press an item and drag to a bin that slides in at the top (light haptic on hover, medium on drop), followed by an Undo snackbar (~5 s); confirm dialog only for an in-progress record. A visible alternative (overflow action or delete button in the editor) always exists; swipe is secondary. Auto-scroll near the viewport edges while dragging. |
| **Haptics allow-list service** | `haptics.dart` is the only file allowed to call the platform haptic API (an audit test enforces it). Everything vibrates through a NAMED event; only events on an allow-list do anything; two user switches (master, wheel). Ordinary taps are silent on purpose. |
| **Horizontal chip rows** | A shared `h_chips.dart` single-row scrollable chip group with fade edges replaces every wrapping chip group, so one-handed scrolling replaces tall wrapped blocks. |
| **Bottom-sheet flows** | Create/edit flows are step sheets with progress dots and always-visible Back / Skip / Cancel (confirm if data was captured) and a manual-entry escape. |
| **Timeline / list virtualisation** | Long histories use lazily built rows, a 3D "wheel" effect computed from distance to a centre line, colour lanes, and progressive detail (summary first, expand for detail); physics constants live in one `feel.dart`. |
| **Graph-first progress** | Charts drawn with `CustomPaint` (no chart dependency); a "richness" ranking orders cards by amount of data and de-emphasises sparse ones. |
| **Golden-image testing** | Real fonts loaded from the SDK cache so text renders identically; light and dark goldens per new screen; developers LOOK at the image. |
| **Accessibility** | Semantics labels and increase/decrease actions on custom controls, dark mode everywhere, a visible control paired with every gesture. |

---

## 10. Testing and quality

| Practice | Detail |
|---|---|
| **Pure engines + injected clock** | Rules, scoring, runners, reminder planning take `now` as a parameter. Tests never read the wall clock or sleep. |
| **Fakes for every edge** | `MemoryPermissionStore`, `MemoryAddressStore`, `FakeNfcService`, fake native bridges, fake provider HTTP, `FakeAdminApi` for the desktop GUI, patched monotonic clock and fake VPN runner on the server. |
| **Global test-state reset** | `installGlobalTestIsolation()` is registered for every test file by `flutter_test_config.dart`: before each test it captures the app's singletons (haptics, permission store, user scope, session, unit setting, address cache...) and restores defaults; after each test it puts originals back. |
| **Polling helpers, not sleeps** | Real I/O (database, files) is awaited by helpers that poll a predicate in real time and pump frames, with a timeout, instead of fixed delays. |
| **Per-file database folders** | Test files run in parallel isolates; a shared default database path made files delete and lock each other's databases. Each file now gets a private temp databases directory. |
| **Golden tests** | Real fonts, light/dark, regenerate deliberately; failure diff images are inspected. |
| **Server tests** | Plain Python scripts per release (`test_vNN.py`) that set data/DB/port environment variables to a temp directory and a spare port label BEFORE importing the app, use `TestClient`, print PASS/FAIL lines, and never touch the real data or the real port. Fake VPN runner covers running / needs-login / stopped / not-installed / junk / timeout. |
| **Migration regression** | Every release re-tests migration from the oldest supported version (jump migrations) on both phone and server. |
| **Cross-implementation checks** | Phone engine and MCP tool results compared on the same data. |
| **Performance budgets** | Heavy engines are timed against large synthetic data (e.g. two thousand records) with generous limits (tests run in parallel on a busy computer; typical result is far below the limit). |
| **Static analysis** | `flutter analyze` clean, desktop build in debug, an audit test for forbidden direct API use (haptics). |

What flaked and how it was fixed: (1) random failures only in full runs, caused by parallel test files sharing one default database path, fixed by per-file temp database folders; (2) state leaking between tests through singletons (unit setting, fake stores, session), fixed by the global reset helper; (3) fixed sleeps too short on a busy computer, replaced by polling helpers; (4) async work finishing after widget-test teardown, fixed by awaiting I/O through polling before assertions; (5) timing assertions on the wall clock, replaced by injected clocks and generous budgets.

---

## 11. Repository layout, scripts and environment

```
<product>/
  app/       Flutter Android app (lib/, test/, android/ Kotlin native layer, pubspec.yaml)
  server/    FastAPI + SQLite (main, admin, media, shared store, vpn detector, cli, mcp, mcp_tools,
             requirements.txt, tests/, data/ <- the only folder that must survive a clean)
  desktop/   Flutter Windows control GUI (lib/, test/)
  scripts/   setup.ps1  run-server.ps1  publish-apk.ps1  build-desktop.ps1  clean.ps1  (+ asset generators)
  docs/      CONTRACT.md  BACKLOG.md  TEAM_PLAYBOOK.md  SETUP.md  ARCHITECTURE.md  release-notes/<version>.json
  resources/ icons and sources
  <product>.cmd   CLI shim -> server\.venv\Scripts\python.exe server\<product>_cli.py
  CLAUDE.md       short project context for any new AI session
```

Scripts:

| Script | Job |
|---|---|
| `setup.ps1` | create venv, install server requirements, `flutter pub get` in app and desktop. Safe to re-run. |
| `run-server.ps1` | start uvicorn on 0.0.0.0:8000, print URLs, offer a firewall rule only after confirmation |
| `publish-apk.ps1` | section 6.2 |
| `build-desktop.ps1 [-Shortcut]` | build the Windows release, optionally create a desktop shortcut that starts in the repo root |
| `clean.ps1` | remove build outputs, `.dart_tool`, `.venv`, `__pycache__` (resolved from the repo root), keep `server/data` and git |

Environment constraints and pitfalls:
- **Windows PowerShell 5.1**: `Join-Path` takes only two arguments (nest it or use `-ChildPath`); no `&&`, `||`, ternary or `??`; write JSON as UTF-8 explicitly; `ConvertFrom-Json` piped into `@()` keeps the array as one element (unroll with `foreach`); avoid `2>&1` on native commands.
- `.cmd` shims: no delayed expansion.
- **Android toolchain**: the first Flutter Android build downloads the NDK and build tools (about 20 minutes); later release builds about 5 minutes; plan agent time-outs. Some permission plugins failed to build against the installed SDK platform, so small Kotlin + MethodChannel code was preferred over fragile plugins.
- **Process safety**: never kill by image name; record PIDs you started; verify the PID owns the port before killing.
- **Plain HTTP on LAN** is a documented limitation; plan HTTPS or use the VPN/tunnel for off-LAN.
- **Signing key**: section 6.6.
- **Pendrive portability**: before moving run `clean.ps1`, commit before and after, on arrival run `setup.ps1`, keep `server/data` with the data. Two computers must share the signing keystore and the data folder state (copy from the newer side).
- **Git workflow**: the orchestrating session commits after review; sub-agents are told not to run git. Keep `CLAUDE.md` and the backlog current so a fresh session can start from them.

---

## 12. Contract-first development process

### 12.1 Mechanics

1. **Backlog**: every user request is appended to `BACKLOG.md` with a date, then batched into a release. User decisions are recorded in a "decisions" section that supersedes earlier text.
2. **Contract addendum** per release in `CONTRACT.md`: version and build, wire formats, endpoints, UX rules, migrations, tests required, who owns which folder. Later addenda say explicitly what they supersede.
3. **Phases**: Phase 1 (parallel): server work and the phone **data layer** (models, migrations, repositories, pure engines, fakes, **no screens**). Phase 2 (parallel): UI work, split by file ownership. Phase 3: verify, integrate, publish.
4. **File ownership**: each agent gets a scope folder (or even a file list) and a "do not touch" list; a UI agent that must call a shared file gets its public API declared in advance.
5. **Verification gates in every prompt**: analyzer clean, unit/widget tests, a debug build; server tests on temp data and a spare port; golden images inspected.
6. **Short reports**: under 100-150 words (files, results, deviations, what needs a real device).
7. **Orchestrator review**: reads key code, runs the real end-to-end (setup, publish, server, endpoints), commits. Only then the human tests on a phone.
8. **Release hygiene**: notes JSON, `min_build` decision, version bump in `pubspec.yaml` and in the fallback constant, publish.

### 12.2 Model assignment rationale

| Role | Model tier | Why |
|---|---|---|
| Orchestrator / reviewer | mid-tier, long-lived session | cheap enough to stay in the loop, sees all context |
| App / desktop engineer | top tier | hardest code (gestures, state, migrations, platform integration), hardest to verify without a device; a wrong design costs a long build |
| Backend engineer, data-layer and pure-engine work | mid tier | well specified by the contract and self-testable |
| Scripts, docs, first-pass research | small tier | mechanical, low risk; **always reviewed** |

Rule: pick the cheapest model that can verify its own work.

### 12.3 Standing rules put into every agent prompt

Scope folder and no-touch list; exact verify commands; temp data and spare port only (never the real data or port); never kill processes by image name, only PIDs you started; do not run git; final report under N words.

### 12.4 Lessons learned (real incidents)

- A test cleanup step killed every process of one image name, including the owner's running server. Result: the standing "no kill by name" rule.
- Small-tier scripts used a three-argument path join (fails on PowerShell 5.1), the clean script only handled the repo root, and the run script could print a different IP than the QR code. Caught only by reading the code: never ship unreviewed scripts.
- Small-tier research contained unsourced numbers; spot-check against official docs.
- Two computers produced packages with different signing keys that could not update each other.
- Gesture-only actions were not discoverable: always pair a gesture with a visible control.
- A plugin for permissions did not build against the installed SDK: prefer small native code.
- Parallel test files corrupted each other through one default database path (section 10).
- Singletons leaking state between tests (section 10).
- Old installs could not sync after a data-shape change until a minimum-build gate and cumulative notes were added.
- A privacy change (sync categories off by default) required a purge feature and a server-side refusal path for formerly uploaded media; plan the "delete my data" route from the start.
- Exposing the server publicly forced a hardening release first (admin deny-list for forwarded requests, registration modes, rate limits, size caps); design the admin guard for public exposure from day one.
- Native behaviour that agents cannot test (widget rendering per launcher, notification timing in battery saver, geofence triggers, permission pages per vendor) must be listed as "needs a real device".
- A reserved-name collision: a deep link in a launch intent was interpreted as a route by the framework; use distinct action strings and no data URI.

---

## 13. How to reuse this architecture

### 13.1 What to keep, rename, replace

| Keep as is | Rename | Replace (domain-specific) |
|---|---|---|
| Envelope, LWW sync, tombstones, `since` + `server_modified`, composite keys | package id, app label, header names `X-<Product>-*`, cache keys, file names `<product>_cli.py`, `<product>_mcp.py`, `<product>.cmd` | Entities A-H and their fields and cleaning functions |
| Auth, token hashing, rate limiter, admin guard, registration modes, invites | liveness JSON `server` value, landing page copy, QR wording, release-note text | Pure engines (series counters, scoring, learned time, runner state engines) |
| Security middleware, body caps, logging redaction | colours/gradient in `theme.dart` | Seed/library data files (built-in catalogs, vocabularies, dictionaries) |
| Update pipeline (`version.json`, history, 426 gate, checksum, installer hand-off) | desktop package name and exe name | UI screens, navigation, icons, copy, glossary |
| Address manager, QR connect, VPN detection | | MCP read/write tools and their descriptions |
| Native bridge pattern, scheduler, widgets, geofence, tag reader (optional) | | Shared-store schema and photo roles (or drop it) |
| Test isolation helpers, golden harness, polling helpers | | Widget snapshot contents and widgets' drawing |
| Scripts, CLI/GUI/MCP control plane, config files | | Reminder types and texts; provider adapters |

Domain-specific things that should be replaced: the main record type and its embedded items; templates; places with coordinates; the user-defined catalog and its unit/step rules; per-day annotations and their kinds; the series/score/level rules; learned-time statistics; the shared reference store, its external code and its validation limits; the seed catalogs; the custom timeline and chart screens; widget layouts; reminder wording; MCP tool names and outputs; the glossary used in UI text, docs and release notes.

### 13.2 Step-by-step recipe

1. **Name it**: choose `<PRODUCT>`, applicationId, header prefix, ports (8000 for real, spare ports per test file).
2. **Fork the skeleton**: copy the repo layout and scripts; rename; run `setup.ps1`; confirm the empty app + server + GUI build.
3. **Write `CONTRACT.md` v1**: the entities, their wire shape, the sync categories, auth mode, update channel. Define the first addendum before writing code.
4. **Server first**: tables with the envelope, `upsert`/`changed`, `/api/sync`, auth, admin guard, security middleware, landing page, `version.json`. Tests on temp data.
5. **Phone data layer**: models + JSON round trips, repositories with `dirty/markClean/applyRemote`, migrations v1, `SyncPermissions` (all off), `Api` with failover, fakes.
6. **Control plane**: `/admin` endpoints, CLI, MCP stub with `server_status` + one read tool, GUI status bar + Devices + Users.
7. **Distribution**: release-notes gate, publish script, in-app updater, QR connect. Create the **shared signing keystore now**.
8. **First UI**: bottom navigation, one list + one editor sheet, delete-by-drag, haptics service, theme tokens.
9. **Privacy screen** and purge route.
10. **Add capabilities one at a time** (reminders, widgets, geofencing, tags, providers), each behind an interface and a fake, each opt-in.
11. **Exposure**: private mesh VPN first; public tunnel only after hardening and registration mode `invite`.
12. **Every release**: addendum, tests (incl. jump migration), release notes, publish, device checklist.

### 13.3 Decisions the new owner must make

| Decision | Options / guidance |
|---|---|
| Entities and wire keys | which records exist, which are templates, which are date-keyed |
| Sync categories | one per entity family; which are local-only forever; default OFF |
| Privacy defaults | what may ever leave the phone; consent text; purge scope |
| Auth mode | accounts only, or accounts + invite-only; registration default; offline unlock |
| Update channel | server-hosted package only, or also a store; `min_build` policy |
| Derived data | which aggregates exist; where the rules live; whether the server mirrors them for MCP |
| GUI panels | Devices / Users / MCP / Logs are generic; add one panel per admin-managed domain object |
| MCP tools | read tools per entity; which (few) write tools; defaults off |
| Native capabilities | widgets? scheduled notifications? geofencing? tags? external providers? each is optional |
| Connectivity | LAN only, private VPN, public tunnel |
| Shared store | needed? external code type, validation limits, contribution counters |
| Media | which purposes may upload; quotas; local-only default |
| Theme and interaction rules | colours, thumb-zone layout, haptic events, gesture set |
| Test strategy | which engines get exhaustive tests; golden screens; performance budgets |

### 13.4 Minimal first milestone

Server: liveness, version, landing page + QR, register/login, `/api/sync` for ONE entity, `/admin/status`, admin guard, one test file. Phone: login, local DB with one entity and migration v1, list + editor, manual "Sync now", server address entry + QR connect, updater. Desktop: status bar, Start/Stop, Show QR, Devices tab. Scripts: setup, run, publish, clean. Docs: `CONTRACT.md` v1, `CLAUDE.md`. Exit criteria: a package built on the PC installs from the QR page on a phone, an edit on the phone appears on the server after sync and returns to a second device, an update published from the PC installs in-app, and the server can be stopped without breaking the app.

### 13.5 Copy-paste starter prompt

```
I want to build <PRODUCT>: <ONE-PARAGRAPH DESCRIPTION OF THE PRODUCT AND ITS USERS>.
Before writing code, tell me what you understood, the architecture and the plan, ask only the questions that block the design, and wait for my approval.

ARCHITECTURE (follow it; it is proven)
Monorepo at <PROJECT_PATH>, portable between two Windows PCs (git; scripts\clean.ps1 removes computer-specific folders; scripts\setup.ps1 rebuilds them; CLAUDE.md + docs keep context):
  app/      Flutter Android app. OFFLINE-FIRST: local SQLite is the source of truth. Every synced row has id, updated_at (UTC ISO), deleted tombstone, dirty flag, user_id. Integer DB version with cumulative jump migrations. Manual "Sync now"; last-write-wins; works fully with the server off.
  server/   Python 3.11 FastAPI + SQLite on the PC (port 8000). Storage, sync, installer hosting, version info, landing page + QR. Optional for daily use.
  desktop/  Flutter Windows GUI controlling the server (status bar top-right, Show QR left of it, tabs Devices / Users / MCP / Logs).
  scripts/  PowerShell 5.1-safe: setup, run-server, publish-apk, build-desktop, clean.
  docs/     CONTRACT.md (versioned addenda = source of truth), BACKLOG.md, TEAM_PLAYBOOK.md, ARCHITECTURE.md, release-notes/<version>.json

ENTITIES: <ENTITY_A: main time-based record>, <ENTITY_B: reusable template>, <ENTITY_C: place with coordinates>, <ENTITY_D: user-defined catalog item>, <ENTITY_F: per-day annotation>, <ENTITY_G: notes>, <ENTITY_H: feedback>. SYNC CATEGORIES (all default OFF, per user): <LIST>. LOCAL-ONLY FOREVER: <LIST>. DERIVED DATA computed on the phone from raw records (never synced): <LIST>.

SERVER: public (landing page, /qr.png?via=, liveness, /api/version, /api/addresses, /download); accounts (username+password, scrypt, hashed bearer tokens, 90-day expiry, rate limits, registration open|invite|closed with single-use invite codes); POST /api/sync with since + server_modified, unknown-key preservation and lenient cleaning; media with quotas; <OPTIONAL: anonymous shared store keyed by <EXTERNAL_CODE> with per-user counters only>; /admin/* ONLY from loopback AND X-Admin-Token AND no proxy/forwarding headers; security middleware (header caps, body caps, early 401, nosniff, no-referrer, generic 500s); env overrides for data dir, DB path and port so tests never touch real data.

CONTROL PLANE: GUI + CLI (start|stop|status|qr|users|backup|purge|mcp|publish) + MCP (local stdio, read-mostly, config file read on every call, writes OFF by default, per-tool toggles, call log). All three control the same server.

DISTRIBUTION: publish script REFUSES to build without docs\release-notes\<version>.json (major/minor lists) and writes version.json (version, build, apk_url, sha256, size, notes, major, minor, min_build, history<=20). In-app updater: 3 s check on open, cumulative notes before "Update now", download, SHA-256 verify, installer hand-off; HTTP 426 gate for builds below min_build (public routes never blocked). QR connect with validation and a confirm dialog. Address manager: LAN / private-VPN / public addresses, automatic ordering, failover, address learning. Create ONE shared release keystore on day one.

UI RULES: <INTERFACE_DESCRIPTION>. Theme tokens in one file, light + dark; bottom navigation and thumb-zone actions; ONE delete gesture (drag to a top bin + Undo) with a visible alternative; haptics only through an allow-list service; horizontal chip rows; bottom-sheet step flows; golden tests with real fonts.

OPTIONAL CAPABILITIES (each behind an interface, a Dart fake and a MethodChannel): <reminders | home-screen widgets via JSON snapshot | geofencing presence | hardware tag reader | external provider adapters with budgets and consent>.

TESTING: pure engines with an injected clock; fakes for every native/network edge; global test-state reset helper registered in flutter_test_config; polling helpers instead of sleeps; a private databases folder per test file; golden tests; server tests as scripts on temp data and spare ports; a jump-migration test every release.

HOW TO RUN THE WORK: you are project manager + reviewer. Write the contract addendum first; split work by folder and file ownership; phase 1 (server + phone data layer, no UI), phase 2 (UI), phase 3 (verify, publish). Every sub-agent prompt contains: scope folder, do-not-touch list, exact verify commands, temp data and spare port only, "never kill processes by image name; only stop PIDs you started", "do not run git", "final report under 150 words". Review scripts yourself. Only ask me to test on the phone after everything is verified on the PC.

PITFALLS: PowerShell 5.1 (two-argument Join-Path, no && or ternary, UTF-8 JSON), no delayed expansion in .cmd shims, first Android build ~20 min, avoid fragile permission plugins (use small Kotlin + MethodChannel), plain HTTP on LAN only, keep the admin plane loopback-only even if the server is later published.

Start by asking only the questions that truly block the design, then present your understanding and plan and wait for my approval.
```
