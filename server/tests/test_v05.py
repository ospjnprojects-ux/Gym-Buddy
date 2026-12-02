"""v0.5.0 tests: gyms, unknown-key preservation, cardio, migration backup, MCP, version policy / 426,
admin client versions. Temp data only (GYMBUDDY_DATA/GYMBUDDY_DB), in-process; port label 8015.
Run: server\.venv\Scripts\python.exe server\tests\test_v05.py"""
import json
import os
import sqlite3
import sys
import tempfile
from datetime import date, timedelta
from pathlib import Path

TMP = Path(tempfile.mkdtemp(prefix="gbv05_"))
os.environ["GYMBUDDY_DATA"] = str(TMP)
os.environ["GYMBUDDY_DB"] = str(TMP / "t.db")
os.environ["GYMBUDDY_PORT"] = "8015"
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

# Pre-v0.5 database (v0.4 schema, one row) to exercise the guarded migration + one-time backup.
old = sqlite3.connect(TMP / "t.db")
old.executescript("""
CREATE TABLE users(id TEXT PRIMARY KEY, username TEXT NOT NULL UNIQUE, pw_hash TEXT NOT NULL, created_at TEXT NOT NULL, disabled INTEGER NOT NULL DEFAULT 0);
CREATE TABLE auth_tokens(token_hash TEXT PRIMARY KEY, user_id TEXT NOT NULL, created_at TEXT NOT NULL, expires_at TEXT NOT NULL);
CREATE TABLE notes(id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '', title TEXT NOT NULL DEFAULT '', body TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id,id));
CREATE TABLE routines(id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '', name TEXT NOT NULL DEFAULT '', exercises TEXT NOT NULL DEFAULT '[]', updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id,id));
CREATE TABLE workouts(id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '', name TEXT NOT NULL DEFAULT '', routine_id TEXT, date TEXT, day TEXT, start_at TEXT, end_at TEXT, status TEXT NOT NULL DEFAULT '', start_lat REAL, start_lon REAL, end_lat REAL, end_lon REAL, exercises TEXT NOT NULL DEFAULT '[]', updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id,id));
INSERT INTO workouts(id,user_id,name,date,start_at,end_at,status,exercises,updated_at,server_modified)
 VALUES('old1','','Legacy','2026-01-01','2026-01-01T10:00:00Z','2026-01-01T11:00:00Z','done','[]','2026-01-01T00:00:00Z','2026-01-01T00:00:00Z');
""")
old.commit()
old.close()

from fastapi.testclient import TestClient  # noqa: E402
import main  # noqa: E402
import mcp_tools as T  # noqa: E402

fails = []


def check(name, cond):
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)


c = TestClient(main.app, client=("127.0.0.1", 5001))
check("backup bak-v04 created", (TMP / "t.db.bak-v04").is_file())
check("backup holds old schema", "extra" not in [r[1] for r in sqlite3.connect(TMP / "t.db.bak-v04").execute("PRAGMA table_info(workouts)")])
main.init_db()
check("backup not recreated/overwritten on re-init", (TMP / "t.db.bak-v04").is_file())

tok = c.post("/api/auth/register", json={"username": "bob", "password": "secret1"}).json()["token"]
tok2 = c.post("/api/auth/register", json={"username": "amy", "password": "secret1"}).json()["token"]
H = {"Authorization": "Bearer " + tok}
H2 = {"Authorization": "Bearer " + tok2}
check("legacy row claimed by first user", any(w["id"] == "old1" for w in c.get("/api/workouts", headers=H).json()))

# ---- gyms
gym = {"id": "g1", "name": "Iron", "lat": 28.6, "lon": 77.2, "radius_m": 150,
       "updated_at": "2026-02-01T00:00:00Z", "deleted": False}
r = c.post("/api/sync", json={"device_id": "d", "gyms": [gym, {"id": "g2", "name": "Bad", "lat": "x", "lon": 999,
                                                              "radius_m": "zz", "updated_at": "2026-02-01T00:00:00Z"}]}, headers=H)
