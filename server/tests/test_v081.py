"""v0.8.1 'Yoga' server tests: session/workout kind gym|yoga, top-level YogaBlock, yoga block items, lenient
cleaning (names per script, clamps, results shape), legacy 0.7.0 shapes normalised on read, no schema change
(no backup needed), MCP outputs with yoga totals, create_routine yoga, purge unaffected. Temp data only
(GYMBUDDY_DATA/GYMBUDDY_DB); in-process; port label 8021 (no socket is opened). No wall-clock dependence.
Run: server\\.venv\\Scripts\\python.exe server\\tests\\test_v081.py"""
import asyncio
import json
import os
import sqlite3
import sys
import tempfile
from pathlib import Path

TMP = Path(tempfile.mkdtemp(prefix="gbv081_"))
os.environ["GYMBUDDY_DATA"] = str(TMP)
os.environ["GYMBUDDY_DB"] = str(TMP / "t.db")
os.environ["GYMBUDDY_PORT"] = "8021"
SERVER = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SERVER))

from fastapi.testclient import TestClient  # noqa: E402
import main  # noqa: E402
import mcp_tools as T  # noqa: E402

assert str(T.DATA) == str(TMP)
fails = []

SA_TADA = "ताडासन"
TE_TADA = "తాడాసనం"
TE_MINE = "నా ఆసనం"
SA_SAVA = "शवासन"


def check(name, cond):
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)


c = TestClient(main.app, client=("127.0.0.1", 5001))
ra = c.post("/api/auth/register", json={"username": "bob", "password": "secret1"}).json()
H = {"Authorization": "Bearer " + ra["token"]}
UID = ra["user"]["id"]
A = {"X-Admin-Token": (TMP / "admin_token").read_text().strip()}
T1 = "2026-10-06T10:00:00.000000Z"


def sync(body):
    r = c.post("/api/sync", json={"device_id": "d", **body}, headers=H)
    assert r.status_code == 200, r.text
    return r.json()


def pose(en, hold=30, **kw):
    return {"key": None, "names": {"sa": "", "te": "", "en": en}, "hold_s": hold, "description": "", **kw}


# ------------------------------------------------------------------ schema
check("no schema change: no bak-v09 backup", not list(TMP.glob("*.bak-v09")))
cn = sqlite3.connect(TMP / "t.db")
check("kind/yoga live in the extra column (no new columns)", "kind" not in [r[1] for r in cn.execute("PRAGMA table_info(routines)")])
cn.close()

# ------------------------------------------------------------------ sessions: kind + yoga block
blk = {"poses": [
    {"key": "tadasana", "names": {"sa": " " + SA_TADA + " ", "te": TE_TADA, "en": "Mountain", "xx": "dropped"}, "hold_s": 30,
     "description": "stand", "future": 7},
    {"key": None, "names": {"te": TE_MINE}, "hold_s": 0},
    {"names": "Cobra", "hold_s": 99999999},
    {"names": {"sa": {"x": 1}, "te": None, "en": ""}, "hold_s": "x"},
    "junk", 4],
    "sets": 3, "transition_s": 8, "results": [[30, None], [28, 10, 7, 9, 99], "junk", [1, 2, 3, 4], [5]], "extra_top": "kept"}
r = sync({"routines": [
    {"id": "ry", "name": "Morning", "kind": "yoga", "yoga": blk, "exercises": [], "updated_at": T1},
    {"id": "rg", "name": "Push", "updated_at": T1, "exercises": [{"id": "x", "name": "Bench", "reps": 5, "sets": 2, "weight_kg": 50}]},
    {"id": "rk", "name": "Bad kind", "kind": "pilates", "yoga": blk, "updated_at": T1},
    {"id": "rn", "name": "Yoga no block", "kind": "yoga", "updated_at": T1}]})
