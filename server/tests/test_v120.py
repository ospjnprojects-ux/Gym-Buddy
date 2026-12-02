"""0.12.0 (ADDENDUM W) wire keys: set done_at / reps_manual / weight_manual, workout variant_id / variant_name,
routine variants. Temp data only, in-process; port label 8020 (never started).
Run: server\.venv\Scripts\python.exe server\tests\test_v120.py"""
import os
import sys
import tempfile
from pathlib import Path

TMP = Path(tempfile.mkdtemp(prefix="gb120_"))
os.environ["GYMBUDDY_DATA"] = str(TMP)
os.environ["GYMBUDDY_DB"] = str(TMP / "t.db")
os.environ["GYMBUDDY_PORT"] = "8020"
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from fastapi.testclient import TestClient  # noqa: E402
import main  # noqa: E402

c = TestClient(main.app, client=("127.0.0.1", 5001))
fails = []


def check(name, cond):
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)


tok = c.post("/api/auth/register", json={"username": "ann", "password": "secret1"}).json()["token"]
H = {"Authorization": "Bearer " + tok}

sets = [
    {"reps": 10, "weight_kg": 40, "done_at": "2026-10-20T10:01:00.000Z", "reps_manual": True, "weight_manual": True},
    {"reps": 10, "weight_kg": 40, "done_at": "2026-10-20T10:03:00.000Z"},
    {"reps": 8, "weight_kg": 45, "done_at": 5, "reps_manual": "yes", "weight_manual": False, "future": 1},
]
bench = {"id": "e1", "name": "Bench", "set_list": sets}
wk = {"id": "w1", "name": "Push", "date": "2026-10-20", "day": "Tuesday", "start_at": "2026-10-20T10:00:00Z",
      "end_at": "2026-10-20T11:00:00Z", "status": "done", "updated_at": "2026-10-20T11:00:00Z",
      "exercises": [bench], "routine_id": "r1", "variant_id": "v1", "variant_name": "Heavy", "future_key": {"a": 1}}
variant = {"id": "v1", "name": "Heavy", "sets": {"e1": [{"reps": 5, "weight_kg": 80, "reps_manual": True}]}}
rt = {"id": "r1", "name": "Push", "updated_at": "2026-10-20T09:00:00Z", "exercises": [bench], "variants": [variant]}
r = c.post("/api/sync", json={"device_id": "d", "workouts": [wk], "routines": [rt]}, headers=H)
check("sync accepts the new keys", r.status_code == 200)

w = c.get("/api/workouts", headers=H).json()[0]
check("workout variant keys come back", w.get("variant_id") == "v1" and w.get("variant_name") == "Heavy")
check("unknown workout keys still come back", w.get("future_key") == {"a": 1})
sl = w["exercises"][0]["set_list"]
check("done_at and manual flags are kept", sl[0] == sets[0] and sl[1]["done_at"] == sets[1]["done_at"])
check("junk done_at / flags are dropped", sl[2] == {"reps": 8, "weight_kg": 45.0})
check("sets without the new keys stay plain", "reps_manual" not in sl[1] and "done_at" not in sl[2])

rr = c.get("/api/routines", headers=H).json()[0]
check("routine variants come back", rr.get("variants") == [variant])

# the sync pull returns the same shapes
pull = c.post("/api/sync", json={"device_id": "other", "since": ""}, headers=H).json()
check("sync pull has variants and variant keys",
      pull["routines"][0].get("variants") == [variant] and pull["workouts"][0].get("variant_id") == "v1")

# clearing the variants removes the key (replace, not merge)
rt2 = dict(rt, updated_at="2026-10-20T12:00:00Z")
rt2.pop("variants")
c.post("/api/sync", json={"device_id": "d", "routines": [rt2]}, headers=H)
check("routine without variants stores none", "variants" not in c.get("/api/routines", headers=H).json()[0])

print("FAILED: %s" % fails if fails else "ALL PASS")
sys.exit(1 if fails else 0)
