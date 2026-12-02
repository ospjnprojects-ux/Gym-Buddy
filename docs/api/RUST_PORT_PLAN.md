# Rust port plan: GymBuddy server on a Jetson Nano

Status: PLAN (2026-12-02). Nothing of this is built. Contract = `SPEC.md` + `SCHEMA.sql` + `openapi.json`; acceptance =
`tests/conformance/` (185 tests) green against the Rust binary, plus the golden-vector tests listed in section 8.
The Python server stays the REFERENCE: it keeps running for the owner until stage 4, and stays in the repo afterwards.

---------------------------------------------------------------------------------------------------------------------
## 1. Goals and non-goals

Goals: a single small compiled binary, headless, low memory (target < 30 MB RSS idle), no Python needed for the HTTP server,
drop-in for every client (phone app, Windows control panel over `/control`, CLI over `/admin` where it runs on the same box),
same data folder and SQLite file (open unchanged; rollback to Python possible at any time until stage 5).

Non-goals (for the first release): new features, schema changes, a new auth scheme, TLS inside the server (https stays the tunnel's
job), rewriting the label OCR/cut-out engine, rewriting the MCP server or the CLI.

---------------------------------------------------------------------------------------------------------------------
## 2. Target platform and build

* Jetson Nano (original, 2019): 4x Cortex-A57 (aarch64), 4 GB (or 2 GB) LPDDR4 SHARED with the GPU, microSD or USB storage.
  JetPack 4.6.x = L4T R32.7 = **Ubuntu 18.04, glibc 2.27, kernel 4.9**. Newer JetPack releases do not support this board.
* **Primary target: `aarch64-unknown-linux-musl`, fully static** (no glibc version question at all; one file to copy).
  Build on the PC with `cargo zigbuild --release --target aarch64-unknown-linux-musl` (zig as the C cross compiler for the bundled
  SQLite) or with `cross` (Docker). Use `rusqlite` with feature `bundled` (compiles SQLite 3.4x from source: no system libsqlite3 needed).
* Fallback target: `aarch64-unknown-linux-gnu` pinned to glibc 2.27: `cargo zigbuild --target aarch64-unknown-linux-gnu.2.27`.
  Use this only if a dependency refuses musl.
* musl notes: its malloc is slow under many threads -> use `mimalloc` as the global allocator (works on musl/aarch64). DNS is not needed
  by the server (no outgoing calls), so musl's resolver limits do not matter.
* Release profile: `opt-level = 3` (or `"s"`), `lto = "thin"`, `codegen-units = 1`, `panic = "abort"`, `strip = true`.
  Expected binary 6-10 MB.
* CI: build x86_64-linux + aarch64-musl; run the conformance suite against the x86_64 build on every change (Linux CI or the laptop with
  `scripts\run-conformance.ps1 -ServerCmd ...` and a Windows build).

---------------------------------------------------------------------------------------------------------------------
## 3. Crates

| need | crate | why / note |
|---|---|---|
| HTTP | `axum` 0.7/0.8 + `hyper` 1 + `tokio` (rt-multi-thread, 2-4 workers) | standard, small, streaming bodies |
| middleware | `tower`, `tower-http` (`limit` for body caps, `set-header`, `catch-panic`, `trace`) | body caps per path need a custom layer (SPEC 2.3) |
| SQLite | `rusqlite` (`bundled`) + one WRITER connection behind a mutex/actor + a small read pool (`r2d2_sqlite` or hand-rolled) | mirrors Python's single write lock; simpler and lighter than `sqlx` (no async DB, no compile-time DB) |
| JSON | `serde`, `serde_json` (`preserve_order` not needed; key order is irrelevant) | float formatting matches Python for the values we store (`100.0`, `2.5`); check with golden vectors |
| time | `time` (formatting `YYYY-MM-DDTHH:MM:SS.ffffffZ`) | must produce exactly 6 fraction digits + `Z` |
| hashing | `scrypt` (RustCrypto) for user/operator/recovery hashes; `sha2`, `hex`, `base64`, `subtle` (constant-time) | **scrypt, not argon2**: existing hashes are scrypt and Python must read new ones during rollback. Argon2 only after stage 5, as a re-hash-on-login migration |
| randomness | `getrandom` / `rand` | tokens: 32 random bytes, url-safe base64 without padding (43 chars), like Python `token_urlsafe(32)` |
| regex | `regex` + **`fancy-regex`** | several Python patterns use look-behind/look-ahead (`(?<![\w.])`, `(?=...)`) which `regex` does not support: redaction (reports.py `_RX`, logbook scrub) needs `fancy-regex`; port each pattern 1:1 and test with the golden vectors |
| QR | `qrcode` + `image` (png only) | `/qr.png` |
| logging | `tracing` + `tracing-subscriber` + a custom layer writing the JSONL logbook (SPEC 23) with redaction BEFORE anything is formatted | keep the ring buffer + errors.json semantics |
| process | `tokio::process` for the label worker and cloudflared; `nix` for nice/kill by PID | never kill by name |
| memory info | read `/proc/meminfo` `MemAvailable` directly (no crate) | RAM gate |
| allocator | `mimalloc` | musl |
| ONNX (optional, later) | `ort` (load-dynamic) | ONLY if the label worker is rewritten in Rust; not in the server process |

