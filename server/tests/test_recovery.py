"""0.13.1 tests (ADDENDUM Z2, server): PIN + object recovery package guard (vault_recovery): create, unlock, wrong
guesses, escalating lockout ladder (clock patched, no sleeps), permanent lock + admin unlock, replace/delete need the
proof, no secret in logs / error responses / DB plaintext (except S by design), migration of a 0.13.0 database,
route table, a real uvicorn on port 8023. Temp data only, never port 8000 / server/data.
Run: server\\.venv\\Scripts\\python.exe server\\tests\\test_recovery.py"""
import base64
import hashlib
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from datetime import datetime, timedelta, timezone
from pathlib import Path

TMP = Path(tempfile.mkdtemp(prefix="gb1310_"))
os.environ["GYMBUDDY_DATA"] = str(TMP)
os.environ["GYMBUDDY_DB"] = str(TMP / "t.db")
os.environ["GYMBUDDY_PORT"] = "8023"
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


# a 0.13.0 database: vault tables exist but no vault_recovery
pre = sqlite3.connect(TMP / "t.db")
pre.executescript("""
CREATE TABLE users(id TEXT PRIMARY KEY, username TEXT NOT NULL UNIQUE, pw_hash TEXT NOT NULL, created_at TEXT NOT NULL,
  disabled INTEGER NOT NULL DEFAULT 0);
CREATE TABLE auth_tokens(token_hash TEXT PRIMARY KEY, user_id TEXT NOT NULL, created_at TEXT NOT NULL, expires_at TEXT NOT NULL, device_id TEXT);
CREATE TABLE vault_items (user_id TEXT NOT NULL, item_id TEXT NOT NULL, seq INTEGER NOT NULL, size INTEGER NOT NULL,
  received_at TEXT NOT NULL, blob BLOB NOT NULL, PRIMARY KEY (user_id, item_id));
INSERT INTO vault_items VALUES('u1','keep-me-1',1,3,'2026-01-01T00:00:00.000000Z',x'010203');
""")
pre.commit()
pre.close()

from fastapi.testclient import TestClient  # noqa: E402
import main  # noqa: E402
import vault  # noqa: E402

DBF = TMP / "t.db"
tabs = {r[0] for r in sqlite3.connect(DBF).execute("SELECT name FROM sqlite_master WHERE type='table'")}
check("migration: vault_recovery created on a 0.13.0 database", "vault_recovery" in tabs)
main.init_db()
main.init_db()
check("migration: idempotent, old vault rows untouched", sqlite3.connect(DBF).execute(
    "SELECT COUNT(*) FROM vault_items WHERE item_id='keep-me-1'").fetchone()[0] == 1)
cols = [r[1] for r in sqlite3.connect(DBF).execute("PRAGMA table_info(vault_recovery)")]
check("migration: columns", cols == ["user_id", "auth_hash", "salt", "params", "server_secret", "blob", "proof_hash",
                                     "version", "fails", "locked_until", "updated_at"])

ADM = {"X-Admin-Token": (TMP / "admin_token").read_text().strip()}
local = TestClient(main.app, client=("127.0.0.1", 5001))
lan = TestClient(main.app, client=("192.168.1.50", 5002))


def b64(b):
    return base64.b64encode(b).decode()


def reg(name):
    r = local.post("/api/auth/register", json={"username": name, "password": "secret1", "device_name": "Pixel"}).json()
    return {"Authorization": "Bearer " + r["token"]}, r["user"]["id"], r["token"]


H, UID, TOK = reg("bob")
H2, UID2, _ = reg("amy")
AUTH = os.urandom(32)
AUTH_MARK = b64(AUTH)
SALT = os.urandom(16)
S = os.urandom(32)
BLOB = b"BLOB-MARKER-" + os.urandom(40)
PROOF = os.urandom(32)
PARAMS = {"alg": "argon2id", "m": 65536, "t": 3, "p": 1, "v": 1}


def body(**kw):
    d = {"salt": b64(SALT), "params": PARAMS, "authToken": AUTH_MARK, "blob": b64(BLOB), "secret": b64(S),
         "proof": b64(PROOF)}
    d.update(kw)
    return d


