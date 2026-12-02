"""ADDENDUM C1 (P1.1-P1.5) tests: database access layer, operators, pairing, devices, /control API, audit, CLI.
Temp data dir only (GYMBUDDY_DATA / GYMBUDDY_DB); the one real server it starts listens on spare port 8030 and is
stopped by its own process handle. Never port 8000, never server/data, never the owner's running server.
Run: server\\.venv\\Scripts\\python.exe server\\tests\\test_control_layer.py"""
import hashlib
import json
import os
import re
import sqlite3
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from datetime import datetime, timedelta, timezone
from pathlib import Path

TMP = Path(tempfile.mkdtemp(prefix="gbctl_"))
os.environ["GYMBUDDY_DATA"] = str(TMP)
os.environ["GYMBUDDY_DB"] = str(TMP / "t.db")
os.environ["GYMBUDDY_PORT"] = "8030"
SERVER = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SERVER))

from fastapi.testclient import TestClient  # noqa: E402
import main  # noqa: E402
import control  # noqa: E402
import db as DB  # noqa: E402

TOK = (TMP / "admin_token").read_text().strip()
H = {"X-Admin-Token": TOK}
local = TestClient(main.app, client=("127.0.0.1", 5000))
fails = []
n_checks = 0


def check(name, cond):
    global n_checks
    n_checks += 1
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)


def all_paths(routes):
    for rt in routes:
        inner = getattr(rt, "original_router", None)
        if inner is not None:
            yield from all_paths(inner.routes)
        elif getattr(rt, "path", None):
            yield rt.path


CONTROL_PATHS = sorted({p for p in all_paths(main.app.routes) if p.startswith("/control")})


def lan(ip="192.168.1.50"):
    return TestClient(main.app, client=(ip, 4321))


def tunnel_headers(ip="203.0.113.9", proto="https", extra=None):
    h = {"X-Forwarded-For": ip}
    if proto:
        h["X-Forwarded-Proto"] = proto
    h.update(extra or {})
    return h


def admin(method, path, **kw):
    return getattr(local, method)(path, headers=H, **kw)


def raw_db():
    c = sqlite3.connect(TMP / "t.db")
    c.row_factory = sqlite3.Row
    return c


def bearer(tok):
    return {"Authorization": "Bearer " + tok}


PW = "correct horse battery"
SECRETS = [PW]  # every secret ever handed out: none may appear in audit, logs, events or errors.json

# ===================================================================== P1.1 db layer
print("== P1.1 database access layer")
offenders = []
for p in SERVER.rglob("*.py"):
    parts = set(p.relative_to(SERVER).parts)
    if parts & {"tests", ".venv", "__pycache__", "data", "data_assets"}:
        continue
    src = p.read_text(encoding="utf-8", errors="replace")
    if re.search(r"^\s*(import\s+sqlite3|from\s+sqlite3\s+import)", src, re.M) and p.name != "db.py":
        offenders.append(p.name)
check("only db.py imports sqlite3 (allow-list)", offenders == [])
check("positive control: the scan does find sqlite3 in db.py",
      bool(re.search(r"^\s*import\s+sqlite3", (SERVER / "db.py").read_text(encoding="utf-8"), re.M)))
check("no other module opens a database file", not any(
    re.search(r"sqlite3\.connect", p.read_text(encoding="utf-8", errors="replace"))
    for p in SERVER.glob("*.py") if p.name != "db.py"))
d1 = TMP / "layer.db"
c = DB.connect(d1)
c.execute("CREATE TABLE t(a INTEGER, b TEXT)")
with c:
    c.execute("INSERT INTO t VALUES(1,'x')")
check("connect: row factory by name and index", c.execute("SELECT a,b FROM t").fetchone()["b"] == "x"
      and c.execute("SELECT a,b FROM t").fetchone()[0] == 1)
try:
    with DB.transaction(c):
        c.execute("INSERT INTO t VALUES(2,'y')")
        raise RuntimeError("boom")
except RuntimeError:
    pass
check("transaction rolls back on error", c.execute("SELECT COUNT(*) FROM t").fetchone()[0] == 1)
with DB.transaction(c):
    c.execute("INSERT INTO t VALUES(3,'z')")
check("transaction commits", sqlite3.connect(d1).execute("SELECT COUNT(*) FROM t").fetchone()[0] == 2)
ac = DB.connect(d1, autocommit=True, row=False)
try:
    with DB.transaction(ac, immediate=True):
        ac.execute("INSERT INTO t VALUES(4,'q')")
        raise RuntimeError("boom")
except RuntimeError:
    pass
check("autocommit connection: explicit transaction rolls back", ac.execute("SELECT COUNT(*) FROM t").fetchone()[0] == 2)
ac.close()
ro = DB.connect(d1, read_only=True)
try:
    ro.execute("INSERT INTO t VALUES(9,'no')")
    ro_blocked = False
except DB.OperationalError:
    ro_blocked = True
check("read_only connection refuses writes", ro_blocked and ro.execute("SELECT COUNT(*) FROM t").fetchone()[0] == 2)
ro.close()
check("columns / table_exists / add_column", DB.columns(c, "t") == ["a", "b"] and DB.table_exists(c, "t")
      and not DB.table_exists(c, "nope") and DB.add_column(c, "t", "z", "TEXT") and not DB.add_column(c, "t", "z", "TEXT"))
