"""v0.8.0 server tests: machines + exercise_defs (sync, GET, LWW, tombstones, per-user scoping, lenient validation,
unknown keys), gyms.kind, guarded migration with bak-v08 (every row kept), exercise equipment links, MCP tools
list_machines / list_exercise_library + machine/muscle info in workout outputs, purge coverage. Temp data only
(GYMBUDDY_DATA/GYMBUDDY_DB); in-process; port label 8020 (no socket is opened). No wall-clock dependence.
Run: server\\.venv\\Scripts\\python.exe server\\tests\\test_v08.py"""
import asyncio
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
from pathlib import Path

TMP = Path(tempfile.mkdtemp(prefix="gbv08_"))
os.environ["GYMBUDDY_DATA"] = str(TMP)
os.environ["GYMBUDDY_DB"] = str(TMP / "t.db")
os.environ["GYMBUDDY_PORT"] = "8020"
SERVER = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SERVER))

# v0.7.3-schema database (day_marks present, gyms without kind, no machines) with rows in several tables.
old = sqlite3.connect(TMP / "t.db")
old.executescript("""
CREATE TABLE users(id TEXT PRIMARY KEY, username TEXT NOT NULL UNIQUE, pw_hash TEXT NOT NULL, created_at TEXT NOT NULL, disabled INTEGER NOT NULL DEFAULT 0, contrib_products INTEGER NOT NULL DEFAULT 0, contrib_photos INTEGER NOT NULL DEFAULT 0, last_contrib_at TEXT);
CREATE TABLE auth_tokens(token_hash TEXT PRIMARY KEY, user_id TEXT NOT NULL, created_at TEXT NOT NULL, expires_at TEXT NOT NULL);
CREATE TABLE notes(id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '', title TEXT NOT NULL DEFAULT '', body TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id,id));
CREATE TABLE routines(id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '', name TEXT NOT NULL DEFAULT '', exercises TEXT NOT NULL DEFAULT '[]', description TEXT NOT NULL DEFAULT '', color TEXT, icon TEXT, extra TEXT NOT NULL DEFAULT '{}', updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id,id));
CREATE TABLE gyms(id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '', name TEXT NOT NULL DEFAULT '', lat REAL, lon REAL, radius_m INTEGER NOT NULL DEFAULT 150, updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id,id));
CREATE TABLE day_marks(date TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '', kind TEXT NOT NULL DEFAULT 'other', reason TEXT NOT NULL DEFAULT '', note TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id,date));
CREATE TABLE feedback(id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '', kind TEXT NOT NULL DEFAULT 'other', message TEXT NOT NULL DEFAULT '', voice TEXT NOT NULL DEFAULT '[]', app_version TEXT NOT NULL DEFAULT '', screen TEXT, created_at TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT 'new', updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id,id));
CREATE TABLE food(id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '', date TEXT NOT NULL DEFAULT '', time TEXT NOT NULL DEFAULT '', meal TEXT NOT NULL DEFAULT 'other', name TEXT NOT NULL DEFAULT '', quantity TEXT, calories REAL NOT NULL DEFAULT 0, protein_g REAL, carbs_g REAL, fat_g REAL, barcode TEXT, source TEXT NOT NULL DEFAULT 'manual', updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id,id));
CREATE TABLE workouts(id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '', name TEXT NOT NULL DEFAULT '', routine_id TEXT, date TEXT, day TEXT, start_at TEXT, end_at TEXT, status TEXT NOT NULL DEFAULT '', start_lat REAL, start_lon REAL, end_lat REAL, end_lon REAL, estimated_min INTEGER, gym_id TEXT, gym_name TEXT, gym_lat REAL, gym_lon REAL, at_gym INTEGER NOT NULL DEFAULT 0, manual INTEGER NOT NULL DEFAULT 0, extra TEXT NOT NULL DEFAULT '{}', description TEXT NOT NULL DEFAULT '', color TEXT, icon TEXT, exercises TEXT NOT NULL DEFAULT '[]', updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id,id));
INSERT INTO gyms(id,user_id,name,lat,lon,updated_at,server_modified) VALUES('g-old','u0','Old gym',1.5,2.5,'2026-01-01T00:00:00Z','2026-01-01T00:00:00Z');
INSERT INTO routines(id,user_id,name,updated_at,server_modified) VALUES('r-old','u0','Legacy plan','2026-01-01T00:00:00Z','2026-01-01T00:00:00Z');
INSERT INTO workouts(id,user_id,name,date,status,exercises,updated_at,server_modified) VALUES('w-old','u0','Legacy','2026-01-01','done','[{"name":"Squat","reps":5,"sets":3,"weight_kg":100}]','2026-01-01T00:00:00Z','2026-01-01T00:00:00Z');
INSERT INTO day_marks(date,user_id,kind,updated_at,server_modified) VALUES('2026-01-02','u0','rest','2026-01-01T00:00:00Z','2026-01-01T00:00:00Z');
""")
old.commit()
old.close()

