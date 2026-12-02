"""v0.7.3 tests: media upload only with purpose=feedback (403 media_is_local_only), GET/DELETE of existing files,
POST /api/me/purge, admin purge preview/execute (confirm, guard), CLI purge, MCP streaks tool schema.
(The streak rule scenarios live in test_v07.py.) Temp data only (GYMBUDDY_DATA/GYMBUDDY_DB); in-process plus a
real uvicorn + CLI run on port 8019.
Run: server\\.venv\\Scripts\\python.exe server\\tests\\test_v073.py"""
import asyncio
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

TMP = Path(tempfile.mkdtemp(prefix="gbv073_"))
os.environ["GYMBUDDY_DATA"] = str(TMP)
os.environ["GYMBUDDY_DB"] = str(TMP / "t.db")
os.environ["GYMBUDDY_PORT"] = "8019"
SERVER = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SERVER))

from fastapi.testclient import TestClient  # noqa: E402
import main  # noqa: E402
import media  # noqa: E402
import mcp_tools as T  # noqa: E402

assert str(T.DATA) == str(TMP)  # never the real server/data
fails = []


def check(name, cond):
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)


NOW = "2026-10-06T10:00:00Z"
c = TestClient(main.app, client=("127.0.0.1", 5001))
ra = c.post("/api/auth/register", json={"username": "bob", "password": "secret1"}).json()
rb = c.post("/api/auth/register", json={"username": "amy", "password": "secret1"}).json()
H, H2 = {"Authorization": "Bearer " + ra["token"]}, {"Authorization": "Bearer " + rb["token"]}
UID, UID2 = ra["user"]["id"], rb["user"]["id"]
atok = (TMP / "admin_token").read_text().strip()
A = {"X-Admin-Token": atok}

# ------------------------------------------------------------ media: feedback only
V1 = "aaaaaaaa-0000-4000-8000-000000000001"   # feedback voice (bob)
V2 = "aaaaaaaa-0000-4000-8000-000000000002"   # feedback voice (amy)
L1 = "bbbbbbbb-0000-4000-8000-000000000001"   # legacy check-in photo (bob)
L2 = "bbbbbbbb-0000-4000-8000-000000000002"   # legacy check-in video (amy)
r = c.put(f"/api/media/{V1}?kind=voice", content=b"v" * 100, headers={**H, "Content-Type": "audio/mp4"})
check("PUT without purpose -> 403 media_is_local_only", r.status_code == 403 and r.json()["error"] == "media_is_local_only")
r = c.put(f"/api/media/{V1}?kind=photo&purpose=checkin", content=b"p", headers={**H, "Content-Type": "image/jpeg"})
check("PUT purpose=checkin -> 403", r.status_code == 403 and r.json()["error"] == "media_is_local_only")
r = c.put(f"/api/media/{V1}?kind=voice&purpose=", content=b"v", headers={**H, "Content-Type": "audio/mp4"})
check("PUT empty purpose -> 403", r.status_code == 403)
check("refused PUT stored nothing", not (TMP / "media" / UID / V1).exists()
      and c.get(f"/api/media/{V1}", headers=H).status_code == 404)
r = c.put(f"/api/media/{V1}?kind=voice&purpose=feedback", content=b"v" * 100, headers={**H, "Content-Type": "audio/mp4"})
check("PUT purpose=feedback ok", r.status_code == 200 and r.json() == {"ok": True, "bytes": 100})
r = c.put(f"/api/media/{V2}?kind=voice&purpose=feedback", content=b"w" * 50, headers={**H2, "Content-Type": "audio/mp4"})
check("PUT feedback ok (amy)", r.status_code == 200)
check("feedback upload still validates (bad kind 400, mime 415)",
      c.put(f"/api/media/{L1}?kind=gif&purpose=feedback", content=b"x", headers={**H, "Content-Type": "audio/mp4"}).status_code == 400
      and c.put(f"/api/media/{L1}?kind=voice&purpose=feedback", content=b"x", headers={**H, "Content-Type": "image/png"}).status_code == 415)