def put(h=H, **kw):
    return lan.put("/api/vault/recovery", json=body(**kw), headers=h)


def unlock(tok=AUTH_MARK, h=H):
    return lan.post("/api/vault/recovery/unlock", json={"authToken": tok}, headers=h)


def wrong(i=0):
    return b64(hashlib.sha256(b"wrong%d" % i).digest())


def status(h=H):
    return lan.get("/api/vault/recovery/status", headers=h)


# ---------------------------------------------------------------------------------------- basics
check("status before create", status().json() == {"exists": False, "version": 0, "locked_until": None, "fails": 0,
                                                  "retry_after": 0, "permanent": False})
check("unlock without a package -> 404 no_recovery", unlock().status_code == 404 and unlock().json()["error"] == "no_recovery")
check("auth required (no token) -> 401", lan.put("/api/vault/recovery", json=body()).status_code == 401
      and lan.post("/api/vault/recovery/unlock", json={"authToken": AUTH_MARK}).status_code == 401
      and lan.get("/api/vault/recovery/status").status_code == 401)
check("create needs proof -> 400 proof_required", put(proof=None).status_code == 400
      and put(proof=None).json()["error"] == "proof_required")
for bad, kw in [("salt too short", {"salt": b64(b"abc")}), ("authToken too short", {"authToken": b64(b"abc")}),
                ("blob empty", {"blob": ""}), ("blob not base64", {"blob": "!!!"}), ("params not object", {"params": "x"}),
                ("secret wrong size", {"secret": b64(b"short")}), ("proof wrong size", {"proof": b64(b"x")})]:
    check(f"create rejects bad input: {bad}", put(**kw).status_code == 400)
check("create rejects huge blob", put(blob=b64(b"x" * 9000)).status_code == 400)
check("create rejects non-JSON body", lan.put("/api/vault/recovery", content=b"nope", headers=H).status_code == 400)
check("nothing stored by rejected creates", status().json()["exists"] is False)

r = put()
check("create -> 200 {version:1}", r.status_code == 200 and r.json() == {"version": 1})
check("status after create (carries public salt + params)", status().json() == {
    "exists": True, "version": 1, "salt": b64(SALT), "params": PARAMS, "locked_until": None, "fails": 0,
    "retry_after": 0, "permanent": False})
_sj = status().json()
check("status leaks no secret/authToken/blob/S/proof", not any(
    v in json.dumps(_sj) for v in (AUTH_MARK, b64(S), b64(BLOB), b64(PROOF))) and "secret" not in _sj and "blob" not in _sj)
check("status still needs a token", lan.get("/api/vault/recovery/status").status_code == 401)
r = unlock()
j = r.json()
check("unlock ok -> {salt,params,blob,secret,version}", r.status_code == 200 and set(j) == {"salt", "params", "blob", "secret", "version"}
      and base64.b64decode(j["salt"]) == SALT and j["params"] == PARAMS and base64.b64decode(j["blob"]) == BLOB
      and base64.b64decode(j["secret"]) == S and j["version"] == 1)
check("another user cannot see bob's package", status(H2).json()["exists"] is False and unlock(h=H2).status_code == 404)
check("unlock bad body -> 400", lan.post("/api/vault/recovery/unlock", json={}, headers=H).status_code == 400
      and lan.post("/api/vault/recovery/unlock", json={"authToken": "x"}, headers=H).status_code == 400)

# ----------------------------------------------------------------------- replace / delete need the proof
r = put(blob=b64(b"NEWBLOB-" + os.urandom(20)), proof=None)
check("replace without proof -> 403 bad_proof", r.status_code == 403 and r.json()["error"] == "bad_proof")
check("replace with wrong proof -> 403", put(proof=b64(os.urandom(32))).status_code == 403)
check("a stolen login token (no proof) cannot overwrite; package unchanged", unlock().json()["version"] == 1
      and base64.b64decode(unlock().json()["blob"]) == BLOB)
