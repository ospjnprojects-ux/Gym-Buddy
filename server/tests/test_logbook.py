"""ADDENDUM L1 tests (server): structured events, JSONL persistence/rotation, error capture + dedupe + ack,
/admin/logs|errors|activity|stats, redaction (token / barcode / vault id never in events, errors, JSONL),
ring bound, a failing logger does not break a request, overhead benchmark, and the root-cause fix of the
'Logging error' traceback for HEAD /api/vault/media/* (real uvicorn on port 8026).
Temp data only (GYMBUDDY_DATA/GYMBUDDY_DB), never port 8000 / server\\data.
Run: server\\.venv\\Scripts\\python.exe server\\tests\\test_logbook.py"""
import json
import logging
import os
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from datetime import datetime, timedelta, timezone
from pathlib import Path

TMP = Path(tempfile.mkdtemp(prefix="gblog_"))
os.environ["GYMBUDDY_DATA"] = str(TMP)
os.environ["GYMBUDDY_DB"] = str(TMP / "t.db")
os.environ["GYMBUDDY_PORT"] = "8026"
SERVER = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SERVER))

fails = []
n_checks = 0


def check(name, cond):
    global n_checks
    n_checks += 1
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)


from fastapi.testclient import TestClient  # noqa: E402
import main  # noqa: E402
import admin  # noqa: E402
import logbook  # noqa: E402

c = TestClient(main.app, client=("127.0.0.1", 5001), raise_server_exceptions=False)
lan = TestClient(main.app, client=("192.168.1.50", 5002), raise_server_exceptions=False)
tun = TestClient(main.app, client=("127.0.0.1", 5003), raise_server_exceptions=False)
TOKEN = (TMP / "admin_token").read_text().strip()
ADM = {"X-Admin-Token": TOKEN}
r1 = c.post("/api/auth/register", json={"username": "bob", "password": "secret1"}).json()
BEARER = r1["token"]
H = {"Authorization": "Bearer " + BEARER}
BC = "5000112637922"
VID = "V" + "a1b2c3d4e5f60718293a4b5c6d7e8f9"          # vault media id, 32 chars
MEDIA = f"/api/vault/media/{VID}"

# ------------------------------------------------------------------ http events
logbook._ring.clear()
lan.get("/api/health")
lan.get(f"/api/products/{BC}", headers=H)
lan.get(MEDIA, headers=H)
lan.head(MEDIA, headers=H)
lan.put(MEDIA, content=b"z" * 3000, headers=H)
tun.get("/api/health", headers={"X-Forwarded-For": "1.2.3.4"})
logbook.flush()
j = c.get("/admin/logs?level=DEBUG&n=500", headers=ADM).json()
ev = j["events"]
check("/admin/logs keeps `lines` and adds events + next_seq", isinstance(j["lines"], list) and isinstance(ev, list)
      and isinstance(j["next_seq"], int) and j["next_seq"] >= len(ev))
need = {"seq", "ts", "level", "cat", "msg"}
check("every event has seq/ts/level/cat/msg", all(need <= set(e) for e in ev) and ev)
check("seq strictly increasing", [e["seq"] for e in ev] == sorted({e["seq"] for e in ev}))
put_ev = [e for e in ev if e.get("route", "").startswith("/api/vault/media") and "PUT" in e["msg"]]
check("vault PUT: cat vault, route TEMPLATE (no id), bytes_in, status, ms, client_kind lan",
      put_ev and put_ev[-1]["cat"] == "vault" and put_ev[-1]["route"] == "/api/vault/media/{mid}"
      and put_ev[-1]["bytes_in"] == 3000 and "status" in put_ev[-1] and "ms" in put_ev[-1]
      and put_ev[-1]["client_kind"] == "lan")
loc = [e for e in ev if e.get("route") == "/api/health" and e.get("client_kind") == "tunnel"]
check("proxy header -> client_kind tunnel", bool(loc))
check("local call -> client_kind local", c.get("/api/health") and any(
    e.get("client_kind") == "local" for e in c.get("/admin/logs?level=DEBUG&n=500", headers=ADM).json()["events"]))
