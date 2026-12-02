# gymbuddy-server (Rust)

A drop-in replacement for the Python GymBuddy server (`server/`): the same HTTP API (`docs/api/SPEC.md`), the same
data folder and SQLite file, the same port (8000) and environment variables. One static binary, no Python needed
to serve phones. The Python server stays in the repo as the reference; both pass the same black-box suite
(`tests/conformance/`, 195 tests).

## Status

| | |
|---|---|
| conformance suite | **195 / 195** pass (debug and release build, Windows x86_64) |
| unit + golden-vector tests | `cargo test --workspace` green (golden vectors generated from the Python code for the sync cleaners, products/food rules, report redaction/accuracy, label parsing) |
| lints | `cargo fmt --check` and `cargo clippy --workspace --all-targets -- -D warnings` clean; `#![forbid(unsafe_code)]` everywhere except `gb-core` (`deny`, with one documented FFI module `sysinfo.rs` for Windows memory/CPU numbers) |
| Windows x86_64 | built and tested here |
| Linux aarch64 (Jetson Nano) | cross-built as a static musl binary with `cargo zigbuild` (see below); NOT run here (no aarch64 machine) |

## Run

```sh
gymbuddy-server                       # = run: port 8000, data folder from GYMBUDDY_DATA (default <repo>/server/data)
gymbuddy-server run --port 18000 --data /tmp/gb-test
gymbuddy-server version
gymbuddy-server check-config          # prints the resolved configuration and checks the data folder (changes nothing)
gymbuddy-server backup [--list]       # SQLite online backup into <data>/backups (safe while the server runs)
gymbuddy-server help
```

Environment (same names as Python): `GYMBUDDY_DATA`, `GYMBUDDY_DB`, `GYMBUDDY_PORT`, `GYMBUDDY_HOST_IP`,
`GYMBUDDY_BACKUP_DELAY`, `GYMBUDDY_MEDIA_QUOTA`, `GYMBUDDY_VAULT_QUOTA`, `GYMBUDDY_CLOUDFLARED`.
Rust only: `GYMBUDDY_BIND` (0.0.0.0), `GYMBUDDY_ROOT` (repo root, for the label worker), `GYMBUDDY_WORKERS` (2 async
threads), `GYMBUDDY_BLOCKING_THREADS` (8, SQLite/file/scrypt work), `GYMBUDDY_DB_READERS` (3 idle read connections),
`GYMBUDDY_MAX_CONNECTIONS` (1024 open sockets; more wait in the OS backlog), `GYMBUDDY_SQLITE_WAL` (off, see below).
The Python CLI (`gymbuddy`) and the MCP server keep working against this server (same `/admin` routes, same files).
On Linux, systemd replaces the CLI's start/stop: `deploy/jetson/gymbuddy-rust.service.example`.

## Build

```powershell
cd server-rs
cargo build --release -p gymbuddy-server          # Windows: target\release\gymbuddy-server.exe (about 15 MB)
cargo test --workspace
..\scripts\run-conformance.ps1 -ServerCmd "$PWD\target\release\gymbuddy-server.exe --port {port} --data {data}"
```

Jetson Nano (aarch64, Ubuntu 18.04 / glibc 2.27): build a fully static musl binary, so the glibc version does not matter.
* From Windows/Linux/macOS with zig: `pip install ziglang` (any venv), `cargo install cargo-zigbuild`,
  `rustup target add aarch64-unknown-linux-musl`, then
  `cargo zigbuild --release --target aarch64-unknown-linux-musl -p gymbuddy-server`
  -> `target/aarch64-unknown-linux-musl/release/gymbuddy-server`. Copy it to `/opt/gymbuddy/bin/` on the Jetson.
* On the Jetson itself (slow, about 20-40 min on 4 A57 cores; needs ~2 GB free disk and swap on a 4 GB board):
  install rustup, `rustup target add aarch64-unknown-linux-musl`, `sudo apt install musl-tools`, then
  `CC_aarch64_unknown_linux_musl=musl-gcc cargo build --release -j 2 --target aarch64-unknown-linux-musl -p gymbuddy-server`
  (or simply `cargo build --release -j 2 -p gymbuddy-server` for a glibc build that runs on that same board).
* CI: `.github/workflows/rust-release.yml` builds aarch64-musl + x86_64-musl + Windows, runs clippy, the unit tests and the
  conformance suite against the Linux build, and attaches the binaries to a `rust-v*` tag release.