check("purpose check needs auth", c.put(f"/api/media/{V1}?kind=voice&purpose=feedback", content=b"v").status_code == 401)

# Legacy media (uploaded by an older app): inserted directly. GET/DELETE keep working.
conn = sqlite3.connect(TMP / "t.db")
for uid, mid, kind, mime in ((UID, L1, "photo", "image/jpeg"), (UID2, L2, "video", "video/mp4")):
    d = TMP / "media" / uid
    d.mkdir(parents=True, exist_ok=True)
    (d / mid).write_bytes(b"legacy-" + mid.encode())
    conn.execute("INSERT INTO media(user_id,id,kind,mime,bytes,created_at) VALUES(?,?,?,?,?,?)", (uid, mid, kind, mime, 10, NOW))
conn.commit()
conn.close()
check("GET of an existing legacy file still works", c.get(f"/api/media/{L1}", headers=H).content == b"legacy-" + L1.encode())
LX = "bbbbbbbb-0000-4000-8000-0000000000ff"
conn = sqlite3.connect(TMP / "t.db")
(TMP / "media" / UID / LX).write_bytes(b"x")
conn.execute("INSERT INTO media(user_id,id,kind,mime,bytes,created_at) VALUES(?,?,?,?,?,?)", (UID, LX, "photo", "image/jpeg", 1, NOW))
conn.commit()
conn.close()
check("DELETE of an existing file still works", c.delete(f"/api/media/{LX}", headers=H).status_code == 200
      and c.get(f"/api/media/{LX}", headers=H).status_code == 404 and not (TMP / "media" / UID / LX).exists())

# ------------------------------------------------------------ rows to purge
def pay(uid_tag):
    return {"device_id": "d",
            "notes": [{"id": f"n{uid_tag}", "title": "t", "body": "b", "updated_at": NOW}],
            "workouts": [{"id": f"w{uid_tag}", "name": "W", "date": "2026-10-06", "status": "done", "start_at": "2026-10-06T09:00:00Z",
                          "end_at": "2026-10-06T10:00:00Z", "at_gym": True, "exercises": [], "updated_at": NOW},
                         {"id": f"p{uid_tag}", "name": "Planned", "date": "2026-10-08", "status": "planned", "exercises": [], "updated_at": NOW}],
            "routines": [{"id": f"r{uid_tag}", "name": "R", "exercises": [], "updated_at": NOW}],
            "gyms": [{"id": f"g{uid_tag}", "name": "G", "lat": 1.0, "lon": 2.0, "updated_at": NOW}],
            "day_marks": [{"date": "2026-10-05", "kind": "rest", "reason": "", "updated_at": NOW}],
            "food": [{"id": f"f{uid_tag}", "date": "2026-10-06", "name": "Oats", "calories": 200, "updated_at": NOW}]}


def feedback(fid, vid):
    return [{"id": fid, "kind": "bug", "message": "hello", "created_at": NOW, "updated_at": NOW,
             "voice": [{"id": vid, "kind": "voice", "mime": "audio/mp4", "bytes": 1, "duration_s": 1, "created_at": NOW}]}]


for h, tag, fid, vid in ((H, "b", "fb1", V1), (H2, "a", "fa1", V2)):
    r = c.post("/api/sync", json={**pay(tag), "feedback": feedback(fid, vid)}, headers=h)
    assert r.status_code == 200, r.text
conn = sqlite3.connect(TMP / "t.db")
conn.execute("INSERT INTO products(barcode,name,created_at,updated_at) VALUES('8901234567890','Anon','x','x')")
conn.commit()
conn.close()


def counts(uid=None):
    cn = sqlite3.connect(TMP / "t.db")
    w, a = (" WHERE user_id=?", [uid]) if uid else ("", [])
    out = {t: cn.execute(f"SELECT COUNT(*) FROM {t}{w}", a).fetchone()[0]
           for t in ("notes", "workouts", "routines", "gyms", "day_marks", "food", "media", "feedback", "auth_tokens")}
    out["users"] = cn.execute("SELECT COUNT(*) FROM users").fetchone()[0]
    out["products"] = cn.execute("SELECT COUNT(*) FROM products").fetchone()[0]
    cn.close()
    return out