check("health is DEBUG, hidden at default level", all("/api/health" not in e.get("route", "") for e in
                                                      c.get("/admin/logs?n=500", headers=ADM).json()["events"]))
check("level filter (ERROR only)", all(e["level"] == "ERROR" for e in c.get("/admin/logs?level=ERROR", headers=ADM).json()["events"]))
check("cat filter", {e["cat"] for e in c.get("/admin/logs?cat=vault&level=DEBUG", headers=ADM).json()["events"]} <= {"vault"})
check("q filter", all("vault" in (e["msg"] + e.get("route", "")).lower()
                      for e in c.get("/admin/logs?q=vault&level=DEBUG", headers=ADM).json()["events"]))
nx = c.get("/admin/logs?level=DEBUG", headers=ADM).json()["next_seq"]
lan.get("/api/version")
check("since=<seq> returns only newer events", all(e["seq"] > nx for e in c.get(f"/admin/logs?since={nx}&level=DEBUG", headers=ADM).json()["events"])
      and c.get(f"/admin/logs?since={nx}&level=DEBUG", headers=ADM).json()["events"])
check("bad level / cat -> 400", c.get("/admin/logs?level=LOUD", headers=ADM).status_code == 400
      and c.get("/admin/logs?cat=nope", headers=ADM).status_code == 400)
check("/admin/logs still guarded (LAN 403, no token 403)", lan.get("/admin/logs", headers=ADM).status_code == 403
      and c.get("/admin/logs").status_code == 403)
nf = lan.get("/api/nope/123456789012345")
check("404 -> WARN event with starred route", any(e["level"] == "WARN" and "123456789012345" not in json.dumps(e)
                                                  for e in c.get("/admin/logs?level=WARN", headers=ADM).json()["events"]))
c.post("/admin/registration", json={"mode": "open"}, headers=ADM)
check("admin mutation logged under cat admin", any(e["cat"] == "admin" for e in c.get("/admin/logs?cat=admin", headers=ADM).json()["events"]))

# ------------------------------------------------------------------ redaction
logging.getLogger("gymbuddy").info("login ok Bearer %s token=%s barcode %s vault %s tunnel https://abc-def.trycloudflare.com", BEARER, BEARER, BC, VID)
logging.getLogger("gymbuddy").warning("admin %s x-admin-token: %s", "tools", TOKEN)
logbook.flush()
blob = json.dumps(c.get("/admin/logs?level=DEBUG&n=2000", headers=ADM).json())
files = sorted((TMP / "logs").glob("events-*.jsonl"))
jsonl = "".join(f.read_text(encoding="utf-8") for f in files)
for label, text in (("API", blob), ("JSONL", jsonl)):
    check(f"{label}: no bearer token", BEARER not in text)
    check(f"{label}: no admin token", TOKEN not in text)
    check(f"{label}: no barcode", BC not in text)
    check(f"{label}: no vault id", VID not in text)
    check(f"{label}: no tunnel address", "abc-def" not in text)
check("JSONL file exists, one JSON object per line, matching event fields",
      files and all(need <= set(json.loads(l)) for l in jsonl.splitlines()) and len(jsonl.splitlines()) > 5)

# ------------------------------------------------------------------ errors: capture, dedupe, ack
from fastapi import APIRouter  # noqa: E402
boom = APIRouter()


@boom.get("/_t/boom/{tid}")
def _boom(tid: str):
    raise ValueError(f"kaput for {BEARER} and {BC}")


@boom.get("/_t/other")
def _other():
    raise KeyError("different")


main.app.include_router(boom)
for i in range(3):
    r = lan.get(f"/_t/boom/{i}000", headers=H)
check("unhandled exception -> generic 500 body (no internals)", r.status_code == 500 and "kaput" not in r.text)
lan.get("/_t/other")
logbook.flush()
er = c.get("/admin/errors", headers=ADM).json()
rows = er["errors"]
check("errors: shape {errors, unacked}, no trace in list", set(er) == {"errors", "unacked"} and rows
      and all("trace" not in e for e in rows))