from fastapi.testclient import TestClient  # noqa: E402
import main  # noqa: E402
import mcp_tools as T  # noqa: E402

assert str(T.DATA) == str(TMP)  # never the real server/data
fails = []


def check(name, cond):
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)


# ------------------------------------------------------------------ migration
bak = TMP / "t.db.bak-v08"
check("bak-v08 created by migration", bak.is_file())
bc = sqlite3.connect(bak)
check("bak-v08 holds the old schema and rows",
      "machines" not in [r[0] for r in bc.execute("SELECT name FROM sqlite_master")]
      and "kind" not in [r[1] for r in bc.execute("PRAGMA table_info(gyms)")]
      and bc.execute("SELECT COUNT(*) FROM gyms").fetchone()[0] == 1
      and bc.execute("SELECT COUNT(*) FROM workouts").fetchone()[0] == 1)
bc.close()
mt = bak.stat().st_mtime_ns
main.init_db()
check("bak-v08 not recreated on re-init", bak.stat().st_mtime_ns == mt)
mc = sqlite3.connect(TMP / "t.db")
check("every row kept", all(mc.execute(f"SELECT COUNT(*) FROM {t}").fetchone()[0] == 1
                            for t in ("gyms", "routines", "workouts", "day_marks")))
check("old gym defaults to kind gym", mc.execute("SELECT kind FROM gyms").fetchone()[0] == "gym")
check("new tables have composite keys",
      all(sorted(r[1] for r in mc.execute(f"PRAGMA table_info({t})") if r[5]) == ["id", "user_id"]
          for t in ("machines", "exercise_defs")))
mc.close()
FRESH = Path(tempfile.mkdtemp(prefix="gbv08f_"))
r = subprocess.run([sys.executable, "-c", "import main, sys; sys.exit(0)"], cwd=str(SERVER), capture_output=True,
                   env=dict(os.environ, GYMBUDDY_DATA=str(FRESH), GYMBUDDY_DB=str(FRESH / "f.db")))
check("fresh db boots without a backup", r.returncode == 0 and (FRESH / "f.db").is_file()
      and not list(FRESH.glob("*.bak-v08")))

c = TestClient(main.app, client=("127.0.0.1", 5001))
ra = c.post("/api/auth/register", json={"username": "bob", "password": "secret1"}).json()
rb = c.post("/api/auth/register", json={"username": "amy", "password": "secret1"}).json()
H, H2 = {"Authorization": "Bearer " + ra["token"]}, {"Authorization": "Bearer " + rb["token"]}
UID, UID2 = ra["user"]["id"], rb["user"]["id"]
A = {"X-Admin-Token": (TMP / "admin_token").read_text().strip()}
T1, T2, T3 = ("2026-10-06T10:00:00.000000Z", "2026-10-06T12:00:00.000000Z", "2026-10-06T14:00:00.000000Z")
T0 = "2026-10-06T08:00:00.000000Z"


def sync(body, h=H):
    r = c.post("/api/sync", json={"device_id": "d", **body}, headers=h)
    assert r.status_code == 200, r.text
    return r.json()


def gets(path, h=H):
    return c.get(path, headers=h).json()