DB.backup(d1, TMP / "layer-copy.db")
check("backup() makes a readable copy", sqlite3.connect(TMP / "layer-copy.db").execute("SELECT COUNT(*) FROM t").fetchone()[0] == 2)
c.close()
check("main.db() still returns Row connections on the configured file", main.db().execute("SELECT 1 AS x").fetchone()["x"] == 1)
check("new tables exist after init_db", {"operators", "control_pairings", "control_devices", "control_audit"} <= {
    r[0] for r in raw_db().execute("SELECT name FROM sqlite_master WHERE type='table'")})

# ===================================================================== P1.2 hashing
print("== P1.2 operator accounts")
h1, h2 = control.hash_password(PW), control.hash_password(PW)
parts = h1.split("$")
check("hash is scrypt (argon2-cffi not installed) with N>=2**15, r=8, p=1",
      control.HASH_NAME == "scrypt" and parts[0] == "scrypt" and int(parts[1]) >= 2 ** 15 and parts[2:4] == ["8", "1"])
check("unique random salt per hash", parts[4] != h2.split("$")[4] and h1 != h2 and len(bytes.fromhex(parts[4])) >= 16)
check("verify: right / wrong / malformed", control.verify_password(PW, h1) and not control.verify_password(PW + "x", h1)
      and not control.verify_password(PW, "garbage") and not control.verify_password(PW, "scrypt$16$8$1$aa$bb"))
check("constant-time compare is used", "compare_digest" in (SERVER / "control.py").read_text(encoding="utf-8"))
check("password rules: min 10, max 256, not repetitive", control.password_problem("short") is not None
      and control.password_problem("a" * 10) is not None and control.password_problem(PW) is None
      and control.password_problem("x1" * 200) is not None)
check("lockout ladder: none below 5, then 60/120/240 s, capped at an hour",
      [control.lock_seconds(n) for n in (0, 4, 5, 6, 7)] == [0, 0, 60, 120, 240] and control.lock_seconds(40) == 3600)

r = admin("post", "/admin/operators", json={"name": "Owner", "password": PW})
check("operator add from loopback + token works, name normalised, no hash in the answer",
      r.status_code == 200 and r.json()["name"] == "owner" and "pw_hash" not in r.text and "scrypt" not in r.text)
check("duplicate operator -> 400", admin("post", "/admin/operators", json={"name": "owner", "password": PW}).status_code == 400)
r = admin("post", "/admin/operators", json={"name": "bob", "password": "tooshort"})
check("short password -> 400 and the password is not echoed", r.status_code == 400 and "tooshort" not in r.text)
check("bad operator name -> 400", admin("post", "/admin/operators", json={"name": "a b", "password": PW}).status_code == 400)
body = {"name": "mallory", "password": PW}
check("operator add from a LAN address -> 403", lan().post("/admin/operators", json=body, headers=H).status_code == 403)
check("operator add through a proxy/tunnel -> 403",
      local.post("/admin/operators", json=body, headers={**H, **tunnel_headers()}).status_code == 403)
check("operator add without the admin token -> 403", local.post("/admin/operators", json=body).status_code == 403)
check("the /control route table is registered", "/control/pair" in CONTROL_PATHS and "/control/status" in CONTROL_PATHS
      and len(CONTROL_PATHS) >= 25)
check("no /control route can create an operator", not [p_ for p_ in CONTROL_PATHS if "operator" in p_])
check("operator list has no secrets", "scrypt" not in admin("get", "/admin/operators").text)
row = raw_db().execute("SELECT * FROM operators WHERE name='owner'").fetchone()
check("stored hash is the scrypt string, the password is nowhere in the database file",
      row["pw_hash"].startswith("scrypt$") and PW.encode() not in (TMP / "t.db").read_bytes())

# ===================================================================== P1.3 pairing
print("== P1.3 pairing")
T0 = datetime(2030, 1, 1, tzinfo=timezone.utc)
offset = {"s": 0}
control._clock = lambda: T0 + timedelta(seconds=offset["s"])


def new_code():
    r_ = admin("post", "/admin/control/pairing")
    assert r_.status_code == 200, r_.text
    j = r_.json()
    SECRETS.append(re.sub(r"[-]", "", j["code"]))
    return j


pj = new_code()
check("pairing code answer: 5 minutes, QR payload with addresses + code, grouped code",
      pj["expires_in_s"] == 300 and re.fullmatch(r"[A-Z2-9]{5}-[A-Z2-9]{5}", pj["code"])
      and json.loads(pj["qr_payload"])["code"] == pj["code"].replace("-", "") and json.loads(pj["qr_payload"])["addresses"]
      and json.loads(pj["qr_payload"])["v"] == 1)
check("pairing code only from loopback admin", lan().post("/admin/control/pairing", headers=H).status_code == 403
      and local.post("/admin/control/pairing", headers={**H, **tunnel_headers()}).status_code == 403)
check("pairing code stored only as a hash", pj["code"].replace("-", "").encode() not in (TMP / "t.db").read_bytes())


def pair(client, code, operator="owner", password=PW, name="Test PC", level="watch", headers=None):
    return client.post("/control/pair", json={"code": code, "operator": operator, "password": password,
                                              "device_name": name, "level": level}, headers=headers or {})


# remote control is OFF by default
check("default settings: remote OFF, LAN http allowed", admin("get", "/admin/control/settings").json()
      == {"remote_control_enabled": False, "allow_lan_http": True})
check("remote off: LAN pairing refused", pair(lan(), pj["code"]).status_code == 403)
check("remote off: tunnel pairing refused", pair(local, pj["code"], headers=tunnel_headers()).status_code == 403)
# local pairing: approved on the spot
r = pair(local, pj["code"], name="Panel", level="full")
j = r.json()
check("local pairing is approved at once and returns the token once", r.status_code == 200 and j["status"] == "approved"
      and j["level"] == "full" and j["token"].startswith("gbc_") and len(j["token"]) > 40 and "claim_secret" not in j)
