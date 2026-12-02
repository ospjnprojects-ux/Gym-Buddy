# Configuration

Nothing in this repository is tied to one person's computer, network or accounts. Everything that differs
between installations is read from environment variables, a settings file in the server's data folder, or
detected at run time. This page lists all of it with the defaults.

## Server (Python, `server/`)

| Variable | Default | What it does |
|---|---|---|
| `GYMBUDDY_PORT` | `8000` | Port the server and the CLI use. |
| `GYMBUDDY_DATA` | `server/data` | Data folder: database, encrypted vault, media, product photos, logs, admin token, published APK. **Never commit it.** |
| `GYMBUDDY_DB` | `<GYMBUDDY_DATA>/gymbuddy.db` | SQLite database file. |
| `GYMBUDDY_BIND` | `127.0.0.1` in the docs' manual commands, `0.0.0.0` in the Docker image | Address uvicorn listens on (deploy kit / Docker). |
| `GYMBUDDY_HOST_IP` | auto-detected LAN address | Force the LAN address shown in the QR code and landing page (useful on machines with several adapters, and in tests: `192.0.2.10`). |
| `GYMBUDDY_CLOUDFLARED` | `tools/cloudflared/cloudflared.exe` | Path to `cloudflared` for the optional quick tunnel (download it yourself, see `tools/cloudflared/README.md`). |
| `GYMBUDDY_TUNNEL_WAIT` | `45` | Seconds the CLI waits for a tunnel address. |
| `GYMBUDDY_VAULT_QUOTA` | 2 GiB | Per-user quota for the encrypted backup. |
| `GYMBUDDY_MEDIA_QUOTA` | 2 GiB | Per-user quota for voice notes and photos. |
| `GYMBUDDY_BACKUP_DELAY` | `20` | Seconds after start before the first daily database backup. |
| `GYMBUDDY_AUTOSTART_TASK` | `GymBuddy Server` | Name of the Windows scheduled task used by `gymbuddy autostart`. |
| `GYMBUDDY_ENV_FILE` | `/etc/gymbuddy/gymbuddy.env` | Linux deploy kit: where the scripts read the variables above. Template: `deploy/jetson/gymbuddy.env.example`. |

**Tailscale** addresses are detected at run time (`tailscale status --json`, or the Tailscale adapter
address); no tailnet name is stored anywhere in the code. **Cloudflare quick-tunnel** addresses are
random and change at every start.

Settings changed from the control panel or CLI (registration mode, MCP switches, label engine paths) are
stored in `<GYMBUDDY_DATA>/settings.json`, which is created on first start and is not in git.

### Optional label engine (server-side OCR and photo cut-outs)

The server can read product labels with RapidOCR and cut out product photos with rembg. These run in a
**separate** Python virtual environment so the main server stays small:

```bash
cd tools/label_bench
python -m venv .venv
.venv/Scripts/pip install -r requirements.txt      # Linux/macOS: .venv/bin/pip
```

The models (`u2net.onnx`, `isnet-general-use.onnx`, about 170 MB each, and the RapidOCR PP-OCR models) are
**not** in git and the server never downloads them. Fetch them once (rembg and RapidOCR download them
the first time you run them by hand, or take them from those projects' GitHub releases) and copy them into
`tools/label_bench/models/` and the RapidOCR package's `models` folder (see `docs/DEPLOY_JETSON.md`
section 13 for file names and checksums). The paths can be
changed under `labels` in `settings.json` (`python`, `model_home`).

## Control panel (Flutter Windows, `desktop/`)

| Setting | Default | What it does |
|---|---|---|
| `GYMBUDDY_ROOT` | found by walking up from the exe until `server/main.py` exists | Repository folder the panel controls. |
| adb path (Phone tab, saved in the panel's settings) | `C:\Android\platform-tools\adb.exe`, then `adb` on `PATH` | Android platform-tools used by the Phone (USB) tab. |
| `LOCALAPPDATA` | Windows default | The panel keeps its session file under `%LOCALAPPDATA%\GymBuddy\ControlPanel`. |

## Phone app (Flutter Android, `app/`)

| Setting | Default | What it does |
|---|---|---|
| Server address | none (the app works without a server) | Entered by scanning the server's QR code or typing it in Settings. |
| `GYMBUDDY_KEY_PROPERTIES` | `app/android/key.properties` | Gradle: the `key.properties` file for the **play** flavor's upload key. Keep it outside the repo. See `docs/play-store/SIGNING.md`. |
| Build flavor | `sideload` | `--flavor sideload` (self-updating APK hosted by your server) or `--flavor play` (Google Play). |
| Open Food Facts contact e-mail | empty | Optional; appended to the User-Agent of Open Food Facts lookups if the user enters one. |

## Tests

| Variable | Default | What it does |
|---|---|---|
| `FLUTTER_ROOT` | `C:\src\flutter` | Golden tests load Roboto and the Material icon font from the Flutter SDK so screenshots use real fonts. CI and other machines set this automatically (`flutter` sets it) or point it at your SDK. |
| `GYMBUDDY_TEST_PORT` | `18000` | Port for the conformance suite's throw-away server (never 8000). |
| `GYMBUDDY_SERVER_CMD` | the Python reference server | Run the conformance suite against another implementation (`{port}` and `{data}` are filled in). |
| `GYMBUDDY_BASE_URL` + `GYMBUDDY_TEST_DATA` | unset | Attach the conformance suite to a server someone else started on a throw-away folder. |
| `GYMBUDDY_KEEP_TEMP` | unset | Keep the conformance temp folder for inspection. |

Golden images are rendered on Windows (fonts and anti-aliasing differ per OS), so CI runs `flutter analyze`
but not the golden tests. Run `flutter test` locally on Windows before sending a UI change.

## What you must never put in the repository

Your server's data folder, admin token, pairing QR codes, signing keys and `key.properties`, `.env` files,
tunnel credentials, real phone serial numbers, home network addresses, or anyone's e-mail address. Tests
use documentation ranges (`192.0.2.x`, `198.51.100.x`, `203.0.113.x`), private example ranges
(`192.168.1.x`, `10.0.0.x`), `example.com` addresses and obviously fake tokens.