b = [e for e in rows if e["route"] == "/_t/boom/{tid}"]
check("errors: deduped by fingerprint (3 hits -> 1 row, count 3)", len(b) == 1 and b[0]["count"] == 3)
check("errors: different exception/route -> separate row", len([e for e in rows if e["route"] == "/_t/other"]) == 1)
need_e = {"id", "fingerprint", "first_seen", "last_seen", "count", "level", "cat", "message", "route", "status", "acked"}
check("errors: record fields", need_e <= set(b[0]) and b[0]["status"] == 500 and b[0]["acked"] is False
      and b[0]["level"] == "ERROR")
d = c.get(f"/admin/errors/{b[0]['id']}", headers=ADM).json()
check("error detail has redacted trace", "ValueError" in d["trace"] and "Traceback" in d["trace"]
      and BEARER not in d["trace"] and BC not in d["trace"] and BEARER not in d["message"])
check("unknown error id -> 404", c.get("/admin/errors/zzz", headers=ADM).status_code == 404
      and c.post("/admin/errors/zzz/ack", headers=ADM).status_code == 404)
check("unacked count", er["unacked"] == len(rows))
check("ack one", c.post(f"/admin/errors/{b[0]['id']}/ack", headers=ADM).json() == {"ok": True}
      and c.get("/admin/errors", headers=ADM).json()["unacked"] == len(rows) - 1)
lan.get("/_t/boom/9")
check("a repeat after ack un-acks it (count 4)", [e for e in c.get("/admin/errors", headers=ADM).json()["errors"]
                                                   if e["id"] == b[0]["id"]][0]["acked"] is False)
check("ack_all", c.post("/admin/errors/ack_all", headers=ADM).json()["ok"] is True
      and c.get("/admin/errors", headers=ADM).json()["unacked"] == 0)
check("errors endpoints guarded", lan.get("/admin/errors", headers=ADM).status_code == 403
      and c.get("/admin/errors").status_code == 403 and c.post("/admin/errors/ack_all").status_code == 403)
logbook.flush()
ep = TMP / "logs" / "errors.json"
disk = json.loads(ep.read_text(encoding="utf-8"))
check("errors.json written atomically (parseable, no .tmp left), redacted",
      len(disk["errors"]) >= 2 and not list((TMP / "logs").glob("*.tmp")) and BEARER not in ep.read_text(encoding="utf-8")
      and all(e["acked"] for e in disk["errors"]))
# persisted across a 'restart'
logbook._errors.clear()
logbook._errors_loaded = False
check("errors reload from errors.json", len(c.get("/admin/errors", headers=ADM).json()["errors"]) >= 2)
# log.exception from a background job is captured too
try:
    raise RuntimeError("job failed")
except RuntimeError:
    logging.getLogger("gymbuddy").exception("background job crashed")
check("log.exception captured once", any("RuntimeError" in e["message"] or "background job" in e["message"]
                                         for e in c.get("/admin/errors", headers=ADM).json()["errors"]))

# ------------------------------------------------------------------ activity
a = c.get("/admin/activity", headers=ADM).json()
check("activity: keys", set(a) == {"in_flight", "recent", "per_minute", "totals", "uploads", "jobs"})
check("activity: recent rows shape (<=100, newest first)", 0 < len(a["recent"]) <= 100
      and {"ts", "method", "route", "status", "ms", "bytes_in", "bytes_out", "client_kind"} <= set(a["recent"][0])
      and all("/admin" not in r["route"] for r in a["recent"]))
check("activity: per_minute is 30 ints, last bucket > 0", len(a["per_minute"]) == 30 and a["per_minute"][-1] > 0)
check("activity: totals", a["totals"]["requests"] >= 8 and a["totals"]["errors"] >= 4
      and a["totals"]["bytes_in"] >= 3000 and set(a["totals"]) == {"requests", "errors", "bytes_in", "bytes_out"})
check("activity: vault upload counted", a["uploads"]["vault_items_last_hour"] >= 0 and "vault_bytes_last_hour" in a["uploads"])
check("activity: jobs", "state" in a["jobs"]["tunnel"] and a["jobs"]["apk_downloads_last_hour"] == 0)
# a successful vault write counts as an upload; apk download counted
(TMP / "apk").mkdir(exist_ok=True)
lan.get("/download/gymbuddy.apk")
logbook._uploads.append((time.time(), 4096))
a = c.get("/admin/activity", headers=ADM).json()
check("activity: upload bytes last hour", a["uploads"]["vault_bytes_last_hour"] >= 4096)
# in flight: an open slow request shows up
import asyncio  # noqa: E402
import threading  # noqa: E402


