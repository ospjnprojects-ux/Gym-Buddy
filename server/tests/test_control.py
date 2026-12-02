"""Control API + MCP tools tests. Uses a temp data dir/DB (never the real server/data).
Run: server\\.venv\\Scripts\\python.exe server\\tests\\test_control.py"""
import asyncio
import json
import os
import sqlite3
import sys
import tempfile
from pathlib import Path

TMP = Path(tempfile.mkdtemp(prefix="gbtest_"))
os.environ["GYMBUDDY_DATA"] = str(TMP)
os.environ["GYMBUDDY_DB"] = str(TMP / "t.db")
os.environ["GYMBUDDY_PORT"] = "8013"
SERVER = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SERVER))

from fastapi.testclient import TestClient  # noqa: E402
import main  # noqa: E402

TOK = (TMP / "admin_token").read_text().strip()
H = {"X-Admin-Token": TOK}
local = TestClient(main.app, client=("127.0.0.1", 5000))
lan = TestClient(main.app, client=("192.168.1.5", 123))
fails = []


def check(name, cond):
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)


# --- guard
check("lan + good token -> 403", lan.get("/admin/status", headers=H).status_code == 403)
check("lan no token -> 403", lan.get("/admin/status").status_code == 403)
check("loopback no token -> 403", local.get("/admin/status").status_code == 403)
check("loopback bad token -> 403", local.get("/admin/status", headers={"X-Admin-Token": "x" * 43}).status_code == 403)
check("ipv6 loopback ok", TestClient(main.app, client=("::1", 1)).get("/admin/status", headers=H).status_code == 200)
for p in ("/admin/clients", "/admin/users", "/admin/logs", "/admin/mcp", "/admin/mcp/log"):
    check(f"lan {p} 403", lan.get(p, headers=H).status_code == 403)
for p in ("/admin/shutdown", "/admin/backup"):
    check(f"lan POST {p} 403", lan.post(p, headers=H).status_code == 403)
check("public health still open from lan", lan.get("/api/health").status_code == 200)
st = local.get("/admin/status", headers=H).json()
check("status shape", st["running"] and st["port"] == 8013 and st["mcp"]["enabled"] is True and "apk" in st)

# --- users, auth
r = local.post("/api/auth/register", json={"username": "alice", "password": "secret1"}).json()
tok, uid = r["token"], r["user"]["id"]
AUTH = {"Authorization": f"Bearer {tok}"}
check("me works", local.get("/api/auth/me", headers=AUTH).status_code == 200)

# --- clients tracking
phone = {"User-Agent": "GymBuddy/0.3.1 Android", "X-GymBuddy-Device": "dev-123", **AUTH}
lan.post("/api/sync", json={"device_id": "dev-123", "notes": []}, headers=phone)
lan.get("/", headers={"User-Agent": "Mozilla/5.0 Chrome"})
lan.get("/api/version", headers={"User-Agent": "curl/8"})
local.get("/api/health", headers={"User-Agent": "python-urllib"})
cl = local.get("/admin/clients", headers=H).json()
by = {c["id"]: c for c in cl}
app_c = by.get("dev-123")
check("app client tracked w/ user + syncing", bool(app_c) and app_c["kind"] == "app" and app_c["username"] == "alice"
      and app_c["activity"] == "syncing" and app_c["ip"] == "192.168.1.5")
check("browser client kind/browsing", any(c["kind"] == "browser" and c["activity"] == "browsing" for c in cl))
check("curl is other/checking", any(c["kind"] == "other" and c["activity"] == "checking" for c in cl))
check("admin + loopback health not counted", not any(c["user_agent"] == "python-urllib" for c in cl))
check("devices_connected == len", local.get("/admin/status", headers=H).json()["devices_connected"] == len(cl))
lan.get("/api/auth/me", headers={"User-Agent": "GymBuddy/0.3.1", "X-GymBuddy-Device": "dev-9",
                                 "Authorization": "Bearer bogus"})
check("invalid bearer -> username null",
      {c["id"]: c for c in local.get("/admin/clients", headers=H).json()}["dev-9"]["username"] is None)

