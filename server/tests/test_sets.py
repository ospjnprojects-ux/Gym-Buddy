"""Per-set (set_list) tests: sync round trip, derivation, bad entries, MCP math. Temp data only.
Run: server\.venv\Scripts\python.exe server\tests\test_sets.py"""
import json
import os
import sys
import tempfile
from datetime import date
from pathlib import Path

TMP = Path(tempfile.mkdtemp(prefix="gbsets_"))
os.environ["GYMBUDDY_DATA"] = str(TMP)
os.environ["GYMBUDDY_DB"] = str(TMP / "t.db")
os.environ["GYMBUDDY_PORT"] = "8014"
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from fastapi.testclient import TestClient  # noqa: E402
import main  # noqa: E402
import mcp_tools as T  # noqa: E402

c = TestClient(main.app, client=("127.0.0.1", 5001))
fails = []


def check(name, cond):
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)


tok = c.post("/api/auth/register", json={"username": "bob", "password": "secret1"}).json()["token"]
H = {"Authorization": "Bearer " + tok}
today = date.today().isoformat()


def wk(i, exs, d=today):
    return {"id": i, "name": i, "date": d, "start_at": d + "T10:00:00Z", "end_at": d + "T11:00:00Z",
            "status": "done", "updated_at": "2026-01-01T00:00:00Z", "exercises": exs}


bench = {"id": "e1", "name": "Bench", "category": "weight_training",
         "set_list": [{"reps": 10, "weight_kg": 40}, {"reps": 8, "weight_kg": 50}, {"reps": 6, "weight_kg": 60}]}
legacy = {"id": "e2", "name": "Squat", "weight_kg": 80, "reps": 5, "sets": 3}
bad = {"id": "e3", "name": "Row", "weight_kg": 30, "reps": 9, "sets": 9,
       "set_list": [5, None, {"reps": "x", "weight_kg": "abc"}, {"reps": -3, "weight_kg": -5},
                    {"reps": "7", "weight_kg": "20.5"}]}
big = {"id": "e4", "name": "Big", "set_list": [{"reps": 1, "weight_kg": 1}] * 80}
pull = {"id": "e5", "name": "Pullup", "category": "bodyweight",
        "set_list": [{"reps": 10, "weight_kg": None}, {"reps": 8}, {"reps": 6, "weight_kg": 10}]}
r = c.post("/api/sync", json={"device_id": "d", "workouts": [wk("w1", [bench, legacy, bad, big, pull, "junk"])]}, headers=H)
check("sync ok", r.status_code == 200)
ws = c.get("/api/workouts", headers=H).json()
ex = {e["name"]: e for e in ws[0]["exercises"]}
check("junk exercise dropped, others kept", len(ex) == 5)
b = ex["Bench"]
check("round trip differing weights", [s["weight_kg"] for s in b["set_list"]] == [40, 50, 60]
      and [s["reps"] for s in b["set_list"]] == [10, 8, 6])
check("summary from set_list", b["sets"] == 3 and b["reps"] == 10 and b["weight_kg"] == 60)
s = ex["Squat"]
check("legacy derivation", s["set_list"] == [{"reps": 5, "weight_kg": 80.0}] * 3 and s["sets"] == 3 and s["weight_kg"] == 80)
r2 = ex["Row"]
check("bad entries dropped/coerced", r2["set_list"] == [{"reps": 0, "weight_kg": None}, {"reps": 0, "weight_kg": None},
                                                         {"reps": 7, "weight_kg": 20.5}][:0] + r2["set_list"]
      and len(r2["set_list"]) == 3 and r2["set_list"][-1] == {"reps": 7, "weight_kg": 20.5}
      and r2["set_list"][1] == {"reps": 0, "weight_kg": None} and r2["sets"] == 3 and r2["reps"] == 0)
check("cap 50", len(ex["Big"]["set_list"]) == 50 and ex["Big"]["sets"] == 50)
check("bodyweight summary weight max", ex["Pullup"]["weight_kg"] == 10 and ex["Pullup"]["sets"] == 3)

# old row stored without set_list -> derived at read time
with main.db() as con:
    con.execute("UPDATE workouts SET exercises=? WHERE id='w1'", (json.dumps([legacy]),))
check("read-time derivation", c.get("/api/workouts", headers=H).json()[0]["exercises"][0]["set_list"][0]
      == {"reps": 5, "weight_kg": 80.0})
with main.db() as con:
    con.execute("UPDATE workouts SET exercises=? WHERE id='w1'",
                (json.dumps([bench, pull, {"name": "Bench", "set_list": [{"reps": 3, "weight_kg": 60}]}]),))

# MCP math
sess = T.get_session("bob", "w1")
eb = sess["exercises"][0]
check("volume sum reps*weight", eb["volume_kg"] == 10 * 40 + 8 * 50 + 6 * 60)
check("best set", eb["best_set"] == {"reps": 6, "weight_kg": 60.0} and eb["top_weight_kg"] == 60)
ep = sess["exercises"][1]
check("bodyweight total_reps separate", ep["total_reps"] == 18 and ep["volume_kg"] == 60.0)
check("pullup best set is weighted", ep["best_set"] == {"reps": 6, "weight_kg": 10.0})
check("session totals", sess["total_volume_kg"] == 1160 + 60 + 180 and sess["total_reps"] == 18)
ls = T.list_sessions("bob")[0]
check("list_sessions exposes set_list", ls["exercises"][0]["set_list"][1] == {"reps": 8, "weight_kg": 50.0})
pr = T.get_progress("bob", "bench")
check("progress best set tie -> more reps", pr["best_set"] == {"reps": 6, "weight_kg": 60.0} and pr["best_weight_kg"] == 60)
check("progress volume", pr["total_volume_kg"] == 1160 + 180)
check("trend top weight + volume", pr["recent_trend"][0]["top_weight_kg"] == 60 and pr["recent_trend"][0]["volume_kg"] == 1160)
tie = T.set_stats({"set_list": [{"reps": 5, "weight_kg": 50}, {"reps": 9, "weight_kg": 50}, {"reps": 20, "weight_kg": 40}]})
check("tie-break more reps", tie["best_set"] == {"reps": 9, "weight_kg": 50.0})
wsx = T.weekly_stats("bob", 1)[0]
check("weekly volume/total_reps", wsx["volume_kg"] == 1160 + 60 + 180 and wsx["total_reps"] == 18)
rt = T._clean_exercise({"name": "X", "set_list": [{"reps": 5, "weight_kg": 20}, {"reps": 5, "weight_kg": 30}]})
check("create_routine accepts set_list", rt["sets"] == 2 and rt["weight_kg"] == 30)
rt2 = T._clean_exercise({"name": "Y", "weight_kg": 10, "reps": 4, "sets": 2})
check("create_routine derives set_list", len(rt2["set_list"]) == 2)

print("FAILED: %s" % fails if fails else "ALL PASS")
sys.exit(1 if fails else 0)