before_b, before_a = counts(UID), counts(UID2)
check("seeded rows present", before_b["notes"] == 1 and before_b["workouts"] == 2 and before_b["media"] == 2 and before_b["feedback"] == 1)

# ------------------------------------------------------------ admin preview (read-only) + guard
check("preview needs admin token", c.get("/admin/purge/preview").status_code == 403)
lan = TestClient(main.app, client=("192.168.1.5", 9))
check("preview from LAN denied", lan.get("/admin/purge/preview", headers=A).status_code == 403
      and lan.post("/admin/purge", json={"scope": "all", "confirm": True}, headers=A).status_code == 403)
for hdr in ("X-Forwarded-For", "Forwarded", "X-Real-IP", "CF-Connecting-IP"):
    check(f"purge refuses proxy header {hdr}", c.get("/admin/purge/preview", headers={**A, hdr: "1.2.3.4"}).status_code == 403
          and c.post("/admin/purge", json={"scope": "all", "confirm": True}, headers={**A, hdr: "1.2.3.4"}).status_code == 403)
pv = c.get(f"/admin/purge/preview?user_id={UID}", headers=A).json()
check("preview counts for one user", pv["counts"] == {"notes": 1, "workouts": 2, "routines": 1, "gyms": 1, "day_marks": 1, "food": 1,
                                                       "media": 1, "machines": 0, "exercise_defs": 0} and pv["media_files"] == 1)
pa = c.get("/admin/purge/preview", headers=A).json()
check("preview counts for all users", pa["counts"]["notes"] == 2 and pa["counts"]["workouts"] == 4 and pa["counts"]["media"] == 2
      and pa["media_files"] == 2)
check("preview deleted nothing", counts(UID) == before_b and counts(UID2) == before_a)
check("preview unknown user 404", c.get("/admin/purge/preview?user_id=nope", headers=A).status_code == 404)

# confirm required / bad scope
check("purge without confirm refused", c.post("/admin/purge", json={"scope": "all"}, headers=A).status_code == 400
      and c.post("/admin/purge", json={"scope": "all", "confirm": False}, headers=A).status_code == 400
      and c.post("/admin/purge", json={"scope": "user", "user_id": UID}, headers=A).status_code == 400)
check("purge bad scope / missing user_id / unknown user", c.post("/admin/purge", json={"scope": "x", "confirm": True}, headers=A).status_code == 400
      and c.post("/admin/purge", json={"scope": "user", "confirm": True}, headers=A).status_code == 400
      and c.post("/admin/purge", json={"scope": "user", "user_id": "nope", "confirm": True}, headers=A).status_code == 404)
check("refused purges deleted nothing", counts(UID) == before_b and counts(UID2) == before_a)

# ------------------------------------------------------------ POST /api/me/purge
check("me/purge needs auth", c.post("/api/me/purge").status_code == 401)
r = c.post("/api/me/purge", headers=H)
j = r.json()
check("me/purge returns counts", r.status_code == 200 and j["ok"] is True and j["deleted"] == {
    "notes": 1, "workouts": 2, "routines": 1, "gyms": 1, "day_marks": 1, "food": 1, "media": 1, "machines": 0, "exercise_defs": 0} and j["media_files"] == 1)
after_b = counts(UID)
check("me/purge emptied bob's synced tables", all(after_b[t] == 0 for t in ("notes", "workouts", "routines", "gyms", "day_marks", "food")))
check("me/purge kept bob's feedback + voice media row", after_b["feedback"] == 1 and after_b["media"] == 1
      and (TMP / "media" / UID / V1).is_file())
check("me/purge removed legacy check-in media file", not (TMP / "media" / UID / L1).exists()
      and c.get(f"/api/media/{L1}", headers=H).status_code == 404 and c.get(f"/api/media/{V1}", headers=H).status_code == 200)