SECRETS.append(j["token"])
FULL_TOK = j["token"]
r = pair(local, pj["code"], name="Panel")
check("pairing code is single use", r.status_code == 403)
ref_fail = r.json()

# constant error answer for every kind of failure
pj2 = new_code()
fail_variants = {
    "wrong code": pair(local, "AAAAA-BBBBB"),
    "used code": pair(local, pj["code"]),
    "unknown operator": pair(local, pj2["code"], operator="nobody"),
    "wrong password": pair(local, pj2["code"], password="definitely wrong pw"),
}
check("every pairing failure gives the identical answer (no user enumeration)",
      all(v.status_code == 403 and v.json() == ref_fail for v in fail_variants.values()))
check("failure body does not echo the submitted values", all("nobody" not in v.text and "wrong pw" not in v.text for v in fail_variants.values()))
check("validation error (422) does not echo the password", "hunter2hunter2" not in local.post(
    "/control/pair", json={"code": "x", "operator": "o", "password": "hunter2hunter2", "level": "bogus"}).text)

# expiry
pj3 = new_code()
offset["s"] += 299
check("code still valid at 299 s", pair(local, pj3["code"], name="Late").status_code == 200)
pj4 = new_code()
offset["s"] += 301
check("code expired after 5 minutes", pair(local, pj4["code"]).status_code == 403)

# lockout with backoff (local requests: not IP rate limited, so the operator lockout is what we test)
admin("post", "/admin/operators", json={"name": "locky", "password": PW})
lc = new_code()


def locky(pw=PW, code=None):
    return pair(local, code or lc["code"], operator="locky", password=pw, name="L")


def locky_row():
    return raw_db().execute("SELECT failed_count, locked_until FROM operators WHERE name='locky'").fetchone()


for i in range(4):
    locky("wrong password number " + str(i))
check("4 wrong passwords: counted, not locked yet", locky_row()["failed_count"] == 4 and locky_row()["locked_until"] is None)
locky("wrong password number 5")
lu = datetime.fromisoformat(locky_row()["locked_until"].replace("Z", "+00:00"))
check("5th wrong password locks for 60 s", locky_row()["failed_count"] == 5
      and abs((lu - control._now()).total_seconds() - 60) < 2)
check("correct password refused during the lock (same constant answer)", locky().status_code == 403 and locky().json() == ref_fail)
check("a bad CODE does not count against the operator", pair(local, "ZZZZZ-ZZZZZ", operator="locky", password="wrong password again").status_code == 403
      and locky_row()["failed_count"] == 5)
offset["s"] += 61
locky("wrong password number 6")
lu = datetime.fromisoformat(locky_row()["locked_until"].replace("Z", "+00:00"))
check("6th failure after the lock: backoff doubles to 120 s", abs((lu - control._now()).total_seconds() - 120) < 2)
offset["s"] += 121
ok = locky()
check("after the lock the right password works and resets the counter", ok.status_code == 200
      and locky_row()["failed_count"] == 0 and locky_row()["locked_until"] is None)
SECRETS.append(ok.json()["token"])

# every attempt costs exactly one scrypt, whatever the input (timing)
calls = []
_orig_verify = control.verify_password
control.verify_password = lambda pw, stored: (calls.append(1), _orig_verify(pw, stored))[1]
tc_ = new_code()
for label, rr_ in (("unknown operator", pair(local, tc_["code"], operator="nobody")),
                   ("bad code, real operator", pair(local, "AAAAA-BBBBB")),
                   ("wrong password", pair(local, tc_["code"], password="not the password!"))):
    pass
control.verify_password = _orig_verify
check("timing: exactly one password verification per attempt (3 attempts -> 3 verifications)", len(calls) == 3)

# disabled operator
r = admin("post", "/admin/operators/locky/disabled", json={"disabled": True})
check("operator can be disabled", r.status_code == 200 and r.json()["disabled"] is True)
dc = new_code()
check("disabled operator cannot pair", pair(local, dc["code"], operator="locky").status_code == 403)
check("devices of a disabled operator stop working at once", local.get("/control/me", headers=bearer(ok.json()["token"])).status_code == 401)
admin("post", "/admin/operators/locky/disabled", json={"disabled": False})
check("re-enabled operator's device works again", local.get("/control/me", headers=bearer(ok.json()["token"])).status_code == 200)
check("disable unknown operator -> 404", admin("post", "/admin/operators/ghost/disabled", json={"disabled": True}).status_code == 404)

# ===================================================================== remote policy
print("== remote policy (default off, https only)")
main.limiter.reset()
r = pair(local, new_code()["code"], name="W", level="watch")
WATCH_TOK = r.json()["token"]
SECRETS.append(WATCH_TOK)
check("local device token works on loopback with remote OFF", local.get("/control/me", headers=bearer(WATCH_TOK)).status_code == 200)
check("remote OFF: LAN client with a valid token -> 403", lan().get("/control/me", headers=bearer(WATCH_TOK)).status_code == 403)
check("remote OFF: tunnel+https with a valid token -> 403",
      local.get("/control/me", headers={**bearer(WATCH_TOK), **tunnel_headers()}).status_code == 403)
check("remote OFF: the 403 body is generic", lan().get("/control/me", headers=bearer(WATCH_TOK)).json()["error"] == "forbidden")
r = admin("post", "/admin/control/settings", json={"remote_control_enabled": True})
check("remote on via the admin API (loopback only)", r.json() == {"remote_control_enabled": True, "allow_lan_http": True}
      and lan().post("/admin/control/settings", json={"remote_control_enabled": False}, headers=H).status_code == 403)
