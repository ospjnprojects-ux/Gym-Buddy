# Rust server (server-rs/): implementation notes against this contract

Status (2026-12-02): `server-rs/` implements every route of `SPEC.md` incl. account deletion (6/6b) and passes the whole
conformance suite (195/195) on Windows x86_64 (debug and release). Build, run, design and measurements:
`server-rs/README.md`; work log and conventions: `server-rs/PROGRESS.md`.

## Where the Rust server deliberately differs ([IMPL] points or fixes the SPEC allows)
* K1: `device_revoked` uses `"this phone was signed out; log in again"` as `detail` on both paths.
* K2: the vault recovery `429 locked` carries `Retry-After` when not permanent.
* K6: address/Tailscale detection never runs a program on a request path (background refresh every 30 s).
* K8-style safety: a sync whose account was deleted while it waited for the write lock answers 401 and writes nothing.
* Request headers with control characters inside a value are accepted like the Python parser (the bytes are dropped
  before parsing); hyper alone would refuse them.
* A refused or early-answered upload body is drained (max 96 MiB / 30 s) so the client sees the 413 instead of a reset.
* Recovery guesses are serialised per user with an async lock (scrypt outside the global write lock); fail counting stays
  atomic. A cut-short vault chunk is truncated back to its start offset (Python left the bytes; the resume offset
  stays consistent either way). `GET /api/vault/changes` stops reading blobs at the 8 MiB page cap.
* Error store fingerprints use `type|route|-` (there is no Python stack frame); records have the same keys.
* `/admin/stats`: `threads` is null on Windows; `host.cpu_pct` comes from `/proc/stat` on Linux (null on Windows).
* Opt-in `GYMBUDDY_SQLITE_WAL=1` (journal WAL + synchronous NORMAL). OFF by default: the SPEC's `journal_mode=delete` holds.
* Databases older than the v0.13 layout (that need a table rebuild) are refused with a clear message; start the Python
  server once on such a file (RUST_PORT_PLAN.md section 7).

## Known remaining differences (no client sends these)
* JSON bodies with `NaN`/`Infinity` literals or lone surrogate escapes: rejected (422/400) where Python's `json.loads`
  accepts them; JSON text columns Python wrote with such values read back as `[]`/`{}`.
* Timestamps: ISO week dates (`2026-W09-1`), an empty fraction (`10:00:00.Z`), a space or other character before the
  offset, offsets with fractional seconds and 10+ fraction digits are unparsable in Rust (Python 3.11 accepts them);
  an unparsable `updated_at` skips the item, as in Python.
* Values that make Python answer 500 (non-finite coordinates stored as REAL inf, UTC overflow of `0001-01-01T00:00+01:00`,
  a legacy yoga `flow` with non-list `poses`) are handled leniently in Rust (null / unparsable / no poses).
* 422 bodies list only the first validation error; `msg`/`type` texts are approximate (SPEC: [IMPL]).
* Report redaction uses fancy-regex with a backtracking budget: a crafted 32 KB input that would take Python minutes is
  stored as "(unprintable)".
* Python `float()` of > 2^64 values in exercise counts saturates in Rust; response floats use serde formatting
  (`1e16` vs `1e+16`, same value); stored JSON text columns are byte-identical to Python (`pyjson`).