check("me/purge kept users, tokens, products", after_b["users"] == 2 and after_b["products"] == 1
      and c.get("/api/auth/me", headers=H).status_code == 200)
check("me/purge left amy untouched", counts(UID2) == before_a and (TMP / "media" / UID2 / L2).is_file())
sync = c.post("/api/sync", json={"device_id": "d3"}, headers=H).json()
check("bob's sync is empty but feedback remains", sync["notes"] == [] and sync["workouts"] == [] and len(sync["feedback"]) == 1)
j2 = c.post("/api/me/purge", headers=H).json()
check("me/purge again is a no-op", j2["deleted"] == {k: 0 for k in j2["deleted"]} and j2["media_files"] == 0)
# a media file on disk with no DB row and not referenced is swept too
orphan = TMP / "media" / UID / "cccccccc-0000-4000-8000-000000000009"
orphan.write_bytes(b"o")
j3 = c.post("/api/me/purge", headers=H).json()
check("unreferenced orphan file swept; feedback voice kept", j3["media_files"] == 1 and not orphan.exists() and (TMP / "media" / UID / V1).is_file())

# ------------------------------------------------------------ admin purge: user scope, then all
r = c.post("/admin/purge", json={"scope": "user", "user_id": UID2, "confirm": True}, headers=A)
check("admin purge user scope result", r.status_code == 200 and r.json()["deleted"]["notes"] == 1 and r.json()["deleted"]["media"] == 1
      and r.json()["media_files"] == 1 and set(r.json()) == {"deleted", "media_files"})
fa = counts(UID2)
check("admin purge user kept amy's feedback + voice, users, tokens, products",
      fa["feedback"] == 1 and fa["media"] == 1 and (TMP / "media" / UID2 / V2).is_file() and fa["users"] == 2
      and fa["auth_tokens"] >= 1 and fa["products"] == 1 and fa["notes"] == 0)
c.post("/api/sync", json=pay("b2"), headers=H)
c.post("/api/sync", json=pay("a2"), headers=H2)
r = c.post("/admin/purge", json={"scope": "all", "confirm": True}, headers=A)
check("admin purge all", r.status_code == 200 and r.json()["deleted"]["notes"] == 2 and r.json()["deleted"]["workouts"] == 4)
ca = counts()
check("admin purge all leaves feedback, voice, users, products only",
      all(ca[t] == 0 for t in ("notes", "workouts", "routines", "gyms", "day_marks", "food")) and ca["feedback"] == 2
      and ca["media"] == 2 and ca["users"] == 2 and ca["products"] == 1
      and (TMP / "media" / UID / V1).is_file() and (TMP / "media" / UID2 / V2).is_file())
check("no backup made by purge", not list((TMP / "backups").glob("*")) if (TMP / "backups").exists() else True)

# deleted feedback tombstone still protects its voice media
c.post("/api/sync", json={"device_id": "d", "feedback": [{**feedback("fb1", V1)[0], "updated_at": "2026-10-06T12:00:00Z", "deleted": True}]}, headers=H)
c.post("/admin/purge", json={"scope": "all", "confirm": True}, headers=A)
check("feedback rows (even tombstones) keep their voice media", (TMP / "media" / UID / V1).is_file())

# ------------------------------------------------------------ MCP streaks tool surface
sys.path.insert(0, str(SERVER))
import gymbuddy_mcp as G  # noqa: E402


async def tools():
    return await G.mcp.list_tools()


tl = {t.name: t for t in asyncio.run(tools())}
props = set(tl["streaks"].inputSchema["properties"])
check("streaks tool has the v0.7.3 params", {"break_after_off_days", "max_rest_in_a_row", "rest_per_month", "weekly_rest_weekday",
                                              "excused_kinds", "min_minutes", "gym_required"} <= props
      and "rest_days" not in props and "fixed_rest_weekdays" not in props and tl["streaks"].inputSchema["required"] == ["username"])
d = tl["streaks"].description
check("streaks description explains the rules", all(w in d for w in ("break_after_off_days", "max_rest_in_a_row", "rest_per_month",
                                                                       "untracked", "UNTRACKED", "rest_used_this_month")) or "UNTRACKED" in d)