# --- disabled
check("disable", local.post(f"/admin/users/{uid}/disabled", json={"disabled": True}, headers=H).status_code == 200)
check("token stops working", local.get("/api/auth/me", headers=AUTH).status_code == 401)
check("login 403", local.post("/api/auth/login", json={"username": "alice", "password": "secret1"}).status_code == 403)
local.post(f"/admin/users/{uid}/disabled", json={"disabled": False}, headers=H)
check("enable -> login ok", local.post("/api/auth/login", json={"username": "alice", "password": "secret1"}).status_code == 200)
check("reset-password", local.post(f"/admin/users/{uid}/reset-password", json={"password": "newpass1"}, headers=H).status_code == 200)
check("old pw fails", local.post("/api/auth/login", json={"username": "alice", "password": "secret1"}).status_code == 401)
check("new pw ok", local.post("/api/auth/login", json={"username": "alice", "password": "newpass1"}).status_code == 200)
check("short pw 400", local.post(f"/admin/users/{uid}/reset-password", json={"password": "1"}, headers=H).status_code == 400)
u = local.get("/admin/users", headers=H).json()[0]
check("users list shape", u["username"] == "alice" and u["disabled"] is False and {"notes", "sessions", "routines", "last_seen"} <= set(u))
check("unknown user 404", local.post("/admin/users/nope/disabled", json={"disabled": True}, headers=H).status_code == 404)

# --- mcp config
cfg = local.get("/admin/mcp", headers=H).json()
check("mcp defaults", cfg["enabled"] and not cfg["writes_enabled"] and cfg["tools"]["list_users"] and not cfg["tools"]["add_note"])
check("mcp toggle", local.post("/admin/mcp", json={"writes_enabled": True, "tools": {"add_note": True}}, headers=H).json()["tools"]["add_note"])
check("mcp unknown tool 400", local.post("/admin/mcp", json={"tools": {"zzz": True}}, headers=H).status_code == 400)
check("config persisted", json.loads((TMP / "mcp_config.json").read_text())["writes_enabled"] is True)
local.post("/admin/mcp", json={"writes_enabled": False, "tools": {"add_note": False}}, headers=H)

# --- seed data then MCP tools in-process through FastMCP
now = main.now_iso()
c = sqlite3.connect(main.DB_PATH)
ex = json.dumps([{"name": "Bench Press", "category": "weight_training", "equipment": "Barbell",
                  "weight_kg": 60, "reps": 10, "sets": 3}])
today = __import__("datetime").date.today().isoformat()
c.execute("INSERT INTO workouts(id,user_id,name,date,day,start_at,end_at,exercises,updated_at,server_modified)"
          " VALUES('w1',?,?,?,?,?,?,?,?,?)",
          (uid, "Morning session", today, "Monday", "2026-01-05T07:00:00Z", "2026-01-05T08:00:00Z", ex, now, now))
c.commit()
c.close()

import gymbuddy_mcp as G  # noqa: E402


async def mcp_calls():
    out = {"names": [t.name for t in await G.mcp.list_tools()]}

    async def call(n, a):
        try:
            res = await G.mcp.call_tool(n, a)
            txt = res[0][0].text if isinstance(res, tuple) else res[0].text
            return True, txt
        except Exception as e:
            return False, str(e)
    out["users"] = await call("list_users", {})
    out["sessions"] = await call("list_sessions", {"username": "alice"})
    out["session"] = await call("get_session", {"username": "alice", "session_id": "w1"})
    out["progress"] = await call("get_progress", {"username": "alice", "exercise": "bench"})
    out["weekly"] = await call("weekly_stats", {"username": "alice", "weeks": 2})
    out["status"] = await call("server_status", {})
    out["badUser"] = await call("list_routines", {"username": "zed"})
    out["w_blocked"] = await call("add_note", {"username": "alice", "title": "t", "body": "b"})
    local.post("/admin/mcp", json={"writes_enabled": True, "tools": {"add_note": True, "create_routine": True}}, headers=H)
    out["w_ok"] = await call("add_note", {"username": "alice", "title": "From Claude", "body": "hello"})
    out["routine"] = await call("create_routine", {"username": "alice", "name": "Push",
                                                   "exercises": [{"name": "Dips", "reps": 12, "sets": 3}]})
    out["routine_bad"] = await call("create_routine", {"username": "alice", "name": "X", "exercises": []})
    local.post("/admin/mcp", json={"tools": {"list_notes": False}}, headers=H)
    out["tool_off"] = await call("list_notes", {"username": "alice"})
    local.post("/admin/mcp", json={"enabled": False}, headers=H)
    out["disabled"] = await call("list_users", {})
    local.post("/admin/mcp", json={"enabled": True}, headers=H)
    return out


o = asyncio.run(mcp_calls())
for k, v in o.items():
    if k != "names":
        print("   ", k, v[0], str(v[1])[:110])