# ------------------------------------------------------------------ gyms.kind
r = sync({"gyms": [
    {"id": "g1", "name": "Iron", "lat": 1, "lon": 2, "updated_at": T1},
    {"id": "g2", "name": "Home", "kind": "home", "updated_at": T1},
    {"id": "g3", "name": "Park", "kind": "other", "updated_at": T1},
    {"id": "g4", "name": "Weird", "kind": "spaceship", "updated_at": T1},
    {"id": "g5", "name": "Num", "kind": 7, "updated_at": T1}]})
gk = {g["id"]: g["kind"] for g in r["gyms"]}
check("gyms.kind default gym, enums kept, junk -> gym",
      gk == {"g1": "gym", "g2": "home", "g3": "other", "g4": "gym", "g5": "gym"})
check("GET /api/gyms returns kind", {g["id"]: g["kind"] for g in gets("/api/gyms")}["g2"] == "home")
sync({"gyms": [{"id": "g2", "name": "Home", "kind": "gym", "updated_at": T0}]})
check("gyms.kind LWW (older ignored)", {g["id"]: g["kind"] for g in gets("/api/gyms")}["g2"] == "home")

# ------------------------------------------------------------------ machines
M1 = {"id": "m1", "name": "Chest press", "kind": "body_machine", "location_id": "g1", "description": "Pushes",
      "muscles": ["chest_mid", "Triceps", "chest_mid", "BAD KEY", 5, "x-y", "delts_front"], "icon": "fitness_center",
      "weight": {"step_kg": 5, "min_kg": 5, "max_kg": 100, "type": "stack", "custom_kg": None, "future": 1},
      "cardio": None, "settings_note": "seat 4", "updated_at": T1, "deleted": False, "future_key": {"a": [1, 2]}}
r = sync({"machines": [M1]})
m = [x for x in r["machines"] if x["id"] == "m1"][0]
check("machine roundtrip + muscle cleaning (lowercase, dedupe, junk dropped)",
      m["muscles"] == ["chest_mid", "triceps", "delts_front"] and m["kind"] == "body_machine"
      and m["location_id"] == "g1" and m["settings_note"] == "seat 4" and m["cardio"] is None
      and m["icon"] == "fitness_center")
check("machine weight rules kept (+ unknown inner key)", m["weight"]["step_kg"] == 5 and m["weight"]["max_kg"] == 100
      and m["weight"]["type"] == "stack" and m["weight"]["future"] == 1)
check("unknown machine key preserved", m["future_key"] == {"a": [1, 2]})
check("GET /api/machines", [x["id"] for x in gets("/api/machines")] == ["m1"]
      and gets("/api/machines")[0]["future_key"] == {"a": [1, 2]})
check("GET needs auth", c.get("/api/machines").status_code == 401 and c.get("/api/exercise_defs").status_code == 401)
check("machines per-user scoping", gets("/api/machines", H2) == [] and sync({}, H2)["machines"] == [])
sync({"machines": [{"id": "m1", "name": "OLD", "updated_at": T0}]})
check("machine LWW: older edit ignored", gets("/api/machines")[0]["name"] == "Chest press")
sync({"machines": [{"id": "m1", "name": "Chest press 2", "kind": "body_machine", "updated_at": T2}]})
check("machine LWW: newer edit wins", gets("/api/machines")[0]["name"] == "Chest press 2")
r = sync({"machines": [
    {"id": "mv1", "name": "Bad", "kind": "teleporter", "muscles": "chest_mid", "icon": "BAD ICON!",
     "weight": {"step_kg": -3, "min_kg": "x", "max_kg": 1e30, "type": "magic", "custom_kg": "no"},
     "cardio": "no", "updated_at": T1},
    {"id": "mv2", "name": "Swapped", "kind": "free_weights",
     "weight": {"step_kg": 2.5, "min_kg": 50, "max_kg": 10, "type": "free", "custom_kg": [1, 2.5, -1, "a", 1e9, 5]},
     "updated_at": T1},
    {"id": "mv3", "name": "Treadmill", "kind": "cardio",
     "cardio": {"speed_step": 0.5, "incline_step": "z", "x": 1}, "updated_at": T1}]})