check("gyms sync ok", r.status_code == 200 and r.json()["accepted"] == 2)
gs = {g["id"]: g for g in r.json()["gyms"]}
check("gyms returned", gs["g1"]["name"] == "Iron" and gs["g1"]["radius_m"] == 150)
check("bad gym coords cleaned", gs["g2"]["lat"] is None and gs["g2"]["lon"] is None and gs["g2"]["radius_m"] == 150)
check("GET /api/gyms", {g["id"] for g in c.get("/api/gyms", headers=H).json()} == {"g1", "g2"})
check("gyms scoped per user", c.get("/api/gyms", headers=H2).json() == [])
check("gyms need auth", c.get("/api/gyms").status_code == 401)
c.post("/api/sync", json={"gyms": [{**gym, "name": "Old name", "updated_at": "2026-01-01T00:00:00Z"}]}, headers=H)
check("gym LWW keeps newer", [g for g in c.get("/api/gyms", headers=H).json() if g["id"] == "g1"][0]["name"] == "Iron")
c.post("/api/sync", json={"gyms": [{**gym, "deleted": True, "updated_at": "2026-03-01T00:00:00Z"}]}, headers=H)
check("gym tombstone hidden from GET", [g["id"] for g in c.get("/api/gyms", headers=H).json()] == ["g2"])
r = c.post("/api/sync", json={"since": "2026-02-15T00:00:00Z"}, headers=H).json()
check("tombstone in sync delta", any(g["id"] == "g1" and g["deleted"] for g in r["gyms"]))
check("other user's sync has no gyms", c.post("/api/sync", json={}, headers=H2).json()["gyms"] == [])
check("same gym id per user independent",
      c.post("/api/sync", json={"gyms": [{**gym, "name": "Amy gym"}]}, headers=H2).json()["gyms"][0]["name"] == "Amy gym")

# ---- workout fields, unknown keys, cardio
today = date.today()
td = today.isoformat()


def wk(i, exs, d=td, **kw):
    w = {"id": i, "name": i, "date": d, "start_at": d + "T10:00:00Z", "end_at": d + "T11:00:00Z",
         "status": "done", "updated_at": "2026-04-01T00:00:00Z", "exercises": exs}
    w.update(kw)
    return w


bench = {"id": "e1", "name": "Bench", "category": "weight_training", "done": True, "future_ex_key": {"a": 1},
         "set_list": [{"reps": 10, "weight_kg": 40}, {"reps": 8, "weight_kg": 50}]}
run = {"id": "e2", "name": "Run", "category": "cardio", "type": "cardio",
       "cardio": {"activity": "Running", "incline": 2, "speed_kmh": 10, "distance_km": 5, "duration_s": 1800}}
oldcardio = {"id": "e3", "name": "Bike", "category": "cardio", "weight_kg": 5, "reps": 1, "sets": 1}
junkcardio = {"id": "e4", "name": "Row", "type": "cardio", "cardio": {"activity": 7, "incline": "x", "distance_km": -3,
                                                                       "duration_s": "90.7"}, "done": "yes"}
w1 = wk("w1", [bench, run, oldcardio, junkcardio, "junk"], estimated_min=75, gym_id="g1", gym_name="Iron",
        gym_lat=28.6, gym_lon=77.2, at_gym=True, manual=False, future_key=[1, 2], another={"x": "y"})
r = c.post("/api/sync", json={"device_id": "d", "workouts": [w1]}, headers=H)
check("workout sync ok", r.status_code == 200)
w = [x for x in c.get("/api/workouts", headers=H).json() if x["id"] == "w1"][0]
check("workout new fields", w["estimated_min"] == 75 and w["gym_id"] == "g1" and w["gym_name"] == "Iron"
      and w["gym_lat"] == 28.6 and w["gym_lon"] == 77.2 and w["at_gym"] is True and w["manual"] is False)
check("unknown workout keys preserved", w.get("future_key") == [1, 2] and w.get("another") == {"x": "y"})
check("junk exercise dropped", len(w["exercises"]) == 4)
ex = {e["id"]: e for e in w["exercises"]}
check("unknown exercise key preserved", ex["e1"].get("future_ex_key") == {"a": 1})
check("strength keeps done/type/set_list", ex["e1"]["done"] is True and ex["e1"]["type"] == "strength"
      and len(ex["e1"]["set_list"]) == 2 and ex["e1"]["weight_kg"] == 50)
check("cardio no fake set_list", "set_list" not in ex["e2"] and ex["e2"]["type"] == "cardio"
      and ex["e2"]["cardio"]["distance_km"] == 5 and ex["e2"]["cardio"]["duration_s"] == 1800)
check("old cardio category derives type, no set_list", ex["e3"]["type"] == "cardio" and "set_list" not in ex["e3"]
      and ex["e3"]["cardio"]["activity"] == "Bike")
j = ex["e4"]
check("lenient cardio cleaning", j["cardio"]["activity"] == "7" and j["cardio"]["incline"] is None
      and j["cardio"]["distance_km"] is None and j["cardio"]["duration_s"] == 90 and j["done"] is True)
r = c.post("/api/sync", json={"workouts": [wk("w2", [], estimated_min="abc", gym_lat=500, at_gym="no", manual=1)]}, headers=H)
w2 = [x for x in c.get("/api/workouts", headers=H).json() if x["id"] == "w2"][0]
check("bad new fields coerced", w2["estimated_min"] is None and w2["gym_lat"] is None and w2["at_gym"] is False
      and w2["manual"] is True)