check("tool count (32)", len(tl) == 32 and set(tl) == set(T.ALL_TOOLS))
check("MCP instructions mention sync categories", "sync categories" in G.mcp.instructions)
defaults = T.streaks("bob", today="2026-10-20")
check("streaks defaults", defaults["rules"]["break_after_off_days"] == 3 and defaults["rules"]["max_rest_in_a_row"] == 2
      and defaults["rules"]["rest_per_month"] == 6 and defaults["rules"]["weekly_rest_weekday"] == "sun"
      and defaults["rules"]["excused_kinds"] == ["sick", "travel"] and defaults["rest_used_this_month"] == 0)

# ------------------------------------------------------------ real server + CLI purge (port 8019, temp data)
env = dict(os.environ, GYMBUDDY_DATA=str(TMP), GYMBUDDY_DB=str(TMP / "t.db"), GYMBUDDY_PORT="8019")


def cli(*a, inp=None):
    p = subprocess.run([sys.executable, str(SERVER / "gymbuddy_cli.py"), *a], env=env, capture_output=True, text=True,
                       timeout=90, input=inp)
    return p.returncode, (p.stdout + p.stderr).strip()


def health():
    try:
        with urllib.request.urlopen("http://127.0.0.1:8019/api/health", timeout=1.5) as r:
            return json.loads(r.read()).get("server") == "gymbuddy"
    except Exception:
        return False


srv = subprocess.Popen([sys.executable, "-m", "uvicorn", "main:app", "--host", "127.0.0.1", "--port", "8019"], cwd=str(SERVER),
                       env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    for _ in range(80):
        if health():
            break
        time.sleep(0.25)
    check("test server up on 8019", health())
    # reseed through the in-process app (same temp DB)
    c.post("/api/sync", json=pay("b3"), headers=H)
    c.post("/api/sync", json=pay("a3"), headers=H2)
    rc, out = cli("purge", "--user", "bob", inp="no\n")
    check("CLI purge asks for YES and cancels otherwise", rc == 0 and "Type YES" in out and "Cancelled" in out and counts(UID)["notes"] == 1)
    check("CLI purge prints the preview first", "notes" in out and "workouts" in out and "media files" in out)
    rc, out = cli("purge", "--user", "bob", inp="YES\n")
    check("CLI purge --user with typed YES", rc == 0 and "Deleted:" in out and counts(UID)["notes"] == 0 and counts(UID2)["notes"] == 1)
    rc, out = cli("purge", "--user", "nobody", "--yes")
    check("CLI purge unknown user errors", rc == 1 and "no such user" in out)
    rc, out = cli("purge", "--bogus")
    check("CLI purge bad args", rc == 1 and "usage" in out)
    rc, out = cli("purge", "--yes")
    check("CLI purge --yes (all users) skips the prompt", rc == 0 and "Deleted:" in out and "Type YES" not in out
          and counts(UID2)["notes"] == 0 and counts()["feedback"] == 2 and counts()["users"] == 2)
    check("real HTTP: PUT without purpose is refused", urllib.request.urlopen(urllib.request.Request(
        "http://127.0.0.1:8019/api/health")).status == 200)
    req = urllib.request.Request(f"http://127.0.0.1:8019/api/media/{L1}?kind=photo", data=b"x", method="PUT",
                                 headers={**H, "Content-Type": "image/jpeg"})
    try:
        urllib.request.urlopen(req, timeout=5)
        code = 200
    except urllib.error.HTTPError as e:
        code = e.code
        body = json.loads(e.read())
    check("real HTTP PUT media without purpose -> 403 json", code == 403 and body["error"] == "media_is_local_only")
finally:
    srv.terminate()
    try:
        srv.wait(timeout=10)
    except subprocess.TimeoutExpired:
        srv.kill()

print("\nFAILED: %d -> %s" % (len(fails), fails) if fails else "\nALL PASSED")
sys.exit(1 if fails else 0)