Avoid: OpenSSL (not needed), `sqlx` (heavier, async SQLite adds nothing here), any crate that needs a newer glibc when building gnu.
Lints: `#![forbid(unsafe_code)]` in the server crate; `cargo audit` + `cargo deny` in CI.

---------------------------------------------------------------------------------------------------------------------
## 4. Module layout (mirrors the Python files so reviewers can compare side by side)

```
server-rs/
  Cargo.toml
  src/main.rs            config (env, SPEC 20), data dir checks, init_db, background jobs, router, graceful shutdown
  src/config.rs          GYMBUDDY_* env, settings.json read/atomic write (unknown keys preserved)
  src/http/security.rs   main.py SecurityMiddleware: admin lockout, header limits, body caps, early 401, headers, 500 shape
  src/http/logbook.rs    logbook.py middleware: route templates, events, activity, totals
  src/http/tracking.rs   admin.py track(): client table (SPEC 15)
  src/http/errors.rs     the error shapes of SPEC 3 (Detail, ApiError, 422 without values)
  src/limits.rs          sliding-window limiter (SPEC 14.9)
  src/db/mod.rs          db.py: writer/reader connections, busy timeout 5 s, journal delete
  src/db/migrate.rs      init_db(): additive steps only (SPEC 18), refuse files older than the v0.13 layout
  src/auth.rs            register/login/me/logout, scrypt, tokens, devices, registration policy, invites
  src/sync/mod.rs        POST /api/sync, the 9 list routes, me/purge
  src/sync/clean.rs      mcp_tools.py cleaners: normalize_exercise, with_summary, derive_status, clean_* (golden vectors!)
  src/media.rs           media.py
  src/vault.rs           vault.py (items, changes, media resumable, recovery, devices)
  src/products.rs        products.py + product_rules.py + gs1.rs (label_parse.py barcode helpers)
  src/food_ref.rs        food_ref.py + food_rules.py (import validation)
  src/food_review.rs     food_review.py
  src/reports.rs         reports.py (+ redact.rs with the exact patterns)
  src/labels/mod.rs      labels.py: queue file, runner task, RAM gate, busy gate, HTTP views
  src/labels/worker.rs   spawn the worker process (job.json / result.json protocol, SPEC 17)
  src/labels/parse.rs    label_parse.py (pure functions; golden vectors)
  src/admin.rs           admin.py routes
  src/control.rs         control.py: gate, pairing, levels, audit, mirrors
  src/tunnel.rs          tunnel.py (cloudflared arm64 on the Jetson)
  src/addresses.rs       LAN detection + optional Tailscale, landing page, qr.png
  src/backup.rs          service.py backups (SQLite online backup API via rusqlite `backup` feature)
  src/version.rs         version.json, history, min_build gate
  tests/                 unit + golden-vector tests; the black-box suite stays in tests/conformance (Python + httpx)
```

---------------------------------------------------------------------------------------------------------------------
## 5. What stays OUTSIDE the server process (sandboxed workers)