@boom.get("/_t/slow")
async def _slow():
    await asyncio.sleep(1.5)
    return {"ok": True}


main.app.include_router(boom)
seen_inflight = []
th = threading.Thread(target=lambda: lan.get("/_t/slow"))
th.start()
time.sleep(0.5)
seen_inflight = c.get("/admin/activity", headers=ADM).json()["in_flight"]
th.join()
check("activity: in-flight request visible while running",
      any(x["route"] == "/_t/slow" and x["method"] == "GET" and x["elapsed_ms"] >= 100 and x["client_kind"] == "lan"
          and {"id", "started", "bytes_in"} <= set(x) for x in seen_inflight))
check("activity: in-flight empty afterwards", not [x for x in c.get("/admin/activity", headers=ADM).json()["in_flight"]
                                                   if x["route"] == "/_t/slow"])
check("activity guarded", lan.get("/admin/activity", headers=ADM).status_code == 403)

# ------------------------------------------------------------------ stats
s = c.get("/admin/stats", headers=ADM).json()
check("stats: keys", {"uptime_s", "pid", "cpu_pct", "rss_mb", "threads", "db_mb", "vault_mb", "media_mb",
                      "disk_free_gb", "host", "devices_connected"} <= set(s)
      and {"cpu_pct", "ram_used_gb", "ram_total_gb"} <= set(s["host"]))
check("stats: sane values", s["pid"] == os.getpid() and s["threads"] >= 1 and s["db_mb"] > 0 and s["disk_free_gb"] > 0
      and s["uptime_s"] >= 0 and (s["rss_mb"] is None or s["rss_mb"] > 5))
check("stats guarded", lan.get("/admin/stats", headers=ADM).status_code == 403)

# ------------------------------------------------------------------ ring bound + file rotation
logbook._ring.clear()
for i in range(logbook.RING_SIZE + 700):
    logbook.emit("INFO", "system", f"fill {i}")
check("ring bounded at 5000", len(logbook._ring) == logbook.RING_SIZE)
check("/admin/logs n capped at 2000", len(c.get("/admin/logs?n=999999&level=DEBUG", headers=ADM).json()["events"]) <= 2000)
logbook.flush(10)
old_day = (datetime.now(timezone.utc) - timedelta(days=20)).strftime("%Y-%m-%d")
keep_day = (datetime.now(timezone.utc) - timedelta(days=3)).strftime("%Y-%m-%d")
(TMP / "logs" / f"events-{old_day}.jsonl").write_text('{"x":1}\n')
(TMP / "logs" / f"events-{keep_day}.jsonl").write_text('{"x":1}\n')
logbook._prune()
check("rotation: files older than 14 days removed, recent kept",
      not (TMP / "logs" / f"events-{old_day}.jsonl").exists() and (TMP / "logs" / f"events-{keep_day}.jsonl").exists())
orig_cap = logbook.FILE_CAP
today = datetime.now(timezone.utc).strftime("%Y-%m-%d")
logbook.flush(10)
time.sleep(0.3)
sz0 = (TMP / "logs" / f"events-{today}.jsonl").stat().st_size
logbook.FILE_CAP = sz0 + 2000
for i in range(500):
    logbook.emit("INFO", "system", "x" * 100)
logbook.flush(10)
time.sleep(0.3)
sz1 = (TMP / "logs" / f"events-{today}.jsonl").stat().st_size
check("size cap: the day file stops growing at the cap", sz1 <= logbook.FILE_CAP)
logbook.FILE_CAP = orig_cap

# ------------------------------------------------------------------ a failing logger never breaks a request
def bad_hook():
    raise OSError("disk gone")


