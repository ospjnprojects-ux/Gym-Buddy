# GymBuddy server conformance suite

Black-box tests that any GymBuddy server implementation (the Python reference today, the Rust port later) must pass.
They talk plain HTTP to a server started on a SPARE port with an EMPTY THROWAWAY data folder. They never touch the
owner's live server (port 8000) or `server\data`.

What is covered and what is not: `docs/api/CONFORMANCE.md`. The contract: `docs/api/SPEC.md`.

## Run (Windows, from the GymBuddy folder)

```powershell
.\scripts\run-conformance.ps1                      # temp copy of the Python server on port 18000, all tests
.\scripts\run-conformance.ps1 -Filter vault        # only tests whose name contains "vault"
.\scripts\run-conformance.ps1 -Port 18100          # another spare port
.\scripts\run-conformance.ps1 -ServerCmd "C:\path\gymbuddy-server.exe"   # any other implementation
.\scripts\run-conformance.ps1 -KeepTemp            # keep the temp data folder for inspection
```
or directly: `server\.venv\Scripts\python.exe tests\conformance\run.py [-k text] [-x] [--list] [test_04_sync.py ...]`.
With pytest installed: `python -m pytest tests/conformance -q` (same tests; `conftest.py` provides the `ctx` fixture).
Needs only Python 3.10+ and `httpx` (both are in `server\.venv`). One server process, ~60 MB RAM, about 75-90 s.

## How the server under test is started (`harness.py`)

1. **Default**: copies `server\*.py` + `server\data_assets` to a temp folder and runs
   `server\.venv\Scripts\python.exe -m uvicorn main:app --host 127.0.0.1 --port <port>` there.
2. **`GYMBUDDY_SERVER_CMD`** (what `-ServerCmd` sets): any command line; `{port}` and `{data}` are replaced.
3. **Attach**: `GYMBUDDY_BASE_URL` + `GYMBUDDY_TEST_DATA` = a server someone else started on a throwaway folder prepared with
   `python tests\conformance\harness.py prepare <folder>`. The suite does not stop it. Port 8000 is always refused.

In cases 1 and 2 the harness prepares the data folder (`version.json` with min_build 40 and a history, a fake APK, `settings.json`
with a label engine path that does NOT exist so label jobs fail fast) and sets these environment variables for the server:

| variable | value | why |
|---|---|---|
| `GYMBUDDY_DATA`, `GYMBUDDY_DB` | temp folder, `<temp>/gymbuddy.db` | isolation |
| `GYMBUDDY_PORT` | 18000 (or `GYMBUDDY_TEST_PORT`) | spare port |
| `GYMBUDDY_BACKUP_DELAY` | 2 | the daily backup appears during the run |
| `GYMBUDDY_HOST_IP` | 192.0.2.10 | a fixed, fake LAN address the tests can look for |
| `GYMBUDDY_CLOUDFLARED` | `fixtures/fake_cloudflared.py` (or `GYMBUDDY_TEST_FAKE_CLOUDFLARED`) | tunnel tests never open a real tunnel |

The port must be free: if anything answers there, the run stops instead of attaching to it. At the end the harness calls
`POST /admin/shutdown`, waits, kills only its own child process if needed, and deletes the temp folder.

## Admin / bootstrap mechanism

* **Admin**: the server creates `<data>/admin_token` at first start; the harness reads it and sends `X-Admin-Token` from 127.0.0.1.
* **First user**: the session registers an `owner...` user from loopback (the first account is always allowed) and sets the
  registration mode explicitly to `open` (`POST /admin/registration`). Tests that change the mode or the remote-control switch restore them.
* **Control devices**: test_12 creates an operator through `/admin/operators` and pairs WATCH/CONTROL/FULL devices from loopback
  (local pairing is approved at once).
* **Callers**: local (127.0.0.1), LAN phone (source address 127.0.0.2, env `GYMBUDDY_LAN_SOURCE`), tunnel (loopback + `X-Forwarded-For`
  + `X-Forwarded-Proto: https`). An implementation must treat ONLY 127.0.0.1 and ::1 as loopback for this to work (that is also the spec).
* All passwords/tokens in the tests are obviously fake values; nothing real is used.

## Writing tests
Every test is `def test_xxx(ctx)`; use `ctx.local`, `ctx.lan` (httpx clients), `ctx.tunnel()` (headers), `ctx.new_user()`,
`ctx.admin(method, path, ...)`, `ctx.data` (the server's data folder, read-only use), `ctx.wait(fn)`. Keep tests independent:
fresh users per test, restore any global setting in `finally`.

## Files
`harness.py` (start/stop), `common.py` (ctx), `conftest.py` (pytest), `run.py` (runner without pytest), `test_01..15_*.py`,
`fixtures/fake_cloudflared.py`, `tools/make_openapi.py` (regenerates `docs/api/openapi.json` from the Python app).