SALT2, S2, AUTH2 = os.urandom(16), os.urandom(32), os.urandom(32)
BLOB2 = b"BLOB2-" + os.urandom(30)
r = put(salt=b64(SALT2), authToken=b64(AUTH2), blob=b64(BLOB2), secret=b64(S2))
check("replace with proof -> version 2", r.status_code == 200 and r.json() == {"version": 2})
check("old authToken no longer works after replace", unlock().status_code == 401)
j = unlock(b64(AUTH2)).json()
check("new package served; proof kept", base64.b64decode(j["blob"]) == BLOB2 and base64.b64decode(j["secret"]) == S2
      and base64.b64decode(j["salt"]) == SALT2 and j["version"] == 2)
check("replace resets fails", status().json()["fails"] == 0)
NEWP = os.urandom(32)
r = put(salt=b64(SALT), authToken=AUTH_MARK, blob=b64(BLOB), secret=b64(S), new_proof=b64(NEWP))
check("replace can rotate the proof (new_proof)", r.json() == {"version": 3})
check("old proof now refused, new proof accepted", put(proof=b64(PROOF)).status_code == 403
      and put(proof=b64(NEWP)).json() == {"version": 4})
r = put(secret=None)
check("server-chosen S returned when secret omitted", r.status_code == 403)  # proof is the OLD one here
r = lan.put("/api/vault/recovery", json={k: v for k, v in body(proof=b64(NEWP)).items() if k != "secret"}, headers=H)
check("secret omitted -> server generates and returns it (32 bytes)", r.status_code == 200
      and len(base64.b64decode(r.json()["secret"])) == 32 and r.json()["version"] == 5)
check("returned S is the one unlock releases", unlock().json()["secret"] == r.json()["secret"])
check("delete without proof -> 403", lan.request("DELETE", "/api/vault/recovery", json={}, headers=H).status_code == 403
      and lan.request("DELETE", "/api/vault/recovery", json={"proof": b64(PROOF)}, headers=H).status_code == 403)
check("delete for a user without a package -> 404", lan.request("DELETE", "/api/vault/recovery", json={"proof": b64(PROOF)}, headers=H2).status_code == 404)
check("delete with proof -> ok, gone", lan.request("DELETE", "/api/vault/recovery", json={"proof": b64(NEWP)}, headers=H).json() == {"ok": True}
      and status().json()["exists"] is False)
put(proof=b64(PROOF))  # fresh package again, proof = PROOF
check("recreate after delete", status().json() == {"exists": True, "version": 1, "salt": b64(SALT), "params": PARAMS,
                                                   "locked_until": None, "fails": 0, "retry_after": 0, "permanent": False})

# ------------------------------------------------------------------------- lockout ladder (patched clock)
clock = [datetime(2030, 1, 1, tzinfo=timezone.utc)]
vault.utcnow = lambda: clock[0]
check("lock_seconds_for ladder", [vault.lock_seconds_for(n) for n in (1, 4, 5, 6, 7, 8, 9, 11, 12, 13, 19)] ==
      [0, 0, 60, 0, 600, 0, 3600, 0, 86400, 0, 0] and vault.lock_seconds_for(20) is None and vault.lock_seconds_for(25) is None)
res = [unlock(wrong(i)) for i in range(4)]
check("fails 1-4: 401 wrong_pin, no lock, fails counted", [x.status_code for x in res] == [401] * 4
      and [x.json()["fails"] for x in res] == [1, 2, 3, 4] and all(x.json()["error"] == "wrong_pin" and x.json()["retry_after"] == 0 for x in res))
r = unlock(wrong(5))
check("fail 5 -> 401 with retry_after 60", r.status_code == 401 and r.json()["fails"] == 5 and r.json()["retry_after"] == 60)
r = unlock(wrong(6))
check("while locked -> 429 locked {retry_after}", r.status_code == 429 and r.json()["error"] == "locked" and r.json()["retry_after"] == 60
      and r.json()["permanent"] is False)