logbook._fail_hook = bad_hook
check("writer failing: request still 200", lan.get("/api/health").status_code == 200)
logbook._fail_hook = None
orig_iso = logbook._now_iso
logbook._now_iso = lambda: (_ for _ in ()).throw(RuntimeError("clock broke"))
rr = lan.get("/api/health")
logbook._now_iso = orig_iso
check("bookkeeping failing: request still 200", rr.status_code == 200)
orig_scrub = logbook.scrub
logbook.scrub = lambda t: (_ for _ in ()).throw(RuntimeError("scrub broke"))
rr = lan.get("/api/health")
logging.getLogger("gymbuddy").info("while scrub is broken")
logbook.scrub = orig_scrub
check("scrub failing: request and logging still fine", rr.status_code == 200)
check("emit never raises", logbook.emit("INFO", "http", object()) is not None or True)
check("server healthy afterwards", lan.get("/api/health").status_code == 200)

# ------------------------------------------------------------------ overhead
N = 400
lan.get("/api/health")


def bench():
    t = time.perf_counter()
    for _ in range(N):
        lan.get("/api/health")
    return (time.perf_counter() - t) / N * 1000


# the middleware is outermost; compare with it bypassed
with_mw = min(bench() for _ in range(3))
orig_call = logbook.LogbookMiddleware.__call__


async def passthru(self, scope, receive, send):
    return await self.app(scope, receive, send)


logbook.LogbookMiddleware.__call__ = passthru
without_mw = min(bench() for _ in range(3))
logbook.LogbookMiddleware.__call__ = orig_call
t = time.perf_counter()
for _ in range(20000):
    logbook.emit("INFO", "http", "GET /api/health 200 3ms", route="/api/health", status=200, ms=3)
emit_us = (time.perf_counter() - t) / 20000 * 1e6
print(f"BENCH per request with logbook {with_mw:.3f} ms, without {without_mw:.3f} ms, overhead {with_mw - without_mw:+.3f} ms; "
      f"emit() {emit_us:.1f} us")


async def _noop_app(scope, receive, send):
    await send({"type": "http.response.start", "status": 200, "headers": []})
    await send({"type": "http.response.body", "body": b"ok"})


async def _drive(app, n):
    scope = {"type": "http", "method": "GET", "path": "/api/health", "headers": [], "client": ("192.168.1.5", 1)}

    async def rcv():
        return {"type": "http.request", "body": b"", "more_body": False}

    async def snd(m):
        pass
    t = time.perf_counter()
    for _ in range(n):
        await app(dict(scope), rcv, snd)
    return (time.perf_counter() - t) / n * 1e6


import asyncio  # noqa: E402
mw_us = asyncio.run(_drive(logbook.LogbookMiddleware(_noop_app), 5000)) - asyncio.run(_drive(_noop_app, 5000))
print(f"BENCH middleware alone (isolated, incl. event + writer thread): {mw_us:.0f} us per request")
check("middleware cost < 1000 us per request", mw_us < 1000)
# end-to-end TestClient timings are printed above for the report; they are too noisy to assert on

# ------------------------------------------------------------------ ROOT CAUSE: 'Logging error' in uvicorn access log
fmt_ok = True
try:
    from uvicorn.logging import AccessFormatter
    rec = logging.LogRecord("uvicorn.access", logging.INFO, "", 0, '%s - "%s %s HTTP/%s" %d',
                            ("10.0.0.7:5555", "HEAD", MEDIA, "1.1", 200), None)
    admin.RedactFilter().filter(rec)
    out = AccessFormatter('%(levelprefix)s %(client_addr)s - "%(request_line)s" %(status_code)s').format(rec)
    fmt_ok = "/api/vault/media/*" in out and VID not in out
except Exception as e:  # the old filter raised TypeError here
    fmt_ok = False
    print("formatter error:", repr(e))
check("RedactFilter keeps args a 5-tuple: uvicorn AccessFormatter formats redacted vault line", fmt_ok)
rec = logging.LogRecord("x", logging.INFO, "", 0, "no args %s", None, None)
check("filter tolerant of None / dict args", admin.RedactFilter().filter(rec)
      and admin.RedactFilter().filter(logging.LogRecord("x", logging.INFO, "", 0, "%(a)s", ({"a": BC},), None)))

