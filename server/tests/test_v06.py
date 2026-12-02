"""v0.6.0 tests: feedback (server-owned status), food, check-ins, timed exercises, media (streaming, Range,
limits, quota, isolation, path traversal), admin endpoints + header hardening, MCP tools, guarded migration.
Temp data only (GYMBUDDY_DATA/GYMBUDDY_DB); in-process plus one real uvicorn smoke test on port 8016.
Run: server\\.venv\\Scripts\\python.exe server\\tests\\test_v06.py"""
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from datetime import date, timedelta
from pathlib import Path

TMP = Path(tempfile.mkdtemp(prefix="gbv06_"))
os.environ["GYMBUDDY_DATA"] = str(TMP)
os.environ["GYMBUDDY_DB"] = str(TMP / "t.db")
os.environ["GYMBUDDY_PORT"] = "8016"
os.environ["GYMBUDDY_MEDIA_QUOTA"] = str(300_000)
SERVER = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SERVER))

# v0.5-schema database with one user-less row -> guarded migration must back it up once.
old = sqlite3.connect(TMP / "t.db")
old.executescript("""
CREATE TABLE users(id TEXT PRIMARY KEY, username TEXT NOT NULL UNIQUE, pw_hash TEXT NOT NULL, created_at TEXT NOT NULL, disabled INTEGER NOT NULL DEFAULT 0);
CREATE TABLE auth_tokens(token_hash TEXT PRIMARY KEY, user_id TEXT NOT NULL, created_at TEXT NOT NULL, expires_at TEXT NOT NULL);
CREATE TABLE notes(id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '', title TEXT NOT NULL DEFAULT '', body TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id,id));
CREATE TABLE routines(id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '', name TEXT NOT NULL DEFAULT '', exercises TEXT NOT NULL DEFAULT '[]', updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id,id));
CREATE TABLE gyms(id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '', name TEXT NOT NULL DEFAULT '', lat REAL, lon REAL, radius_m INTEGER NOT NULL DEFAULT 150, updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id,id));
CREATE TABLE workouts(id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '', name TEXT NOT NULL DEFAULT '', routine_id TEXT, date TEXT, day TEXT, start_at TEXT, end_at TEXT, status TEXT NOT NULL DEFAULT '', start_lat REAL, start_lon REAL, end_lat REAL, end_lon REAL, estimated_min INTEGER, gym_id TEXT, gym_name TEXT, gym_lat REAL, gym_lon REAL, at_gym INTEGER NOT NULL DEFAULT 0, manual INTEGER NOT NULL DEFAULT 0, extra TEXT NOT NULL DEFAULT '{}', exercises TEXT NOT NULL DEFAULT '[]', updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id,id));
INSERT INTO workouts(id,user_id,name,date,start_at,end_at,status,exercises,updated_at,server_modified)
 VALUES('old1','','Legacy','2026-01-01','2026-01-01T10:00:00Z','2026-01-01T11:00:00Z','done','[]','2026-01-01T00:00:00Z','2026-01-01T00:00:00Z');
""")
old.commit()
old.close()

from fastapi.testclient import TestClient  # noqa: E402
import main  # noqa: E402
import media  # noqa: E402
import mcp_tools as T  # noqa: E402

fails = []


def check(name, cond):
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)


bak = TMP / "t.db.bak-v05"
check("bak-v05 created by migration", bak.is_file())
check("bak-v05 holds the old schema", "feedback" not in [r[0] for r in sqlite3.connect(bak).execute(
    "SELECT name FROM sqlite_master")])
mt = bak.stat().st_mtime_ns
main.init_db()
check("bak-v05 not recreated on re-init", bak.stat().st_mtime_ns == mt)
tabs = [r[0] for r in sqlite3.connect(TMP / "t.db").execute("SELECT name FROM sqlite_master WHERE type='table'")]
check("new tables exist", {"feedback", "food", "media"} <= set(tabs))

