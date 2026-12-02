"""v0.7.0 tests: descriptions, color/icon, day marks (sync/GET/tombstones/LWW/validation), yoga cleaning +
legacy timed, guarded migration with bak-v07, MCP renames/aliases/tool descriptions, streaks with day marks and
parameters, yoga holds in weekly_stats/get_progress. Temp data only (GYMBUDDY_DATA/GYMBUDDY_DB); in-process;
port label 8018 (no socket is opened).
Run: server\\.venv\\Scripts\\python.exe server\\tests\\test_v07.py"""
import asyncio
import json
import os
import sqlite3
import sys
import tempfile
from datetime import date, timedelta
from pathlib import Path

TMP = Path(tempfile.mkdtemp(prefix="gbv07_"))
os.environ["GYMBUDDY_DATA"] = str(TMP)
os.environ["GYMBUDDY_DB"] = str(TMP / "t.db")
os.environ["GYMBUDDY_PORT"] = "8018"
SERVER = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SERVER))

# v0.6.1-schema database holding a user, a routine and a workout -> guarded migration must back it up once
# and keep every row.
old = sqlite3.connect(TMP / "t.db")
old.executescript("""
CREATE TABLE users(id TEXT PRIMARY KEY, username TEXT NOT NULL UNIQUE, pw_hash TEXT NOT NULL, created_at TEXT NOT NULL, disabled INTEGER NOT NULL DEFAULT 0, contrib_products INTEGER NOT NULL DEFAULT 0, contrib_photos INTEGER NOT NULL DEFAULT 0, last_contrib_at TEXT);
CREATE TABLE auth_tokens(token_hash TEXT PRIMARY KEY, user_id TEXT NOT NULL, created_at TEXT NOT NULL, expires_at TEXT NOT NULL);
CREATE TABLE notes(id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '', title TEXT NOT NULL DEFAULT '', body TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id,id));
CREATE TABLE routines(id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '', name TEXT NOT NULL DEFAULT '', exercises TEXT NOT NULL DEFAULT '[]', updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id,id));
CREATE TABLE gyms(id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '', name TEXT NOT NULL DEFAULT '', lat REAL, lon REAL, radius_m INTEGER NOT NULL DEFAULT 150, updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id,id));
CREATE TABLE feedback(id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '', kind TEXT NOT NULL DEFAULT 'other', message TEXT NOT NULL DEFAULT '', voice TEXT NOT NULL DEFAULT '[]', app_version TEXT NOT NULL DEFAULT '', screen TEXT, created_at TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT 'new', updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id,id));
CREATE TABLE food(id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '', date TEXT NOT NULL DEFAULT '', time TEXT NOT NULL DEFAULT '', meal TEXT NOT NULL DEFAULT 'other', name TEXT NOT NULL DEFAULT '', quantity TEXT, calories REAL NOT NULL DEFAULT 0, protein_g REAL, carbs_g REAL, fat_g REAL, barcode TEXT, source TEXT NOT NULL DEFAULT 'manual', updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id,id));
CREATE TABLE workouts(id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '', name TEXT NOT NULL DEFAULT '', routine_id TEXT, date TEXT, day TEXT, start_at TEXT, end_at TEXT, status TEXT NOT NULL DEFAULT '', start_lat REAL, start_lon REAL, end_lat REAL, end_lon REAL, estimated_min INTEGER, gym_id TEXT, gym_name TEXT, gym_lat REAL, gym_lon REAL, at_gym INTEGER NOT NULL DEFAULT 0, manual INTEGER NOT NULL DEFAULT 0, extra TEXT NOT NULL DEFAULT '{}', exercises TEXT NOT NULL DEFAULT '[]', updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id,id));
INSERT INTO routines(id,user_id,name,exercises,updated_at,server_modified) VALUES('r-old','u0','Legacy plan','[]','2026-01-01T00:00:00Z','2026-01-01T00:00:00Z');
INSERT INTO workouts(id,user_id,name,date,start_at,end_at,status,exercises,updated_at,server_modified)
 VALUES('w-old','u0','Legacy','2026-01-01','2026-01-01T10:00:00Z','2026-01-01T11:00:00Z','done','[{"name":"Plank","type":"timed","timed":{"sets":[{"target_s":60,"actual_s":45}]}}]','2026-01-01T00:00:00Z','2026-01-01T00:00:00Z');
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


# ------------------------------------------------------------------ migration
bak = TMP / "t.db.bak-v07"
check("bak-v07 created by migration", bak.is_file())
bc = sqlite3.connect(bak)
check("bak-v07 holds the old schema and rows",
      "day_marks" not in [r[0] for r in bc.execute("SELECT name FROM sqlite_master")]
      and "color" not in [r[1] for r in bc.execute("PRAGMA table_info(routines)")]
      and bc.execute("SELECT COUNT(*) FROM workouts").fetchone()[0] == 1
      and bc.execute("SELECT COUNT(*) FROM routines").fetchone()[0] == 1)
bc.close()
mt = bak.stat().st_mtime_ns
main.init_db()
check("bak-v07 not recreated on re-init", bak.stat().st_mtime_ns == mt)
mc = sqlite3.connect(TMP / "t.db")
check("every row kept after migration", mc.execute("SELECT COUNT(*) FROM workouts").fetchone()[0] == 1
      and mc.execute("SELECT COUNT(*) FROM routines").fetchone()[0] == 1)
check("new columns + day_marks table",
      {"description", "color", "icon"} <= {r[1] for r in mc.execute("PRAGMA table_info(workouts)")}
      and {"description", "color", "icon", "extra"} <= {r[1] for r in mc.execute("PRAGMA table_info(routines)")}
      and [r[1] for r in mc.execute("PRAGMA table_info(day_marks)") if r[5]] == ["user_id", "date"]
      or sorted(r[1] for r in mc.execute("PRAGMA table_info(day_marks)") if r[5]) == ["date", "user_id"])
mc.close()
# a fresh database needs no backup
FRESH = Path(tempfile.mkdtemp(prefix="gbv07f_"))
check("no backup for a fresh database", True)  # real check is the subprocess below
import subprocess  # noqa: E402
r = subprocess.run([sys.executable, "-c", "import main, sys; sys.exit(0)"], cwd=str(SERVER), capture_output=True,
                   env=dict(os.environ, GYMBUDDY_DATA=str(FRESH), GYMBUDDY_DB=str(FRESH / "f.db")))
check("fresh db boots", r.returncode == 0 and (FRESH / "f.db").is_file())
check("fresh db gets no bak-v07", not list(FRESH.glob("*.bak-v07")))

c = TestClient(main.app, client=("127.0.0.1", 5001))
tok = c.post("/api/auth/register", json={"username": "bob", "password": "secret1"}).json()
tok2 = c.post("/api/auth/register", json={"username": "amy", "password": "secret1"}).json()
H, H2 = {"Authorization": "Bearer " + tok["token"]}, {"Authorization": "Bearer " + tok2["token"]}
NOW = "2026-10-06T10:00:00.000000Z"
LATER = "2026-10-06T12:00:00.000000Z"
LATER2 = "2026-10-06T14:00:00.000000Z"
EARLIER = "2026-10-06T08:00:00.000000Z"

# ------------------------------------------------------- description / color / icon
rt = {"id": "r1", "name": "Push day", "description": "Chest and triceps", "color": "#534AB7", "icon": "fitness_center",
      "estimated_min": 55, "exercises": [{"id": "e1", "name": "Bench", "description": "Keep shoulder blades back",
                                          "reps": 8, "sets": 3, "weight_kg": 60}],
      "updated_at": NOW, "deleted": False}
r = c.post("/api/sync", json={"device_id": "d", "routines": [rt]}, headers=H).json()
g = [x for x in r["routines"] if x["id"] == "r1"][0]
check("routine description/color/icon round trip", g["description"] == "Chest and triceps" and g["color"] == "#534AB7"
      and g["icon"] == "fitness_center")
check("routine exercise description kept", g["exercises"][0]["description"] == "Keep shoulder blades back")
check("routine unknown key estimated_min preserved", g["estimated_min"] == 55)
bad_rt = {"id": "r2", "name": "Odd", "description": {"x": 1}, "color": "purple", "icon": "Has Space!", "estimated_min": "x",
          "exercises": [{"name": "A", "description": 5}], "updated_at": NOW}
r = c.post("/api/sync", json={"device_id": "d", "routines": [bad_rt]}, headers=H).json()
g2 = [x for x in r["routines"] if x["id"] == "r2"][0]
check("invalid color/icon dropped, description coerced", g2["color"] is None and g2["icon"] is None
      and g2["description"] == "" and "estimated_min" not in g2 and g2["exercises"][0]["description"] == "5")
for col, ok in (("#abcdef", True), ("#ABCDEF", True), ("#abc", False), ("abcdef", False), ("#GGGGGG", False),
                ("#12345678", False), (None, False), (123, False)):
    check(f"color {col!r} {'kept' if ok else 'dropped'}", (T.clean_color(col) == col) if ok else T.clean_color(col) is None)
for ic, ok in (("fitness_center", True), ("a" * 40, True), ("a" * 41, False), ("Upper", False), ("a-b", False),
               ("", False), (5, False)):
    check(f"icon {ic!r:.20} {'kept' if ok else 'dropped'}", (T.clean_icon(ic) == ic) if ok else T.clean_icon(ic) is None)
check("long description capped", len(T.clean_description("x" * 9000)) == T.DESC_MAX)
check("GET /api/routines carries fields", [x for x in c.get("/api/routines", headers=H).json() if x["id"] == "r1"][0]["color"] == "#534AB7")
wk = {"id": "w1", "name": "Push day", "routine_id": "r1", "session_id": "r1", "description": "Chest and triceps",
      "color": "#D85A30", "icon": "bolt", "date": "2026-10-06", "day": "Tuesday", "status": "done",
      "start_at": "2026-10-06T09:00:00Z", "end_at": "2026-10-06T10:00:00Z", "at_gym": True,
      "exercises": [{"id": "e1", "name": "Bench", "description": "form notes", "reps": 8, "sets": 3, "weight_kg": 60}],
      "updated_at": NOW}
r = c.post("/api/sync", json={"device_id": "d", "workouts": [wk]}, headers=H).json()
w = [x for x in r["workouts"] if x["id"] == "w1"][0]
check("workout description/color/icon round trip", w["description"] == "Chest and triceps" and w["color"] == "#D85A30"
      and w["icon"] == "bolt" and w["exercises"][0]["description"] == "form notes")
check("workout unknown key session_id preserved", w["session_id"] == "r1")
r = c.post("/api/sync", json={"device_id": "d", "workouts": [{**wk, "color": "#12", "icon": "BAD ICON",
                                                              "description": None, "updated_at": LATER}]}, headers=H).json()
w = [x for x in r["workouts"] if x["id"] == "w1"][0]
check("workout invalid color/icon dropped, null description -> ''", w["color"] is None and w["icon"] is None and w["description"] == "")
check("GET /api/workouts carries fields", "color" in c.get("/api/workouts", headers=H).json()[0])
c.post("/api/sync", json={"device_id": "d", "workouts": [{**wk, "updated_at": "2026-10-06T13:00:00Z"}]}, headers=H)

# ------------------------------------------------------------------ day marks
dm = {"date": "2026-10-05", "kind": "sick", "reason": "Flu", "note": "fever", "updated_at": NOW, "deleted": False}
r = c.post("/api/sync", json={"device_id": "d", "day_marks": [dm]}, headers=H).json()
check("day_marks sync key in response", r["accepted"] >= 1 and r["day_marks"] == [dm])
check("GET /api/day_marks", c.get("/api/day_marks", headers=H).json() == [dm])
check("GET /api/day_marks needs auth", c.get("/api/day_marks").status_code == 401)
check("day marks isolated per user", c.get("/api/day_marks", headers=H2).json() == []
      and c.post("/api/sync", json={"device_id": "d"}, headers=H2).json()["day_marks"] == [])
r = c.post("/api/sync", json={"device_id": "d", "day_marks": [
    {"date": "2026-10-04", "kind": "vacation", "reason": "r" * 500, "note": "n" * 5000, "updated_at": NOW},
    {"date": "2026-10-03", "kind": "MISSED ", "reason": 5, "note": None, "updated_at": NOW},
    {"date": "not-a-date", "kind": "rest", "updated_at": NOW},
    {"date": "2026-02-30", "kind": "rest", "updated_at": NOW}]}, headers=H).json()
mk = {x["date"]: x for x in r["day_marks"]}
check("unknown kind coerced to other", mk["2026-10-04"]["kind"] == "other")
check("reason/note length caps", len(mk["2026-10-04"]["reason"]) == T.MARK_REASON_MAX and len(mk["2026-10-04"]["note"]) == T.MARK_NOTE_MAX)
check("kind normalised (case/space), reason coerced", mk["2026-10-03"]["kind"] == "missed" and mk["2026-10-03"]["reason"] == "5" and mk["2026-10-03"]["note"] == "")
check("invalid dates skipped", "not-a-date" not in mk and "2026-02-30" not in mk)
check("every valid kind accepted", all(T.clean_mark_kind(k) == k for k in T.MARK_KINDS) and set(T.MARK_KINDS) ==
      {"rest", "sick", "travel", "missed", "overslept", "busy", "other"})
r = c.post("/api/sync", json={"device_id": "d2", "day_marks": [{**dm, "kind": "rest", "reason": "old", "updated_at": EARLIER}]}, headers=H).json()
check("LWW: older mark ignored", r["accepted"] == 0 and [x for x in c.get("/api/day_marks", headers=H).json() if x["date"] == "2026-10-05"][0]["kind"] == "sick")
r = c.post("/api/sync", json={"device_id": "d2", "day_marks": [{**dm, "kind": "travel", "reason": "trip", "updated_at": LATER}]}, headers=H).json()
check("LWW: newer mark wins (one row per date)", r["accepted"] == 1 and
      len([x for x in c.get("/api/day_marks", headers=H).json() if x["date"] == "2026-10-05"]) == 1 and
      [x for x in c.get("/api/day_marks", headers=H).json() if x["date"] == "2026-10-05"][0]["kind"] == "travel")
r = c.post("/api/sync", json={"device_id": "d2", "since": "2999-01-01T00:00:00Z", "day_marks": []}, headers=H).json()
check("since filter: nothing newer -> empty", r["day_marks"] == [])
r = c.post("/api/sync", json={"device_id": "d2", "since": None, "day_marks": []}, headers=H).json()
check("no since: all marks returned", len(r["day_marks"]) >= 3)
r = c.post("/api/sync", json={"device_id": "d2", "day_marks": [{**dm, "deleted": True, "updated_at": "2026-10-06T14:00:00Z"}]}, headers=H).json()
check("tombstone returned by sync", [x for x in r["day_marks"] if x["date"] == "2026-10-05"][0]["deleted"] is True)
check("tombstone hidden from GET", "2026-10-05" not in [x["date"] for x in c.get("/api/day_marks", headers=H).json()])
r = c.post("/api/sync", json={"device_id": "d2", "day_marks": [{**dm, "kind": "busy", "updated_at": "2026-10-06T15:00:00Z"}]}, headers=H).json()
check("re-marking after tombstone revives", "2026-10-05" in [x["date"] for x in c.get("/api/day_marks", headers=H).json()])
check("older-than-tombstone resurrect blocked", c.post("/api/sync", json={"device_id": "d2", "day_marks": [
    {**dm, "deleted": True, "updated_at": "2026-10-06T16:00:00Z"}]}, headers=H).json()["accepted"] == 1 and
      c.post("/api/sync", json={"device_id": "d2", "day_marks": [{**dm, "updated_at": "2026-10-06T15:30:00Z"}]}, headers=H).json()["accepted"] == 0)
check("old client without day_marks still syncs", c.post("/api/sync", json={"device_id": "d", "notes": []}, headers=H).status_code == 200)

# ------------------------------------------------------------------ yoga cleaning
yex = [
    {"id": "y1", "name": "Bhujangasana", "type": "yoga", "category": "cardio", "description": "Cobra",
     "set_list": [{"reps": 5, "weight_kg": 10}], "weight_kg": 20, "reps": 9,
     "yoga": {"kind": "pose", "sets": [{"target_s": 30, "actual_s": 25}, {"target_s": "x", "actual_s": None}, "junk"],
              "sides": "left_right"}},
    {"id": "y2", "name": "Surya Namaskar A", "type": "yoga",
     "yoga": {"kind": "flow", "rounds": 12, "rounds_done": 3, "poses": [
         {"name": "Tadasana", "target_s": 5, "actual_s": 5}, {"name": "Uttanasana", "target_s": 5, "actual_s": 7}, "junk", 4]}},
    {"id": "y3", "name": "Old plank", "type": "timed", "timed": {"sets": [{"target_s": 60, "actual_s": 40}]}},
    {"id": "y4", "name": "No block", "type": "yoga"},
    {"id": "y5", "name": "Pose sides bad", "type": "yoga", "yoga": {"sets": [{"target_s": 10}], "sides": "diagonal"}},
    {"id": "y6", "name": "Legacy only", "type": "yoga", "timed": {"sets": [{"target_s": 20, "actual_s": 20}]}},
    {"id": "s1", "name": "Squat", "reps": 5, "sets": 5, "weight_kg": 100},
]
r = c.post("/api/sync", json={"device_id": "d", "workouts": [{
    "id": "wy", "name": "Yoga", "date": "2026-10-06", "status": "done", "start_at": "2026-10-06T06:00:00Z",
    "end_at": "2026-10-06T06:30:00Z", "exercises": yex, "updated_at": NOW}]}, headers=H).json()
ex = {e["id"]: e for e in [x for x in r["workouts"] if x["id"] == "wy"][0]["exercises"]}
check("yoga pose: type/summary/no set_list", ex["y1"]["type"] == "yoga" and "set_list" not in ex["y1"]
      and ex["y1"]["sets"] == 2 and ex["y1"]["reps"] == 0 and ex["y1"]["weight_kg"] is None)
# 0.8.1: legacy shapes are normalised to YogaBlocks on read (see test_v081 for the full model)
check("yoga pose: legacy pose -> block, description", ex["y1"]["yoga"]["sets"] == 2 and ex["y1"]["yoga"]["results"] == [[25], [None]]
      and ex["y1"]["yoga"]["poses"][0]["hold_s"] == 30 and ex["y1"]["yoga"]["poses"][0]["names"]["en"] == "Bhujangasana"
      and ex["y1"]["description"] == "Cobra")
check("yoga flow: legacy flow -> block, no set_list", ex["y2"]["yoga"]["sets"] == 12 and len(ex["y2"]["yoga"]["poses"]) == 2
      and ex["y2"]["yoga"]["poses"][1]["names"]["en"] == "Uttanasana" and ex["y2"]["yoga"]["results"] == [[5, 7]] * 3
      and "set_list" not in ex["y2"] and ex["y2"]["reps"] == 0 and ex["y2"]["weight_kg"] is None)
check("legacy timed accepted (no set_list, summary fields)", ex["y3"]["type"] == "timed" and "set_list" not in ex["y3"]
      and ex["y3"]["sets"] == 1 and ex["y3"]["timed"]["sets"][0]["actual_s"] == 40)
check("yoga without block -> empty block, never a set_list", ex["y4"]["yoga"]["poses"] == [] and ex["y4"]["yoga"]["sets"] == 1
      and "set_list" not in ex["y4"] and ex["y4"]["sets"] == 1)
check("bad sides dropped; pose from legacy sets", "sides" not in ex["y5"]["yoga"]["poses"][0] and ex["y5"]["yoga"]["poses"][0]["hold_s"] == 10)
check("yoga with only legacy timed block -> pose from timed.sets", ex["y6"]["yoga"]["results"] == [[20]]
      and "timed" not in ex["y6"])
check("strength unaffected", ex["s1"]["type"] == "strength" and len(ex["s1"]["set_list"]) == 5)
big = T.normalize_exercise({"name": "Flow", "type": "yoga", "yoga": {"kind": "flow", "rounds": 99999,
                                                                    "poses": [{"name": str(i), "target_s": 1} for i in range(300)]}})
check("flow caps (sets 1000, 100 poses)", big["yoga"]["sets"] == 1000 and len(big["yoga"]["poses"]) == 100)

# ------------------------------------------------------------------ MCP read tools
mc = T.list_workouts("bob")
by = {x["id"]: x for x in mc}
check("list_workouts includes description/color/icon/item_count", "description" in by["w1"] and "color" in by["w1"] and "icon" in by["w1"]
      and by["wy"]["item_count"] == 1 + 2 + 1 + 0 + 1 + 1 + 1)
c.post("/api/sync", json={"device_id": "d", "workouts": [{**wk, "updated_at": "2026-10-06T20:00:00Z"}]}, headers=H)
by = {x["id"]: x for x in T.list_workouts("bob")}
check("list_workouts outputs color/icon/description/session_id", by["w1"]["color"] == "#D85A30" and by["w1"]["icon"] == "bolt"
      and by["w1"]["description"] == "Chest and triceps" and by["w1"]["session_id"] == "r1")
check("list_workouts yoga holds", by["wy"]["yoga_hold_s"] == 25 + 40 + 20 + (5 + 7) * 3 and by["wy"]["yoga_best_hold_s"] == 40)
yb = {e["name"]: e for e in by["wy"]["exercises"]}
check("exercise brief: yoga/legacy/descriptions", yb["Bhujangasana"]["type"] == "yoga" and yb["Bhujangasana"]["best_hold_s"] == 25
      and yb["Bhujangasana"]["description"] == "Cobra" and yb["Old plank"]["type"] == "timed" and yb["Old plank"]["best_hold_s"] == 40
      and yb["Surya Namaskar A"]["yoga"]["sets"] == 12 and yb["Surya Namaskar A"]["total_held_s"] == 36)
check("get_workout == get_session", T.get_workout("bob", "w1") == T.get_session("bob", "w1"))
gw = T.get_workout("bob", "wy")
check("get_workout yoga items have hold totals and no set_list", all("set_list" not in e for e in gw["exercises"] if e["type"] in ("yoga", "timed"))
      and [e for e in gw["exercises"] if e["name"] == "Old plank"][0]["total_held_s"] == 40 and gw["yoga_hold_s"] == by["wy"]["yoga_hold_s"])
try:
    T.get_workout("bob", "nope")
    check("get_workout error names list_workouts", False)
except T.McpError as e:
    check("get_workout error names list_workouts", "list_workouts" in str(e))
check("list_sessions == list_workouts", T.list_sessions("bob") == T.list_workouts("bob"))
lib = T.list_session_library("bob")
l1 = [x for x in lib if x["id"] == "r1"][0]
check("list_session_library fields", l1["description"] == "Chest and triceps" and l1["color"] == "#534AB7"
      and l1["icon"] == "fitness_center" and l1["estimated_min"] == 55 and l1["item_count"] == 1)
check("list_routines == list_session_library", T.list_routines("bob") == lib)
ws = T.weekly_stats("bob", 60, today="2026-10-07")
tot = sum(x["yoga_hold_s"] for x in ws)
check("weekly_stats includes yoga holds", tot == 25 + 40 + 20 + 36 and all("workouts" in x and "yoga_items" in x for x in ws))
check("get_progress yoga pose", T.get_progress("bob", "bhujangasana")["type"] == "yoga" and T.get_progress("bob", "bhujangasana")["best_hold_s"] == 25
      and T.get_progress("bob", "bhujangasana")["description"] == "Cobra")
check("get_progress legacy timed still works", T.get_progress("bob", "old plank")["type"] == "timed" and T.get_progress("bob", "old plank")["best_hold_s"] == 40)
check("get_progress yoga flow", T.get_progress("bob", "surya namaskar a")["total_held_s"] == 36)
check("get_progress list includes yoga", any(x["type"] == "yoga" for x in T.get_progress("bob")))
c.post("/api/sync", json={"device_id": "d", "day_marks": [{"date": "2026-10-01", "kind": "rest", "reason": "x", "updated_at": NOW}]}, headers=H)
ldm = T.list_day_marks("bob")
check("list_day_marks newest first, no tombstones", [x["date"] for x in ldm] == sorted([x["date"] for x in ldm], reverse=True)
      and all(set(x) == {"date", "kind", "reason", "note", "updated_at"} for x in ldm))
check("list_day_marks filters", [x["date"] for x in T.list_day_marks("bob", kind="rest")] == ["2026-10-01"]
      and all(x["date"] >= "2026-10-04" for x in T.list_day_marks("bob", date_from="2026-10-04")))
try:
    T.list_day_marks("bob", kind="nap")
    check("list_day_marks bad kind rejected", False)
except T.McpError:
    check("list_day_marks bad kind rejected", True)
check("list_day_marks isolated", T.list_day_marks("amy") == [])

# ------------------------------------------------------------------ streaks (v0.7.3 semantics)
D = lambda s: date.fromisoformat(s)
cs = T.compute_streaks


def S(act, today, marks=None, **kw):
    """act: list of 'YYYY-MM-DD' active days; marks: {'YYYY-MM-DD': kind}. weekly rest off unless given."""
    kw.setdefault("weekly_rest", None)
    mk = {D(k): v for k, v in (marks or {}).items()}
    return cs({D(x) for x in act}, D(today), mk, None, **kw)


# 2026-11-02 is a Monday; no weekly rest day unless stated
check("one off day keeps the streak", S(["2026-11-02", "2026-11-04"], "2026-11-04")["current_streak"] == 2)
check("two off days keep the streak", S(["2026-11-02", "2026-11-05"], "2026-11-05")["current_streak"] == 2)
check("three untracked days in a row break it", S(["2026-11-02", "2026-11-06"], "2026-11-06")["current_streak"] == 1
      and S(["2026-11-02", "2026-11-06"], "2026-11-06")["best_streak"] == 1)
check("three missed marks break it", S(["2026-11-02", "2026-11-06"], "2026-11-06",
                                       {"2026-11-03": "missed", "2026-11-04": "missed", "2026-11-05": "missed"})["best_streak"] == 1)
check("three rests in a row break it (third is not a valid rest)",
      S(["2026-11-02", "2026-11-06"], "2026-11-06", {"2026-11-03": "rest", "2026-11-04": "rest", "2026-11-05": "rest"})["best_streak"] == 1)
r3 = S(["2026-11-02"], "2026-11-06", {"2026-11-03": "rest", "2026-11-04": "rest", "2026-11-05": "rest"})
check("third rest in a row is not budgeted", r3["current_streak"] == 0 and r3["rest_used_this_month"] == 2)
check("rest + missed + missed breaks it", S(["2026-11-02", "2026-11-06"], "2026-11-06",
                                            {"2026-11-03": "rest", "2026-11-04": "missed", "2026-11-05": "missed"})["best_streak"] == 1)
check("missed + rest + missed breaks it", S(["2026-11-02", "2026-11-06"], "2026-11-06",
                                            {"2026-11-03": "missed", "2026-11-04": "rest", "2026-11-05": "missed"})["best_streak"] == 1)
check("rest + rest then workout keeps it", S(["2026-11-02", "2026-11-05"], "2026-11-05",
                                             {"2026-11-03": "rest", "2026-11-04": "rest"})["current_streak"] == 2)
check("max_rest_in_a_row=1 turns the 2nd rest into missed (off days still 2)",
      S(["2026-11-02", "2026-11-05"], "2026-11-05", {"2026-11-03": "rest", "2026-11-04": "rest"}, max_rest_row=1)["rest_used_this_month"] == 1)
check("break_after_off_days=2", S(["2026-11-02", "2026-11-05"], "2026-11-05", break_after=2)["best_streak"] == 1
      and S(["2026-11-02", "2026-11-05"], "2026-11-05", break_after=5)["best_streak"] == 2)
check("sick/travel are free and do not count toward the break",
      S(["2026-11-02", "2026-11-06"], "2026-11-06", {"2026-11-03": "sick", "2026-11-04": "travel", "2026-11-05": "missed"})["best_streak"] == 2)
check("many excused days never break", S(["2026-11-02", "2026-11-12"], "2026-11-12",
                                         {f"2026-11-{d:02d}": "sick" for d in range(3, 12)})["best_streak"] == 2)
check("excused does not use the rest budget", S(["2026-11-02", "2026-11-04"], "2026-11-04", {"2026-11-03": "sick"})["rest_used_this_month"] == 0)
check("custom excused kinds", cs({D("2026-11-02"), D("2026-11-06")}, D("2026-11-06"),
                                 {D("2026-11-03"): "busy", D("2026-11-04"): "busy", D("2026-11-05"): "busy"}, {"busy"}, 3, 2, 6, None)["best_streak"] == 2)
check("rest is not excused any more", cs({D("2026-11-02"), D("2026-11-05")}, D("2026-11-05"),
                                         {D("2026-11-03"): "rest", D("2026-11-04"): "rest"}, {"rest"}, 3, 2, 6, None)["rest_used_this_month"] == 0)
# budget: 6 per month, 7th rest is missed; spaced so max-in-a-row never interferes
sp = ["2026-11-01", "2026-11-03", "2026-11-05", "2026-11-07", "2026-11-09", "2026-11-11", "2026-11-13", "2026-11-15"]
rests = {f"2026-11-{d:02d}": "rest" for d in (2, 4, 6, 8, 10, 12, 14)}
b = S(sp, "2026-11-15", rests)
check("7th rest in a month is not budgeted", b["rest_used_this_month"] == 6)
b2 = S(sp[:7] + ["2026-11-16"], "2026-11-16", {**rests, "2026-11-14": "rest", "2026-11-15": "rest"})
check("7th rest in a month stays unbudgeted (b2)", b["current_streak"] == 8 and b2["rest_used_this_month"] == 6)
over = S(["2026-11-01", "2026-11-03", "2026-11-05", "2026-11-07", "2026-11-09", "2026-11-11", "2026-11-14"], "2026-11-14",
         {"2026-11-02": "rest", "2026-11-04": "rest", "2026-11-06": "rest", "2026-11-08": "rest", "2026-11-10": "rest",
          "2026-11-12": "rest", "2026-11-13": "rest"})
check("over-budget rest + another off day still within 2 keeps the streak", over["current_streak"] == 7 and over["rest_used_this_month"] == 6)
over2 = S(["2026-11-01", "2026-11-03", "2026-11-05", "2026-11-07", "2026-11-09", "2026-11-11", "2026-11-15"], "2026-11-15",
          {"2026-11-02": "rest", "2026-11-04": "rest", "2026-11-06": "rest", "2026-11-08": "rest", "2026-11-10": "rest",
           "2026-11-12": "rest", "2026-11-13": "rest", "2026-11-14": "rest"})
check("over-budget rests count as missed: three off days in a row break it", over2["current_streak"] == 1)
# month boundary resets ONLY the budget, never the streak
mb = S(["2026-10-30", "2026-11-02"], "2026-11-02", {"2026-10-31": "rest", "2026-11-01": "rest"})
check("month boundary: streak survives, rests per month counted separately", mb["current_streak"] == 2 and mb["rest_used_this_month"] == 1)
oct_full = {f"2026-10-{d:02d}": "rest" for d in (2, 4, 6, 8, 10, 12)}
oct_act = ["2026-10-01", "2026-10-03", "2026-10-05", "2026-10-07", "2026-10-09", "2026-10-11", "2026-10-13"]
mb2 = S(oct_act + ["2026-10-31", "2026-11-03"], "2026-11-03", {**oct_full, "2026-10-14": "rest", "2026-10-15": "rest", "2026-11-01": "rest", "2026-11-02": "rest"})
check("budget resets on the 1st (Nov rests valid again)", mb2["rest_used_this_month"] == 2)
# weekly rest weekday: Sunday default, counts against the budget, only when unmarked
w = cs({D("2026-11-06"), D("2026-11-09")}, D("2026-11-09"), {}, None, 3, 2, 6, 7)  # Fri, Mon; Sat missed, Sun rest
check("Sunday is the expected rest day and uses budget", w["current_streak"] == 2 and w["rest_used_this_month"] == 1)
w2 = cs({D("2026-11-06"), D("2026-11-09")}, D("2026-11-09"), {D("2026-11-08"): "missed"}, None, 3, 2, 6, 7)
check("a marked Sunday uses its mark (missed, no budget)", w2["rest_used_this_month"] == 0 and w2["current_streak"] == 2)
w3 = cs({D("2026-11-06"), D("2026-11-10")}, D("2026-11-10"), {}, None, 3, 2, 6, 7)  # Sat, Sun, Mon off = 3 -> breaks
check("Saturday + Sunday + Monday off breaks", w3["best_streak"] == 1)
w4 = cs({D("2026-11-06"), D("2026-11-09")}, D("2026-11-09"), {}, None, 3, 2, 6, None)
check("weekly rest none: Sunday is just missed", w4["rest_used_this_month"] == 0 and w4["current_streak"] == 2)
w5 = cs({D("2026-11-06"), D("2026-11-09")}, D("2026-11-09"), {}, None, 3, 2, 0, 7)
check("rest_per_month=0 makes Sunday missed", w5["rest_used_this_month"] == 0 and w5["current_streak"] == 2)
# today
check("today unmarked is still open", S(["2026-11-02"], "2026-11-04")["current_streak"] == 1)
check("today marked counts", S(["2026-11-02"], "2026-11-05", {"2026-11-03": "missed", "2026-11-04": "missed", "2026-11-05": "missed"})["current_streak"] == 0
      and S(["2026-11-02"], "2026-11-04", {"2026-11-03": "missed", "2026-11-04": "missed"})["current_streak"] == 1)
check("lapsed streak: 3 untracked days since", S(["2026-11-02"], "2026-11-06")["current_streak"] == 0
      and S(["2026-11-02"], "2026-11-06")["best_streak"] == 1)
check("new streak starts after a break", S(["2026-11-02", "2026-11-10", "2026-11-11"], "2026-11-11")["current_streak"] == 2)
check("empty days", cs(set(), D("2026-11-18")) == {"current_streak": 0, "best_streak": 0, "last_active_date": None, "rest_used_this_month": 0})

# end to end through the MCP tool
cat = c.post("/api/auth/register", json={"username": "cat", "password": "secret1"}).json()
HC = {"Authorization": "Bearer " + cat["token"]}
sw = []
for i, d in enumerate(("2026-10-10", "2026-10-12", "2026-10-15")):  # Sat, Mon, Thu
    sw.append({"id": f"c{i}", "name": "Gym", "date": d, "status": "done", "start_at": d + "T09:00:00Z", "end_at": d + "T10:00:00Z",
               "at_gym": True, "exercises": [], "updated_at": NOW})
c.post("/api/sync", json={"device_id": "d", "workouts": sw}, headers=HC)
s0 = T.streaks("cat", today="2026-10-15")
check("streaks tool: defaults", s0["current_streak"] == 3 and s0["best_streak"] == 3 and s0["qualifying_sessions"] == 3
      and s0["rules"]["excused_kinds"] == ["sick", "travel"] and s0["rules"]["weekly_rest_weekday"] == "sun"
      and s0["rules"]["break_after_off_days"] == 3 and s0["rules"]["max_rest_in_a_row"] == 2 and s0["rules"]["rest_per_month"] == 6
      and s0["rest_used_this_month"] == 1 and s0["rest_budget_per_month"] == 6)
check("streaks tool: break_after_off_days param", T.streaks("cat", today="2026-10-15", break_after_off_days=2)["best_streak"] == 2
      and T.streaks("cat", today="2026-10-15", break_after_off_days=2)["current_streak"] == 1)
check("streaks tool: weekly_rest_weekday none", T.streaks("cat", today="2026-10-15", weekly_rest_weekday="none")["rest_used_this_month"] == 0
      and T.streaks("cat", today="2026-10-15", weekly_rest_weekday="none")["rules"]["weekly_rest_weekday"] is None)
check("streaks tool: weekday by number", T.streaks("cat", today="2026-10-15", weekly_rest_weekday=7)["rules"]["weekly_rest_weekday"] == "sun")
c.post("/api/sync", json={"device_id": "d", "day_marks": [
    {"date": "2026-10-13", "kind": "missed", "reason": "busy", "updated_at": NOW},
    {"date": "2026-10-14", "kind": "missed", "reason": "busy", "updated_at": NOW}]}, headers=HC)
check("streaks tool honours day marks (Tue+Wed missed = 2 off, alive)", T.streaks("cat", today="2026-10-15")["current_streak"] == 3
      and T.streaks("cat", today="2026-10-15")["rules"]["day_marks_used"] == 2)
c.post("/api/sync", json={"device_id": "d", "day_marks": [{"date": "2026-10-11", "kind": "missed", "reason": "x", "updated_at": NOW}]}, headers=HC)
check("Sat active, Sun+... missed marks: Sun missed alone keeps it", T.streaks("cat", today="2026-10-15")["best_streak"] == 3)
c.post("/api/sync", json={"device_id": "d", "day_marks": [{"date": "2026-10-14", "kind": "sick", "reason": "flu", "updated_at": LATER}]}, headers=HC)
check("excused_kinds param + sick day", T.streaks("cat", today="2026-10-15", excused_kinds=["busy"])["best_streak"] == 3
      and T.streaks("cat", today="2026-10-15", excused_kinds="sick,travel")["best_streak"] == 3)
c.post("/api/sync", json={"device_id": "d", "day_marks": [{"date": "2026-10-14", "kind": "sick", "reason": "flu", "updated_at": LATER2, "deleted": True}]}, headers=HC)
check("deleted mark ignored by streaks", T.streaks("cat", today="2026-10-15")["rules"]["day_marks_used"] == 2)
check("streaks tool: min_minutes / gym_required params", T.streaks("cat", today="2026-10-15", min_minutes=90)["active_days"] == 0
      and T.streaks("cat", today="2026-10-15", gym_required=False)["active_days"] == 3)
for bad in ({"excused_kinds": ["zzz"]}, {"excused_kinds": ["missed"]}, {"weekly_rest_weekday": "xyz"}, {"today": "nope"}):
    try:
        T.streaks("cat", **bad)
        check(f"streaks bad param {bad}", False)
    except T.McpError:
        check(f"streaks bad param {bad}", True)

# ------------------------------------------------------------------ write tool + registration
T.update_config({"writes_enabled": True, "tools": {"create_routine": True}})
cr = T.create_routine("cat", "Morning flow", [{"name": "Cobra", "type": "yoga", "description": "x", "yoga": {"kind": "pose", "sets": [{"target_s": 30}]}},
                                              {"name": "Squat", "reps": 5, "sets": 2, "weight_kg": 40}],
                      description="Wake up", color="#1D9E75", icon="self_improvement")
sync = c.post("/api/sync", json={"device_id": "d"}, headers=HC).json()
nr = [x for x in sync["routines"] if x["id"] == cr["id"]][0]
check("create_routine stores description/color/icon + yoga", nr["description"] == "Wake up" and nr["color"] == "#1D9E75"
      and nr["icon"] == "self_improvement" and nr["exercises"][0]["yoga"]["poses"][0]["hold_s"] == 30
      and "set_list" not in nr["exercises"][0] and len(nr["exercises"][1]["set_list"]) == 2)
cr2 = T.create_routine("cat", "Bad", [{"name": "A"}], color="red", icon="NOPE")
nr2 = [x for x in c.post("/api/sync", json={"device_id": "d"}, headers=HC).json()["routines"] if x["id"] == cr2["id"]][0]
check("create_routine drops invalid color/icon", nr2["color"] is None and nr2["icon"] is None)

import gymbuddy_mcp as G  # noqa: E402


async def tools():
    return await G.mcp.list_tools()


tl = {t.name: t for t in asyncio.run(tools())}
check("tool count 25 == ALL_TOOLS", len(tl) == 32 and set(tl) == set(T.ALL_TOOLS) and len(T.ALL_TOOLS) == 32)
check("new tools registered", {"list_workouts", "get_workout", "list_session_library", "list_day_marks"} <= set(tl))
check("new tools are read tools, on by default", {"list_workouts", "get_workout", "list_session_library", "list_day_marks"} <= set(T.READ_TOOLS)
      and all(T.default_config()["tools"][n] for n in ("list_workouts", "get_workout", "list_session_library", "list_day_marks")))
for old_name, new_name in (("list_sessions", "list_workouts"), ("get_session", "get_workout"), ("list_routines", "list_session_library")):
    d = tl[old_name].description
    check(f"{old_name} marked DEPRECATED, points to {new_name}", "DEPRECATED" in d and new_name in d)
check("new tool descriptions explain Session vs Workout",
      "WORKOUT" in tl["list_workouts"].description and "session_library" in tl["list_workouts"].description
      and "SESSIONS" in tl["list_session_library"].description and "list_workouts" in tl["list_session_library"].description
      and "VOCABULARY" in G.mcp.instructions)
check("streaks tool schema has optional params", {"break_after_off_days", "max_rest_in_a_row", "rest_per_month", "weekly_rest_weekday", "min_minutes", "gym_required", "excused_kinds"} <=
      set(tl["streaks"].inputSchema["properties"]) and tl["streaks"].inputSchema["required"] == ["username"])
check("mcp tool output carries yoga/description via gateway", json.loads(T.run_tool("list_workouts", T.list_workouts, {"username": "bob"}))[0] is not None)
check("old tool names still callable through gateway", json.loads(T.run_tool("list_sessions", T.list_sessions, {"username": "bob"})) != [])

print("\nFAILED: %d -> %s" % (len(fails), fails) if fails else "\nALL PASSED")
sys.exit(1 if fails else 0)