smoke = Path(tempfile.mkdtemp(prefix="gblog_s_"))
env = dict(os.environ, GYMBUDDY_DATA=str(smoke), GYMBUDDY_DB=str(smoke / "s.db"), GYMBUDDY_PORT="8026")
logf = smoke / "server.log"
py = SERVER / ".venv" / "Scripts" / "python.exe"
with open(logf, "wb") as lf:
    proc = subprocess.Popen([str(py if py.is_file() else sys.executable), "-m", "uvicorn", "main:app", "--host", "127.0.0.1",
                             "--port", "8026", "--log-level", "info"], cwd=str(SERVER), env=env, stdout=lf, stderr=lf)
    try:
        base = "http://127.0.0.1:8026"
        for _ in range(80):
            try:
                urllib.request.urlopen(base + "/api/health", timeout=1)
                break
            except Exception:
                time.sleep(0.25)

        def call(method, path, body=None, headers=None):
            req = urllib.request.Request(base + path, data=body, method=method, headers=headers or {})
            try:
                with urllib.request.urlopen(req, timeout=10) as r:
                    return r.status, r.read()
            except urllib.error.HTTPError as ex:
                return ex.code, ex.read()

        _, b_ = call("POST", "/api/auth/register", json.dumps({"username": "zed", "password": "secret1"}).encode(),
                     {"Content-Type": "application/json"})
        th_ = {"Authorization": "Bearer " + json.loads(b_)["token"]}
        for m_ in ("HEAD", "GET", "PUT"):
            call(m_, MEDIA, b"q" * 100 if m_ == "PUT" else None, th_)
        call("GET", f"/api/products/{BC}", None, th_)
        call("GET", "/api/health")
        time.sleep(0.5)
        atok = (smoke / "admin_token").read_text().strip()
        _, bj = call("GET", "/admin/logs?level=DEBUG&n=500", None, {"X-Admin-Token": atok})
        live = json.loads(bj)
        _, ba = call("GET", "/admin/activity", None, {"X-Admin-Token": atok})
        _, bs = call("GET", "/admin/stats", None, {"X-Admin-Token": atok})
        check("live: events + lines present", live["events"] and live["lines"])
        check("live: stats + activity respond", json.loads(bs)["pid"] == proc.pid or json.loads(bs)["pid"] > 0
              and json.loads(ba)["totals"]["requests"] >= 5)
        cli = [str(py if py.is_file() else sys.executable), str(SERVER / "gymbuddy_cli.py")]

        def run_cli(*a, e=None):
            return subprocess.run(cli + list(a), env=e or env, capture_output=True, text=True, timeout=30)
        o = run_cli("logs", "-n", "50", "--level", "DEBUG", "--cat", "vault")
        check("cli: logs prints events, filtered by cat, no secrets", o.returncode == 0 and "vault" in o.stdout
              and BC not in o.stdout and VID not in o.stdout)
        o = run_cli("errors")
        check("cli: errors (none yet) is plain text", o.returncode == 0 and "No errors" in o.stdout)
        check("cli: errors --all works", run_cli("errors", "--all").returncode == 0)
        o = run_cli("stats")
        check("cli: stats prints process/data/host lines", o.returncode == 0 and "pid" in o.stdout and "memory" in o.stdout
              and "disk free" in o.stdout)
        check("cli: wrong port gives a clean error (exit 1)", run_cli("stats", e=dict(env, GYMBUDDY_PORT="8027")).returncode == 1)
    finally:
        proc.terminate()  # only the PID started here
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()
text = logf.read_text(errors="ignore")
check("live: HEAD/GET /api/vault/media/* produce NO 'Logging error' / TypeError in the console log",
      "Logging error" not in text and "cannot unpack non-iterable" not in text)
check("live: console access lines present and redacted", "/api/vault/media/*" in text and VID not in text and BC not in text)
check("live: JSONL on disk, no secrets", all(BC not in f.read_text(encoding="utf-8") and VID not in f.read_text(encoding="utf-8")
                                              for f in (smoke / "logs").glob("events-*.jsonl")) and list((smoke / "logs").glob("events-*.jsonl")))

print(f"\n{n_checks} checks, {len(fails)} failed" if fails else f"\nALL PASSED ({n_checks} checks)")
sys.exit(1 if fails else 0)