c = TestClient(main.app, client=("127.0.0.1", 5001))
tok = c.post("/api/auth/register", json={"username": "bob", "password": "secret1"}).json()
tok2 = c.post("/api/auth/register", json={"username": "amy", "password": "secret1"}).json()
H, H2 = {"Authorization": "Bearer " + tok["token"]}, {"Authorization": "Bearer " + tok2["token"]}
UID, UID2 = tok["user"]["id"], tok2["user"]["id"]
NOW = "2026-10-06T10:00:00Z"
TD = date.today().isoformat()  # fixture day = the real today (tools use the wall clock)

# ------------------------------------------------------------ feedback (status server-owned)
voice = {"id": "11111111-1111-4111-8111-111111111111", "kind": "photo", "mime": "audio/mp4", "bytes": 10,
         "duration_s": 3, "created_at": NOW}
fb = {"id": "f1", "kind": "bug", "message": "Crash on sets", "voice": [voice, {"id": "../../x"}, "junk"],
      "app_version": "0.6.0", "screen": "today", "created_at": NOW, "updated_at": NOW, "deleted": False,
      "status": "done"}
r = c.post("/api/sync", json={"device_id": "d", "feedback": [fb]}, headers=H).json()
f = r["feedback"][0]
check("feedback stored; phone-sent status ignored", f["status"] == "new" and f["message"] == "Crash on sets")
check("voice refs cleaned (bad id dropped, kind forced)", len(f["voice"]) == 1 and f["voice"][0]["kind"] == "voice")
r = c.post("/api/sync", json={"device_id": "d", "feedback": [{**fb, "message": "edited", "updated_at": "2026-10-06T11:00:00Z",
                                                            "status": "done"}]}, headers=H).json()
check("edit keeps server status", r["feedback"][0]["message"] == "edited" and r["feedback"][0]["status"] == "new")
bad = c.post("/api/sync", json={"device_id": "d", "feedback": [{"id": "f2", "kind": "zzz", "message": 5,
                                                              "updated_at": NOW}]}, headers=H)
check("lenient feedback cleaning", bad.status_code == 200 and
      [x for x in bad.json()["feedback"] if x["id"] == "f2"][0]["kind"] == "other")
check("GET /api/feedback own", {x["id"] for x in c.get("/api/feedback", headers=H).json()} == {"f1", "f2"})
check("feedback isolated from other user (GET + sync)", c.get("/api/feedback", headers=H2).json() == [] and
      c.post("/api/sync", json={"device_id": "d2"}, headers=H2).json()["feedback"] == [])

# ------------------------------------------------------------ food
food = {"id": "e1", "date": TD, "time": "08:30", "meal": "breakfast", "name": "Oats", "quantity": "60 g",
        "calories": 230, "protein_g": 8, "carbs_g": 40, "fat_g": 4, "barcode": "8901234567890",
        "source": "openfoodfacts", "updated_at": NOW, "deleted": False}
r = c.post("/api/sync", json={"device_id": "d", "food": [food, {"id": "e2", "date": "bad", "meal": "x",
                                                              "name": "Odd", "calories": "NaN?", "updated_at": TD + "T10:00:00Z"}]},
           headers=H).json()
fe = {x["id"]: x for x in r["food"]}
check("food roundtrip", fe["e1"]["calories"] == 230 and fe["e1"]["meal"] == "breakfast" and fe["e1"]["protein_g"] == 8)
check("food lenient cleaning", fe["e2"]["date"] == TD and fe["e2"]["meal"] == "other" and fe["e2"]["calories"] == 0)
check("GET /api/food?date=", [x["id"] for x in c.get("/api/food?date=" + TD, headers=H).json()] != [] and
      c.get("/api/food?date=2020-01-01", headers=H).json() == [])
check("food isolated", c.get("/api/food", headers=H2).json() == [])
tomb = c.post("/api/sync", json={"device_id": "d", "food": [{**food, "updated_at": "2026-10-06T12:00:00Z", "deleted": True}]},
              headers=H).json()
check("food tombstone", [x for x in tomb["food"] if x["id"] == "e1"][0]["deleted"] and
      "e1" not in [x["id"] for x in c.get("/api/food", headers=H).json()])

# ------------------------------------------------------------ check-in + timed
mid_photo = "aaaaaaaa-0000-4000-8000-000000000001"
ci = {"body_weight_kg": 81.5, "note": "felt strong", "at": NOW,
      "photos": [{"id": mid_photo, "kind": "voice", "mime": "image/jpeg", "bytes": 5, "duration_s": None, "created_at": NOW},
                 {"id": "../etc/passwd"}], "voice": [], "videos": "junk", "future_key": 1}