Release profile: `opt-level=3`, `lto="fat"`, `codegen-units=1`, `strip`, `panic="unwind"` (NOT abort on purpose: a bug in
one handler must answer 500 and keep the server running; the middleware catches the unwind). mimalloc is the allocator on
musl (musl's malloc is slow with threads).

## Design (where things live)

`crates/core` (shared: config, state, SQLite, migrations, errors, extractors, auth, limits, logbook, client tracking,
settings, version/min_build, Range/ETag file serving, backups, invites, account deletion), `crates/sync`, `crates/files`
(media, vault, devices, purge), `crates/products` (products, food reference, food review), `crates/reports`,
`crates/labels` (label job queue + worker orchestration + label_parse), `crates/admin` (/admin, /control, tunnel, daily
backup), `crates/server` (binary: accept loop, the SPEC 2 middleware, public + auth routes, CLI). `PROGRESS.md` has the
conventions and the work log.

* **HTTP**: tokio (2 worker threads) + axum 0.7 + hyper 1 with our own accept loop: at most `GYMBUDDY_MAX_CONNECTIONS`
  open sockets (backpressure), 30 s header-read timeout (slow-loris), 256 headers parsed (the SPEC's 100-header limit
  answers its own 431 JSON), graceful shutdown (answers in flight finish, label worker and tunnel stopped, hard exit after 8 s).
  A small reader in front of hyper drops control characters inside request HEADER lines (the Python parser accepts
  them; hyper would refuse the request); bodies are never touched.
* **Body caps** exactly per SPEC 2.3, also for chunked bodies; a refused or early-answered upload is drained (bounded,
  96 MiB / 30 s) so the client receives the 413 instead of a TCP reset.
* **SQLite**: rusqlite (bundled SQLite), ONE writer connection behind an async lock (waiting writers do not hold
  threads), a small pool of read connections, every call on the blocking pool, prepared-statement cache, busy timeout 5 s,
  foreign keys off, `journal_mode` unchanged (`delete`, like Python, so the Python CLI/MCP and a rollback to Python keep
  working). Opt-in `GYMBUDDY_SQLITE_WAL=1` switches to WAL + `synchronous=NORMAL` (3-4x more writes/s, see benchmarks;
  a power cut may lose the last commits but never corrupts the file; the Python tools still read a WAL database, but
  the switch is persistent in the file, so only enable it once the Rust server is the only server).
* **Migrations**: a fresh file gets exactly `docs/api/SCHEMA.sql`; an existing 0.13+ file gets only the additive steps of
  the Python server (same one-time `.bak-vNN` copies). Files older than the v0.13 layout (table rebuilds) are refused
  with a clear message and left untouched: start the Python server once on them.
* **Streaming**: uploads (media, vault media) go to `.part` files chunk by chunk with limits/quotas checked while
  streaming; downloads (APK, media, vault, photos) are streamed in 64 KiB chunks with single Range support.
* **Update distribution**: `GET /api/version` and the `app` notice in every sync answer come from `version.json`, cached
  by its mtime+size; the APK sha256/size are computed once per APK mtime+size, never per request. `/download/gymbuddy.apk`
  supports `Range` (resumable over a tunnel), `ETag`, `Last-Modified`, `If-None-Match` (304) and `If-Range`.
  Older APKs for rollback are kept by `scripts/publish-apk.ps1` (history in `version.json`); the server serves the current one.
* **Security**: constant-time compares (admin token, proofs, hashes), scrypt hashes identical to Python (existing
  passwords verify; scrypt runs on the blocking pool), user ids validated before any path is built, every id by regex,
  logbook redaction before anything is written, no host paths through /control, the label worker as a separate,
  lower-priority process without network access of its own (see SPEC 17).
* **Label reading**: the Python worker (`server/label_worker.py`) runs as a subprocess with the exact protocol of SPEC 17;
  the server works fully without it (jobs fail fast with a plain reason).

## Measurements (Windows laptop, Intel CPU, release build, load generator on the same machine)

`tools/loadtest` (`gb-loadtest`, driven by `tools/loadtest/run-bench.ps1`): N phones, each on its own keep-alive
connection, loop `POST /api/sync` with 2 note edits + 1 workout (a WRITE every time = worst case) and read back
everything changed since their last sync. 20 s per level.

| journal | phones | sync req/s | p50 | p95 | server memory (working set / peak) | errors |
|---|---|---|---|---|---|---|
| idle | - | - | - | - | **14 MB** (private 6 MB) | |
| delete (default) | 50 | 133 | 313 ms | 875 ms | 27 / 45 MB | 0 |
| delete (default) | 200 | 131 | 1.3 s | 2.3 s | 34 / 45 MB | 0 |
| delete (default) | 1000 | 126 | 7.4 s | 8.0 s | 42 / 85 MB | 0 |
| WAL (opt-in) | 50 | 393 | 117 ms | 264 ms | 32 / 45 MB | 0 |
| WAL (opt-in) | 200 | 360 | 576 ms | 799 ms | 36 / 48 MB | 0 |
| WAL (opt-in) | 1000 | 571 | 1.8 s | 2.0 s | 44 / 96 MB | 0 |

Reading the numbers: throughput is flat across 50-1000 phones because every sync with changes is one SQLite write
transaction and SQLite has ONE writer; with the rollback journal each commit waits for the disk (several fsyncs), so the
disk, not the CPU, sets the ceiling (~130 writing syncs/s here; the server process used about 1 CPU core). Latency then
grows linearly with the queue. Nothing failed and memory stayed below 100 MB with 1000 open connections.

**Estimate for a Jetson Nano 4 GB** (not measured on the device): its CPU is roughly 3-5x slower per core than this
laptop, and SD/USB storage fsyncs are slower than an NVMe SSD. Expect very roughly 30-80 writing syncs/s with the
default journal on a USB SSD (less on a microSD card), 100-250/s with WAL. A phone syncs a few times per gym session (on
open, after a workout, in the background), so even 30 syncs/s = 1800/min is enough for a few thousand active users or
tens of thousands of registered users with normal usage; the practical limits are the single SQLite writer and the
storage, then the label worker's RAM (it needs 1.2-1.5 GB free and runs one job at a time), not the HTTP server (idle
~10-15 MB, under 100 MB with 1000 open connections). Bursts (everyone syncing at the same minute) queue, they do not fail.
Re-measure on the device: `run-bench.ps1` (or run `gb-loadtest` against the Jetson from another machine on the LAN).