check("tools/list has 32 tools", len(o["names"]) == 32)
check("list_users", o["users"][0] and '"alice"' in o["users"][1])
check("list_sessions", o["sessions"][0] and "Morning session" in o["sessions"][1] and '"minutes":60.0' in o["sessions"][1])
check("get_session volume 1800", o["session"][0] and "1800.0" in o["session"][1])
check("get_progress", o["progress"][0] and '"best_weight_kg":60.0' in o["progress"][1] and "\"best_set\":{\"reps\":10,\"weight_kg\":60.0}" in o["progress"][1])
check("weekly_stats", o["weekly"][0] and '"sessions":1' in o["weekly"][1])
check("server_status", o["status"][0] and '"users":1' in o["status"][1])
check("unknown user error", (not o["badUser"][0]) and "No such user" in o["badUser"][1])
check("write blocked", (not o["w_blocked"][0]) and "blocked" in o["w_blocked"][1])
check("write allowed", o["w_ok"][0] and '"ok":true' in o["w_ok"][1])
check("create_routine ok", o["routine"][0])
check("create_routine bad input", not o["routine_bad"][0])
check("per-tool toggle off", (not o["tool_off"][0]) and "turned off" in o["tool_off"][1])
check("disabled error", (not o["disabled"][0]) and "disabled in GymBuddy Server" in o["disabled"][1])
tk = local.post("/api/auth/login", json={"username": "alice", "password": "newpass1"}).json()["token"]
sy = local.post("/api/sync", json={"device_id": "d", "since": None}, headers={"Authorization": f"Bearer {tk}"}).json()
check("mcp note + routine reach sync",
      any(n["title"] == "From Claude" for n in sy["notes"]) and any(r["name"] == "Push" for r in sy["routines"]))
lines = [json.loads(x) for x in (TMP / "mcp_log.jsonl").read_text().splitlines()]
check("mcp log written", len(lines) >= 13 and all({"time", "tool", "args_summary", "ok", "ms"} <= set(x) for x in lines))
check("mcp log endpoint", len(local.get("/admin/mcp/log?n=5", headers=H).json()) == 5)
check("log has failures flagged", any(not x["ok"] for x in lines))

# --- v0.4 planned sessions
A2 = {"Authorization": f"Bearer {tk}"}
pl_ex = [{"id": "e1", "name": "Squat", "category": "weight_training", "weight_kg": 100, "reps": 5, "sets": 5}]
pl = {"id": "p1", "name": "Leg day", "date": today, "day": "Tue", "start_at": None, "end_at": None,
      "status": "planned", "exercises": pl_ex, "updated_at": main.now_iso()}
sy = local.post("/api/sync", json={"device_id": "d", "workouts": [pl]}, headers=A2)
check("planned null start_at accepted", sy.status_code == 200 and sy.json()["accepted"] == 1)
got = {w["id"]: w for w in sy.json()["workouts"]}
check("planned round trip", got["p1"]["status"] == "planned" and got["p1"]["start_at"] is None and got["p1"]["end_at"] is None)
check("legacy row (no status) derived done", got["w1"]["status"] == "done")
# status missing on push -> derived; unknown value -> derived
leg = [{"id": "p2", "name": "Run", "date": today, "start_at": "2026-02-01T07:00:00Z", "updated_at": main.now_iso()},
       {"id": "p3", "name": "Odd", "date": today, "start_at": "2026-02-01T07:00:00Z",
        "end_at": "2026-02-01T08:00:00Z", "status": "bogus", "updated_at": main.now_iso()},
       {"id": "p4", "name": "Empty", "date": today, "updated_at": main.now_iso()}]
g2 = {w["id"]: w for w in local.post("/api/sync", json={"device_id": "d", "workouts": leg}, headers=A2).json()["workouts"]}
check("derive running/done/planned", (g2["p2"]["status"], g2["p3"]["status"], g2["p4"]["status"]) == ("running", "done", "planned"))
lw = local.get("/api/workouts", headers=A2)
check("/api/workouts ok with null start_at, has status", lw.status_code == 200 and all("status" in w for w in lw.json())
      and any(w["id"] == "p1" for w in lw.json()))
check("admin users counts include status", (lambda u: u["planned"] == 2 and u["sessions"] == 3 and u["done"] == 2
      and u["running"] == 1)(local.get("/admin/users", headers=H).json()[0]))