* **Label OCR + background cut-out** (SPEC 17): keep the existing protocol (`job.json` in, `result.json` out, exit codes 0/2/other) and run it as a
  child process with: lower priority (`nice 10`), its own cgroup memory limit (`systemd-run --scope -p MemoryMax=1200M` or a pre-made slice),
  no network (`systemd-run -p PrivateNetwork=yes` or `unshare -n`), read-only access to the photos, write access only to its work folder,
  timeout + kill by handle. The RAM gate (>= 1500 MB free for OCR, >= 1200 MB for a cut-out) stays in the server.
  Engine options on the Jetson (decide at stage 3; the server does not care which):
  1. the current Python worker in a venv: needs Python >= 3.8 (Ubuntu 18.04 ships 3.6; install 3.8 from deadsnakes) and aarch64 wheels of
     onnxruntime/opencv/rembg; heavy but zero code change;
  2. a small Rust worker using `ort` (onnxruntime aarch64 build) + the same PP-OCRv6 / u2net ONNX models, later; possibly CUDA via the Jetson GPU;
  3. keep the label engine on the Windows PC as a remote worker (needs a new, authenticated job API: a contract change, not in scope).
  Until one exists, `engine.found` is false and jobs fail fast with the plain reason; nothing else is affected.
* **cloudflared** (tunnel): a separate program (arm64 build exists), started/stopped by PID as today.
* **MCP server** (`gymbuddy_mcp.py`) and **CLI** (`gymbuddy_cli.py`): unchanged Python, they need Python 3 on the box that holds the data
  (they read SQLite/JSON files directly and call `/admin` on loopback). The CLI's `start/stop/autostart` are replaced by systemd on Linux.

---------------------------------------------------------------------------------------------------------------------
## 6. Memory and CPU budget (Jetson Nano 4 GB, shared with the GPU)

| part | budget | how |
|---|---|---|
| Rust server idle | 10-25 MB RSS | tokio 2-4 workers, blocking pool max 8, mimalloc |
| SQLite | ~2 MB page cache per connection x (1 writer + 3 readers) | default cache_size; no mmap |
| uploads | never buffer whole bodies | stream to `.part` files with the caps of SPEC 2.3 (vault chunk 65 MiB, media 80 MiB) |
| logbook ring | 5000 events (~2-3 MB) | as Python |
| client table, limiter | bounded (500/2000 entries, 20000 keys) | as Python |
| label worker | 0.5-1 GB, only while a job runs | separate process, RAM gate + cgroup limit |
| OS + desktop off | headless Ubuntu ~400-600 MB | disable the GUI (`systemctl set-default multi-user.target`) |

CPU: requests are tiny; scrypt (N=2^14, ~16 MB, ~50-100 ms on A57) per login/registration is the heaviest request work -> run it on the
blocking pool, never on the async workers. Operator scrypt N=2^15 (~32 MB) for pairing.

---------------------------------------------------------------------------------------------------------------------
## 7. Moving the existing data (same SQLite file must open unchanged)

1. On the PC: `gymbuddy backup`, then STOP the Python server (owner does this; never automatically).
2. Copy the whole data folder (`server\data`: gymbuddy.db, admin_token, settings.json, mcp_config.json, version.json, apk/, media/, vault/,
   products/, backups/, logs/) to the Jetson, e.g. `/var/lib/gymbuddy/data` (owned by a dedicated `gymbuddy` user, mode 0700).
   Vault, media and product folders are NOT inside the DB backups: they must be copied too.
3. Fix host-specific settings: `settings.json labels.python/model_home` (Windows paths) -> Linux paths or remove; cloudflared path via env.
4. Start Rust with `GYMBUDDY_DATA=/var/lib/gymbuddy/data`. On start it runs only additive migrations (none expected for a 0.17.0 file) and
   refuses (clear message, no changes) a file older than the v0.13 layout. It must not change `PRAGMA user_version` or the journal mode.
5. Clients: phone tokens stay valid (same `auth_tokens` sha256 rows); control-panel tokens stay valid; the LAN ADDRESS CHANGES -> phones
   need the new address (QR on the landing page / app settings). Recommend a DHCP reservation for the Jetson.
6. Rollback: stop Rust, start Python on the same folder (works as long as Rust wrote only the documented formats: that is what the conformance
   suite + `test_14_files` check).