check("old-client workout defaults", [x for x in c.get("/api/workouts", headers=H).json() if x["id"] == "old1"][0]["at_gym"] is False)
rt = c.post("/api/sync", json={"routines": [{"id": "r1", "name": "R", "updated_at": "2026-04-01T00:00:00Z",
                                             "exercises": [run, {"name": "x", "mystery": 1}]}]}, headers=H).json()
check("routine cardio + unknown key", "set_list" not in rt["routines"][0]["exercises"][0]
      and rt["routines"][0]["exercises"][1].get("mystery") == 1)

# ---- MCP
s = T.get_session("bob", "w1")
check("mcp session gym fields", s["estimated_min"] == 75 and s["gym_name"] == "Iron" and s["at_gym"] is True and s["manual"] is False)
check("mcp done count", s["exercises_done"] == 2)  # bench + junkcardio
se = {e["id"]: e for e in s["exercises"]}
check("mcp cardio stats", se["e2"]["distance_km"] == 5 and se["e2"]["pace_min_per_km"] == 6.0
      and se["e2"]["avg_speed_kmh"] == 10 and "set_list" not in se["e2"])
check("mcp session distance/minutes", s["total_distance_km"] == 5 and s["cardio_minutes"] == 30.0 + 1.5)
check("mcp cardio not in volume", s["total_volume_kg"] == 10 * 40 + 8 * 50)
ls = T.list_sessions("bob", date_from=td, date_to=td)[0]
brief = {e["name"]: e for e in ls["exercises"]}
check("mcp list brief cardio+done", brief["Run"]["type"] == "cardio" and brief["Bench"]["done"] is True
      and "set_list" not in brief["Run"])
pr = T.get_progress("bob", "running")
check("mcp cardio progress", pr["type"] == "cardio" and pr["total_distance_km"] == 5 and pr["best_pace_min_per_km"] == 6.0)
check("mcp progress listing includes cardio", any(x.get("type") == "cardio" for x in T.get_progress("bob")))
ws = T.weekly_stats("bob", 1)[0]
check("weekly cardio distance", ws["distance_km"] == 5 and ws["cardio_minutes"] >= 30)
check("mcp list_gyms", [g["name"] for g in T.list_gyms("bob")] == ["Bad"] and T.list_gyms("amy")[0]["name"] == "Amy gym")
check("server_status gyms count", T.server_status()["counts"]["gyms"] == 2)
rx = T._clean_exercise({"name": "Row", "type": "cardio", "cardio": {"distance_km": 2}, "done": True})
check("create_routine cardio no set_list", "set_list" not in rx and rx["cardio"]["distance_km"] == 2 and rx["done"] is True)

# streaks
def sess(i, offset, minutes=45, at_gym=True, status="done", manual=False):
    d = (today - timedelta(days=offset)).isoformat()
    end = f"{d}T{10 + minutes // 60:02d}:{minutes % 60:02d}:00Z"
    return wk(i, [], d=d, end_at=end, at_gym=at_gym, status=status, manual=manual)


c.post("/api/sync", json={"workouts": [
    sess("s0", 0), sess("s1", 1), sess("s3", 3),             # 0,1,3: rest day at 2 allowed -> chain of 3
    sess("s5", 5, minutes=10),                                # too short
    sess("s6", 6, at_gym=False),                              # not at gym
    sess("s9", 9), sess("s10", 10), sess("s11", 11), sess("s12", 12),  # old chain of 4
    sess("sp", 14, status="planned"),
]}, headers=H)
st = T.streaks("bob")
check("streak current with rest day", st["current_streak"] == 3 and st["best_streak"] == 4)
check("streak min minutes / at_gym / planned excluded", st["active_days"] == 7 and st["qualifying_sessions"] == 8)
st0 = T.streaks("bob", break_after_off_days=1)
check("streak break_after_off_days=1", st0["current_streak"] == 2 and st0["best_streak"] == 4)
check("streak min_minutes override", T.streaks("bob", min_minutes=5)["active_days"] == 8)
tomorrow2 = (today + timedelta(days=4)).isoformat()
check("streak lapses", T.streaks("bob", today=tomorrow2)["current_streak"] == 0)
check("streak alive via rest day", T.streaks("bob", today=(today + timedelta(days=2)).isoformat())["current_streak"] == 3)

try:
    T.streaks("nobody")
    check("streaks unknown user raises", False)
except T.McpError:
    check("streaks unknown user raises", True)
check("tools registered in config", "streaks" in T.READ_TOOLS and "list_gyms" in T.default_config()["tools"])
out = json.loads(T.run_tool("streaks", T.streaks, {"username": "bob"}))
check("run_tool streaks", out["current_streak"] == 3)