async def mcp2():
    async def call(n, a):
        res = await G.mcp.call_tool(n, a)
        return (res[0][0].text if isinstance(res, tuple) else res[0].text)
    return (await call("list_sessions", {"username": "alice"}), await call("get_session", {"username": "alice", "session_id": "p1"}),
            await call("weekly_stats", {"username": "alice", "weeks": 2}), await call("get_progress", {"username": "alice"}),
            await call("list_users", {}), await call("get_progress", {"username": "alice", "exercise": "bench"}))


ls, gs, wk, pg, lu, pb = asyncio.run(mcp2())
check("list_sessions shows planned with status", '"id":"p1"' in ls and '"status":"planned"' in ls and '"status":"done"' in ls)
check("get_session planned status, zero volume", '"status":"planned"' in gs and '"total_volume_kg":0.0' in gs)
check("weekly_stats excludes planned", sum(x["sessions"] for x in json.loads(wk)) == 3 and sum(x["volume_kg"] for x in json.loads(wk)) == 1800.0)
check("get_progress excludes planned exercise", "squat" not in pg.lower() and "bench" in pg.lower())
check("list_users counts", '"planned":2' in lu and '"sessions":3' in lu)

# --- migration on a COPY of a v0.3 db (start_at NOT NULL, no status column)
import importlib, shutil  # noqa: E402
v03 = TMP / "v03.db"
mc = sqlite3.connect(v03)
mc.executescript("""CREATE TABLE users(id TEXT PRIMARY KEY, username TEXT NOT NULL UNIQUE, pw_hash TEXT NOT NULL, created_at TEXT NOT NULL, disabled INTEGER NOT NULL DEFAULT 0);
CREATE TABLE workouts(id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '', name TEXT NOT NULL DEFAULT '', routine_id TEXT,
 date TEXT, day TEXT, start_at TEXT NOT NULL, end_at TEXT, start_lat REAL, start_lon REAL, end_lat REAL, end_lon REAL,
 exercises TEXT NOT NULL DEFAULT '[]', updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, device_id TEXT,
 server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id));
CREATE TABLE notes(id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '', title TEXT NOT NULL DEFAULT '', body TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id));
CREATE TABLE routines(id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '', name TEXT NOT NULL DEFAULT '', exercises TEXT NOT NULL DEFAULT '[]', updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id));
INSERT INTO users VALUES('u',  'zed', 'x', '2026-01-01T00:00:00Z', 0);
INSERT INTO workouts(id,user_id,name,date,start_at,end_at,updated_at,server_modified) VALUES
 ('a','u','Done one','2026-01-05','2026-01-05T07:00:00Z','2026-01-05T08:00:00Z','2026-01-05T08:00:00Z','2026-01-05T08:00:00Z'),
 ('b','u','Live one','2026-01-06','2026-01-06T07:00:00Z',NULL,'2026-01-06T08:00:00Z','2026-01-06T08:00:00Z');
""")
mc.commit()
mc.close()
before = v03.read_bytes()
main.DB_PATH = v03
main.init_db()
mc = sqlite3.connect(v03)
bak = Path(str(v03) + ".bak-v03")
check("v03 backup made once, identical to original", bak.is_file() and bak.read_bytes() == before)
info = {r[1]: r for r in mc.execute("PRAGMA table_info(workouts)")}
check("start_at nullable + status column after migration", info["start_at"][3] == 0 and "status" in info)
rows = dict(mc.execute("SELECT id, status FROM workouts").fetchall())
check("all rows preserved + status derived", rows == {"a": "done", "b": "running"})
mc.execute("INSERT INTO workouts(id,user_id,name,status,updated_at,server_modified) VALUES('c','u','P','planned','x','x')")
mc.commit()
main.init_db()  # idempotent second run
check("migration idempotent", mc.execute("SELECT COUNT(*) FROM workouts").fetchone()[0] == 3)
mc.close()
main.DB_PATH = Path(os.environ["GYMBUDDY_DB"])

# --- backup + logs
b = local.post("/admin/backup", headers=H).json()
bp = Path(b["path"]) if Path(b["path"]).is_absolute() else SERVER.parent / b["path"]
check("backup file exists + valid", bp.is_file() and sqlite3.connect(bp).execute("select count(*) from users").fetchone()[0] == 1)
lg = local.get("/admin/logs?n=50", headers=H).json()["lines"]
check("logs ring has lines, no token", len(lg) > 0 and not any(TOK in x for x in lg))
check("shutdown ok (no uvicorn here)", local.post("/admin/shutdown", headers=H).json() == {"ok": True})
check("shutdown guarded", lan.post("/admin/shutdown", headers=H).status_code == 403)

print("\nFAILED:", fails if fails else "none")
sys.exit(1 if fails else 0)
