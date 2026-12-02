# GymBuddy

GymBuddy is a personal gym and food companion for Android, with a small self-hosted server.

- The **phone app** (Flutter, Android) is offline-first: workouts, sessions and routines, sets, yoga,
  streaks, reminders and widgets, diet and food knowledge (Telugu-first ingredient names, quiz), product
  scanning, gems/rewards. Everything works with no server at all.
- The **server** (Python, FastAPI, SQLite) is optional. It syncs, keeps an **end-to-end encrypted backup**
  (the "vault": the server stores scrambled bytes it cannot read), stores voice notes and product photos,
  hosts the app download and update for sideloaded phones, and collects feedback and food-name corrections.
- The **control panel** (Flutter, Windows) and the **CLI** manage a server running on the same computer.

## How the pieces fit

```
   Android phone (app/)                          Server machine (server/)
  +-------------------------+                   +--------------------------------------------+
  | GymBuddy app            |   HTTP(S) :8000   | FastAPI + uvicorn  (main.py and modules)   |
  | - local SQLite (truth)  | <---------------> | - /api/*      sync, vault, media, products |
  | - encrypts vault items  |   LAN Wi-Fi, or   | - /admin/*    loopback + admin token only  |
  |   BEFORE sending        |   Tailscale /     | - landing page, QR, APK + version.json     |
  | - self-update (sideload |   Cloudflare      |                                            |
  |   build only)           |   tunnel          | SQLite file + vault/ media/ products/ logs |
  +-------------------------+                   | all under GYMBUDDY_DATA (default           |
                                                |   server/data, NEVER in git)               |
                                                +---------------------^----------------------+
                                                                      | /admin over 127.0.0.1
                                                +---------------------+----------------------+
                                                | Same machine only:                         |
                                                |  - control panel (desktop/, Windows)       |
                                                |  - CLI  (gymbuddy.cmd / gymbuddy)          |
                                                |  - MCP  (server/gymbuddy_mcp.py, stdio)    |
                                                +--------------------------------------------+
```

Two Android builds come from one code base: **sideload** (the APK the server hosts; updates itself) and
**play** (Google Play; no self-update). See `docs/play-store/`.

## Folder map

| Folder | What is in it |
|---|---|
| `app/` | Flutter Android app (package `com.gymbuddy.app`). Tests and golden images in `app/test/`. |
| `server/` | Python server. `main.py` is the entry point; `requirements.txt`; plain-script tests in `server/tests/`. |
| `desktop/` | Flutter Windows control panel for the server. |
| `scripts/` | Windows PowerShell helpers: setup, run server, publish APK, build desktop, clean. |
| `deploy/jetson/` | Linux / NVIDIA Jetson Nano deployment kit (systemd, backups, health check, updates, Docker option). |
| `docs/` | Design, contract, security model, API spec (`docs/api/`), release notes, food data, guides. |
| `tests/conformance/` | Black-box API tests that any server implementation (Python today, native later) must pass. |
| `tools/` | Side tools: label-reading benchmark, cloudflared (downloaded separately, not in git). |
| `assets/` | Icons. |

## Run the server locally (Windows, for development)

Needs Python 3.11. From the repo folder in PowerShell:

```powershell
scripts\setup.ps1                 # creates server\.venv, installs requirements, flutter pub get
.\gymbuddy.cmd start              # starts the server in the background on port 8000
.\gymbuddy.cmd status             # shows the LAN address phones should use
```

Any OS, by hand (a throw-away data folder, a spare port, so real data is never touched):

```bash
cd server
python3.11 -m venv .venv && .venv/bin/pip install -r requirements.txt   # Windows: .venv\Scripts\...
GYMBUDDY_DATA=/tmp/gb-data GYMBUDDY_PORT=8020 .venv/bin/python -m uvicorn main:app --host 127.0.0.1 --port 8020
curl http://127.0.0.1:8020/api/health
```

Server settings are environment variables: `GYMBUDDY_PORT` (8000), `GYMBUDDY_DATA` (data folder),
`GYMBUDDY_DB` (database file). See [docs/CONFIGURATION.md](docs/CONFIGURATION.md) for the full list.

## Build the app

Flutter (stable) with the Android SDK and Java 17:

```bash
cd app
flutter pub get
flutter build apk --release --flavor sideload     # APK for sideloading / the server's update channel
flutter build appbundle --release --flavor play   # AAB for Google Play (needs the upload key, see below)
```

Release signing keys are **never** in git; maintainers keep them outside the repository. Details:
`docs/TEAM_GUIDE.md` and `docs/play-store/RELEASE_CHECKLIST.md`.

## Documentation

| Read this | For |
|---|---|
| [docs/TEAM_GUIDE.md](docs/TEAM_GUIDE.md) | **Start here if you just cloned the repo**: setup, secrets, builds, tests |
| [docs/DEPLOY_JETSON.md](docs/DEPLOY_JETSON.md) | Running the server on a Jetson Nano (or any Linux box) |
| [docs/play-store/RELEASE_CHECKLIST.md](docs/play-store/RELEASE_CHECKLIST.md) | Publishing to Google Play |
| [docs/api/SPEC.md](docs/api/SPEC.md), [docs/api/openapi.json](docs/api/openapi.json) | The server API contract |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), [docs/BUILD_RULES.md](docs/BUILD_RULES.md) | How the system is designed and built |
| [docs/SECURITY.md](docs/SECURITY.md) | Encrypted backup (vault) and recovery threat model |
| [docs/CONTRACT.md](docs/CONTRACT.md) | Every agreed change, as numbered addenda |
| [docs/REPO_AUDIT.md](docs/REPO_AUDIT.md) | What is deliberately kept out of git, and why |

## Privacy

Real user data (database, vault, media, product photos, logs, tokens, backups, the published APK) lives
only in the server's data folder and is ignored by git. Never commit it, never paste it into issues.
Report a security problem privately (see [SECURITY.md](SECURITY.md)), not in a public issue.

## Open source

GymBuddy is an open-source project by **Panchajanyam**, developed in the open at
https://github.com/ospjnprojects-ux/Gym-Buddy.

- **Licence:** [Apache License 2.0](LICENSE), Copyright 2026 Panchajanyam. Third-party components keep their
  own licences, see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
- **Contributing:** see [CONTRIBUTING.md](CONTRIBUTING.md) (setup, tests, privacy rules) and the
  [Code of Conduct](CODE_OF_CONDUCT.md).
- **Security:** report vulnerabilities privately as described in [SECURITY.md](SECURITY.md).
- **Third-party components:** every library, model, data source and asset with its licence is listed in
  [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Food data looked up by barcode comes from
  [Open Food Facts](https://world.openfoodfacts.org) (ODbL).
- **Configuration:** nothing is tied to one machine or network; see
  [docs/CONFIGURATION.md](docs/CONFIGURATION.md).
- **Self-hosting:** the server is meant to run on your own computer or a small Linux box
  ([docs/DEPLOY_JETSON.md](docs/DEPLOY_JETSON.md)); your data never goes to Panchajanyam.