rt = {x["id"]: x for x in r["routines"]}
y = rt["ry"]["yoga"]
check("yoga session kind + block", rt["ry"]["kind"] == "yoga" and rt["ry"]["exercises"] == [])
check("names cleaned per script, stripped, unknown script dropped", y["poses"][0]["names"] == {"sa": SA_TADA, "te": TE_TADA, "en": "Mountain"})
check("custom pose: only user's language, hold_s>=1, key null", y["poses"][1]["names"] == {"sa": "", "te": TE_MINE, "en": ""}
      and y["poses"][1]["key"] is None and y["poses"][1]["hold_s"] == 1)
check("bare string name -> en; hold clamped to a day", y["poses"][2]["names"]["en"] == "Cobra" and y["poses"][2]["hold_s"] == 86400)
check("nameless pose gets a placeholder; bad hold -> default", y["poses"][3]["names"]["en"] == "Pose 4" and y["poses"][3]["hold_s"] == 30)
check("junk poses dropped", len(y["poses"]) == 4)
check("pose unknown keys + dictionary key preserved", y["poses"][0]["key"] == "tadasana" and y["poses"][0]["future"] == 7
      and y["poses"][0]["description"] == "stand")
check("sets/transition kept; block unknown key preserved", y["sets"] == 3 and y["transition_s"] == 8 and y["extra_top"] == "kept")
check("results shape-checked (rows<=sets, padded/cut to poses, junk row -> nulls)", y["results"] == [
    [30, None, None, None], [28, 10, 7, 9], [None] * 4])
check("gym session default kind, no yoga key", rt["rg"]["kind"] == "gym" and "yoga" not in rt["rg"])
check("bad kind -> gym and yoga dropped", rt["rk"]["kind"] == "gym" and "yoga" not in rt["rk"])
check("yoga session without block -> empty block", rt["rn"]["yoga"] == {"poses": [], "sets": 1, "transition_s": 5, "results": None})
check("GET /api/routines carries kind/yoga", {x["id"]: x for x in c.get("/api/routines", headers=H).json()}["ry"]["yoga"] == y)

# clamps and defaults
r = sync({"routines": [{"id": "rc", "name": "Clamp", "kind": "yoga", "updated_at": T1,
                        "yoga": {"poses": [pose("A")], "sets": 0, "transition_s": -3, "results": "nope"}},
                       {"id": "rc2", "name": "Clamp2", "kind": "yoga", "updated_at": T1,
                        "yoga": {"poses": [pose("A")], "sets": 5000, "transition_s": 99999, "results": [[1.5, True, "5", -2]]}},
                       {"id": "rc3", "name": "Clamp3", "kind": "yoga", "updated_at": T1,
                        "yoga": {"poses": [pose("A")] * 150}}]})
rc = {x["id"]: x["yoga"] for x in r["routines"] if x["id"].startswith("rc")}
check("sets>=1, transition>=0, bad results -> null", rc["rc"]["sets"] == 1 and rc["rc"]["transition_s"] == 0 and rc["rc"]["results"] is None)
check("sets<=1000, transition<=3600, cells coerced", rc["rc2"]["sets"] == 1000 and rc["rc2"]["transition_s"] == 3600
      and rc["rc2"]["results"] == [[1]])
check("poses capped at 100, default transition 5", len(rc["rc3"]["poses"]) == 100 and rc["rc3"]["transition_s"] == 5)

# ------------------------------------------------------------------ workouts + yoga block item
wk = {"id": "wy", "name": "Yoga day", "date": "2026-10-06", "status": "done", "start_at": "2026-10-06T06:00:00Z",
      "end_at": "2026-10-06T06:30:00Z", "kind": "yoga", "routine_id": "ry", "updated_at": T1,
      "yoga": {"poses": [pose("Tadasana", 30), pose("Bhujangasana", 20)], "sets": 2, "transition_s": 5,
               "results": [[30, 20], [30, 15]]}}
