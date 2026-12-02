# server-rs: progress log and working rules

Running log of the Rust port of the GymBuddy server (contract: `docs/api/SPEC.md`, `docs/api/SCHEMA.sql`,
acceptance: `tests/conformance/`, plan: `docs/api/RUST_PORT_PLAN.md`). Written so another agent can continue.

## Layout (Cargo workspace, one binary `gymbuddy-server`)

| crate | folder | what | Python source |
|---|---|---|---|
| gb-core | crates/core | config, AppState, SQLite (1 writer + read pool), migrations, errors, extractors, auth helpers + extractors, limiter, logbook, tracking, settings, version, file serving (Range/ETag), backups, invites, gs1, sysinfo | main.py (parts), db.py, logbook.py, service.py (backups) |
| gb-sync | crates/sync | `POST /api/sync`, the 9 GET lists | main.py sync part, mcp_tools.py cleaners |
| gb-files | crates/files | media, vault, devices, `/api/me/purge`, purge helpers, admin media/vault/devices | media.py, vault.py |
| gb-products | crates/products | products, food reference, food review (+ admin) | products.py, product_rules.py, food_ref.py, food_rules.py, food_review.py |
| gb-reports | crates/reports | diagnostics, label corrections (+ admin) | reports.py |
| gb-labels | crates/labels | label job queue/runner/worker protocol, label.json, label_parse | labels.py, label_parse.py |
| gb-admin | crates/admin | /admin core, MCP config, control admin, /control, tunnel, daily backup job | admin.py, control.py, tunnel.py, service.py, tailscale.py |
| gymbuddy-server | crates/server | main, CLI, accept loop, middleware (SPEC 2), public routes, /api/auth/* | main.py (middleware, auth, public) |

Dependency direction: server -> all; admin -> files, labels, reports; everything -> core. Feature crates never
depend on each other otherwise (labels is reached from products through `st.photo_stored()` = a hook in core).

## Conventions for every crate (READ before writing code)

* `use gb_core::prelude::*;` gives AppState, ApiError/ApiResult, JsonBody/OptJsonBody/Q, lax_bool/opt_lax_bool,
  AuthUser/SyncUser/VaultUser, ReqInfo, now_iso/norm_ts, util, pyjson, axum Router/get/post/put/delete/Path/State/Json,
  serde Deserialize, serde_json json!/Value/Map, rusqlite OptionalExtension, params!, RowExt.
* Routes are FULL paths (`/api/media/:mid`, axum 0.7 syntax `:param`). Each crate exposes `router()` /
  `admin_router()` (see its lib.rs; the signatures in lib.rs are the contract other crates call: keep them).
* The security middleware (crates/server/src/middleware.rs) already did: admin lockout for every `/admin*` path,
  header limits, body caps (a body over its cap makes the read fail and the middleware answers 413), early 401 for
  unauthenticated `/api` writes, security headers, 404/405 bodies, HEAD -> 405 except `/api/media/`, `/api/vault/media/`,
  `/admin/media/` (axum answers HEAD on every GET route; the middleware fixes that). Handlers do NOT repeat these.
* The router 404 body `{"detail":"Not Found"}` must ONLY come from the fallback: a handler's own 404 uses its
  specific text (`media not found`, `product not found`, ...). test_15 checks this for every documented route.
* Errors: `ApiError::detail(400,"text")` -> `{"detail"}`; `ApiError::coded(403,"code","msg")` -> `{"error","message","detail"}`;
  `ApiError::plain(415,"bad_mime","msg")` -> `{"error","message"}` (media/products/food ref); `.with("limit", n)` extra keys;
  `.with_header("retry-after", "5")`; `ApiError::json(status, json!(..))` any body; `ApiError::too_many(wait)` generic 429;
  `ApiError::UpdateRequired(mb)`; `?` on rusqlite/io errors -> 500 + error store.
* Bodies: `JsonBody<T>` (required, 422 like FastAPI), `OptJsonBody<T>` (optional). Typed bools that pydantic parses
  leniently: `#[serde(deserialize_with = "lax_bool")]`. Unknown keys are ignored by serde by default (= pydantic).
  Raw bodies: take `axum::body::Body` / `Request` and stream (`into_data_stream()`); never buffer a media file.
* Query strings: `Q<T>` (422 on bad types) or `Query<HashMap<String,String>>` and validate by hand.
* DB: `st.db.read(move |c| { ... Ok(x) }).await?` (pooled read connection) and `st.db.write(move |tx| { ... }).await?`
  (ONE `BEGIN IMMEDIATE` transaction under the global write lock; Err = rollback). Closures run on the blocking pool.
  Use `c.prepare_cached(sql)`. Read columns BY NAME (`row.get::<_, Option<String>>("col")`, or RowExt `s/os/i/oi/of/b/v`).
  Never hold a DB closure open across `.await`. Use `st.db.read_blocking/write_blocking` only on your own background threads.
* JSON stored in TEXT columns: `pyjson::dumps(&v)` (= Python `json.dumps`, ensure_ascii) or `pyjson::dumps_utf8` when the
  Python code used `ensure_ascii=False`. Responses: plain `Json(value)`.
* Time: `gb_core::time::{now_iso, norm_ts, parse_ts, iso, iso_secs, iso_millis}` (canonical `...ffffffZ`).
* Limits: `st.limiter.hit(key, n, window_s)` -> 0 or seconds to wait (key = any string, prefix it with your bucket name);
  per-IP named buckets: `gb_core::auth::rate_limit(&st, &info, "sync")`. Local-direct (`info.local_direct()`) callers are
  exempt from PER-IP limits only.
* Files: `gb_core::files::serve_file(path, &headers, ServeOpts{..})` streams with Range; `util::write_atomic`,
  `util::is_hex32` (validate user ids BEFORE building any path), `util::is_barcode`, `gs1::{photo_file, gs1_equivalent, ROLES}`.
* Logging: `st.logbook.emit(level, cat, msg)` (scrubbed). NEVER log bodies, tokens, barcodes, vault ids, user ids.
* Settings: `st.read_settings()`, `st.update_settings(map)`, `st.label_settings()`, `st.registration_state(hint)`.
* Version: `st.read_version().await` (Arc<Map>), `st.check_min_build(&headers)`.
* Lints: each crate has `#![forbid(unsafe_code)]`; `cargo clippy -p <crate> -- -D warnings` must be clean; `cargo fmt`.

## Build and test (Windows laptop; RAM and disk are tight)

From the GymBuddy folder, in PowerShell:
```powershell
$env:PATH = "$env:USERPROFILE\.cargo\bin;$env:PATH"; $env:CARGO_TARGET_DIR = "$PWD\server-rs\target"
cd server-rs
cargo check -j 2 -p gb-sync                      # your crate only (fast)
cargo build -j 2 -p gymbuddy-server              # the binary (needs every crate to compile)
Copy-Item target\debug\gymbuddy-server.exe $env:TEMP\gb-<you>.exe -Force   # run a COPY: a running exe cannot be relinked
cd ..; .\scripts\run-conformance.ps1 -Port <your port> -ServerCmd "$env:TEMP\gb-<you>.exe --port {port} --data {data}" -Filter <name part>
```
* Always `-j 2`. Cargo serialises builds on the shared target dir ("Blocking waiting for file lock"): just wait.
* If the binary fails to build because ANOTHER crate is mid-edit, wait a minute and retry; never edit other crates.
* NEVER use port 8000 or `server\data` (the owner's live server). Ports: sync 18100, files 18200, products 18300,
  reports 18400, labels 18500, admin 18600, integration 18700.
* `-Filter` matches test names (e.g. `-Filter vault`); `server\.venv\Scripts\python.exe tests\conformance\run.py --list` lists them.
* Python reference for comparison: `.\scripts\run-conformance.ps1 -Port 18900 -Filter x` (no -ServerCmd) runs the Python server.
* No git commits. No personal data (names, e-mails, IPs, host names, user folders) in any file: placeholders only.

## Stage log

| stage | status | conformance (pass/total) | notes |
|---|---|---|---|
| 1 skeleton, config, logging, db + migrations | done | - | core + server crates (lead agent) |
| 2 auth, pairing, tokens, rate limits | done | - | auth in crates/server, pairing/control in crates/admin |
| 3 sync + core data routes | done | test_04 25/25 | crates/sync, golden vectors (13k validity + 255 sync cases) |
| 4 media/vault/products/files + APK distribution | done | test_05..08 all pass | crates/files, crates/products; APK Range/ETag in crates/server |
| 5 control, admin, reports, label corrections, label jobs | done | test_09..13 all pass | crates/admin, crates/reports, crates/labels |
| 6 account deletion (SPEC 6/6b) | done | test_16 10/10 | core/account.rs + routes in server/admin crates |
| 7 hardening, benchmarks, release builds, docs | done | **195/195** (debug + release) | clippy -D warnings clean, fmt, cargo test green; README.md has the numbers |

## Open items / ideas for a next agent
* Run the aarch64-musl binary on the Jetson (never run here: no aarch64 machine) and re-measure with `tools/loadtest`.
* `cargo audit` / `cargo deny` were not run locally (not installed; the CI workflow is the place to add them).
* Timestamp parser corner cases that Python 3.11 accepts and Rust does not: docs/api/RUST_NOTES.md.
* Optional: skip the write transaction for a sync that carries no items (pure read-back) to raise read throughput.
* The golden-vector files are large (sync 12.5 MB, labels 2 MB, reports 1 MB); trim in the generators if repo size matters.