check("remote ON + LAN http allowed (default): LAN works", lan().get("/control/me", headers=bearer(WATCH_TOK)).status_code == 200)
check("tunnel WITHOUT https is refused (403 https_required)",
      local.get("/control/me", headers={**bearer(WATCH_TOK), **tunnel_headers(proto=None)}).status_code == 403
      and local.get("/control/me", headers={**bearer(WATCH_TOK), **tunnel_headers(proto="http")}).json().get("error") == "https_required")
check("tunnel with X-Forwarded-Proto: https works", local.get("/control/me", headers={**bearer(WATCH_TOK), **tunnel_headers()}).status_code == 200)
check("tunnel with Cf-Visitor https only works", local.get("/control/me", headers={**bearer(WATCH_TOK), **tunnel_headers(
    proto=None, extra={"Cf-Visitor": '{"scheme":"https"}'})}).status_code == 200)
check("tunnel with Cf-Visitor http is refused", local.get("/control/me", headers={**bearer(WATCH_TOK), **tunnel_headers(
    proto=None, extra={"Cf-Visitor": '{"scheme":"http"}'})}).status_code == 403)
check("conflicting proto chain (https, http) is refused", local.get("/control/me", headers={**bearer(WATCH_TOK), **tunnel_headers(
    proto="https, http")}).status_code == 403)
admin("post", "/admin/control/settings", json={"allow_lan_http": False})
check("allow_lan_http=false: plain-http LAN refused",
      lan().get("/control/me", headers=bearer(WATCH_TOK)).status_code == 403
      and lan().get("/control/me", headers=bearer(WATCH_TOK)).json()["error"] == "https_required")
check("a peer behind a proxy is judged by the proxy's headers (uvicorn rewrites the peer address): http refused, https ok",
      lan().get("/control/me", headers={**bearer(WATCH_TOK), **tunnel_headers(proto="http")}).status_code == 403
      and lan().get("/control/me", headers={**bearer(WATCH_TOK), **tunnel_headers()}).status_code == 200)
check("allow_lan_http=false: tunnel+https and local still work",
      local.get("/control/me", headers={**bearer(WATCH_TOK), **tunnel_headers()}).status_code == 200
      and local.get("/control/me", headers=bearer(WATCH_TOK)).status_code == 200)
admin("post", "/admin/control/settings", json={"allow_lan_http": True})
check("settings persisted in settings.json", json.loads((TMP / "settings.json").read_text())["remote_control_enabled"] is True)

# ===================================================================== pending flow, approve, claim, revoke
print("== pairing from a remote client: pending, approve, claim once, revoke")
main.limiter.reset()
LAN_IP = "192.168.7.7"
r = pair(lan(LAN_IP), new_code()["code"], name="Pixel Control", level="full")
pj_ = r.json()
check("remote pairing is PENDING and returns no token", r.status_code == 200 and pj_["status"] == "pending"
      and "token" not in pj_ and pj_["claim_secret"] and pj_["device_id"])
SECRETS.append(pj_["claim_secret"])
did, csec = pj_["device_id"], pj_["claim_secret"]
check("claim while pending -> pending", lan(LAN_IP).post("/control/pair/claim", json={"device_id": did, "claim_secret": csec}).json() == {"status": "pending"})
dl = admin("get", "/admin/control/panels").json()
mine = [d for d in dl if d["id"] == did][0]
check("device list shows pending + requested level, no tokens or hashes", mine["status"] == "pending"
      and mine["requested_level"] == "full" and mine["level"] is None and "hash" not in json.dumps(dl) and "token" not in json.dumps(dl))
check("wrong claim secret -> constant 403", lan(LAN_IP).post("/control/pair/claim", json={"device_id": did, "claim_secret": "nope"}).status_code == 403
      and lan(LAN_IP).post("/control/pair/claim", json={"device_id": "0" * 16, "claim_secret": csec}).json()
      == lan(LAN_IP).post("/control/pair/claim", json={"device_id": did, "claim_secret": "nope"}).json())
check("approve by LAN address is refused (admin side only)", lan().post(f"/admin/control/panels/{did}/approve", headers=H).status_code == 403)
check("approve with a bad level -> 400", admin("post", f"/admin/control/panels/{did}/approve", json={"level": "root"}).status_code == 400)
r = admin("post", f"/admin/control/panels/{did[:6]}/approve", json={"level": "control"})
check("approve by id prefix, granted level can differ from the requested one", r.status_code == 200
      and r.json()["status"] == "approved" and r.json()["level"] == "control" and r.json()["requested_level"] == "full")
check("approving twice -> 400, unknown id -> 404", admin("post", f"/admin/control/panels/{did}/approve").status_code == 400
      and admin("post", "/admin/control/panels/ffffffffffff/approve").status_code == 404)
r = lan(LAN_IP).post("/control/pair/claim", json={"device_id": did, "claim_secret": csec})
CT = r.json().get("token", "")
SECRETS.append(CT)
check("claim after approval returns the token (once) and the level", r.status_code == 200 and r.json()["status"] == "approved"
      and r.json()["level"] == "control" and CT.startswith("gbc_"))
check("token is stored only as a SHA-256 hash", raw_db().execute("SELECT token_hash FROM control_devices WHERE id=?", (did,)).fetchone()[0]
      == hashlib.sha256(CT.encode()).hexdigest() and CT.encode() not in (TMP / "t.db").read_bytes())
