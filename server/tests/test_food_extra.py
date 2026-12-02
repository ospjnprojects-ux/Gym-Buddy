"""0.17.0 (CONTRACT ADDENDUM G1-B) food entries keep sugars_g, fiber_g, salt_g, sat_fat_g, grams, portion and any
unknown key (food.extra JSON column). Covers: old-shape round trip unchanged, new keys round trip (sync pull and
GET /api/food), unknown keys, number validation, the 8 KB size cap, and the migration of a database made by the
previous schema (backup once, rows kept, init run twice).
Temp data only, in-process; port label 8031 (never started).
Run: server\\.venv\\Scripts\\python.exe server\\tests\\test_food_extra.py"""
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
from pathlib import Path

TMP = Path(tempfile.mkdtemp(prefix="gbfoodx_"))
DB = TMP / "t.db"
os.environ["GYMBUDDY_DATA"] = str(TMP)
os.environ["GYMBUDDY_DB"] = str(DB)
os.environ["GYMBUDDY_PORT"] = "8031"
SERVER = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SERVER))

fails = []


def check(name, cond):
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)


NOW = "2026-11-07T10:00:00Z"
OLD = {"id": "old1", "date": "2026-11-07", "time": "08:30", "meal": "breakfast", "name": "Oats", "quantity": "60 g",
       "calories": 230.0, "protein_g": 8.0, "carbs_g": 40.0, "fat_g": 4.0, "barcode": "8901234567890",
       "source": "openfoodfacts", "updated_at": NOW, "deleted": False}
OLD_KEYS = set(OLD)


def same(got, sent):
    """Old keys equal (updated_at is normalised by the server to .000000Z, so compare its instant)."""
    return all(got[k] == sent[k] for k in OLD_KEYS if k != "updated_at") and \
        got["updated_at"].replace(".000000", "") == sent["updated_at"]

# ---------------------------------------------------------------- 1. a database made by the PREVIOUS schema
# Build the current schema in a child process, store one old-shape entry through the real sync endpoint, then
# drop food.extra so the file is exactly what the previous server version wrote.
child = r"""
import sys, json
sys.path.insert(0, sys.argv[1])
from fastapi.testclient import TestClient
import main
c = TestClient(main.app, client=("127.0.0.1", 5001))
tok = c.post("/api/auth/register", json={"username": "ann", "password": "secret1"}).json()["token"]
r = c.post("/api/sync", json={"device_id": "d", "food": [json.loads(sys.argv[2])]},
           headers={"Authorization": "Bearer " + tok})
assert r.status_code == 200, r.text
print(tok)
"""
p = subprocess.run([sys.executable, "-c", child, str(SERVER), json.dumps(OLD)], capture_output=True, text=True,
                   env=dict(os.environ), timeout=120)
check("previous-schema database built", p.returncode == 0)
TOKEN = p.stdout.strip().splitlines()[-1] if p.returncode == 0 else ""
con = sqlite3.connect(DB)
con.execute("ALTER TABLE food DROP COLUMN extra")
con.commit()
cols_before = [r[1] for r in con.execute("PRAGMA table_info(food)")]
con.close()
check("food table has no extra column before the migration", "extra" not in cols_before)

from fastapi.testclient import TestClient  # noqa: E402
import main  # noqa: E402  (init_db runs here: the migration)

bak = TMP / "t.db.bak-v17"
check("bak-v17 created before the migration", bak.is_file())
bcols = [r[1] for r in sqlite3.connect(bak).execute("PRAGMA table_info(food)")]
check("bak-v17 holds the previous schema and the row", "extra" not in bcols and
      sqlite3.connect(bak).execute("SELECT COUNT(*) FROM food").fetchone()[0] == 1)
cols = [r[1] for r in sqlite3.connect(DB).execute("PRAGMA table_info(food)")]
check("food.extra column added", "extra" in cols and set(cols_before) <= set(cols))
mt = bak.stat().st_mtime_ns
main.init_db()
main.init_db()
check("migration run twice: same columns, backup not recreated",
      [r[1] for r in sqlite3.connect(DB).execute("PRAGMA table_info(food)")] == cols and bak.stat().st_mtime_ns == mt)
check("only one backup of this kind", len(list(TMP.glob("t.db.bak-v17*"))) == 1)

c = TestClient(main.app, client=("127.0.0.1", 5001))
H = {"Authorization": "Bearer " + TOKEN}
got = c.get("/api/food", headers=H).json()
check("migrated old row reads back unchanged (same keys, same values)",
      len(got) == 1 and set(got[0]) == OLD_KEYS and same(got[0], OLD))
check("migrated row extra is '{}'",
      sqlite3.connect(DB).execute("SELECT extra FROM food WHERE id='old1'").fetchone()[0] == "{}")

