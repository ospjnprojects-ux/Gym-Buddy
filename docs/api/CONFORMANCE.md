# Conformance: what the black-box suite proves, and what it does not

Suite: `tests/conformance/` (README there). 195 tests in 16 files, HTTP only (`httpx`) + read-only checks of the throwaway data folder.
Result on 2026-12-02 against the Python reference server (temp copy, port 18000): see the bottom line of the last run in the final report /
`scripts\run-conformance.ps1`. The older in-process tests in `server/tests/` (22 files, ~1,600 `check()` lines, FastAPI TestClient) are still the
Python server's unit tests; they cannot run against another implementation. This suite can.

How it presents different callers to the server:
* **local** = plain connection from 127.0.0.1 (owner's tools; admin works, per-IP limits skipped);
* **LAN phone** = connection from source address **127.0.0.2** (only exact 127.0.0.1/::1 are loopback, so the server sees a LAN peer);
* **tunnel** = loopback + `X-Forwarded-For: <fake IP>` (+ `X-Forwarded-Proto: https`), exactly what cloudflared adds; each test gets its own fake IP.

---------------------------------------------------------------------------------------------------------------------
## 1. Coverage by area

| file | tests | covers (SPEC section) |
|---|---|---|
| test_01_public | 16 | health, version contract (sha256/size from APK, history), APK download, landing headers + escaping + proxied view, addresses (local vs proxied), QR, no OpenAPI/docs, 404/405 shapes, early 401 before 404/405, no CORS (5, 11, 2) |
| test_02_middleware | 19 | admin lockout (token, LAN, 10 proxy headers, spellings, `//admin`, unknown paths), 431 (count, size), 400 bad Content-Length, 413 declared + streamed + default cap, early 401, 422 shape without echo, security headers, `/control` no-store (1-3) |
| test_03_auth | 20 | register shape/validation/normalisation, 409, device names, login/me/logout, same failure text, failed-login brake + Retry-After, register limit per IP, local exempt, open/invite/closed, invite create/normalise/single use/revoke/DELETE twin, invite race (6 parallel), duplicate keeps invite, disable/enable, reset-password revokes, devices list + sign-out -> device_revoked, admin users/devices (4, 8, 10) |
| test_04_sync | 25 | sync shape + `app` notice, LWW, ties, idempotent re-send, timestamp normalisation, unparsable skipped, 422, since + server_modified, order, tombstones, isolation, workout cleaning + unknown keys + set_list, status derivation, cardio, routines/gyms/day_marks, feedback server-owned status, food extra keys (0.17.0), machines/exercise_defs, lists, 426 by header and by User-Agent, never-gated routes, me/purge, admin purge (6, 11) |
| test_05_media | 10 | purpose=feedback privacy, upload/GET/Range/416/multi-range/HEAD/DELETE idempotent, replace by id, validation codes, size limit, isolation, admin reader + HEAD + Range, file layout (7) |
| test_06_vault | 14 | byte-exact round trip, url-safe base64 in / standard out, upsert + seq, paging + clamps, validation codes, isolation, stats + purge + seq never reused, media single shot + Range + on-disk verbatim, resumable chunks (offset_mismatch, length_mismatch, HEAD partial), bad range/too large, recovery create/unlock/replace proof/wrong_pin/locked/owner unlock/delete, nothing leaks to admin or logs, admin purge, 426 (8) |
| test_07_products | 12 | create/get shape, needs name, fill-only, validation + route precedence, photos (sniffing, slot_filled, headers, state -> processing, file layout), 413, status + seen rules, GS1 UPC-A/EAN-13 equivalence, contributor counters only, admin search/stats/edit/state rule/photos/delete (+ folder), per-user write limit 120/h, 426 (9) |
| test_08_food | 6 | nutrients document, ingredient import/idempotent re-import/delta feed/paging/tombstone, dry run + reject, admin CRUD + stats, dishes feed, food review validation (HTML refused, bidi dropped, 413), idempotency, latest-per-user aggregate (9) |
| test_09_reports | 11 | 16 redaction golden vectors, server's own LAN address + admin token -> `<server>`, group id formula + detail shape + prefix lookup, idempotent/rejected counts, body rules, ack + re-open + ack_all, export, per-device rate limit, label corrections consent/ingest/dedupe/accuracy/no identity/too_many (16) |
| test_10_labels | 6 | status shape, trigger validation (400/404 texts), job lifecycle: queue -> busy wait -> run -> FAIL FAST without engine, job view keys, label.json + labels_queue.json formats, barcode never in logs, all-products trigger, result errors, images (webp, headers), product delete removes outputs (17) |
| test_11_admin | 14 | status shape, client tracking (kind, version, integer build, activity, username, admin/control not tracked), logs query/filters/since, route templates + no secrets in logs, errors endpoints, activity + stats shapes, manual backup (name, valid SQLite, listing), daily backup job, MCP config persisted + 400 unknown tool, legacy check-ins, settings.json keeps other keys, uptime (10, 15, 22, 23) |
| test_12_control | 20 | operator rules, pairing code format, local pair + me, constant pairing failures + single-use code + 422 level, 401 shape, FULL level matrix (35 routes x 3 levels, shutdown only refused), every route needs a token, purge confirm, mirrors equal /admin, backup hides host path, labels hide host paths, label images, invites/registration via control, FULL user actions, remote OFF default (LAN, pair, tunnel), remote pairing pending -> approve (prefix, level change) -> claim once -> LAN http switch -> tunnel https rules (XFP chain, Cf-Visitor) -> revoke, failed-auth brake, lenient boolean settings, audit rows (shape, order, templates, refusals yes, successful GET no, no secrets), secrets not in logs/settings (13) |
| test_13_tunnel | 2 | tunnel start/status/stop with a fake cloudflared, addresses gain/lose `tunnel`, address never logged, idempotent start, /control tunnel start/stop (5, 10, 20) |
| test_14_files | 7 | DB schema == SCHEMA.sql (columns, types, NOT NULL, defaults, PK, indexes), journal_mode, user_version, scrypt user hash recomputed, token sha256 row, operator hash format, canonical stored timestamps, logbook JSONL format, no secrets in log files, data folder layout (18-23) |
| test_15_routes | 3 | openapi.json lists 172 operations; each one exists on the server (no router 404/405); a few undocumented paths are 404 (0) |
| test_16_account | 10 | account deletion: token required, typed DELETE + password (another user's password refused), everything of that account gone (rows, media + vault folders, login, admin list, text erased from the db file and from a backup) while another account and shared products stay, repeat -> 401 / admin 404, per-account brake 5 then 429 + Retry-After, not behind the 426 gate, admin door (confirm, 404, LAN 403), control door needs FULL, audit line without username or id (6, 6b) |

---------------------------------------------------------------------------------------------------------------------
## 2. NOT covered (honest list)

| gap | why | what would cover it |
|---|---|---|
| G1 `POST /admin/shutdown` and `/control/shutdown` executed | would stop the server mid-suite | the harness DOES call `/admin/shutdown` at teardown and waits for the process to exit (not asserted as a test) |
| G2 exhaustive cleaning rules (every clamp of every field) | by example only (about 40 cases) | golden vectors from the Python cleaners (RUST_PORT_PLAN.md section 8) |
| G3 migrations of OLD databases (.bak-v02..v17), first account claiming legacy rows, `public_seen` default policy | need a pre-made old file / a fresh server per case; the suite starts one fresh server and sets the mode explicitly | old-DB fixture files + a second harness run; the Python unit tests (`server/tests/test_v05..v130`) cover them in-process |
| G4 real label OCR / cut-out output (label.json `ready`, second opinion, merge) | the engine is deliberately absent (RAM, safety) | `server/tests/test_labels.py` (fake worker) + golden vectors for label_parse; a manual run with the real engine |
| G5 RAM-gate deferral (`waiting for free memory`) | the suite sets the gate to 0 so jobs never wait for RAM | unit test of the runner; Python `test_labels.py` covers it with a fake RAM function |
| G6 long time windows: token expiry (90 days), recovery lock ladder beyond 5 fails, 1-hour/1-day locks, register limit reset, report retention 90 days, log retention 14 days, daily backup pruning to 7 | wall clock | Python unit tests patch the clock; a port should expose the same constants and unit-test them |
| G7 quotas (2 GiB media/vault), 256 MiB vault file, 80 MiB video, 8 MiB vault page limit | too much disk/RAM for the laptop | env `GYMBUDDY_MEDIA_QUOTA`/`GYMBUDDY_VAULT_QUOTA` lowered in a dedicated run |
| G8 per-IP limits sync 240/min, products 300/min, vault 600/min + 300/min per user, qr 60/min, public 300/min, control 240/min per IP and 120/min per device, pairing 10/600 s and 60 codes/hour, invite 100 wrong/hour, operator lockout ladder | many requests; tested: login brake, register limit, product writes, diagnostics, control failed-auth brake | a "slow" opt-in test file |
| G9 500 error shape + error capture | no black-box way to make the server crash | Python `test_logbook.py` (in-process fault injection) |
| G10 timing / constant-time claims | measured by equal bodies only | not testable reliably |
| G11 CLI commands and the MCP stdio server | not HTTP | `server/tests/test_stdio_cli.py`, `test_service.py`; they keep working unchanged if the formats hold |
| G12 Tailscale / Funnel address detection | depends on the machine | implementation detail (SPEC 20) |
| G13 landing page markup, QR image content | not a client contract | headers and escaping are tested |
| G14 concurrency of two syncs / two pairing claims at once | only the invite race is tested | add threaded variants if the port changes the locking model |

---------------------------------------------------------------------------------------------------------------------
## 3. Python unit tests that remain the reference for the gaps
`server/tests/`: test_v05 (426, migrations), test_v06/v07/v08/v081/v120/sets (cleaning, migrations), test_v073 (purge), test_v095 (addresses),
test_v101 (limits), test_v130 + test_products (products), test_vault + test_recovery (vault, lock ladder), test_food_ref/review/extra,
test_logbook (errors, rotation), test_control + test_control_layer (admin + control incl. lockout ladder), test_tunnel, test_service
(backups, autostart), test_stdio_cli (MCP + CLI), test_labels (label jobs with a fake worker), test_reports (reports, retention, accuracy).
Run one with `server\.venv\Scripts\python.exe server\tests\test_<name>.py` (temp data dirs, spare ports, never 8000).