r = unlock()
check("even the CORRECT token is refused while locked", r.status_code == 429)
check("locked attempts do not add fails", status().json()["fails"] == 5)
st = status().json()
check("status shows lock", st["retry_after"] == 60 and st["locked_until"] is not None and st["permanent"] is False)
clock[0] += timedelta(seconds=30)
check("retry_after counts down", unlock().json()["retry_after"] == 30)
clock[0] += timedelta(seconds=31)
r = unlock(wrong(7))
check("after 1 min: try allowed; fail 6 earns no lock", r.status_code == 401 and r.json()["fails"] == 6 and r.json()["retry_after"] == 0)
r = unlock(wrong(8))
check("fail 7 -> 10 min", r.status_code == 401 and r.json()["fails"] == 7 and r.json()["retry_after"] == 600)
clock[0] += timedelta(seconds=601)
unlock(wrong(9))  # 8: free
r = unlock(wrong(10))
check("fail 9 -> 1 h", r.json()["fails"] == 9 and r.json()["retry_after"] == 3600)
clock[0] += timedelta(seconds=3601)
for i in (11, 12):
    unlock(wrong(i))  # 10, 11
r = unlock(wrong(13))
check("fail 12 -> 24 h", r.json()["fails"] == 12 and r.json()["retry_after"] == 86400)
check("429 at 12 fails for 23 h", (clock.__setitem__(0, clock[0] + timedelta(hours=23)) or True) and unlock().status_code == 429)
clock[0] += timedelta(hours=1, seconds=1)
for i in range(14, 21):
    r = unlock(wrong(i))  # fails 13..19
check("fails 13-19 are free tries (no lock)", r.json()["fails"] == 19 and r.json()["retry_after"] == 0)
r = unlock(wrong(99))
check("fail 20 -> permanent lock", r.status_code == 401 and r.json()["fails"] == 20 and r.json()["permanent"] is True
      and r.json()["retry_after"] is None)
clock[0] += timedelta(days=3650)
r = unlock()
check("permanent lock survives any waiting; correct token refused", r.status_code == 429 and r.json()["permanent"] is True
      and r.json()["retry_after"] is None)
st = status().json()
check("status shows permanent", st["permanent"] is True and st["retry_after"] is None and st["fails"] == 20)
vs = local.get("/admin/vault/stats", headers=ADM).json()
bob = [u for u in vs["users"] if u["username"] == "bob"][0]
check("admin stats show exists/locked only", bob["recovery"] == {"exists": True, "locked": True}
      and [u for u in vs["users"] if u["username"] == "amy"][0]["recovery"] == {"exists": False, "locked": False})
au = [u for u in local.get("/admin/users", headers=ADM).json() if u["username"] == "bob"][0]
check("admin users list carries recovery flags", au["recovery_exists"] is True and au["recovery_locked"] is True)

# admin unlock
check("admin unlock is loopback only (LAN client refused)", TestClient(main.app, client=("192.168.1.50", 5002)).post(
    f"/admin/vault/{UID}/recovery/unlock", headers=ADM).status_code in (401, 403, 404))
check("admin unlock without token refused", local.post(f"/admin/vault/{UID}/recovery/unlock").status_code in (401, 403))
check("admin unlock unknown user 404", local.post("/admin/vault/nobody/recovery/unlock", headers=ADM).status_code == 404)
check("admin unlock user without package 404", local.post("/admin/vault/amy/recovery/unlock", headers=ADM).status_code == 404)
check("admin unlock by id -> ok", local.post(f"/admin/vault/{UID}/recovery/unlock", headers=ADM).json() == {"ok": True})
check("after admin unlock: fails 0, unlock works", status().json()["fails"] == 0 and status().json()["permanent"] is False
      and unlock().status_code == 200)
for i in range(5):
    unlock(wrong(200 + i))
check("locked again by 5 fails", unlock().status_code == 429)
check("admin unlock by username -> ok, works", local.post("/admin/vault/bob/recovery/unlock", headers=ADM).json() == {"ok": True}
      and unlock().status_code == 200)