# ---------------------------------------------------------------- 2. old-shape round trip (old phone)
old2 = dict(OLD, id="old2", updated_at="2026-11-07T10:05:00Z")
r = c.post("/api/sync", json={"device_id": "d", "food": [old2]}, headers=H)
check("old-shape sync accepted", r.status_code == 200 and r.json()["accepted"] == 1)
pulled = {x["id"]: x for x in r.json()["food"]}
check("old-shape pull: exactly the old keys", set(pulled["old2"]) == OLD_KEYS and
      same(pulled["old2"], old2))
check("old-shape GET /api/food: exactly the old keys",
      all(set(x) == OLD_KEYS for x in c.get("/api/food", headers=H).json()))

# ---------------------------------------------------------------- 3. G1-B keys round trip
portion = {"kind": "fraction", "value": 0.5, "pack_g": 200, "basis": "per100", "approx": True, "unit": "ml"}
new = dict(OLD, id="new1", updated_at="2026-11-07T11:00:00Z", sugars_g=12.5, fiber_g=3, salt_g=0.4, sat_fat_g=1.2,
           grams=100, portion=portion)
r = c.post("/api/sync", json={"device_id": "d", "food": [new]}, headers=H).json()
n = {x["id"]: x for x in r["food"]}["new1"]
want = {"sugars_g": 12.5, "fiber_g": 3.0, "salt_g": 0.4, "sat_fat_g": 1.2, "grams": 100.0}
check("G1-B numbers come back in the sync pull", all(n.get(k) == v for k, v in want.items()))
check("portion comes back in the sync pull", n.get("portion") == {**portion, "pack_g": 200.0})
check("old keys unchanged next to the new ones", same(n, new))
g = {x["id"]: x for x in c.get("/api/food?date=2026-11-07", headers=H).json()}["new1"]
check("G1-B keys come back in GET /api/food", all(g.get(k) == v for k, v in want.items()) and
      g.get("portion") == n["portion"])
pull = c.post("/api/sync", json={"device_id": "other", "since": ""}, headers=H).json()
check("another device's full pull gets the G1-B keys", {x["id"]: x for x in pull["food"]}["new1"] == n)
n2 = {x["id"]: x for x in c.post("/api/sync", json={"device_id": "d", "food": [dict(
    OLD, id="new2", updated_at=NOW, portion={"kind": "pack", "value": 1, "pack_g": None, "basis": "per100"},
    sugars_g=None)]}, headers=H).json()["food"]}["new2"]
check("pack_g null and missing optional keys are fine",
      same(n2, dict(OLD, id="new2")) and set(n2) == OLD_KEYS | {"portion", "sugars_g"} and n2["sugars_g"] is None and
      n2["portion"] == {"kind": "pack", "value": 1.0, "pack_g": None, "basis": "per100"})

# ---------------------------------------------------------------- 4. unknown keys round trip
unk = dict(OLD, id="unk1", updated_at=NOW, future_key={"a": [1, 2, {"b": "x"}]}, note_te="పాలు", flag=True,
           portion=dict(portion, future_sub="kept"))
r = c.post("/api/sync", json={"device_id": "d", "food": [unk]}, headers=H).json()
u = {x["id"]: x for x in r["food"]}["unk1"]
check("unknown keys come back (nested, unicode, bool)",
      u.get("future_key") == unk["future_key"] and u.get("note_te") == "పాలు" and u.get("flag") is True)
check("unknown portion sub-keys come back", u["portion"].get("future_sub") == "kept")
spoof = dict(OLD, id="spoof", updated_at=NOW, user_id="someone", server_modified="x", device_id="y",
             extra={"calories": 1}, status="zzz")
s = {x["id"]: x for x in c.post("/api/sync", json={"device_id": "d", "food": [spoof]}, headers=H).json()["food"]}
check("server-owned names are never stored as extra; known keys are never overridden",
      "spoof" in s and "user_id" not in s["spoof"] and "server_modified" not in s["spoof"] and
      "extra" not in s["spoof"] and s["spoof"]["calories"] == 230.0 and s["spoof"].get("status") == "zzz")
check("a later sync without the unknown keys replaces them (last write wins, whole entry)",
      set({x["id"]: x for x in c.post("/api/sync", json={"device_id": "d", "food": [dict(
          OLD, id="unk1", updated_at="2026-11-07T12:00:00Z")]}, headers=H).json()["food"]}["unk1"]) == OLD_KEYS)

# ---------------------------------------------------------------- 5. number validation (lenient: bad key dropped)
bad = dict(OLD, id="bad1", updated_at=NOW, sugars_g=-1, fiber_g="3", salt_g=True, sat_fat_g=float("inf"),
           grams=100001, portion={"kind": "x" * 50, "value": -2, "pack_g": "big", "basis": 7, "approx": "yes"})