wk = {"id": "w1", "name": "Push", "date": TD, "start_at": TD + "T09:00:00Z", "end_at": TD + "T10:00:00Z",
      "status": "done", "updated_at": NOW, "checkin": ci, "unknown_top": "keep",
      "exercises": [{"id": "x1", "name": "Plank", "type": "timed", "category": "cardio", "set_list": [{"reps": 5}],
                     "timed": {"sets": [{"target_s": 60, "actual_s": 30}, {"target_s": 60, "actual_s": None}, "junk",
                                        {"target_s": "x"}]}},
                    {"id": "x2", "name": "Bench", "reps": 10, "sets": 2, "weight_kg": 50}]}
r = c.post("/api/sync", json={"device_id": "d", "workouts": [wk, {"id": "w2", "name": "Bad", "updated_at": NOW,
                                                               "checkin": "oops"}]}, headers=H).json()
w = {x["id"]: x for x in r["workouts"]}["w1"]
tx = w["exercises"][0]
check("timed: no fake set_list, summary", "set_list" not in tx and tx["type"] == "timed" and tx["sets"] == 3 and
      tx["reps"] == 0 and tx["weight_kg"] is None and tx["timed"]["sets"][0] == {"target_s": 60, "actual_s": 30})
check("strength unaffected by timed", w["exercises"][1]["set_list"] == [{"reps": 10, "weight_kg": 50.0}] * 2)
cik = w["checkin"]
check("checkin cleaned (weight/note/photo kind forced, bad ref dropped)", cik["body_weight_kg"] == 81.5 and
      cik["note"] == "felt strong" and len(cik["photos"]) == 1 and cik["photos"][0]["kind"] == "photo" and
      cik["videos"] == [])
check("unknown workout keys preserved", w["unknown_top"] == "keep")
check("bad checkin dropped, workout kept", "checkin" not in {x["id"]: x for x in r["workouts"]}["w2"])
check("checkin served via /api/workouts", [x for x in c.get("/api/workouts", headers=H).json() if x["id"] == "w1"][0]["checkin"]["note"])

# ------------------------------------------------------------ media
png = b"\x89PNG" + bytes(range(256)) * 40  # 10,244 bytes
r = c.put(f"/api/media/{mid_photo}?purpose=feedback&kind=photo", content=png, headers={**H, "Content-Type": "image/jpeg"})
check("media PUT ok", r.status_code == 200 and r.json() == {"ok": True, "bytes": len(png)})
check("file on disk in per-user dir", (TMP / "media" / UID / mid_photo).read_bytes() == png)
r = c.put(f"/api/media/{mid_photo}?purpose=feedback&kind=photo", content=png, headers={**H, "Content-Type": "image/jpeg"})
check("media PUT idempotent", r.status_code == 200 and
      sqlite3.connect(TMP / "t.db").execute("SELECT COUNT(*) FROM media WHERE id=?", (mid_photo,)).fetchone()[0] == 1)
g = c.get(f"/api/media/{mid_photo}", headers=H)
check("media GET bytes + content-type", g.status_code == 200 and g.content == png and
      g.headers["content-type"] == "image/jpeg" and g.headers["accept-ranges"] == "bytes")
g = c.get(f"/api/media/{mid_photo}", headers={**H, "Range": "bytes=10-19"})
check("Range a-b", g.status_code == 206 and g.content == png[10:20] and g.headers["content-range"] == f"bytes 10-19/{len(png)}")
g = c.get(f"/api/media/{mid_photo}", headers={**H, "Range": "bytes=-5"})
check("Range suffix", g.status_code == 206 and g.content == png[-5:])
g = c.get(f"/api/media/{mid_photo}", headers={**H, "Range": f"bytes={len(png) - 3}-"})
check("Range open end", g.status_code == 206 and g.content == png[-3:])
g = c.get(f"/api/media/{mid_photo}", headers={**H, "Range": "bytes=99999999-"})
check("Range unsatisfiable 416", g.status_code == 416)
check("media needs auth", c.get(f"/api/media/{mid_photo}").status_code == 401)
check("other user gets 404 (GET)", c.get(f"/api/media/{mid_photo}", headers=H2).status_code == 404)
check("other user delete does not remove", c.delete(f"/api/media/{mid_photo}", headers=H2).status_code == 200 and
      c.get(f"/api/media/{mid_photo}", headers=H).status_code == 200)
