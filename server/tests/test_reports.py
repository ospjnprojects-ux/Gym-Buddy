"""ADDENDUM D2 (server half) tests: POST /api/diagnostics (problem reports) and POST /api/label-corrections, the
/admin + /control report routes, retention, redaction, CLI `gymbuddy reports` + `gymbuddy labels accuracy` (offline and
live), the MCP tool problem_reports and the accuracy computation on synthetic data.
Temp data only (GYMBUDDY_DATA / GYMBUDDY_DB); the CLI offline checks use port 8046 (nothing listens there) and the one
real server started here listens on spare port 8047 and is stopped by its own process handle. Never port 8000, never
server/data, never the owner's running server.
Run: server\\.venv\\Scripts\\python.exe server\\tests\\test_reports.py"""
import asyncio
import json
import os
import re
import socket
import sqlite3
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from datetime import datetime, timedelta, timezone
from pathlib import Path

TMP = Path(tempfile.mkdtemp(prefix="gbrep_"))
os.environ["GYMBUDDY_DATA"] = str(TMP)
os.environ["GYMBUDDY_DB"] = str(TMP / "t.db")
os.environ["GYMBUDDY_PORT"] = "8046"          # nothing listens there: the CLI's offline fallback is exercised
os.environ["GYMBUDDY_BACKUP_DELAY"] = "100000"
SERVER = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SERVER))

from fastapi.testclient import TestClient  # noqa: E402
import main  # noqa: E402
import reports as R  # noqa: E402
import mcp_tools as T  # noqa: E402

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


def raw_db():
    c = sqlite3.connect(TMP / "t.db")
    c.row_factory = sqlite3.Row
    return c


def admin(method, path, **kw):
    return getattr(local, method)(path, headers=H, **kw)


def bearer(tok, extra=None):
    return {"Authorization": "Bearer " + tok, **(extra or {})}


def port_free(p):
    s = socket.socket()
    try:
        return s.connect_ex(("127.0.0.1", p)) != 0
    finally:
        s.close()


def register(name, pw="secret-pass-1"):
    r_ = local.post("/api/auth/register", json={"username": name, "password": pw, "device_name": "Pixel"})
    assert r_.status_code == 200, r_.text
    return r_.json()


def login(name, pw="secret-pass-1"):
    r_ = local.post("/api/auth/login", json={"username": name, "password": pw, "device_name": "Second phone"})
    assert r_.status_code == 200, r_.text
    return r_.json()


def report(cid, **kw):
    base = {"client_id": cid, "fingerprint": "StateError|food_screen.dart:42|food", "kind": "error",
            "app_version": "0.16.0", "build": 44, "android": "16", "device_model": "SM-X000", "screen": "food",
            "error_type": "StateError", "message": "Bad state: no element", "stack": "#0 main (package:gymbuddy/main.dart:10:3)",
            "breadcrumbs": [{"t": "2026-11-07T10:00:00Z", "kind": "nav", "name": "/food"}],
            "memory": {"free_mb": 350, "total_mb": 7600}, "occurred_at": "2026-11-07T10:00:05Z"}
    base.update(kw)
    return base


def diag(tok, reps, extra_headers=None):
    return local.post("/api/diagnostics", json={"reports": reps}, headers=bearer(tok, extra_headers))


check("ports 8046/8047 are free (no stray server)", port_free(8046) and port_free(8047))