check("second claim is refused (token shown once)", lan(LAN_IP).post("/control/pair/claim", json={"device_id": did, "claim_secret": csec}).status_code == 403)
check("claimed token works from the LAN", lan(LAN_IP).get("/control/me", headers=bearer(CT)).json()["level"] == "control")
r = admin("post", f"/admin/control/panels/{did}/revoke")
check("revoke answers revoked", r.status_code == 200 and r.json()["status"] == "revoked")
check("revoke takes effect IMMEDIATELY", lan(LAN_IP).get("/control/me", headers=bearer(CT)).status_code == 401)
check("claim after revoke -> 403", lan(LAN_IP).post("/control/pair/claim", json={"device_id": did, "claim_secret": csec}).status_code == 403)
r1 = lan(LAN_IP).get("/control/me", headers=bearer(CT))
check("401 answers are identical for missing / garbage / revoked tokens",
      r1.json() == lan(LAN_IP).get("/control/me").json() == lan(LAN_IP).get("/control/me", headers=bearer("garbage")).json()
      == lan(LAN_IP).get("/control/me", headers={"Authorization": "Basic abc"}).json())
check("unapproved/pending device has no way in: a guessed token is useless", lan(LAN_IP).get("/control/me", headers=bearer("gbc_" + "A" * 43)).status_code == 401)

# ===================================================================== level matrix
print("== level enforcement matrix")
main.limiter.reset()


def mk(level):
    t = pair(local, new_code()["code"], name=level + "-dev", level=level).json()["token"]
    SECRETS.append(t)
    return t


TOKENS = {"watch": mk("watch"), "control": mk("control"), "full": mk("full")}
RANK = {"watch": 1, "control": 2, "full": 3}
# (method, path, body, required level) - tunnel/start is only exercised for the refusal (it would launch cloudflared)
ROUTES = [
    ("get", "/control/me", None, "watch"), ("get", "/control/status", None, "watch"), ("get", "/control/logs?n=5", None, "watch"),
    ("get", "/control/errors", None, "watch"), ("get", "/control/errors/none", None, "watch"),
    ("get", "/control/activity", None, "watch"), ("get", "/control/stats", None, "watch"), ("get", "/control/users", None, "watch"),
    ("get", "/control/audit?n=5", None, "watch"),
    ("get", "/control/labels", None, "watch"), ("get", "/control/labels/12345670", None, "watch"),  # F1.2
    ("get", "/control/labels/12345670/image/nutrition", None, "watch"), ("get", "/control/labels/12345670/image/clean", None, "watch"),
    ("post", "/control/labels/read", {"barcode": "12345670"}, "control"),
    ("post", "/control/labels/cutout", {"barcode": "12345670"}, "control"),
    ("post", "/control/errors/ack_all", None, "control"), ("post", "/control/errors/none/ack", None, "control"),
    ("get", "/control/reports", None, "watch"), ("get", "/control/reports/abcdef123456", None, "watch"),  # D2
    ("post", "/control/reports/ack_all", None, "control"), ("post", "/control/reports/abcdef123456/ack", None, "control"),
    ("post", "/control/backup", None, "control"), ("get", "/control/backups", None, "control"),
    ("get", "/control/tunnel", None, "control"), ("post", "/control/tunnel/stop", None, "control"),
    ("get", "/control/registration", None, "control"), ("post", "/control/registration", {"mode": "open"}, "control"),
    ("get", "/control/invites", None, "control"), ("post", "/control/invites", {}, "control"),
    ("post", "/control/invites/none/revoke", None, "control"),
    ("post", "/control/users/none/disabled", {"disabled": True}, "full"),
    ("post", "/control/users/none/reset-password", {"password": "abcdef123"}, "full"),
    ("post", "/control/users/none/delete", {"confirm": "DELETE"}, "full"),
    ("get", "/control/purge/preview?user_id=none", None, "full"), ("post", "/control/purge", {"scope": "all", "confirm": False}, "full"),
    ("post", "/control/shutdown", None, "full"),
]
NOT_EXERCISED = [("post", "/control/tunnel/start", None, "control")]
bad = []
for method, path, body, need in ROUTES + NOT_EXERCISED:
    for lv, tok in TOKENS.items():
        if (method, path, body, need) in NOT_EXERCISED and RANK[lv] >= RANK[need]:
            continue
        rr = getattr(local, method)(path, headers=bearer(tok), **({"json": body} if body is not None else {}))
        allowed = RANK[lv] >= RANK[need]
        if allowed and rr.status_code in (401, 403):
            bad.append((method, path, lv, rr.status_code))
        if not allowed and not (rr.status_code == 403 and rr.json().get("error") == "level_too_low"):
            bad.append((method, path, lv, rr.status_code))
check(f"level matrix: {len(ROUTES) + len(NOT_EXERCISED)} routes x 3 levels all enforced as specified", bad == [])
if bad:
    print("   matrix failures:", bad)
check("no token -> 401 on every control route", all(
    getattr(local, m_)(p_.split("?")[0], **({"json": b_} if b_ is not None else {})).status_code == 401
    for m_, p_, b_, _ in ROUTES))
check("purge needs confirm even for FULL", local.post("/control/purge", headers=bearer(TOKENS["full"]),
                                                      json={"scope": "all", "confirm": False}).status_code == 400)
check("watch is GET only: no POST route is open to it", all(
    local.post(p_.split("?")[0], headers=bearer(TOKENS["watch"]), **({"json": b_} if b_ is not None else {})).status_code == 403
    for m_, p_, b_, n_ in ROUTES if m_ == "post"))
