# Known issues and quirks of the Python reference server (found 2026-12-02)

Found while writing `SPEC.md` and running `tests/conformance/` against a throwaway copy of the server (git `7cc5c89`).
None of them was fixed in `server/` (that folder was outside this work's area and the owner's live server runs from it);
the conformance tests are written so they pass on Python today WITHOUT turning a bug into the spec. For each item: what
happens, why it matters, and what the Rust port should do.

| id | severity | summary |
|---|---|---|
| K1 | low | `device_revoked` 401: `detail` text differs between two code paths |
| K2 | low | vault recovery `429 locked` has no `Retry-After` header |
| K3 | info | the early-401 rule runs before routing (401 instead of 404/405 for unauthenticated `/api` writes) |
| K4 | low | lenient booleans: `"yes"`, `"on"`, `1` count as true in typed JSON bodies (also for `remote_control_enabled`) |
| K5 | info | backup file names and `modified` use LOCAL time; everything else is UTC |
| K6 | info (unconfirmed) | a first registration once took more than 10 s on the laptop |
| K7 | info | `PUT /api/media/{mid}` without `kind` answers 422 before the privacy refusal |
| K8 | low | account deletion: a request of the same account in flight, or a backup being written at that second, can keep some rows |

---

### K1. `device_revoked`: two different `detail` texts
* GET routes (route dependency): `{"error":"device_revoked","message":"this phone was signed out; log in again","detail":"this phone was signed out; log in again"}`.
* POST/PUT/DELETE (security middleware, early 401): `{"error":"device_revoked","detail":"this phone was signed out","message":"this phone was signed out; log in again"}`.
* Impact: none today (the app checks `error == "device_revoked"`, `app/lib/api.dart`).
* Port: keep `error` and `message` exactly; either `detail` text is acceptable (the suite checks `error`, `message` and `WWW-Authenticate` only).
  Recommended: use `"this phone was signed out; log in again"` in both places.

### K2. Recovery unlock `429 locked` without `Retry-After`
* `POST /api/vault/recovery/unlock` while locked: body has `retry_after` (seconds, or null when permanent) but no `Retry-After` header. Every other 429 has one.
* Impact: the app reads the body, so nothing breaks; generic HTTP clients would retry immediately.
* Port: SHOULD add `Retry-After: <retry_after>` when not permanent (the suite accepts the header when present and checks it is >= 1).
  Trivial Python fix (one line in `vault.py` `err(429, "locked", ...)` -> add the header) is left to the owner/server agent.

### K3. Early 401 before 404/405 on `/api/` writes
* `DELETE /api/health` or `POST /api/no-such-route` without a token -> `401 {"detail":"missing or invalid token"}`, not 405/404.
* This is by design (the token is checked before the body is read, to stop unauthenticated uploads) and is pinned as [MUST] in SPEC section 2.4.
  Listed here only because it surprises people reading logs.

### K4. Lenient booleans (pydantic "lax" mode)
* `POST /admin/control/settings {"remote_control_enabled":"yes"}` switches remote control ON (also `"on"`, `"1"`, `1`, `"true"`); `"maybe"` -> 422.
  The same applies to every typed boolean (`disabled`, `confirm` in purge bodies, `writes_enabled`, ...).
* Impact: admin/control routes only, which are already trusted; by the same parsing `"confirm":"yes"` would also pass the purge
  confirmation (`confirm is True` is checked AFTER parsing; follows from the code, not separately tested).
* Port: accept exactly the pydantic lax set (SPEC section 2) for compatibility, or be stricter ONLY after checking the GUI/CLI never send strings
  (they send real JSON booleans today). Do not accept more.

### K5. Local time in backups
* `gymbuddy-YYYYmmdd-HHMMSS.db`, `gymbuddy-daily-YYYYMMDD.db` and `/admin/backups[].modified` use the machine's LOCAL clock (Python `datetime.now()`);
  all API timestamps and log files are UTC. The daily file therefore rolls over at local midnight.
* Port: keep local time for these names (the CLI and GUI show them; a Jetson set to UTC simply shows UTC).

### K6. Slow first registration (observed once, cause not proven)
* During one probe run the very first `POST /api/auth/register` on a fresh server did not answer within 10 s (later runs: well under 1 s).
  Suspected cause: the registration policy asks for the public address on the request path (`registration_state` -> `public_url()` -> Tailscale
  detection via `tailscale status` subprocess on Windows, cached afterwards). Not reproduced; the suite uses a 60 s client timeout.
* Port: never run external programs on a request path; refresh address detection in the background.

### K7. Media upload validation order
* `PUT /api/media/{mid}` with no `kind` query parameter -> 422 (FastAPI required parameter) before the `purpose` privacy check
  (403 `media_is_local_only`). With `kind` present and no/other `purpose` -> 403.
* Impact: none (the app always sends both). Port: either order is acceptable; the suite always sends `kind`.

### K8. Account deletion races (SPEC 6b)
* A request of the same account that passed its token check just BEFORE the deletion committed (a sync, a media or vault upload) can still
  write its rows/file a moment AFTER it: orphan rows under a user id that no longer exists (no login can ever read them again). The phone
  sends nothing else while its delete screen is busy, so this needs a second phone of the same account syncing at that very second.
* A daily backup that is being written at the very moment of a deletion may still hold the account's rows; it is not cleaned until the next
  deletion and ages out after 7 days. Manual backups started at that moment: the same, and they are never pruned.
* Port: re-check that the user row still exists inside the write transaction of every write route, and take the backup job's lock during
  the backup clean-up. Both are improvements, not required for conformance.

---

## Things checked and found CORRECT (no issue)
Admin lockout for every spelling and proxy header; 431/413/400 limits; LWW with idempotent re-send; late old edits reach other phones
(`server_modified`); tombstones; user isolation; min_build 426 incl. the User-Agent mapping; vault seq never reused after purge; chunked
vault upload offsets; recovery lock ladder start (5 wrong -> locked) and owner unlock; GS1 UPC-A/EAN-13 lookups; one-time invite under 6 parallel
registrations; constant pairing failures; level matrix of the 35 older gated /control routes x 3 levels (users/{uid}/delete: test_16); remote-off default; https-only tunnel rules;
failed-auth brake; audit rows without secrets; diagnostics re-redaction incl. the server's own LAN address and admin token; label jobs fail fast
and harmlessly without the engine and never log barcodes; tunnel address never logged; schema of a fresh DB identical to `SCHEMA.sql`;
stored password/token hash formats.