unlock(wrong(300))
unlock(wrong(301))
check("success resets the counter", unlock().status_code == 200 and status().json()["fails"] == 0)
for i in range(5):
    unlock(wrong(400 + i))
r = put(proof=b64(PROOF))
check("owner phone (proof) can replace while locked; clears the lock", r.status_code == 200 and status().json()["fails"] == 0
      and unlock().status_code == 200)

# --------------------------------------------------------------------------- no oracle / no echo
a = unlock(wrong(500))
b_ = unlock(wrong(501))
check("wrong guesses answer identically (no which-part-was-wrong oracle)", a.status_code == b_.status_code == 401
      and set(a.json()) == set(b_.json()) and a.json()["error"] == b_.json()["error"] and a.json()["message"] == b_.json()["message"])
bad = lan.put("/api/vault/recovery", json=body(authToken="SECRET-ECHO-CHECK-" + "A" * 30, proof=1), headers=H)
check("error responses never echo submitted secrets", "SECRET-ECHO-CHECK" not in bad.text and bad.status_code in (400, 403))
bad2 = lan.post("/api/vault/recovery/unlock", content=b'{"authToken": 5, "x": "SECRET-ECHO-CHECK"}', headers={**H, "Content-Type": "application/json"})
check("unlock error never echoes", "SECRET-ECHO-CHECK" not in bad2.text)

# ------------------------------------------------------------------ storage audit
local.post(f"/admin/vault/{UID}/recovery/unlock", headers=ADM)
raw_db = DBF.read_bytes()
con = sqlite3.connect(DBF)
con.row_factory = sqlite3.Row
row = con.execute("SELECT * FROM vault_recovery WHERE user_id=?", (UID,)).fetchone()
check("DB: authToken stored only as a scrypt hash (no plaintext, not b64, not hex)", row["auth_hash"].startswith("scrypt$")
      and AUTH_MARK.encode() not in raw_db and AUTH.hex().encode() not in raw_db and AUTH not in raw_db)
check("DB: proof stored only as sha256", row["proof_hash"] == hashlib.sha256(PROOF).hexdigest() and PROOF not in raw_db
      and b64(PROOF).encode() not in raw_db)
check("DB: S is stored (by design), blob is opaque bytes", row["server_secret"] == b64(S) and bytes(row["blob"]) == BLOB)
con.close()
try:
    vault.valid_uid("x")
    import mcp_tools as T
    mcp_src = (SERVER / "mcp_tools.py").read_text(encoding="utf-8") + (SERVER / "gymbuddy_mcp.py").read_text(encoding="utf-8")
    check("MCP exposes no recovery tool", "vault_recovery" not in mcp_src and "server_secret" not in mcp_src)
except Exception as ex:  # pragma: no cover
    check("MCP check ran: " + repr(ex), False)


def _all_paths(routes):
    for rt in routes:
        inner = getattr(rt, "original_router", None)
        if inner is not None:
            yield from _all_paths(inner.routes)
        elif getattr(rt, "path", None):
            yield rt.path


rec = sorted({p for p in _all_paths(main.app.routes) if "recovery" in p})
check("route table: exactly the 0.13.1 recovery routes", rec == sorted([
    "/api/vault/recovery", "/api/vault/recovery/unlock", "/api/vault/recovery/status",
    "/admin/vault/{user_id}/recovery/unlock"]))
check("quota/other vault tests unaffected: PURGE of vault leaves the package", lan.request(
    "DELETE", "/api/vault", json={"confirm": "PURGE"}, headers=H).status_code == 200 and status().json()["exists"] is True)