check("a mirrored call returns the same data as /admin", set(local.get("/control/stats", headers=bearer(TOKENS["watch"])).json())
      == set(admin("get", "/admin/stats").json()))
check("backup answer carries only a file name, not a host path", "\\" not in local.post(
    "/control/backup", headers=bearer(TOKENS["control"])).text and "/" not in local.post(
    "/control/backup", headers=bearer(TOKENS["control"])).json()["name"])
fd = [d for d in admin("get", "/admin/control/panels").json() if d["name"] == "full-dev"][0]["id"]
admin("post", f"/admin/control/panels/{fd}/revoke")
check("revoked FULL device is refused at once", local.get("/control/me", headers=bearer(TOKENS["full"])).status_code == 401)

# ===================================================================== rate limits
print("== rate limits")
main.limiter.reset()
IP1 = "10.1.1.1"
codes = [lan(IP1).get("/control/me", headers=bearer("bad" + str(i))).status_code for i in range(21)]
check("20 failed authentications per address, then 429", codes[:20] == [401] * 20 and codes[20] == 429)
rr = lan(IP1).get("/control/me", headers=bearer(TOKENS["watch"]))
check("the blocked address stays blocked (even with a good token) and answers Retry-After", rr.status_code == 429 and "retry-after" in rr.headers)
check("a different address is not affected", lan("10.1.1.2").get("/control/me", headers=bearer(TOKENS["watch"])).status_code == 200)
main.limiter.reset()
codes = [pair(lan("10.2.2.2"), "AAAAA-BBBBB").status_code for _ in range(11)]
check("pairing attempts are strict: 10 per address, then 429", codes[:10] == [403] * 10 and codes[10] == 429)
main.limiter.reset()
codes = [lan("10.3.3.3").get("/control/me", headers=bearer(TOKENS["watch"])).status_code for _ in range(121)]
check("per-device limit: 120 per minute, then 429", codes[:120] == [200] * 120 and codes[120] == 429)
main.limiter.reset()
tc = TOKENS["control"]
ok_n = 0
got_429 = False
for i in range(130):
    for tk in (TOKENS["watch"], tc):
        s_ = lan("10.4.4.4").get("/control/me", headers=bearer(tk)).status_code
        ok_n += s_ == 200
        got_429 = got_429 or s_ == 429
check("per-address limit: 240 per minute across devices", got_429 and ok_n <= 240)
main.limiter.reset()
codes = [main.limiter.hit(("probe",), 1, 60) for _ in range(2)]
check("limiter.check() peeks without recording", main.limiter.check(("fresh",), 1, 60) == 0 and main.limiter.check(("fresh",), 1, 60) == 0)
mon = [lan("10.5.5.5").get("/control/me", headers=bearer(TOKENS["watch"])).status_code for _ in range(3)]
check("local processes are not address-rate-limited", all(local.get("/control/status", headers=bearer(TOKENS["watch"])).status_code == 200 for _ in range(3)) and mon == [200] * 3)
r = local.post("/control/pair", content=b"x" * 70000, headers={"content-type": "application/json"})
check("request size cap: 70 KB body to /control -> 413", r.status_code == 413)
main.limiter.reset()
for i in range(60):
    pair(lan(f"10.9.{i // 250}.{i % 250 + 1}"), "AAAAA-BBBBB")
check("global brake: 60 bad pairing codes in an hour from anywhere block remote pairing (429)",
      pair(lan("10.99.0.1"), "AAAAA-BBBBB").status_code == 429)
bc = new_code()
check("the global brake never blocks pairing at this PC", pair(local, bc["code"], name="After brake").status_code == 200)
main.limiter.reset()

# ===================================================================== audit
print("== audit")
rows = raw_db().execute("SELECT * FROM control_audit ORDER BY id").fetchall()
check("audit rows exist for control calls, including refusals", len(rows) > 100 and any(r_["status"] == 401 for r_ in rows)
      and any(r_["status"] == 403 for r_ in rows) and any(r_["status"] == 200 for r_ in rows) and any(r_["status"] == 429 for r_ in rows))
check("audit columns: ts, device, operator, method, route, status, client_kind", set(rows[0].keys())
      == {"id", "ts", "device_id", "operator_id", "method", "route", "status", "client_kind"})
check("audit stores the route TEMPLATE, never ids or queries", any(r_["route"] == "/control/users/{uid}/disabled" for r_ in rows)
      and not any("none" in r_["route"] or "?" in r_["route"] for r_ in rows))
check("audit client_kind covers local / lan / tunnel", {"local", "lan", "tunnel"} <= {r_["client_kind"] for r_ in rows})
check("authenticated rows carry device and operator", any(r_["device_id"] and r_["operator_id"] for r_ in rows))
a = local.get("/control/audit?n=10", headers=bearer(TOKENS["watch"])).json()["audit"]
check("GET /control/audit (WATCH): newest first, names resolved, n capped",
      len(a) == 10 and a[0]["id"] > a[-1]["id"] and "device" in a[0] and local.get(
          "/control/audit?n=99999", headers=bearer(TOKENS["watch"])).json()["audit"].__len__() <= control.AUDIT_MAX_N)
check("/admin/control/audit works for the CLI", admin("get", "/admin/control/audit?n=3").json()["audit"].__len__() == 3)
main.admin.logbook.flush()
dump = json.dumps([dict(r_) for r_ in raw_db().execute("SELECT * FROM control_audit")])
dump += "\n".join(main.admin.ring.lines)
dump += json.dumps(main.admin.logbook.query(5000, None, None, 0, None)[0])
for f_ in (TMP / "logs").glob("*") if (TMP / "logs").is_dir() else []:
    dump += f_.read_text(encoding="utf-8", errors="replace")