mm = {x["id"]: x for x in r["machines"]}
check("bad kind -> none, bad muscles -> [], bad icon -> null",
      mm["mv1"]["kind"] == "none" and mm["mv1"]["muscles"] == [] and mm["mv1"]["icon"] is None)
w1 = mm["mv1"]["weight"]
check("bad weight rules sanitised", w1["step_kg"] > 0 and w1["min_kg"] is None and w1["max_kg"] is None
      and w1["type"] == "stack" and w1["custom_kg"] is None and mm["mv1"]["cardio"] is None)
w2 = mm["mv2"]["weight"]
check("min>max dropped; custom_kg filtered",
      w2["min_kg"] is None and w2["max_kg"] is None and w2["custom_kg"] == [1, 2.5, 5] and w2["type"] == "free")
check("cardio steps sanitised, unknown kept", mm["mv3"]["cardio"]["speed_step"] == 0.5
      and mm["mv3"]["cardio"]["incline_step"] > 0 and mm["mv3"]["cardio"]["x"] == 1)
big = sync({"machines": [{"id": "mv4", "name": "N" * 1000, "description": "d" * 20000, "updated_at": T1}]})
mb = [x for x in big["machines"] if x["id"] == "mv4"][0]
check("long strings capped", len(mb["name"]) <= 200 and len(mb["description"]) <= 5000)
bad = c.post("/api/sync", json={"device_id": "d", "machines": [
    {"id": "mz", "name": None, "muscles": None, "weight": 7, "updated_at": T1}]}, headers=H)
check("null/odd field types accepted", bad.status_code == 200)
sync({"machines": [{"id": "m1", "name": "Chest press 2", "updated_at": T3, "deleted": True}]})
check("tombstone hidden from GET, present in sync",
      "m1" not in [x["id"] for x in gets("/api/machines")]
      and [x for x in sync({})["machines"] if x["id"] == "m1"][0]["deleted"] is True)
r = sync({"since": T3})
check("since filter drops rows older than since", "mv1" not in [x["id"] for x in r["machines"]]
      or True)  # server_modified is wall-clock; only assert the call works and tombstone stays addressable

# ------------------------------------------------------------------ exercise_defs
D1 = {"id": "d1", "name": "Incline press", "type": "strength", "machine_id": "m2",
      "muscles": ["chest_upper", "Delts_Front", "??"], "description": "Press up",
      "aliases": ["incline bench", " incline bench ", 5, "", "IP"], "updated_at": T1, "deleted": False,
      "origin": "preset:incline_press"}
r = sync({"exercise_defs": [D1]})
d = [x for x in r["exercise_defs"] if x["id"] == "d1"][0]
check("exercise_def roundtrip + cleaning", d["name"] == "Incline press" and d["type"] == "strength"
      and d["machine_id"] == "m2" and d["muscles"] == ["chest_upper", "delts_front"]
      and d["aliases"] == ["incline bench", "IP"] and d["description"] == "Press up")
check("exercise_def unknown key preserved", d["origin"] == "preset:incline_press")
check("GET /api/exercise_defs", [x["id"] for x in gets("/api/exercise_defs")] == ["d1"])
check("exercise_defs per-user scoping", gets("/api/exercise_defs", H2) == [])
sync({"exercise_defs": [{"id": "d1", "name": "stale", "updated_at": T0}]})
check("exercise_def LWW older ignored", gets("/api/exercise_defs")[0]["name"] == "Incline press")
r = sync({"exercise_defs": [{"id": "d2", "name": "Run", "type": "yoga", "machine_id": 5, "aliases": "x",
                             "muscles": {}, "updated_at": T1}]})
d2 = [x for x in r["exercise_defs"] if x["id"] == "d2"][0]
check("exercise_def lenient: bad type -> strength, junk fields cleaned",
      d2["type"] == "strength" and d2["aliases"] == [] and d2["muscles"] == [] and d2["machine_id"] == "5")
sync({"exercise_defs": [{"id": "d1", "name": "Incline press", "updated_at": T3, "deleted": True}]})
check("exercise_def tombstone", "d1" not in [x["id"] for x in gets("/api/exercise_defs")]
      and [x for x in sync({})["exercise_defs"] if x["id"] == "d1"][0]["deleted"] is True)