# ---- version policy
(TMP / "version.json").write_text(json.dumps({
    "version": "0.5.0", "build": 8, "notes": "n", "min_build": 7,
    "history": [{"version": "0.4.1", "build": 7, "major": ["a"], "minor": []},
                {"version": "0.5.0", "build": 8, "major": ["b"], "minor": ["c"]}] +
               [{"version": f"0.0.{i}", "build": i} for i in range(1, 30)]}), encoding="utf-8")
v = c.get("/api/version").json()
check("version min_build", v["min_build"] == 7)
check("version history newest first, max 20", v["history"][0]["build"] == 29 and len(v["history"]) == 20)
(TMP / "version.json").write_text(json.dumps({"version": "0.5.0", "build": 8, "min_build": 7,
    "history": [{"version": "0.4.1", "build": 7, "major": ["a"], "minor": []},
                {"version": "0.5.0", "build": 8, "major": ["b"], "minor": ["c"]},
                {"version": "0.3.2", "build": 5, "major": [], "minor": []}]}), encoding="utf-8")
v = c.get("/api/version").json()
check("history ordered + entries intact", [h["build"] for h in v["history"]] == [8, 7, 5] and v["history"][1]["major"] == ["a"])

old_b = {**H, "X-GymBuddy-Build": "6"}
r = c.post("/api/sync", json={"notes": [{"id": "n1", "title": "x", "updated_at": "2026-05-01T00:00:00Z"}]}, headers=old_b)
check("old build gets 426", r.status_code == 426 and r.json() == {
    "error": "update_required", "min_build": 7, "message": "Please update Gym Buddy"})
check("426 did not touch data", c.get("/api/notes", headers=H).json() == [])
for path in ("/api/workouts", "/api/routines", "/api/gyms", "/api/notes"):
    check("426 on " + path, c.get(path, headers=old_b).status_code == 426)
check("min build allowed", c.get("/api/workouts", headers={**H, "X-GymBuddy-Build": "7"}).status_code == 200)
check("unknown build allowed", c.get("/api/workouts", headers=H).status_code == 200)
check("old UA version blocked via history", c.get("/api/workouts", headers={**H, "User-Agent": "GymBuddy/0.3.2 Android"}).status_code == 426)
check("new UA version allowed", c.get("/api/workouts", headers={**H, "User-Agent": "GymBuddy/0.5.0 Android"}).status_code == 200)
check("unknown UA version allowed", c.get("/api/workouts", headers={**H, "User-Agent": "GymBuddy/9.9.9 Android"}).status_code == 200)
check("header beats UA", c.get("/api/workouts", headers={**H, "User-Agent": "GymBuddy/0.3.2 Android", "X-GymBuddy-Build": "8"}).status_code == 200)
check("garbage build header ignored", c.get("/api/workouts", headers={**H, "X-GymBuddy-Build": "abc"}).status_code == 200)
low = {"X-GymBuddy-Build": "1"}
check("public endpoints never blocked", all(c.get(p, headers=low).status_code == 200 for p in ("/api/health", "/api/version", "/")))
check("download never blocked (404 ok, not 426)", c.get("/download/gymbuddy.apk", headers=low).status_code in (200, 404))
check("auth endpoints never blocked", c.post("/api/auth/login", json={"username": "bob", "password": "secret1"}, headers=low).status_code == 200
      and c.get("/api/auth/me", headers={**H, **low}).status_code == 200)
check("unauthenticated old build gets 401 not 426", c.get("/api/workouts", headers=low).status_code == 401)

# ---- admin clients
AH = {"X-Admin-Token": (TMP / "admin_token").read_text().strip()}
c.get("/api/version", headers={"User-Agent": "GymBuddy/0.5.0 Android", "X-GymBuddy-Device": "dev-xyz", "X-GymBuddy-Build": "8"})
c.get("/api/version", headers={"User-Agent": "GymBuddy/0.5.0 Android", "X-GymBuddy-Device": "dev-xyz"})
cl = {x["id"]: x for x in c.get("/admin/clients", headers=AH).json()}
check("admin client app version/build", cl["dev-xyz"]["app_version"] == "0.5.0" and cl["dev-xyz"]["app_build"] == 8)
c.get("/api/health", headers={"User-Agent": "Mozilla/5.0", "X-Forwarded-For": "1.2.3.4"})
cl = c.get("/admin/clients", headers=AH).json()
check("non-app clients have null version", all(x["app_version"] is None for x in cl if x["kind"] != "app"))

# ---- idempotent re-init on migrated db
before = set(r[1] for r in sqlite3.connect(TMP / "t.db").execute("PRAGMA table_info(workouts)"))
main.init_db()
check("re-init stable", before == set(r[1] for r in sqlite3.connect(TMP / "t.db").execute("PRAGMA table_info(workouts)")) and "extra" in before)

print("FAILED: %s" % fails if fails else "ALL PASS")
sys.exit(1 if fails else 0)