wg = {"id": "wg", "name": "Gym + block", "date": "2026-10-05", "status": "done", "start_at": "2026-10-05T06:00:00Z",
      "end_at": "2026-10-05T07:00:00Z", "updated_at": T1, "mystery": {"a": 1},
      "exercises": [{"id": "e1", "name": "Squat", "reps": 5, "sets": 3, "weight_kg": 100},
                    {"id": "e2", "name": "Cool down", "type": "yoga", "set_list": [{"reps": 1}], "category": "cardio",
                     "yoga": {"poses": [pose("Balasana", 60)], "sets": 1, "results": [[55]]}}]}
r = sync({"workouts": [wk, wg]})
ww = {x["id"]: x for x in r["workouts"]}
check("yoga workout: kind + block + unchanged scalars", ww["wy"]["kind"] == "yoga" and ww["wy"]["yoga"]["results"] == [[30, 20], [30, 15]]
      and ww["wy"]["routine_id"] == "ry" and ww["wy"]["exercises"] == [])
check("gym workout default kind; unknown keys preserved", ww["wg"]["kind"] == "gym" and ww["wg"]["mystery"] == {"a": 1})
e2 = ww["wg"]["exercises"][1]
check("yoga item: type yoga, block, never a set_list", e2["type"] == "yoga" and "set_list" not in e2 and e2["yoga"]["results"] == [[55]]
      and e2["sets"] == 1 and e2["weight_kg"] is None)
check("strength item unaffected", ww["wg"]["exercises"][0]["type"] == "strength" and len(ww["wg"]["exercises"][0]["set_list"]) == 3)
check("GET /api/workouts carries kind/yoga", {x["id"]: x for x in c.get("/api/workouts", headers=H).json()}["wy"]["yoga"] == ww["wy"]["yoga"])
sync({"workouts": [{**wk, "yoga": {"poses": [pose("Tadasana")], "sets": 1}, "updated_at": "2026-10-06T09:00:00.000000Z"}]})
check("LWW: older yoga edit ignored", {x["id"]: x for x in c.get("/api/workouts", headers=H).json()}["wy"]["yoga"]["sets"] == 2)

# ------------------------------------------------------------------ legacy 0.7.0 shapes on read
cn = sqlite3.connect(TMP / "t.db")
legacy = [
    {"id": "l1", "name": "Plank", "type": "yoga", "description": "core",
     "yoga": {"kind": "pose", "sets": [{"target_s": 45, "actual_s": 40}, {"target_s": 60, "actual_s": None}], "sides": "left_right"}},
    {"id": "l2", "name": "Surya", "type": "yoga", "yoga": {"kind": "flow", "rounds": 4, "rounds_done": 2, "poses": [
        {"name": "Tadasana", "target_s": 5, "actual_s": 5}, {"name": "Uttanasana", "target_s": 6, "actual_s": 7}]}},
    {"id": "l3", "name": "Flow plan", "type": "yoga", "yoga": {"kind": "flow", "rounds": 12, "poses": [{"name": "A", "target_s": 8}]}},
    {"id": "l4", "name": "Old hold", "type": "timed", "timed": {"sets": [{"target_s": 90, "actual_s": 80}]}},
    {"id": "l5", "name": "Timed as yoga", "type": "yoga", "timed": {"sets": [{"target_s": 20, "actual_s": 20}]}},
]
cn.execute("INSERT INTO workouts(id,user_id,name,date,start_at,end_at,status,exercises,updated_at,server_modified) "
           "VALUES('wl',?,'Legacy','2026-10-04','2026-10-04T06:00:00Z','2026-10-04T07:00:00Z','done',?,?,?)",
           (UID, json.dumps(legacy), T1, T1))
cn.execute("INSERT INTO routines(id,user_id,name,exercises,updated_at,server_modified) VALUES('rl',?,'Legacy plan',?,?,?)",
           (UID, json.dumps(legacy[:3]), T1, T1))