dump += (TMP / "settings.json").read_text()
leaks = [s_[:6] + "..." for s_ in SECRETS if s_ and s_ in dump]
check("no password, token, claim secret or pairing code in audit rows, log ring, events, JSONL or settings", leaks == [])
PLANT = "gbc_PLANTED" + "x" * 30


def find_leaks(secrets_, text):
    return [s_ for s_ in secrets_ if s_ and s_ in text]


check("positive control: the leak scan finds a planted token", find_leaks(SECRETS + [PLANT], dump + PLANT) == [PLANT])
check("control answers are never cached (Cache-Control: no-store), also refusals",
      local.get("/control/me", headers=bearer(TOKENS["watch"])).headers.get("cache-control") == "no-store"
      and local.get("/control/me").headers.get("cache-control") == "no-store")
check("operator hash (scrypt$) in no log or audit", "scrypt$" not in dump)

# ===================================================================== /admin unchanged
print("== /admin unchanged")
check("admin: loopback + token works", admin("get", "/admin/status").status_code == 200)
check("admin: LAN + good token -> 403", lan().get("/admin/status", headers=H).status_code == 403)
check("admin: loopback without token -> 403", local.get("/admin/status").status_code == 403)
check("admin: proxy header -> 403", local.get("/admin/status", headers={**H, "X-Forwarded-For": "1.2.3.4"}).status_code == 403)
check("a device token is NOT an admin token", local.get("/admin/status", headers=bearer(TOKENS["watch"])).status_code == 403
      and local.get("/admin/status", headers={"X-Admin-Token": TOKENS["watch"]}).status_code == 403)
check("admin token is not a control token", local.get("/control/me", headers=bearer(TOK)).status_code == 401)
check("control routes never mirror /admin, vault, media or files",
      not [p_ for p_ in CONTROL_PATHS if re.search(r"vault|media|/admin|download|file|data|recovery", p_)])
def _covered(tpl):
    rx = re.compile("^" + re.sub(r"\{[^}]+\}", "[^/]+", tpl) + "$")
    return any(rx.match(p_.split("?")[0]) for _, p_, _, _ in ROUTES + NOT_EXERCISED)


check("every /control route except pair/claim is in the level matrix",
      [t_ for t_ in CONTROL_PATHS if t_ not in ("/control/pair", "/control/pair/claim") and not _covered(t_)] == [])
check("admin guard code is unchanged", "def denied(host: str, header_names, token" in (SERVER / "admin.py").read_text(encoding="utf-8"))

# ===================================================================== real server + CLI on 8030
print("== CLI against a real server on port 8030")
smoke = Path(tempfile.mkdtemp(prefix="gbctl_s_"))
env = dict(os.environ, GYMBUDDY_DATA=str(smoke), GYMBUDDY_DB=str(smoke / "s.db"), GYMBUDDY_PORT="8030", GYMBUDDY_BACKUP_DELAY="100000")
PY = str(SERVER / ".venv" / "Scripts" / "python.exe") if (SERVER / ".venv" / "Scripts" / "python.exe").is_file() else sys.executable
base = "http://127.0.0.1:8030"


def cli(*a, inp=None):
    p = subprocess.run([PY, str(SERVER / "gymbuddy_cli.py"), *a], env=env, capture_output=True, text=True, timeout=90, input=inp)
    return p.returncode, (p.stdout + p.stderr)


def call(method, path, body=None, headers=None):
    req = urllib.request.Request(base + path, data=json.dumps(body).encode() if body is not None else None, method=method,
                                 headers={"Content-Type": "application/json", **(headers or {})})
    try:
        with urllib.request.urlopen(req, timeout=15) as rr:
            return rr.status, json.loads(rr.read() or b"{}")
    except urllib.error.HTTPError as ex:
        try:
            return ex.code, json.loads(ex.read() or b"{}")
        except ValueError:
            return ex.code, {}