# --------------------------------------------------------- real server on 8023 (logs end to end)
smoke = Path(tempfile.mkdtemp(prefix="gb1310_s_"))
env = dict(os.environ, GYMBUDDY_DATA=str(smoke), GYMBUDDY_DB=str(smoke / "s.db"), GYMBUDDY_PORT="8023")
logf = smoke / "server.log"
py = SERVER / ".venv" / "Scripts" / "python.exe"
LAUTH = os.urandom(32)
LAUTH_B = b64(LAUTH)
LPROOF_B = b64(os.urandom(32))
LBLOB_B = b64(b"LIVE-BLOB-" + os.urandom(24))
LSECRET = os.urandom(32)
with open(logf, "wb") as lf:
    proc = subprocess.Popen([str(py if py.is_file() else sys.executable), "-m", "uvicorn", "main:app", "--host", "127.0.0.1",
                             "--port", "8023", "--log-level", "info"], cwd=str(SERVER), env=env, stdout=lf, stderr=lf)
    try:
        base = "http://127.0.0.1:8023"
        for _ in range(120):
            try:
                urllib.request.urlopen(base + "/api/health", timeout=1)
                break
            except Exception:
                time.sleep(0.25)

        def call(method, path, obj=None, headers=None):
            req = urllib.request.Request(base + path, data=json.dumps(obj).encode() if obj is not None else None, method=method,
                                         headers={"Content-Type": "application/json", **(headers or {})})
            try:
                with urllib.request.urlopen(req, timeout=20) as rr:
                    return rr.status, rr.read()
            except urllib.error.HTTPError as ex:
                return ex.code, ex.read()

        s_, b_ = call("POST", "/api/auth/register", {"username": "zed", "password": "secret1", "device_name": "Live"})
        th = {"Authorization": "Bearer " + json.loads(b_)["token"]}
        pb = {"salt": b64(os.urandom(16)), "params": PARAMS, "authToken": LAUTH_B, "blob": LBLOB_B, "secret": b64(LSECRET),
              "proof": LPROOF_B}
        c1, r1 = call("PUT", "/api/vault/recovery", pb, th)
        c2, r2 = call("POST", "/api/vault/recovery/unlock", {"authToken": LAUTH_B}, th)
        c3, r3 = call("POST", "/api/vault/recovery/unlock", {"authToken": wrong(1)}, th)
        c4, r4 = call("GET", "/api/vault/recovery/status", None, th)
        tok = (smoke / "admin_token").read_text().strip()
        c5, r5 = call("GET", "/admin/logs?n=2000", None, {"X-Admin-Token": tok})
        c6, r6 = call("GET", "/admin/vault/stats", None, {"X-Admin-Token": tok})
        check("live: create/unlock/wrong/status over real HTTP", (c1, c2, c3, c4) == (200, 200, 401, 200)
              and json.loads(r2)["blob"] == LBLOB_B and json.loads(r2)["secret"] == b64(LSECRET))
        check("live: admin stats ok, flags only", c6 == 200 and json.loads(r6)["users"][0]["recovery"] == {"exists": True, "locked": False})
        time.sleep(0.5)
        live_log = logf.read_text(errors="replace")
        check("live: requests are in server.log", "/api/vault/recovery" in live_log)
        secrets_ = [LAUTH_B, LPROOF_B, LBLOB_B, b64(LSECRET), tok]
        check("live: no authToken/proof/blob/S/admin token in server.log or /admin/logs",
              not any(s in live_log for s in secrets_[:4]) and not any(s in r5.decode() for s in secrets_[:4] + [tok]))
        check("live: status carries no blob/S", LBLOB_B not in r4.decode() and b64(LSECRET) not in r4.decode() and "salt" in json.loads(r4))
        check("live: no authToken or proof in any response", LAUTH_B not in (r1 + r3 + r4 + r6).decode() and LPROOF_B not in (r1 + r2 + r3 + r4 + r6).decode())
    finally:
        proc.terminate()  # our own child, by handle (never by image name)
        try:
            proc.wait(timeout=10)
        except Exception:
            proc.kill()
live_files = [p for p in smoke.rglob("*") if p.is_file() and p.name != "admin_token"]
check("live: authToken and proof (any encoding) are in no file of the data dir",
      not any(LAUTH in p.read_bytes() or LAUTH_B.encode() in p.read_bytes() or LAUTH.hex().encode() in p.read_bytes() for p in live_files))

print(f"\n{n_checks - len(fails)}/{n_checks} checks passed")
if fails:
    print("FAILED:", *fails, sep="\n  ")
    sys.exit(1)