raw = json.dumps({"device_id": "d", "food": [bad]})  # Python writes Infinity: the server must survive it
r = c.post("/api/sync", content=raw, headers=dict(H, **{"Content-Type": "application/json"}))
check("sync with bad G1-B values still 200 and stores the entry", r.status_code == 200 and
      "bad1" in {x["id"] for x in r.json()["food"]})
b = {x["id"]: x for x in r.json()["food"]}["bad1"]
check("negative / bool / infinite / too big numbers are dropped",
      all(k not in b for k in ("sugars_g", "salt_g", "sat_fat_g", "grams")))
check("numeric text is accepted as a number (same rule as protein_g)", b.get("fiber_g") == 3.0)
check("bad portion parts dropped, kind capped to 20 chars", b.get("portion") == {"kind": "x" * 20})
check("grams exactly 100000 is kept", {x["id"]: x for x in c.post("/api/sync", json={"device_id": "d", "food": [
    dict(OLD, id="g1", updated_at=NOW, grams=100000)]}, headers=H).json()["food"]}["g1"].get("grams") == 100000.0)
nan_unknown = json.dumps({"device_id": "d", "food": [dict(OLD, id="nan1", updated_at=NOW,
                                                          future={"v": float("nan"), "w": [float("-inf"), 1]})]})
r = c.post("/api/sync", content=nan_unknown, headers=dict(H, **{"Content-Type": "application/json"}))
check("NaN/Infinity inside unknown keys become null (pull stays valid JSON)", r.status_code == 200 and
      {x["id"]: x for x in r.json()["food"]}["nan1"].get("future") == {"v": None, "w": [None, 1]})
deep = {"a": {"b": {"c": {"d": {"e": {"f": {"g": {"h": {"i": 1}}}}}}}}}
dd = {x["id"]: x for x in c.post("/api/sync", json={"device_id": "d", "food": [dict(
    OLD, id="deep1", updated_at=NOW, deep=deep)]}, headers=H).json()["food"]}["deep1"]
check("nesting deeper than 8 levels is cut to null", dd["deep"]["a"]["b"]["c"]["d"]["e"]["f"]["g"] == {"h": None})

# ---------------------------------------------------------------- 6. size cap (8 KB): unknown keys dropped, typed kept
big = dict(OLD, id="big1", updated_at=NOW, sugars_g=5, grams=50, portion=dict(portion, junk="j" * 5000),
           blob="z" * 9000, small="kept?")
r = c.post("/api/sync", json={"device_id": "d", "food": [big]}, headers=H)
bg = {x["id"]: x for x in r.json()["food"]}["big1"]
check("oversize extra: entry stored, old columns kept", r.status_code == 200 and bg["calories"] == 230.0)
check("oversize extra: all unknown keys dropped", "blob" not in bg and "small" not in bg and
      "junk" not in bg.get("portion", {}))
check("oversize extra: typed G1-B keys kept", bg.get("sugars_g") == 5.0 and bg.get("grams") == 50.0 and
      bg.get("portion") == {**portion, "pack_g": 200.0})
stored = sqlite3.connect(DB).execute("SELECT extra FROM food WHERE id='big1'").fetchone()[0]
check("stored extra is under the cap", len(stored.encode("utf-8")) <= main.FOOD_EXTRA_MAX)
fit = dict(OLD, id="fit1", updated_at=NOW, blob="z" * 7000)
check("an extra just under 8 KB is kept whole",
      {x["id"]: x for x in c.post("/api/sync", json={"device_id": "d", "food": [fit]}, headers=H).json()["food"]}
      ["fit1"].get("blob") == "z" * 7000)

# ---------------------------------------------------------------- 7. last-write-wins still holds for the extra
stale = dict(new, updated_at="2026-11-07T09:00:00Z", sugars_g=99)
r = c.post("/api/sync", json={"device_id": "d", "food": [stale]}, headers=H).json()
check("an older push does not overwrite the newer entry's G1-B keys",
      r["accepted"] == 0 and {x["id"]: x for x in c.get("/api/food", headers=H).json()}["new1"]["sugars_g"] == 12.5)

# ---------------------------------------------------------------- 7b. G1-A: every sync answer carries an update notice
ans = c.post("/api/sync", json={"device_id": "d"}, headers=H).json()
check("sync answer announces the published app version (version, build, min_build)",
      isinstance(ans.get("app"), dict) and set(ans["app"]) == {"version", "build", "min_build"}
      and isinstance(ans["app"]["build"], int) and isinstance(ans["app"]["min_build"], int))

# ---------------------------------------------------------------- 8. db.py rule still holds
check("main.py does not import sqlite3", "import sqlite3" not in (SERVER / "main.py").read_text(encoding="utf-8"))

print("FAILED: %s" % fails if fails else "ALL PASS")
sys.exit(1 if fails else 0)