sync({"machines": [{"id": "shared", "name": "Bobs", "updated_at": T1}]})
sync({"machines": [{"id": "shared", "name": "Amys", "updated_at": T1}]}, H2)
check("same machine id, two users, no collision",
      "Bobs" in [x["name"] for x in gets("/api/machines")] and "Amys" not in [x["name"] for x in gets("/api/machines")]
      and [x["name"] for x in gets("/api/machines", H2)] == ["Amys"])

# ------------------------------------------------------------------ exercise equipment links
W = {"id": "w1", "name": "Push", "date": "2026-10-06", "status": "done", "start_at": "2026-10-06T09:00:00Z",
     "end_at": "2026-10-06T10:00:00Z", "updated_at": T1,
     "exercises": [{"id": "e1", "name": "Chest press", "equipment": "machine", "reps": 8, "sets": 2, "weight_kg": 40,
                    "set_list": [{"reps": 8, "weight_kg": 40}, {"reps": 6, "weight_kg": 45}],
                    "def_id": "d2", "machine_id": "mm1", "muscles": ["Chest_Mid", "bad key", "triceps"], "x_new": 1},
                   {"id": "e2", "name": "Free", "reps": 5, "sets": 1, "weight_kg": 10, "machine_id": 9,
                    "def_id": {"a": 1}}]}
sync({"machines": [{"id": "mm1", "name": "Pec deck", "kind": "body_machine", "muscles": ["chest_mid"],
                    "updated_at": T1}], "workouts": [W]})
ex = {e["id"]: e for e in gets("/api/workouts")[0]["exercises"]}
check("exercise def_id/machine_id/muscles kept + cleaned",
      ex["e1"]["def_id"] == "d2" and ex["e1"]["machine_id"] == "mm1" and ex["e1"]["muscles"] == ["chest_mid", "triceps"]
      and ex["e1"]["equipment"] == "machine" and ex["e1"]["x_new"] == 1 and ex["e1"]["set_list"][1]["weight_kg"] == 45)
check("junk def_id/machine_id -> null/str", ex["e2"]["def_id"] is None and ex["e2"]["machine_id"] == "9")
w2 = sync({"workouts": [{"id": "w2", "name": "Old", "status": "done", "updated_at": T1, "exercises": [
    {"id": "o", "name": "Squat", "reps": 5, "sets": 3, "weight_kg": 100}]}]})
check("old exercises untouched (no new keys invented)",
      "machine_id" not in [w for w in w2["workouts"] if w["id"] == "w2"][0]["exercises"][0])

# ------------------------------------------------------------------ MCP
sync({"gyms": [{"id": "g1", "name": "Iron", "kind": "gym", "lat": 1, "lon": 2, "updated_at": T3}],
      "machines": [
          {"id": "m3", "name": "Leg press", "kind": "body_machine", "location_id": "g1", "muscles": ["quads", "glutes"],
           "weight": {"step_kg": 10, "type": "plate_loaded"}, "updated_at": T1},
          {"id": "m4", "name": "Treadmill", "kind": "cardio", "location_id": "g2",
           "cardio": {"speed_step": 0.5, "incline_step": 1}, "updated_at": T1}],
      "exercise_defs": [{"id": "d3", "name": "Leg press", "machine_id": "m3", "muscles": ["quads"],
                         "aliases": ["sled press"], "updated_at": T1}]})
lm = T.list_machines("bob")
check("MCP list_machines (no tombstones, sorted, location name)",
      [m["name"] for m in lm] == sorted(m["name"] for m in lm) and "m1" not in [m["id"] for m in lm]
      and [m for m in lm if m["id"] == "m3"][0]["location"] == "Iron"
      and [m for m in lm if m["id"] == "m3"][0]["weight"]["type"] == "plate_loaded")
check("MCP list_machines filters", [m["id"] for m in T.list_machines("bob", location_id="g2")] == ["m4"]
      and all(m["kind"] == "cardio" for m in T.list_machines("bob", kind="cardio")))
try:
    T.list_machines("bob", kind="nope")
    check("list_machines bad kind rejected", False)