cn.commit()
cn.close()
rd = sync({})
le = {e["id"]: e for e in {x["id"]: x for x in rd["workouts"]}["wl"]["exercises"]}
p0 = le["l1"]["yoga"]["poses"][0]
check("legacy pose -> one-pose block (hold = first target, sets = len, results from actual)",
      le["l1"]["yoga"]["sets"] == 2 and len(le["l1"]["yoga"]["poses"]) == 1 and p0["hold_s"] == 45
      and p0["names"]["en"] == "Plank" and le["l1"]["yoga"]["results"] == [[40], [None]]
      and "kind" not in le["l1"]["yoga"] and "sides" not in le["l1"]["yoga"] and le["l1"]["description"] == "core")
check("legacy flow -> block (sets = rounds, names.en = name, results when present)",
      le["l2"]["yoga"]["sets"] == 4 and [p["names"]["en"] for p in le["l2"]["yoga"]["poses"]] == ["Tadasana", "Uttanasana"]
      and [p["hold_s"] for p in le["l2"]["yoga"]["poses"]] == [5, 6] and le["l2"]["yoga"]["results"] == [[5, 7], [5, 7]])
check("legacy flow without actuals -> results null", le["l3"]["yoga"]["sets"] == 12 and le["l3"]["yoga"]["results"] is None)
check("legacy timed stays type timed, no set_list", le["l4"]["type"] == "timed" and "set_list" not in le["l4"])
check("yoga + only timed block -> block", le["l5"]["yoga"]["results"] == [[20]] and "timed" not in le["l5"])
rl = {x["id"]: x for x in rd["routines"]}["rl"]
check("legacy routine items normalised on read", rl["exercises"][1]["yoga"]["sets"] == 4 and rl["kind"] == "gym")
back = {x["id"]: x for x in rd["workouts"]}["wl"]
sync({"workouts": [{**back, "updated_at": "2026-10-06T11:00:00.000000Z"}]})
cn = sqlite3.connect(TMP / "t.db")
stored = json.loads(cn.execute("SELECT exercises FROM workouts WHERE id='wl'").fetchone()[0])
cn.close()
check("saved back in the block shape", stored[1]["yoga"]["poses"][0]["names"]["en"] == "Tadasana" and "rounds" not in stored[1]["yoga"])
idem = sync({})
_a = {x["id"]: x for x in idem["workouts"]}["wl"]["exercises"]
check("cleaning is idempotent", [x.get("yoga") for x in _a] == [x.get("yoga") for x in back["exercises"]])

# ------------------------------------------------------------------ MCP outputs
lw = {x["id"]: x for x in T.list_workouts("bob")}
check("list_workouts: yoga workout kind, block, totals", lw["wy"]["kind"] == "yoga" and lw["wy"]["yoga"]["sets"] == 2
      and lw["wy"]["yoga_poses_done"] == 4 and lw["wy"]["yoga_hold_s"] == 95 and lw["wy"]["yoga_sets"] == 2
      and lw["wy"]["yoga_sets_done"] == 2 and lw["wy"]["yoga_best_hold_s"] == 30 and lw["wy"]["item_count"] == 2)
check("list_workouts: gym workout with yoga item", lw["wg"]["kind"] == "gym" and lw["wg"]["yoga"] is None
      and lw["wg"]["yoga_hold_s"] == 55 and lw["wg"]["yoga_poses_done"] == 1 and lw["wg"]["item_count"] == 2)
brief = {e["name"]: e for e in lw["wg"]["exercises"]}["Cool down"]
check("exercise brief for yoga block", brief["type"] == "yoga" and brief["total_held_s"] == 55 and brief["poses_done"] == 1
      and brief["sets_done"] == 1 and "set_list" not in brief)
gw = T.get_workout("bob", "wy")
check("get_workout yoga workout", gw["kind"] == "yoga" and gw["yoga_hold_s"] == 95 and gw["yoga"]["results"] == [[30, 20], [30, 15]]
      and gw["total_volume_kg"] == 0.0)