logf = smoke / "server.log"
cli_pw = "cli password number one"
secrets_live = [cli_pw]
with open(logf, "wb") as lf:
    proc = subprocess.Popen([PY, "-m", "uvicorn", "main:app", "--host", "127.0.0.1", "--port", "8030", "--log-level", "info"],
                            cwd=str(SERVER), env=env, stdout=lf, stderr=lf)
    try:
        for _ in range(160):
            try:
                urllib.request.urlopen(base + "/api/health", timeout=1)
                break
            except Exception:
                time.sleep(0.25)
        rc, out = cli("operator", "add", "alice", "--password-stdin", inp=cli_pw + "\n")
        check("cli: operator add (password from stdin, never echoed)", rc == 0 and "alice" in out and cli_pw not in out)
        rc, out = cli("operator", "add", "alice", "--password-stdin", inp=cli_pw + "\n")
        check("cli: duplicate operator -> exit 1 with the reason", rc == 1 and "already exists" in out)
        rc, out = cli("operator", "add", "carol", "--password-stdin", inp="short\n")
        check("cli: short password refused", rc == 1 and "at least 10" in out and "short" not in out.replace("at least", ""))
        rc, out = cli("operator", "list")
        check("cli: operator list", rc == 0 and "alice" in out and "scrypt" not in out)
        rc, out = cli("remote", "status")
        check("cli: remote status shows OFF by default", rc == 0 and "OFF" in out and "LAN" in out.upper())
        rc, out = cli("devices", "pair", "--qr")
        m_ = re.search(r"([A-Z2-9]{5}-[A-Z2-9]{5})", out)
        check("cli: devices pair prints a code, expiry and saves a QR image", rc == 0 and m_ and "5 minutes" in out
              and (smoke / "pairing-qr.png").is_file())
        code1 = m_.group(1) if m_ else "AAAAA-BBBBB"
        secrets_live.append(code1.replace("-", ""))
        s_, j_ = call("POST", "/control/pair", {"code": code1, "operator": "alice", "password": cli_pw, "device_name": "Local Panel", "level": "full"})
        check("live: loopback pairing approves on the spot", s_ == 200 and j_.get("status") == "approved" and j_["token"].startswith("gbc_"))
        tok_local = j_.get("token", "")
        secrets_live.append(tok_local)
        s_, j_ = call("GET", "/control/me", headers=bearer(tok_local))
        check("live: device token works over real HTTP", s_ == 200 and j_["level"] == "full" and j_["operator"] == "alice")
        # remote path through "proxy" headers, remote on
        s_, j_ = call("POST", "/control/pair", {"code": "AAAAA-BBBBB", "operator": "alice", "password": cli_pw}, tunnel_headers())
        check("live: remote control is OFF by default (tunnel request -> 403)", s_ == 403)
        rc, out = cli("remote", "on")
        check("cli: remote on", rc == 0 and "ON" in out)
        rc, out = cli("remote", "status")
        check("cli: remote status shows ON", "remote control: ON" in out.lower().replace("  ", " ") or "ON" in out)
        rc, out = cli("devices", "pair")
        code2 = re.search(r"([A-Z2-9]{5}-[A-Z2-9]{5})", out).group(1)
        secrets_live.append(code2.replace("-", ""))
        s_, j_ = call("POST", "/control/pair", {"code": code2, "operator": "alice", "password": cli_pw, "device_name": "Phone", "level": "watch"}, tunnel_headers())
        check("live: tunnel pairing is pending", s_ == 200 and j_.get("status") == "pending")
        dev, cs = j_.get("device_id", ""), j_.get("claim_secret", "")
        secrets_live.append(cs)
        rc, out = cli("devices", "list")
        check("cli: devices list shows the pending phone and the approved panel", rc == 0 and "Phone" in out and "pending" in out
              and "Local Panel" in out and "approved" in out)
        rc, out = cli("devices", "approve", dev[:6], "--level", "control")
        check("cli: devices approve <id> --level control", rc == 0 and "control" in out)
        s_, j_ = call("POST", "/control/pair/claim", {"device_id": dev, "claim_secret": cs}, tunnel_headers())
        tok_remote = j_.get("token", "")
        secrets_live.append(tok_remote)
        check("live: claim returns the token once", s_ == 200 and tok_remote.startswith("gbc_") and j_["level"] == "control")
        s_, j_ = call("GET", "/control/stats", headers={**bearer(tok_remote), **tunnel_headers()})
        check("live: remote device reads stats through https headers", s_ == 200 and "pid" in j_)
        s_, j_ = call("POST", "/control/shutdown", headers={**bearer(tok_remote), **tunnel_headers()})
        check("live: CONTROL level cannot shut the server down", s_ == 403 and j_.get("error") == "level_too_low")
        s_, j_ = call("GET", "/control/me", headers={**bearer(tok_remote), **tunnel_headers(proto="http")})
        check("live: remote over plain http is refused", s_ == 403)
        s_, _ = call("GET", "/admin/status", headers={**H, **tunnel_headers()})
        check("live: /admin through the tunnel is refused", s_ == 403)
        s_, _ = call("GET", "/admin/status", headers={"X-Admin-Token": (smoke / "admin_token").read_text().strip()})
        check("live: /admin on loopback with its token still works", s_ == 200)
        rc, out = cli("devices", "revoke", dev)
        check("cli: devices revoke", rc == 0 and "revoked" in out)
        s_, _ = call("GET", "/control/me", headers={**bearer(tok_remote), **tunnel_headers()})
        check("live: revoked device refused immediately", s_ == 401)
        rc, out = cli("audit", "-n", "40")
        check("cli: audit prints rows (device, operator, route, status), no secrets", rc == 0 and "/control/shutdown" in out and "403" in out and "/control/stats" not in out and "alice" in out
              and not any(s_ in out for s_ in secrets_live if s_))
        rc, out = cli("remote", "off")
        s_, _ = call("GET", "/control/me", headers={**bearer(tok_remote), **tunnel_headers()})
        check("cli: remote off -> tunnel requests refused again", rc == 0 and "OFF" in out and s_ == 403)
        rc, out = cli("remote", "lan-http", "off")
        rc2, out2 = cli("remote", "status")
        check("cli: remote lan-http off is shown in status", rc == 0 and "LAN" in out2.upper() and "off" in out2.lower())
        time.sleep(0.6)
    finally:
        proc.terminate()  # our own child, by handle (never by image name)
        try:
            proc.wait(timeout=10)
        except Exception:
            proc.kill()
live_log = logf.read_text(errors="replace")
check("live: server log holds none of the passwords, tokens, claim secrets or pairing codes",
      not any(s_ in live_log for s_ in secrets_live if s_))
live_files = [p for p in smoke.rglob("*") if p.is_file() and p.name not in ("admin_token",) and p.suffix != ".png"]
check("live: no password or token in any file of the data folder (only hashes)",
      not any(s_.encode() in p.read_bytes() for p in live_files for s_ in secrets_live if s_ and not re.fullmatch(r"[A-Z2-9]{10}", s_)))

print(f"\n{n_checks - len(fails)}/{n_checks} checks passed")
print("FAILED: " + (", ".join(fails) if fails else "none"))
sys.exit(1 if fails else 0)