# ===================================================================== schema + migration
print("== schema + migration (db.py)")
c = raw_db()
check("tables diag_reports, diag_groups, label_corrections exist", all(
    c.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?", (t,)).fetchone() for t in R.TABLES))
check("label_corrections has NO user/device column", not ({"user_id", "device_id", "username", "client_id"}
                                                          & {r_[1] for r_ in c.execute("PRAGMA table_info(label_corrections)")}))
c.close()
OLD = TMP / "old.db"
oc = sqlite3.connect(OLD)
oc.execute("CREATE TABLE users (id TEXT PRIMARY KEY, username TEXT NOT NULL UNIQUE, pw_hash TEXT NOT NULL, created_at TEXT NOT NULL)")
oc.execute("INSERT INTO users VALUES('u1','old','x','2026-01-01')")
oc.commit()
oc.close()
saved = main.DB_PATH
main.DB_PATH = OLD
try:
    main.init_db()
    main.init_db()   # idempotent
finally:
    main.DB_PATH = saved
oc = sqlite3.connect(OLD)
check("migration on an older database adds the new tables, keeps old rows, runs twice", all(
    oc.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?", (t,)).fetchone() for t in R.TABLES)
    and oc.execute("SELECT username FROM users WHERE id='u1'").fetchone()[0] == "old")
oc.close()
check("reports.py does not import sqlite3 (db.py only)", not re.search(r"^\s*(import\s+sqlite3|from\s+sqlite3)",
                                                                      (SERVER / "reports.py").read_text(encoding="utf-8"), re.M))

# ===================================================================== POST /api/diagnostics
print("== POST /api/diagnostics")
alice = register("alice")
A = alice["token"]
alice2 = login("alice")          # a second phone of the same user = a second device
A2 = alice2["token"]
bob = register("bob")
B = bob["token"]
check("no token -> 401", local.post("/api/diagnostics", json={"reports": []}).status_code == 401)
check("bad token -> 401", diag("nope", [report("x1")]).status_code == 401)
r = diag(A, [report("c1"), report("c2", app_version="0.15.0", occurred_at="2026-11-01T08:00:00Z"),
             report("c3", fingerprint="TypeError|x.dart:1|home", error_type="TypeError", screen="home", kind="crash")])
check("3 good reports -> accepted 3", r.status_code == 200 and r.json() == {"accepted": 3, "duplicates": 0, "rejected": 0})
r = diag(A, [report("c1"), report("c2"), report("c4")])
check("idempotent by (device, client_id): resend -> duplicates, new one accepted",
      r.json() == {"accepted": 1, "duplicates": 2, "rejected": 0})
r = diag(A2, [report("c1")])
check("the same client_id from ANOTHER device is a new report", r.json() == {"accepted": 1, "duplicates": 0, "rejected": 0})
check("client ids are stored only as a one-way hash", not raw_db().execute(
    "SELECT 1 FROM diag_reports WHERE client_id IN ('c1','c2','c3','c4')").fetchone())
big = report("big", stack="x" * (R.REPORT_MAX_BYTES + 10))
r = diag(A, [report("u1", unknown_key={"a": 1}, extra="ignored"), {"kind": "error"}, report("k1", kind="weird"),
             big, "not an object", report("bad id with spaces")])
check("unknown keys ignored; missing client_id / bad kind / >32 KB / non-object / bad id rejected",
      r.json() == {"accepted": 1, "duplicates": 0, "rejected": 5})
r = diag(A, [report(f"m{i}") for i in range(21)])
check("21 reports in one call -> 400 too_many", r.status_code == 400 and r.json()["error"] == "too_many")
check("reports must be a list -> 400", local.post("/api/diagnostics", json={"reports": "x"}, headers=bearer(A)).status_code == 400)
check("body not JSON -> 400", local.post("/api/diagnostics", content=b"{nope", headers={**bearer(A), "content-type": "application/json"}).status_code == 400)
r = local.post("/api/diagnostics", content=b"x" * (R.DIAG_BODY_CAP + 10), headers={**bearer(A), "content-type": "application/json"})
check("body over the cap (20 x 32 KB) -> 413", r.status_code == 413)
r = diag(A, [report("long", message="word " * 400, stack="line x\n" * 3000, fingerprint="F|" * 150,
                    breadcrumbs=[{"t": "2026-11-07T10:00:00Z", "kind": "tap", "name": f"b{i}"} for i in range(50)])])
row = raw_db().execute("SELECT * FROM diag_reports ORDER BY id DESC LIMIT 1").fetchone()
check("caps: message 500, stack 8000, fingerprint 80, breadcrumbs 30 (the newest)", r.json()["accepted"] == 1
      and len(row["message"]) == 500 and len(row["stack"]) == 8000 and len(row["fingerprint"]) == 80
      and len(json.loads(row["breadcrumbs"])) == 30 and json.loads(row["breadcrumbs"])[-1]["name"] == "b49")
r = diag(A, [report("future", occurred_at="2099-01-01T00:00:00Z"), report("garbage-t", occurred_at="yesterday")])
rows = raw_db().execute("SELECT occurred_at, received_at FROM diag_reports ORDER BY id DESC LIMIT 2").fetchall()
check("future / unparsable occurred_at -> the receive time", all(x["occurred_at"] == x["received_at"] for x in rows))

# ===================================================================== redaction
print("== redaction (the server never trusts the phone)")
OWN = (main.addresses() or [{"url": "http://127.0.0.1:8000"}])[0]["url"]
OWN_HOST = re.sub(r"^https?://|:\d+$|/.*$", "", OWN)
TOKP = "gbc_" + "Zq9" * 12
PLANTS = [TOKP, "abc123SECRETxyz9", "3f9a3f9a3f9a3f9a3f9a3f9a3f9a3f9a", "8906144570480", "906144", "570480", "jdoeprivate",
          "192.168.1.23", "tail1234", "brave-lion-tea", "owner.person", "holiday_photo", "hunter2pin", TOK]
if OWN_HOST not in ("127.0.0.1", "localhost"):
    PLANTS.append(OWN_HOST)
dirty = (f"token={TOKP} Authorization: Bearer abc123SECRETxyz9 id 3f9a3f9a3f9a3f9a3f9a3f9a3f9a3f9a barcode 8906144570480 "
         f"spaced 8 906144 570480 at C:\\Users\\jdoeprivate\\AppData\\x.db /storage/emulated/0/DCIM/holiday_photo.jpg "
         f"server http://192.168.1.23:8000/api/sync 192.168.1.23 gym-pc.tail1234.ts.net brave-lion-tea.trycloudflare.com "
         f"mail owner.person@example.com pin=hunter2pin own {OWN} admin {TOK}")
r = diag(A, [report("dirty", fingerprint="E|" + dirty[:70], message=dirty, stack=dirty + "\n#1 x (package:gymbuddy/a.dart:3:4)",
                    screen="/food/product/8906144570480", error_type="Err 8906144570480", device_model="SM-X000 8906144570480",
                    android="16", app_version="0.16.0+8906144570480",
                    breadcrumbs=[{"t": "2026-11-07T10:00:00Z", "kind": "nav", "name": "/product/8906144570480 " + TOKP}])])
check("dirty report accepted", r.json()["accepted"] == 1)
drow = raw_db().execute("SELECT * FROM diag_reports WHERE id=(SELECT MAX(id) FROM diag_reports)").fetchone()
stored = json.dumps(dict(drow))
leaks = [p for p in PLANTS if p in stored]
check("stored report: no token, id, barcode, path user name, address, e-mail, pin or admin token", leaks == [])
if leaks:
    print("   leaks:", leaks)
check("useful text survives redaction (stack frame kept, placeholders shown)",
      "package:gymbuddy/a.dart:3:4" in drow["stack"] and "<number>" in drow["stack"] and "<url>" in drow["stack"]
      and "C:\\Users\\<user>" in drow["stack"] and "<host>" in drow["stack"] and "<email>" in drow["stack"])
if fails and fails[-1].startswith("useful text"):
    print("   stored stack:", drow["stack"][:600])
DIRTY_GID = R.group_id(drow["fingerprint"])
check("positive control: the leak scan finds a planted value", [p for p in PLANTS if p in stored + PLANTS[0]] == [PLANTS[0]])
DB_SNAPSHOT = (TMP / "t.db").read_bytes()   # taken before any product / label correction carries a barcode legitimately

# ===================================================================== grouping + admin read
print("== grouping, /admin/reports, detail, ack, export")
j = admin("get", "/admin/reports").json()
groups = {g["fingerprint"]: g for g in j["reports"]}
g1 = groups["StateError|food_screen.dart:42|food"]
check("grouped by fingerprint: count, devices, first/last seen, app versions sorted",
      g1["count"] == 7 and g1["devices"] == 2 and g1["first_seen"] <= "2026-11-01T08:00:00.000000Z"
      and g1["last_seen"] >= "2026-11-07T10:00:05"
      and g1["app_versions"] == ["0.15.0", "0.16.0"] and not g1["acked"] and len(g1["id"]) == 12)
check("list: unacked count, total, retention 90 days", j["unacked"] == j["total"] == len(j["reports"]) and j["retention_days"] == 90)
check("API list output carries no planted secret", not [p for p in PLANTS if p in json.dumps(j)])
d = admin("get", f"/admin/reports/{g1['id']}").json()
check("detail: latest stack, breadcrumbs, memory, occurrences, android/device/screen counts",
      d["stack"].startswith("#0 main") and d["breadcrumbs"][0]["name"] == "/food" and d["memory"]["free_mb"] == 350
      and len(d["occurrences"]) == 7 and d["device_models"][0] == {"value": "SM-X000", "count": 7})
dd = admin("get", f"/admin/reports/{DIRTY_GID}")
check("detail of the dirty report: no planted secret", dd.status_code == 200 and not [p for p in PLANTS if p in dd.text])
check("unknown id -> 404; malformed id -> 404", admin("get", "/admin/reports/abcdefabcdef").status_code == 404
      and admin("get", "/admin/reports/zz").status_code == 404)
check("ack -> ok; the group is acked", admin("post", f"/admin/reports/{g1['id']}/ack").json() == {"ok": True}
      and [g for g in admin("get", "/admin/reports").json()["reports"] if g["id"] == g1["id"]][0]["acked"])
time.sleep(0.01)
diag(A, [report("reopen")])
check("a new report of the same problem re-opens the group",
      not [g for g in admin("get", "/admin/reports").json()["reports"] if g["id"] == g1["id"]][0]["acked"])
check("ack unknown -> 404", admin("post", "/admin/reports/abcdefabcdef/ack").status_code == 404)
ex = admin("get", "/admin/reports/export").json()["text"]
check("export: plain text with id, stack, breadcrumbs; no planted secret",
      g1["id"] in ex and "stack (latest):" in ex and "breadcrumbs" in ex and not [p for p in PLANTS if p in ex])
n_open = admin("get", "/admin/reports").json()["unacked"]
check("ack_all acks every open group", admin("post", "/admin/reports/ack_all").json() == {"ok": True, "acked": n_open}
      and admin("get", "/admin/reports").json()["unacked"] == 0)
check("export (default) after ack_all is empty; --all still lists them",
      "No problem reports." in admin("get", "/admin/reports/export").json()["text"]
      and g1["id"] in admin("get", "/admin/reports/export?all=true").json()["text"])
check("admin routes need the admin token", local.get("/admin/reports").status_code == 403
      and local.get("/admin/reports", headers=bearer(A)).status_code == 403)

# ===================================================================== rate limit
print("== rate limit per device")
main.limiter.reset()
codes = [diag(B, [report(f"rl{i}")]).status_code for i in range(R.DIAG_RATE[0] + 1)]
rr = diag(B, [report("rl-x")])
check(f"{R.DIAG_RATE[0]} calls per device per {R.DIAG_RATE[1]} s, then 429 with Retry-After",
      codes[:-1] == [200] * R.DIAG_RATE[0] and codes[-1] == 429 and rr.status_code == 429 and "retry-after" in rr.headers
      and rr.json()["error"] == "rate_limited")
check("another device is not affected", diag(A, [report("rl-other")]).status_code == 200)
main.limiter.reset()

# ===================================================================== control layer (levels + audit)
print("== /control/reports: levels and audit")
OPW = "correct horse battery"
assert admin("post", "/admin/operators", json={"name": "owner", "password": OPW}).status_code == 200


def ctl_token(level):
    code = admin("post", "/admin/control/pairing").json()["code"]
    r_ = local.post("/control/pair", json={"code": code, "operator": "owner", "password": OPW,
                                           "device_name": level + "-panel", "level": level})
    return r_.json()["token"]


CT = {lv: ctl_token(lv) for lv in ("watch", "control", "full")}
diag(A, [report("ctl-1", fingerprint="Ctl|x|y")])
cg = [g for g in local.get("/control/reports", headers=bearer(CT["watch"])).json()["reports"] if g["fingerprint"] == "Ctl|x|y"]
check("WATCH reads the list and a detail", len(cg) == 1 and local.get(f"/control/reports/{cg[0]['id']}",
                                                                       headers=bearer(CT["watch"])).status_code == 200)
r = local.post(f"/control/reports/{cg[0]['id']}/ack", headers=bearer(CT["watch"]))
check("WATCH may not ack (403 level_too_low)", r.status_code == 403 and r.json()["error"] == "level_too_low"
      and local.post("/control/reports/ack_all", headers=bearer(CT["watch"])).status_code == 403)
check("CONTROL acks one and all; FULL too", local.post(f"/control/reports/{cg[0]['id']}/ack", headers=bearer(CT["control"])).json()
      == {"ok": True} and local.post("/control/reports/ack_all", headers=bearer(CT["full"])).status_code == 200)
check("no token -> 401", local.get("/control/reports").status_code == 401)
check("control detail of the dirty report: no planted secret, no host path",
      not [p for p in PLANTS if p in local.get(f"/control/reports/{DIRTY_GID}", headers=bearer(CT["watch"])).text]
      and str(TMP) not in local.get("/control/reports", headers=bearer(CT["watch"])).text)
aud = [dict(r_) for r_ in raw_db().execute("SELECT * FROM control_audit")]
check("ack calls (and the refusals) are audit-logged with the route TEMPLATE only",
      any(a["route"] == "/control/reports/{rid}/ack" and a["status"] == 200 for a in aud)
      and any(a["route"] == "/control/reports/{rid}/ack" and a["status"] == 403 for a in aud)
      and any(a["route"] == "/control/reports/ack_all" for a in aud) and not any(cg[0]["id"] in a["route"] for a in aud))
check("audit rows hold no planted secret", not [p for p in PLANTS if p in json.dumps(aud)])

# ===================================================================== retention
print("== retention (90 days)")
before = raw_db().execute("SELECT COUNT(*) FROM diag_reports").fetchone()[0]
real_clock = R._clock
R._clock = lambda: datetime.now(timezone.utc) + timedelta(days=R.RETENTION_DAYS - 1)
check("89 days later: everything still listed", admin("get", "/admin/reports").json()["total"] > 0
      and raw_db().execute("SELECT COUNT(*) FROM diag_reports").fetchone()[0] == before)
R._clock = lambda: datetime.now(timezone.utc) + timedelta(days=R.RETENTION_DAYS + 1)
diag(A, [report("fresh-after-91d", fingerprint="Fresh|1|2")])
lst = admin("get", "/admin/reports").json()
check("91 days later: old reports and their groups are deleted; a fresh one stays",
      [g["fingerprint"] for g in lst["reports"]] == ["Fresh|1|2"]
      and raw_db().execute("SELECT COUNT(*) FROM diag_reports").fetchone()[0] == 1
      and raw_db().execute("SELECT COUNT(*) FROM diag_groups").fetchone()[0] == 1)
R._clock = real_clock
cc = raw_db()
cc.execute("DELETE FROM diag_reports")
cc.execute("DELETE FROM diag_groups")
cc.commit()
cc.close()
main.limiter.reset()
diag(A, [report("again-1"), report("again-2", fingerprint="TypeError|x.dart:1|home", error_type="TypeError", kind="crash")])

# ===================================================================== label corrections
print("== POST /api/label-corrections (consent gate)")


def corr(cid, barcode="8906144570480", parsed=None, confirmed=None, corrected=None, **kw):
    rec = {"client_id": cid, "barcode": barcode, "app_version": "0.16.0", "engine": "mlkit-latin",
           "photos": [{"role": "nutrition", "lines": [{"text": "Energy 40.8 kcal", "conf": 0.93}, {"text": "Sugar 6 g", "conf": None}]}],
           "parsed": parsed if parsed is not None else {"energy_kcal": 40.8, "sugars_g": 6},
           "confirmed": confirmed if confirmed is not None else {"energy_kcal": 40.8, "sugars_g": 9},
           "corrected": corrected if corrected is not None else ["sugars_g"], "occurred_at": "2026-11-07T10:00:00Z"}
    rec.update(kw)
    return rec


def lc(tok, recs, consent=False):
    return local.post("/api/label-corrections", json={"records": recs},
                      headers=bearer(tok, {"X-GymBuddy-Product-Sharing": "on"} if consent else None))


check("no token -> 401", local.post("/api/label-corrections", json={"records": []}).status_code == 401)
r = lc(B, [corr("b1")])
check("no consent (no header, never shared a product) -> 403 with a plain reason",
      r.status_code == 403 and r.json()["error"] == "no_consent" and "sharing product data" in r.json()["message"])
check("consent header 'off' is not consent", local.post("/api/label-corrections", json={"records": [corr("b1")]},
                                                        headers=bearer(B, {"X-GymBuddy-Product-Sharing": "off"})).status_code == 403)
r = lc(B, [corr("b1"), corr("b2", barcode="12345670")], consent=True)
check("consent header on -> accepted", r.status_code == 200 and r.json() == {"accepted": 2, "duplicates": 0, "rejected": 0})
check("resend -> duplicates (idempotent per user + client id)", lc(B, [corr("b1")], consent=True).json()
      == {"accepted": 0, "duplicates": 1, "rejected": 0})
check("the same client id from another user is a new record", lc(A, [corr("b1")], consent=True).json()["accepted"] == 1)
# alice shares a product the normal way (that path is consent-gated on the phone): from then on no header is needed
pr = local.post("/api/products", json={"barcode": "4006381333931", "name": "Test bar"}, headers=bearer(A))
check("product shared by alice (created)", pr.status_code == 200 and pr.json()["created"])
check("an account that already shares product data is accepted without the header",
      lc(A, [corr("a2", barcode="4006381333931")]).json()["accepted"] == 1)
huge = corr("huge", photos=[{"role": "nutrition", "lines": [{"text": "x" * 290, "conf": 0.5}] * 300}])
r = lc(B, [huge, corr("badbc", barcode="12ab"), corr("badparsed", parsed=[1, 2]), "x", corr("ok3", unknown={"k": 1})], consent=True)
check(">64 KB / bad barcode / bad parsed / non-object rejected; unknown keys ignored",
      r.json() == {"accepted": 1, "duplicates": 0, "rejected": 4})
check("11 records -> 400 too_many", lc(B, [corr(f"n{i}") for i in range(11)], consent=True).status_code == 400)
row = raw_db().execute("SELECT * FROM label_corrections ORDER BY id LIMIT 1").fetchone()
ids = [alice["user"]["id"], bob["user"]["id"], alice["device"]["id"], bob["device"]["id"], "alice", "bob"]
dump = json.dumps([dict(x) for x in raw_db().execute("SELECT * FROM label_corrections")])
check("stored correction: barcode, photos lines with conf, parsed/confirmed/corrected; no user/device id or name",
      row["barcode"] == "8906144570480" and json.loads(row["photos"])[0]["lines"][0]["conf"] == 0.93
      and json.loads(row["corrected"]) == ["sugars_g"] and not [x for x in ids if x in dump])
check("summary endpoint", admin("get", "/admin/label-corrections").json()["records"] == 5)
main.limiter.reset()
codes = [lc(B, [corr(f"rl{i}")], consent=True).status_code for i in range(R.CORR_RATE[0] + 1)]
check("label corrections are rate-limited per user", codes[-1] == 429 and codes[:-1] == [200] * R.CORR_RATE[0])
main.limiter.reset()

# ===================================================================== accuracy (synthetic)
print("== accuracy on synthetic data")
SYN = [
    {"barcode": "11111111", "occurred_at": "2026-10-03T10:00:00Z",
     "parsed": {"energy_kcal": 40.8, "sugars_g": 6, "sodium_mg": 1, "serving": "330 l", "fat_g": 58, "protein_g": None, "lot": "O.5"},
     "confirmed": {"energy_kcal": 40.8, "sugars_g": 9, "sodium_mg": 7, "serving": "330 ml", "fat_g": 5.8, "protein_g": 1.2, "lot": "0.5"},
     "corrected": ["sugars_g", "sodium_mg", "serving", "fat_g", "lot"]},
    {"barcode": "22222222", "occurred_at": "2026-11-05T10:00:00Z",
     "parsed": {"energy_kcal": 52, "sugars_g": 9, "sodium_mg": 10, "fat_g": 0},
     "confirmed": {"energy_kcal": 52, "sugars_g": 9, "sodium_mg": 18, "fat_g": 0, "fibre_g": None},
     "corrected": []},
    {"barcode": "22222222", "occurred_at": "2026-11-06T10:00:00Z",
     "parsed": {"energy_kcal": 52.0, "sugars_g": 6}, "confirmed": {"energy_kcal": 52, "sugars_g": 9}, "corrected": ["sugars_g"]},
]
acc = R.compute_accuracy(SYN)
F = {f["field"]: f for f in acc["fields"]}
check("per field: read right / corrected / empty", F["energy_kcal"]["right"] == 3 and F["sugars_g"]["corrected"] == 2
      and F["sugars_g"]["right"] == 1 and F["protein_g"]["empty"] == 1 and F["sodium_mg"]["corrected"] == 2
      and "fibre_g" not in F and F["energy_kcal"]["right_pct"] == 100.0)
check("a value that differs counts as corrected even when the phone did not list it", F["sodium_mg"]["corrected"] == 2)
C = {x["pair"]: x["count"] for x in acc["confusions"]}
check("confusions: 6<->9 x2, 1<->7, l<->ml, 0<->O, decimal point, 0<->8", C.get("6<->9") == 2 and C.get("1<->7") == 1
      and C.get("l<->ml") == 1 and C.get("0<->O") == 1 and C.get("decimal point") == 1 and C.get("0<->8") == 1)
check("overall + by month", acc["overall"]["total"] == sum(f["total"] for f in acc["fields"])
      and [m_["month"] for m_ in acc["by_month"]] == ["2026-10", "2026-11"] and acc["records"] == 3 and acc["labels"] == 2)
check("worst labels: the worst first, with the wrong fields", acc["worst_labels"][0]["barcode"] == "11111111"
      and "sugars_g" in acc["worst_labels"][0]["wrong_fields"] and acc["worst_labels"][1]["barcode"] == "22222222")
check("no records -> zero, no crash", R.compute_accuracy([])["records"] == 0 and "No label corrections yet" in R.accuracy_text(R.compute_accuracy([])))
txt = R.accuracy_text(acc)
check("accuracy text: table, confusions, worst labels", "sugars_g" in txt and "6<->9 x2" in txt and "Worst labels:" in txt)
api_acc = admin("get", "/admin/label-corrections/accuracy").json()
check("/admin/label-corrections/accuracy on the stored records", api_acc["records"] >= 5
      and any(x["pair"] == "6<->9" for x in api_acc["confusions"]))

# ===================================================================== MCP
print("== MCP tool problem_reports")
check("problem_reports is a READ tool, on by default; tool count 32", "problem_reports" in T.READ_TOOLS
      and T.default_config()["tools"]["problem_reports"] and len(T.ALL_TOOLS) == 32 and "problem_reports" not in T.WRITE_TOOLS)
mj = json.loads(T.run_tool("problem_reports", T.problem_reports, {}))
check("MCP list: unacked groups only by default", mj["unacked"] == len(mj["reports"]) == 2)
mid = mj["reports"][0]["id"]
md = json.loads(T.run_tool("problem_reports", T.problem_reports, {"report_id": mid}))
check("MCP detail has the stack and occurrences", "stack" in md and md["occurrences"])
try:
    T.run_tool("problem_reports", T.problem_reports, {"report_id": "../etc"})
    bad = ""
except T.McpError as e:
    bad = str(e)
check("MCP bad id -> plain error", "report_id" in bad)
import gymbuddy_mcp  # noqa: E402
tl = {t.name for t in asyncio.run(gymbuddy_mcp.mcp.list_tools())}
check("MCP server lists 32 tools incl. problem_reports, no report write tool", len(tl) == 32 and "problem_reports" in tl
      and not any("report" in t for t in T.WRITE_TOOLS))

# ===================================================================== logs never hold bodies
print("== logs")
MARK = "zebrafinch" + "Q7"
diag(A, [report("mark", message="body text " + MARK, stack=MARK)])
lc(B, [corr("mark-lc", photos=[{"role": "nutrition", "lines": [{"text": MARK, "conf": 0.5}]}])], consent=True)
main.admin.logbook.flush()
logs = "\n".join(main.admin.ring.lines) + json.dumps(main.admin.logbook.query(5000, None, None, 0, None)[0])
for f_ in (TMP / "logs").glob("*") if (TMP / "logs").is_dir() else []:
    logs += f_.read_text(encoding="utf-8", errors="replace")
check("report and correction bodies are never logged (marker absent from ring, events, JSONL, errors.json)", MARK not in logs)
check("no planted secret in any log", not [p for p in PLANTS if p in logs])
check("the receive is logged as counts only", "problem reports received: 1 accepted" in logs)
check("DB snapshot after the dirty report holds no planted secret",
      not [p for p in PLANTS if p.encode() in DB_SNAPSHOT])

# ===================================================================== CLI offline
print("== CLI offline (server stopped, read-only DB)")
PY = sys.executable
diag(A, [report("dirty2", fingerprint="Dirty|x", message=dirty, stack=dirty)])


def cli(*a, env=None):
    p = subprocess.run([PY, str(SERVER / "gymbuddy_cli.py"), *a], env=env or dict(os.environ),
                       capture_output=True, text=True, timeout=90)
    return p.returncode, p.stdout + p.stderr


db_before = (TMP / "t.db").read_bytes()
rc, out = cli("reports")
check("cli offline: reports lists unacked groups (read-only fallback)", rc == 0 and "server not running" in out
      and "unacknowledged" in out)
dirty_gid = R.group_id("Dirty|x")
check("cli offline: the list shows the dirty group", dirty_gid in out)
rc, out2 = cli("reports", "show", dirty_gid)
check("cli offline: show prints stack, breadcrumbs, occurrences", rc == 0 and "stack (latest):" in out2 and "last occurrences:" in out2)
rc, out3 = cli("reports", "export", "--all")
check("cli offline: export prints the paste-ready text", rc == 0 and "GymBuddy problem reports, exported" in out3 and dirty_gid in out3)
rc, out4 = cli("reports", "ack", dirty_gid)
check("cli offline: ack needs the running server (exit 1, plain message)", rc == 1 and "needs the running server" in out4)
rc, out5 = cli("labels", "accuracy")
check("cli offline: labels accuracy reads the DB read-only", rc == 0 and "Label reading accuracy:" in out5 and "sugars_g" in out5)
rc, out6 = cli("reports", "show", "abcdefabcdef")
check("cli offline: unknown id -> exit 1", rc == 1 and "no such report" in out6)
rc, out7 = cli("reports", "bogus")
check("cli: usage on a bad subcommand", rc == 1 and "usage: gymbuddy reports" in out7)
allout = out + out2 + out3 + out4 + out6   # (labels accuracy legitimately prints product barcodes)
leaks = [p for p in PLANTS if p in allout]
check("cli reports output (offline) holds no planted secret", leaks == [])
if leaks:
    print("   leaks:", leaks)
check("cli offline never wrote to the database", (TMP / "t.db").read_bytes() == db_before)

# ===================================================================== CLI live (real server on 8047)
print("== CLI live against a real server on port 8047")
SMOKE = Path(tempfile.mkdtemp(prefix="gbrep_s_"))
env = dict(os.environ, GYMBUDDY_DATA=str(SMOKE), GYMBUDDY_DB=str(SMOKE / "s.db"), GYMBUDDY_PORT="8047",
           GYMBUDDY_BACKUP_DELAY="100000")
proc = subprocess.Popen([PY, "-m", "uvicorn", "main:app", "--host", "127.0.0.1", "--port", "8047", "--log-level", "warning"],
                        cwd=str(SERVER), env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def http(method, path, body=None, headers=None):
    data = json.dumps(body).encode() if body is not None else None
    rq = urllib.request.Request("http://127.0.0.1:8047" + path, data=data, method=method,
                                headers={"Content-Type": "application/json", **(headers or {})})
    try:
        with urllib.request.urlopen(rq, timeout=10) as r_:
            return r_.status, json.loads(r_.read() or b"{}")
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"{}")


try:
    def up():
        try:
            with urllib.request.urlopen("http://127.0.0.1:8047/api/health", timeout=1) as r_:
                return r_.status == 200
        except Exception:
            return False
    end = time.monotonic() + 60
    while time.monotonic() < end and not up():
        time.sleep(0.2)
    check("live server on spare port 8047 started", up())
    st, reg = http("POST", "/api/auth/register", {"username": "carol", "password": "secret-pass-1"})
    ctok = reg.get("token", "")
    st, res = http("POST", "/api/diagnostics", {"reports": [report("live-1", message=dirty), report("live-2", kind="crash",
                   fingerprint="Live|crash", error_type="NullPointerException")]}, {"Authorization": "Bearer " + ctok})
    check("live: phone posts 2 reports", st == 200 and res == {"accepted": 2, "duplicates": 0, "rejected": 0})
    st, res = http("POST", "/api/label-corrections", {"records": [corr("live-lc")]},
                   {"Authorization": "Bearer " + ctok, "X-GymBuddy-Product-Sharing": "on"})
    check("live: label correction accepted with consent", st == 200 and res["accepted"] == 1)
    rc, lo = cli("reports", env=env)
    lid = R.group_id("Live|crash")
    check("cli live: reports lists both groups", rc == 0 and "2 unacknowledged" in lo and lid in lo and "server not running" not in lo)
    rc, lo2 = cli("reports", "show", lid, env=env)
    check("cli live: show", rc == 0 and "NullPointerException" in lo2 and "stack (latest):" in lo2)
    rc, lo3 = cli("reports", "export", env=env)
    check("cli live: export", rc == 0 and lid in lo3)
    rc, lo4 = cli("reports", "ack", lid, env=env)
    rc2, lo5 = cli("reports", env=env)
    check("cli live: ack <id> then the list shows 1 unacknowledged", rc == 0 and "Acknowledged" in lo4 and "1 unacknowledged" in lo5)
    rc, lo6 = cli("reports", "ack", "--all", env=env)
    rc2, lo7 = cli("reports", env=env)
    check("cli live: ack --all", rc == 0 and "Acknowledged 1 group(s)." in lo6 and "No unacknowledged problem reports" in lo7)
    rc, lo8 = cli("reports", "--all", env=env)
    check("cli live: --all shows acknowledged groups", rc == 0 and "(acked)" in lo8)
    rc, lo9 = cli("labels", "accuracy", env=env)
    check("cli live: labels accuracy", rc == 0 and "1 confirmed reading(s)" in lo9 and "6<->9 x1" in lo9)
    rc, lo10 = cli("reports", "show", "abcdefabcdef", env=env)
    check("cli live: unknown id -> exit 1, 404", rc == 1 and "404" in lo10)
    live_out = lo + lo2 + lo3 + lo4 + lo5 + lo6 + lo7 + lo8 + lo10
    leaks = [p for p in PLANTS if p in live_out and p != TOK]
    check("cli reports output (live) holds no planted secret", leaks == [])
    if leaks:
        print("   leaks:", leaks)
    out_log = SMOKE / "logs"
    txt = "".join(f_.read_text(encoding="utf-8", errors="replace") for f_ in out_log.glob("*")) if out_log.is_dir() else ""
    check("live server logs hold no report body", "Bad state" not in txt and not [p for p in PLANTS if p in txt and p != TOK])
finally:
    proc.terminate()   # our own child, by handle
    proc.wait(20)

print()
print(f"{n_checks - len(fails)}/{n_checks} checks passed")
print("FAILED: " + (", ".join(fails) if fails else "none"))
sys.exit(1 if fails else 0)