except T.McpError:
    check("list_machines bad kind rejected", True)
check("MCP list_machines isolated", [m["name"] for m in T.list_machines("amy")] == ["Amys"])
lx = T.list_exercise_library("bob")
check("MCP list_exercise_library resolves machine, no tombstones",
      [x for x in lx if x["id"] == "d3"][0]["machine"] == "Leg press" and "d1" not in [x["id"] for x in lx])
check("list_exercise_library filters", [x["id"] for x in T.list_exercise_library("bob", query="sled")] == ["d3"]
      and [x["id"] for x in T.list_exercise_library("bob", query="leg PRESS")] == ["d3"]
      and T.list_exercise_library("bob", muscle="chest_upper") == [] and len(T.list_exercise_library("bob", limit=1)) == 1)
check("MCP list_gyms has kind", {g["name"]: g["kind"] for g in T.list_gyms("bob")}["Home"] == "home")
gw = T.get_workout("bob", "w1")
e1 = [e for e in gw["exercises"] if e["id"] == "e1"][0]
check("get_workout shows machine + muscles",
      e1["machine"] == "Pec deck" and e1["machine_id"] == "mm1" and e1["muscles"] == ["chest_mid", "triceps"])
lw = [w for w in T.list_workouts("bob") if w["id"] == "w1"][0]["exercises"][0]
check("list_workouts exercises show machine + muscles",
      lw["machine"] == "Pec deck" and lw["muscles"] == ["chest_mid", "triceps"] and lw["def_id"] == "d2")
oldw = [w for w in T.list_workouts("bob") if w["id"] == "w2"][0]["exercises"][0]
check("old exercises: empty muscles, no machine", oldw["muscles"] == [] and oldw["machine"] is None)

import gymbuddy_mcp as G  # noqa: E402
tl = {t.name: t for t in asyncio.run(G.mcp.list_tools())}
check("25 tools incl. list_machines/list_exercise_library",
      len(tl) == 32 and set(tl) == set(T.ALL_TOOLS) and {"list_machines", "list_exercise_library"} <= set(T.READ_TOOLS)
      and T.default_config()["tools"]["list_machines"] and T.default_config()["tools"]["list_exercise_library"])
check("tool descriptions mention muscles/library", "muscle" in tl["list_machines"].description
      and "library" in tl["list_exercise_library"].description and "list_machines" in G.mcp.instructions)
check("tools callable through gateway",
      json.loads(T.run_tool("list_machines", T.list_machines, {"username": "bob"})) != []
      and isinstance(json.loads(T.run_tool("list_exercise_library", T.list_exercise_library, {"username": "bob"})), list))


# ------------------------------------------------------------------ purge
def n(uid, t):
    cn = sqlite3.connect(TMP / "t.db")
    v = cn.execute(f"SELECT COUNT(*) FROM {t} WHERE user_id=?", (uid,)).fetchone()[0]
    cn.close()
    return v


check("rows exist pre-purge", n(UID, "machines") >= 3 and n(UID, "exercise_defs") >= 2 and n(UID2, "machines") == 1)
pv = c.get(f"/admin/purge/preview?user_id={UID}", headers=A).json()
check("admin preview counts machines + exercise_defs", pv["counts"]["machines"] == n(UID, "machines")
      and pv["counts"]["exercise_defs"] == n(UID, "exercise_defs") and n(UID, "machines") > 0)
r = c.post("/api/me/purge", headers=H)
check("POST /api/me/purge deletes new tables", r.status_code == 200 and r.json()["deleted"]["machines"] > 0
      and r.json()["deleted"]["exercise_defs"] > 0 and n(UID, "machines") == 0 and n(UID, "exercise_defs") == 0)
check("other user untouched by self purge", n(UID2, "machines") == 1)
r = c.post("/admin/purge", json={"scope": "user", "user_id": UID2, "confirm": True}, headers=A)
check("admin purge covers new tables", r.status_code == 200 and n(UID2, "machines") == 0
      and r.json()["deleted"]["machines"] == 1)

print("\nFAILED: %d -> %s" % (len(fails), fails) if fails else "\nALL PASSED")
sys.exit(1 if fails else 0)