# same id uploaded by another user is a separate file
c.put(f"/api/media/{mid_photo}?purpose=feedback&kind=photo", content=b"amy-bytes", headers={**H2, "Content-Type": "image/png"})
check("same id, separate per-user file", c.get(f"/api/media/{mid_photo}", headers=H2).content == b"amy-bytes" and
      c.get(f"/api/media/{mid_photo}", headers=H).content == png)
# validation
for bad_id in ("..", "%2e%2e", "..%2f..%2fetc", "a b", "not-hex-zzzzzzzz", "abc", "..%5c..%5cwin"):
    rr = c.put(f"/api/media/{bad_id}?purpose=feedback&kind=photo", content=b"x", headers={**H, "Content-Type": "image/png"})
    gg = c.get(f"/api/media/{bad_id}", headers=H)
    check(f"bad id {bad_id!r} rejected", rr.status_code in (400, 404, 405) and gg.status_code in (404, 405, 400))
check("no files escaped media dir", {p.name for p in TMP.glob("*")} >= {"media"} and
      not any(p.name in ("passwd", "x") for p in TMP.rglob("*") if p.is_file()))
v1 = "bbbbbbbb-0000-4000-8000-000000000002"
check("bad kind 400", c.put(f"/api/media/{v1}?purpose=feedback&kind=gif", content=b"x", headers={**H, "Content-Type": "image/png"}).status_code == 400)
check("mime/kind mismatch 415", c.put(f"/api/media/{v1}?purpose=feedback&kind=voice", content=b"x", headers={**H, "Content-Type": "image/png"}).status_code == 415)
check("html mime refused", c.put(f"/api/media/{v1}?purpose=feedback&kind=photo", content=b"<script>", headers={**H, "Content-Type": "text/html"}).status_code == 415)
check("empty body 400", c.put(f"/api/media/{v1}?purpose=feedback&kind=voice", content=b"", headers={**H, "Content-Type": "audio/mp4"}).status_code == 400)
big = b"0" * (8 * 1024 * 1024 + 1)
r = c.put(f"/api/media/{v1}?purpose=feedback&kind=photo", content=big, headers={**H, "Content-Type": "image/jpeg"})
check("photo over 8 MB -> 413, nothing kept", r.status_code == 413 and not (TMP / "media" / UID / v1).exists() and
      not list((TMP / "media" / UID).glob("*.part")))