lib = {x["id"]: x for x in T.list_session_library("bob")}
check("list_session_library: yoga session", lib["ry"]["kind"] == "yoga" and lib["ry"]["yoga"]["sets"] == 3
      and lib["ry"]["yoga_poses"] == 4 and lib["ry"]["yoga_sets"] == 3 and lib["ry"]["item_count"] == 4
      and lib["rg"]["kind"] == "gym" and lib["rg"]["yoga"] is None)
pg = T.get_progress("bob", "yoga day")
check("get_progress: yoga session by name", pg["type"] == "yoga" and pg["total_held_s"] == 95 and pg["total_poses_done"] == 4
      and pg["total_sets_done"] == 2 and pg["best_hold_s"] == 30)
check("get_progress: yoga block item", T.get_progress("bob", "cool down")["total_held_s"] == 55)
ws = T.weekly_stats("bob", 3, today="2026-10-07")
wk0 = [x for x in ws if x["week_start"] == "2026-10-05"][0]
check("weekly_stats: yoga totals", wk0["yoga_hold_s"] == 95 + 55 and wk0["yoga_poses_done"] == 5 and wk0["yoga_sets"] == 3
      and "yoga_items" in wk0)
import gymbuddy_mcp  # noqa: E402

tools = asyncio.run(gymbuddy_mcp.mcp.list_tools())
doc = " ".join((t.description or "") for t in tools) + gymbuddy_mcp.mcp.instructions
check("tool descriptions explain Set / Asana / Samaya", all(w in doc for w in ("SET", "ASANA", "SAMAYA")))
sync({"workouts": [{**wk, "id": "wp", "status": "planned", "start_at": None, "end_at": None,
                    "updated_at": "2026-10-06T12:00:00.000000Z"}]})
ws2 = T.weekly_stats("bob", 3, today="2026-10-07")
check("planned yoga not counted in weekly_stats", [x for x in ws2 if x["week_start"] == "2026-10-05"][0]["yoga_hold_s"] == wk0["yoga_hold_s"])

# ------------------------------------------------------------------ MCP write
T.update_config({"writes_enabled": True, "tools": {"create_routine": True}})
cr = T.create_routine("bob", "Evening", None, kind="yoga",
                      yoga={"poses": [{"names": {"en": "Savasana", "sa": SA_SAVA}, "hold_s": 120}], "sets": 1})
got = {x["id"]: x for x in sync({})["routines"]}[cr["id"]]
check("create_routine yoga session", got["kind"] == "yoga" and got["yoga"]["poses"][0]["hold_s"] == 120 and got["exercises"] == [])
try:
    T.create_routine("bob", "Empty", None, kind="yoga", yoga={"poses": []})
    check("empty yoga session rejected", False)
except T.McpError:
    check("empty yoga session rejected", True)
cg = T.create_routine("bob", "Mixed", [{"name": "Squat", "reps": 5, "sets": 2, "weight_kg": 40},
                                       {"name": "Stretch", "type": "yoga", "yoga": {"poses": [pose("Balasana", 40)], "sets": 2}}])
mg = {x["id"]: x for x in sync({})["routines"]}[cg["id"]]
check("create_routine gym with yoga block item", mg["kind"] == "gym" and mg["exercises"][1]["yoga"]["sets"] == 2)


# ------------------------------------------------------------------ purge unaffected
def n(uid, t):
    cc = sqlite3.connect(TMP / "t.db")
    v = cc.execute(f"SELECT COUNT(*) FROM {t} WHERE user_id=?", (uid,)).fetchone()[0]
    cc.close()
    return v


pv = c.get(f"/admin/purge/preview?user_id={UID}", headers=A).json()
check("purge preview counts yoga rows as workouts/routines", pv["counts"]["workouts"] == n(UID, "workouts") > 0
      and pv["counts"]["routines"] == n(UID, "routines") > 0)
r = c.post("/api/me/purge", headers=H)
check("self purge deletes yoga rows", r.status_code == 200 and n(UID, "workouts") == 0 and n(UID, "routines") == 0)

print("\nFAILED: %d -> %s" % (len(fails), fails) if fails else "\nALL PASSED")
sys.exit(1 if fails else 0)