**Important product gap to decide before stage 4**: `/admin` is loopback-only by design. With the server on the Jetson, the Windows control panel
on the PC can no longer use `/admin`; it must use `/control` (pairing, levels; LAN plain http is allowed by default; remote control must be switched
on once from the Jetson: `gymbuddy remote on` over SSH). Admin-only features that `/control` does not mirror today (operators, panel approve, products
and food editing, MCP config, feedback, devices, vault admin) would need SSH + CLI on the Jetson, or new `/control` routes (a contract change for the
owner to decide; not part of the port).

---------------------------------------------------------------------------------------------------------------------
## 8. Golden vectors to generate from Python BEFORE porting the pure logic

The black-box suite pins behaviour by example. For the pure functions, generate input/output files from the Python modules and replay them in
Rust unit tests (store under `tests/conformance/vectors/`, regenerate when Python changes):
1. `mcp_tools` cleaners (`normalize_exercise`, `with_summary`, `derive_status`, `clean_food`, `clean_machine`, `clean_exercise_def`, `clean_yoga`,
   `clean_checkin`) + `main.clean_food_extra`: a fuzz corpus incl. old-schema rows and unknown keys.
2. `reports.redact` + `clean_report` + `compute_accuracy` + `confusions`.
3. `logbook.scrub` + `admin.redact` + `route_of`.
4. `label_parse.parse/merge/barcode_check/compare/gs1_ok/gs1_equivalent` over the OCR outputs in `tools/label_bench`.
5. `product_rules.clean_product`, `food_rules` import validation, `food_review` answer validation.
6. Hash compatibility: scrypt strings for users/operators/recovery produced by Python verify in Rust and vice versa.

---------------------------------------------------------------------------------------------------------------------
## 9. Staged rollout

| stage | what | done when |
|---|---|---|
| 0 | spec + conformance suite + this plan | (now) 185 tests green on Python |
| 1 | Rust skeleton: config, db open + migrate check, middleware, public, auth, sync, lists, version/426 | `run-conformance.ps1 -ServerCmd ...` green for test_01-04, 14 |
| 2 | everything else (media, vault, products, food, reports, labels queue/worker protocol, admin, control, tunnel, backups, logbook) | all 185 conformance tests + golden vectors green on Windows and Linux x86_64 |
| 3 | Jetson trial: aarch64-musl build, systemd unit, a COPY of the data, a test phone pointed at it; Python stays live on the PC | 1 week soak: RSS < 30 MB idle, no errors in `/admin/errors`, backups appear daily, phone sync/vault OK |
| 4 | cut-over (owner decides the day): stop Python, move data (section 7), start Rust on the Jetson, phones switch address | phones sync; rollback rehearsed once |
| 5 | Python server retired from production (kept in repo as reference + in CI against the suite); then optional improvements (argon2 re-hash, K-issue fixes) | owner OK |

systemd unit sketch (stage 3): `User=gymbuddy`, `Environment=GYMBUDDY_DATA=/var/lib/gymbuddy/data`, `ExecStart=/usr/local/bin/gymbuddy-server`,
`Restart=on-failure`, `MemoryMax=300M` (server only; the worker gets its own scope), `NoNewPrivileges=yes`, `ProtectSystem=strict`,
`ReadWritePaths=/var/lib/gymbuddy`, `ProtectHome=yes`, `PrivateTmp=yes`, `RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX`.
Storage: prefer a USB SSD for the data folder over the microSD card (SQLite journal writes wear SD cards); keep backups off the device.

---------------------------------------------------------------------------------------------------------------------
## 10. Risks

| risk | mitigation |
|---|---|
| subtle cleaning differences corrupt phone data | golden vectors (section 8) + suite; stage 3 with a copy of the data |
| regex dialect differences in redaction | `fancy-regex`, 1:1 patterns, golden vectors; when unsure redact MORE |
| label engine on Ubuntu 18.04 / Python 3.6 | engine is optional; options in section 5 |
| Jetson Nano is end-of-life (JetPack 4.x, Ubuntu 18.04 without updates) | static musl binary has no system dependencies; keep the box off the internet except the tunnel; plan a newer SBC later (the same binary runs on any aarch64 Linux) |
| `/admin` loopback-only vs a headless box | section 7 product gap: decide /control additions or SSH workflow before cut-over |
| float/JSON formatting differences in stored JSON | compare stored rows in `test_14_files` style checks; golden vectors |