def chunks(n, size=1000):
    for _ in range(n // size):  # no Content-Length: exercises the in-stream limit/quota checks
        yield b"1" * size


r = c.put(f"/api/media/{v1}?purpose=feedback&kind=photo", content=chunks(9_000_000, 100_000), headers={**H, "Content-Type": "image/jpeg"})
check("streamed over-limit aborted mid-stream (413)", r.status_code == 413 and not (TMP / "media" / UID / v1).exists())
# quota (300,000): bob has 10,244 stored; add 250,000 ok then another 100,000 fails with 507
q1, q2 = "cccccccc-0000-4000-8000-000000000003", "dddddddd-0000-4000-8000-000000000004"
check("big-ish upload ok", c.put(f"/api/media/{q1}?purpose=feedback&kind=voice", content=b"v" * 250_000,
                                 headers={**H, "Content-Type": "audio/mp4"}).status_code == 200)
r = c.put(f"/api/media/{q2}?purpose=feedback&kind=voice", content=b"v" * 100_000, headers={**H, "Content-Type": "audio/mp4"})
check("quota exceeded -> 507 JSON", r.status_code == 507 and r.json()["error"] == "quota_exceeded")
r = c.put(f"/api/media/{q2}?purpose=feedback&kind=voice", content=chunks(100_000, 10_000), headers={**H, "Content-Type": "audio/mp4"})
check("quota enforced while streaming", r.status_code == 507 and not (TMP / "media" / UID / q2).exists())
check("replacing own file not double counted", c.put(f"/api/media/{q1}?purpose=feedback&kind=voice", content=b"w" * 280_000,
                                                      headers={**H, "Content-Type": "audio/mp4"}).status_code == 200)
check("amy quota independent", c.put(f"/api/media/{q2}?purpose=feedback&kind=voice", content=b"v" * 100_000,
                                      headers={**H2, "Content-Type": "audio/mp4"}).status_code == 200)
check("DELETE ok + gone", c.delete(f"/api/media/{q1}", headers=H).json() == {"ok": True} and
      c.get(f"/api/media/{q1}", headers=H).status_code == 404 and not (TMP / "media" / UID / q1).exists())
check("DELETE idempotent / bad id harmless", c.delete(f"/api/media/{q1}", headers=H).status_code == 200 and
      c.delete("/api/media/..%2f..", headers=H).status_code in (200, 404))

# 426 gate applies to media too (old build)
(TMP / "version.json").write_text(json.dumps({"version": "0.6.0", "build": 9, "min_build": 9}), encoding="utf-8")
check("old build blocked on media", c.get(f"/api/media/{mid_photo}", headers={**H, "X-GymBuddy-Build": "5"}).status_code == 426)
(TMP / "version.json").unlink()

# ------------------------------------------------------------ admin
atok = (TMP / "admin_token").read_text().strip()
A = {"X-Admin-Token": atok}
lan = TestClient(main.app, client=("192.168.1.5", 9))
check("admin from LAN denied", lan.get(f"/admin/media/{UID}/{mid_photo}", headers=A).status_code == 403)
check("admin without token denied", c.get(f"/admin/media/{UID}/{mid_photo}").status_code == 403)
for h in ("X-Forwarded-For", "Forwarded", "X-Real-IP", "CF-Connecting-IP"):
    check(f"admin rejects {h}", c.get("/admin/status", headers={**A, h: "1.2.3.4"}).status_code == 403)
check("admin ok on loopback + token", c.get("/admin/status", headers=A).status_code == 200)
st = c.get("/admin/status", headers=A).json()
check("status counters", st["feedback_new"] == 2 and st["media_bytes"] > 0)
check("admin media bytes + range", c.get(f"/admin/media/{UID}/{mid_photo}", headers=A).content == png and
      c.get(f"/admin/media/{UID}/{mid_photo}", headers={**A, "Range": "bytes=0-3"}).content == png[:4])
check("admin media path traversal", all(c.get(f"/admin/media/{u}/{i}", headers=A).status_code in (404, 400)
                                        for u, i in ((UID, ".."), ("..", mid_photo), (UID, "..%2f..%2ft.db"), ("x", "y"))))
check("admin media wrong user 404", c.get(f"/admin/media/{UID2}/{mid_photo}", headers=A).content == b"amy-bytes" and
      c.get(f"/admin/media/{UID2}/{v1}", headers=A).status_code == 404)
fl = c.get("/admin/feedback", headers=A).json()
check("admin feedback list", {x["id"] for x in fl} == {"f1", "f2"} and fl[0]["username"] == "bob" and
      {"user_id", "username", "id", "kind", "message", "voice", "app_version", "screen", "created_at", "status"} <= set(fl[0]))
check("admin feedback filters", len(c.get(f"/admin/feedback?user_id={UID2}", headers=A).json()) == 0 and
      len(c.get("/admin/feedback?status=new", headers=A).json()) == 2 and
      c.get("/admin/feedback?status=zzz", headers=A).status_code == 400)
since = c.post("/api/sync", json={"device_id": "d"}, headers=H).json()["server_time"]
time.sleep(0.01)
r = c.post(f"/admin/feedback/{UID}/f1/status", json={"status": "seen"}, headers=A)
check("admin sets status", r.status_code == 200 and c.get("/admin/feedback?status=seen", headers=A).json()[0]["id"] == "f1")
check("bad status 400 / unknown 404", c.post(f"/admin/feedback/{UID}/f1/status", json={"status": "x"}, headers=A).status_code == 400 and
      c.post(f"/admin/feedback/{UID}/nope/status", json={"status": "seen"}, headers=A).status_code == 404)
r = c.post("/api/sync", json={"device_id": "d", "since": since, "feedback": [{**fb, "status": "new", "updated_at": "2026-10-06T13:00:00Z"}]}, headers=H).json()
check("phone sees admin status on sync; phone cannot reset it", [x for x in r["feedback"] if x["id"] == "f1"][0]["status"] == "seen")
check("status endpoint needs admin", c.post(f"/admin/feedback/{UID}/f1/status", json={"status": "done"}).status_code == 403)
cks = c.get("/admin/checkins", headers=A).json()
check("admin checkins", len(cks) == 1 and cks[0]["workout_id"] == "w1" and cks[0]["body_weight_kg"] == 81.5 and
      cks[0]["username"] == "bob" and cks[0]["photos"][0]["id"] == mid_photo)
check("admin checkins user filter", c.get(f"/admin/checkins?user_id={UID2}", headers=A).json() == [])
us = {u["username"]: u for u in c.get("/admin/users", headers=A).json()}
check("users list carries feedback_new", us["bob"]["feedback_new"] == 1 and us["amy"]["feedback_new"] == 0)

# ------------------------------------------------------------ MCP tools
today = date.today().isoformat()
for i, wt in enumerate((82.0, 81.0, 80.0)):
    d = (date.today() - timedelta(days=14 - 7 * i)).isoformat()
    c.post("/api/sync", json={"device_id": "d", "workouts": [{"id": f"bw{i}", "name": "S", "date": d, "status": "done",
                                                            "start_at": d + "T09:00:00Z", "end_at": d + "T10:00:00Z", "updated_at": NOW,
                                                            "checkin": {"body_weight_kg": wt, "note": "n"}}]}, headers=H)
c.post("/api/sync", json={"device_id": "d", "food": [
    {"id": "m1", "date": today, "time": "08:00", "meal": "breakfast", "name": "A", "calories": 300, "protein_g": 20, "updated_at": NOW},
    {"id": "m2", "date": today, "time": "13:00", "meal": "lunch", "name": "B", "calories": 700, "updated_at": NOW}]}, headers=H)
lf = T.list_feedback(status="new")
check("mcp list_feedback", len(lf) == 1 and lf[0]["id"] == "f2" and lf[0]["voice_note_count"] == 0 and "voice" not in lf[0])
check("mcp list_feedback user filter", len(T.list_feedback("bob")) == 2 and T.list_feedback("amy") == [])
ld = T.list_diet("bob", date_from=today)
check("mcp list_diet", [x["id"] for x in ld if x["id"] in ("m1", "m2")] == ["m2", "m1"])
ds = T.diet_summary("bob", 7)
check("mcp diet_summary", ds["days_logged"] == 1 and ds["per_day"][0]["calories"] == 1000 and
      ds["average_per_logged_day"]["protein_g"] == 20)
bwt = T.body_weight("bob", 60)
check("mcp body_weight + trend", [p["weight_kg"] for p in bwt["points"]] == [82.0, 81.0, 80.0, 81.5] or
      [p["weight_kg"] for p in bwt["points"]][:3] == [82.0, 81.0, 80.0])
check("mcp body_weight slope", abs(bwt["trend_kg_per_week"] + 1.0) < 0.8 and bwt["latest_kg"] is not None)
ls = T.list_sessions("bob", limit=50)
s1 = [x for x in ls if x["id"] == "w1"][0]
check("mcp list_sessions: checkin counts only", s1["checkin"] == {"body_weight_kg": 81.5, "note": "felt strong", "at": NOW.replace("Z", ".000000Z"),
                                                                 "photo_count": 1, "voice_count": 0, "video_count": 0} or
      (s1["checkin"]["photo_count"] == 1 and "photos" not in s1["checkin"]))
check("mcp timed brief", s1["exercises"][0]["type"] == "timed" and s1["exercises"][0]["best_hold_s"] == 30)
gs = T.get_session("bob", "w1")
check("mcp get_session checkin + timed", gs["checkin"]["note"] == "felt strong" and gs["exercises"][0]["total_held_s"] == 30)
check("mcp progress timed", T.get_progress("bob", "plank")["type"] == "timed")
check("mcp status counters", T.server_status()["counts"]["feedback_new"] == 1)
check("mcp tool lists", len(T.ALL_TOOLS) == 32 and "add_food" in T.WRITE_TOOLS and "add_food" not in T.default_config()["tools"].keys() - set(T.WRITE_TOOLS) and
      not T.default_config()["tools"]["add_food"])
try:
    T.run_tool("add_food", T.add_food, {"username": "bob", "name": "x", "calories": 1})
    check("add_food blocked without writes", False)
except T.McpError:
    check("add_food blocked without writes", True)
T.update_config({"writes_enabled": True, "tools": {"add_food": True}})
out = json.loads(T.run_tool("add_food", T.add_food, {"username": "bob", "name": "Banana", "calories": 105, "meal": "snack",
                                                      "date": today, "time": "16:20", "quantity": "1 medium"}))
check("add_food writes + shows in sync", out["ok"] and "Banana" in [x["name"] for x in
      c.get(f"/api/food?date={today}", headers=H).json()])
for bad in ({"name": "", "calories": 1}, {"name": "x", "calories": -3}, {"name": "x", "calories": 1, "date": "6/10"},
            {"name": "x", "calories": 1, "meal": "brunch"}, {"name": "x", "calories": 1, "time": "25:00"}):
    try:
        T.add_food("bob", **bad)
        check(f"add_food rejects {bad}", False)
    except T.McpError:
        check(f"add_food rejects {bad}", True)

# ------------------------------------------------------------ real server smoke test (port 8016)
smoke_dir = Path(tempfile.mkdtemp(prefix="gbv06s_"))
env = dict(os.environ, GYMBUDDY_DATA=str(smoke_dir), GYMBUDDY_DB=str(smoke_dir / "s.db"), GYMBUDDY_PORT="8016", GYMBUDDY_MEDIA_QUOTA="")
py = SERVER / ".venv" / "Scripts" / "python.exe"
proc = subprocess.Popen([str(py if py.is_file() else sys.executable), "-m", "uvicorn", "main:app", "--host", "127.0.0.1",
                         "--port", "8016", "--log-level", "warning"], cwd=str(SERVER), env=env,
                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    base = "http://127.0.0.1:8016"
    for _ in range(60):
        try:
            urllib.request.urlopen(base + "/api/health", timeout=1)
            break
        except Exception:
            time.sleep(0.25)

    def call(method, path, body=None, headers=None):
        req = urllib.request.Request(base + path, data=body, method=method, headers=headers or {})
        try:
            with urllib.request.urlopen(req, timeout=10) as r:
                return r.status, r.read(), dict(r.headers)
        except urllib.error.HTTPError as e:
            return e.code, e.read(), dict(e.headers)

    s, b, _ = call("POST", "/api/auth/register", json.dumps({"username": "zed", "password": "secret1"}).encode(),
                   {"Content-Type": "application/json"})
    th = {"Authorization": "Bearer " + json.loads(b)["token"]}
    data = os.urandom(3_000_000)
    s, b, _ = call("PUT", "/api/media/eeeeeeee-0000-4000-8000-000000000005?purpose=feedback&kind=video", data, {**th, "Content-Type": "video/mp4"})
    check("live: PUT 3 MB video", s == 200 and json.loads(b)["bytes"] == len(data))
    s, b, h = call("GET", "/api/media/eeeeeeee-0000-4000-8000-000000000005", None, {**th, "Range": "bytes=1000000-1000009"})
    check("live: Range GET", s == 206 and b == data[1000000:1000010] and h.get("content-type", h.get("Content-Type")) == "video/mp4")
    s, b, h = call("GET", "/api/media/eeeeeeee-0000-4000-8000-000000000005", None, th)
    check("live: full GET", s == 200 and b == data)
    s, _, _ = call("GET", "/admin/status", None, {"X-Admin-Token": (smoke_dir / "admin_token").read_text().strip(),
                                                  "X-Forwarded-For": "8.8.8.8"})
    check("live: admin rejects forwarded header", s == 403)
finally:
    proc.terminate()
    try:
        proc.wait(timeout=10)
    except subprocess.TimeoutExpired:
        proc.kill()

print("\nFAILED: %d" % len(fails) if fails else "\nALL PASSED")
sys.exit(1 if fails else 0)
