"""Account deletion (Google Play 'Delete my account'): POST /api/me/delete-account, POST /admin/users/{uid}/delete,
/control/users/{uid}/delete, backups cleaned, pending folder removals, last-account registration rule, CLI usage.
Temp data only (GYMBUDDY_DATA/GYMBUDDY_DB); in-process TestClient, no port is opened. Fake test values only.
Run: server\\.venv\\Scripts\\python.exe server\\tests\\test_account_delete.py"""
import base64
import json
import os
import sqlite3
import sys
import tempfile
from pathlib import Path

TMP = Path(tempfile.mkdtemp(prefix="gbacctdel_"))
os.environ["GYMBUDDY_DATA"] = str(TMP)
os.environ["GYMBUDDY_DB"] = str(TMP / "t.db")
os.environ["GYMBUDDY_PORT"] = "8029"
os.environ["GYMBUDDY_BACKUP_DELAY"] = "100000"
SERVER = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SERVER))

from fastapi.testclient import TestClient  # noqa: E402
import account  # noqa: E402
import main  # noqa: E402
import mcp_tools as T  # noqa: E402

assert str(T.DATA) == str(TMP)  # never the real server/data
fails = []


def check(name, cond):
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)


PW = "not-a-real-pw-1"
NOW = "2026-11-20T10:00:00.000000Z"
MARK_A = "MARKER-A-qzx-7731"   # text that must vanish from every database file
MARK_B = "MARKER-B-qzx-4410"
local = TestClient(main.app, client=("127.0.0.1", 5001))
A = {"X-Admin-Token": (TMP / "admin_token").read_text().strip()}
assert local.post("/admin/registration", json={"mode": "open"}, headers=A).status_code == 200


def register(name):
    j = local.post("/api/auth/register", json={"username": name, "password": PW, "device_name": "Test phone"}).json()
    return j, {"Authorization": "Bearer " + j["token"]}


def b64(b: bytes) -> str:
    return base64.b64encode(b).decode()


def seed(h, mark, voice_id):
    r = local.put(f"/api/media/{voice_id}?kind=voice&purpose=feedback", content=b"v" * 64,
                  headers={**h, "Content-Type": "audio/mp4"})
    assert r.status_code == 200, r.text
    body = {"notes": [{"id": "n1", "title": "t", "body": mark, "updated_at": NOW}],
            "workouts": [{"id": "w1", "name": mark, "updated_at": NOW}],
            "food": [{"id": "f1", "name": mark, "date": "2026-11-20", "calories": 100, "updated_at": NOW}],
            "feedback": [{"id": "fb1", "kind": "idea", "message": mark, "created_at": NOW, "updated_at": NOW,
                          "voice": [{"id": voice_id, "kind": "voice", "mime": "audio/mp4", "bytes": 64}]}],
            "day_marks": [{"date": "2026-11-19", "kind": "rest", "note": mark, "updated_at": NOW}]}
    assert local.post("/api/sync", json=body, headers=h).status_code == 200
    assert local.put("/api/vault/items", json={"items": [{"id": "item00001", "blob": b64(mark.encode())}]},
                     headers=h).status_code == 200
    assert local.put("/api/vault/media/media0001", content=b"c" * 100, headers=h).status_code == 200
    rr = local.put("/api/vault/recovery", json={"salt": b64(b"s" * 16), "params": {"n": 1}, "authToken": b64(b"a" * 32),
                                                "blob": b64(b"b" * 40), "proof": b64(b"p" * 32)}, headers=h)
    assert rr.status_code == 200, rr.text
    assert local.post("/api/food/review", json={"answers": [{"client_id": "answer0001", "item_id": "rice",
                                                             "field": "name_te", "verdict": "correct"}]},
                      headers=h).status_code == 200
    assert local.post("/api/diagnostics", json={"reports": [{"client_id": "rep1", "kind": "manual",
                                                             "message": "report text", "fingerprint": "fp-" + mark}]},
                      headers=h).status_code == 200


ja, HA = register("deluser.a")
jb, HB = register("deluser.b")
UA, UB = ja["user"]["id"], jb["user"]["id"]
VA, VB = "aaaaaaaa-0000-4000-8000-0000000000a1", "aaaaaaaa-0000-4000-8000-0000000000b1"
seed(HA, MARK_A, VA)
seed(HB, MARK_B, VB)
# shared product data contributed by A: anonymous, must stay
check("product created by A", local.post("/api/products", json={"barcode": "12345670", "name": "Test oats"},
                                         headers=HA).status_code == 200)
# backups made BEFORE the deletion hold A's rows
bk = local.post("/admin/backup", headers=A)
check("manual backup written", bk.status_code == 200)
mig = TMP / "t.db.bak-v17"
sqlite3.connect(TMP / "t.db").execute(f"VACUUM INTO '{mig.as_posix()}'")
backup_files = sorted((TMP / "backups").glob("gymbuddy-*.db")) + [mig]
check("A's text is inside the backups before", all(MARK_A.encode() in f.read_bytes() for f in backup_files))

# ------------------------------------------------------------------------------------- refusals
r = local.post("/api/me/delete-account", json={"password": PW, "confirm": "delete"}, headers=HA)
check("confirm must be exactly DELETE -> 400 confirm_required", r.status_code == 400 and r.json()["error"] == "confirm_required")
r = local.post("/api/me/delete-account", json={"password": PW})
check("no token -> 401", r.status_code == 401)
r = local.post("/api/me/delete-account", json={"password": "wrong-pw-9", "confirm": "DELETE"}, headers=HA)
check("wrong password -> 403 wrong_password", r.status_code == 403 and r.json()["error"] == "wrong_password")
check("nothing deleted after the refusals", local.get("/api/notes", headers=HA).status_code == 200
      and len(local.get("/api/notes", headers=HA).json()) == 1)
r = local.post("/api/me/delete-account", json={"confirm": "DELETE"}, headers=HA)
check("password missing -> 422", r.status_code == 422)

# ------------------------------------------------------------------------------------- the deletion
r = local.post("/api/me/delete-account", json={"password": PW, "confirm": "DELETE"}, headers=HA)
check("delete -> 200", r.status_code == 200)
j = r.json()
d = j["deleted"]
check("answer counts the rows", j["ok"] is True and d["account"] == 1 and d["notes"] == 1 and d["workouts"] == 1
      and d["food"] == 1 and d["feedback"] == 1 and d["day_marks"] == 1 and d["media"] == 1 and d["vault_items"] == 1
      and d["vault_media"] == 1 and d["vault_recovery"] == 1 and d["food_review"] == 1 and d["problem_reports"] == 1
      and d["devices"] == 1 and d["sessions"] == 1)
check("answer counts files and backups", j["files"] == {"media": 1, "vault": 1}
      and j["backups"] == {"checked": 2, "cleaned": 2, "failed": 0})
check("the old token is dead (401)", local.get("/api/auth/me", headers=HA).status_code == 401)
check("a repeat with the same token -> 401 (nothing left to delete)",
      local.post("/api/me/delete-account", json={"password": PW, "confirm": "DELETE"}, headers=HA).status_code == 401)
check("login with the old password fails",
      local.post("/api/auth/login", json={"username": "deluser.a", "password": PW}).status_code == 401)
con = sqlite3.connect(TMP / "t.db")
tables = [r[0] for r in con.execute("SELECT name FROM sqlite_master WHERE type='table'")]
left = {t: con.execute(f"SELECT COUNT(*) FROM {t} WHERE user_id=?", (UA,)).fetchone()[0]
        for t in tables if "user_id" in [c[1] for c in con.execute(f"PRAGMA table_info({t})")]}
check("no row of A in any table with a user_id", sum(left.values()) == 0)
check("no users/devices/tokens row of A", con.execute("SELECT COUNT(*) FROM users WHERE id=?", (UA,)).fetchone()[0] == 0
      and con.execute("SELECT COUNT(*) FROM devices WHERE user_id=?", (UA,)).fetchone()[0] == 0)
check("problem reports of A gone, B's kept", con.execute("SELECT COUNT(*) FROM diag_reports").fetchone()[0] == 1
      and con.execute("SELECT COUNT(*) FROM diag_groups").fetchone()[0] == 1)
check("product stays (anonymous shared data)", con.execute("SELECT COUNT(*) FROM products").fetchone()[0] == 1)
con.close()
check("A's text is not in the database file any more (secure_delete)", MARK_A.encode() not in (TMP / "t.db").read_bytes())
check("B's text is still there", MARK_B.encode() in (TMP / "t.db").read_bytes())
check("A's media and vault folders are gone", not (TMP / "media" / UA).exists() and not (TMP / "vault" / UA).exists())
check("B's media and vault folders are kept", (TMP / "media" / UB / VB).is_file() and (TMP / "vault" / UB / "media0001").is_file())
check("B still sees all of B's data", len(local.get("/api/notes", headers=HB).json()) == 1
      and local.get("/api/vault/stats", headers=HB).json()["items"] == 1
      and local.get(f"/api/media/{VB}", headers=HB).status_code == 200)
for f in backup_files:
    bcon = sqlite3.connect(f)
    n = bcon.execute("SELECT COUNT(*) FROM users WHERE id=?", (UA,)).fetchone()[0] + \
        bcon.execute("SELECT COUNT(*) FROM notes WHERE user_id=?", (UA,)).fetchone()[0]
    nb = bcon.execute("SELECT COUNT(*) FROM notes WHERE user_id=?", (UB,)).fetchone()[0]
    bcon.close()
    check(f"backup {f.name}: A gone, B kept, A's text erased", n == 0 and nb == 1 and MARK_A.encode() not in f.read_bytes())
main.admin.logbook.flush()
ev = "".join(p.read_text(encoding="utf-8") for p in (TMP / "logs").glob("events-*.jsonl"))
check("audit line written", "account deleted by the account holder" in ev)
check("audit line has no username or user id", "deluser.a" not in ev and UA not in ev)
check("admin users list no longer has A", [u["username"] for u in local.get("/admin/users", headers=A).json()] == ["deluser.b"])

# ------------------------------------------------------------------------------------- rate limit
jc, HC = register("deluser.c")
codes = [local.post("/api/me/delete-account", json={"password": "wrong-pw-9", "confirm": "DELETE"}, headers=HC).status_code
         for _ in range(5)]
r = local.post("/api/me/delete-account", json={"password": PW, "confirm": "DELETE"}, headers=HC)
check("5 tries per account per 15 min, then 429 even with the right password",
      codes == [403] * 5 and r.status_code == 429 and r.json()["error"] == "rate_limited" and "retry-after" in r.headers)
check("rate-limited account still exists", local.get("/api/auth/me", headers=HC).status_code == 200)
main.limiter.reset()

# ------------------------------------------------------------------------------------- admin door
check("admin delete needs confirm DELETE", local.post(f"/admin/users/{jc['user']['id']}/delete", json={"confirm": "yes"},
                                                       headers=A).status_code == 400)
check("admin delete unknown user -> 404", local.post("/admin/users/" + "0" * 32 + "/delete", json={"confirm": "DELETE"},
                                                     headers=A).status_code == 404)
check("admin delete not reachable from the LAN", TestClient(main.app, client=("192.168.1.9", 5002)).post(
    f"/admin/users/{jc['user']['id']}/delete", json={"confirm": "DELETE"}, headers=A).status_code == 403)
r = local.post(f"/admin/users/{jc['user']['id']}/delete", json={"confirm": "DELETE"}, headers=A)
check("admin delete -> 200 and the account is gone", r.status_code == 200 and r.json()["deleted"]["account"] == 1
      and local.get("/api/auth/me", headers=HC).status_code == 401)
check("admin delete again -> 404 (idempotent: nothing left)", local.post(
    f"/admin/users/{jc['user']['id']}/delete", json={"confirm": "DELETE"}, headers=A).status_code == 404)

# ------------------------------------------------------------------------------------- pending folder removal
jd, HD = register("deluser.d")
assert local.put("/api/vault/media/media0002", content=b"c" * 10, headers=HD).status_code == 200
real_remove = account._remove_dir
account._remove_dir = lambda d: False  # simulate a file Windows keeps open
try:
    r = local.post("/api/me/delete-account", json={"password": PW, "confirm": "DELETE"}, headers=HD)
finally:
    account._remove_dir = real_remove
pend = json.loads((TMP / "pending_deletes.json").read_text())
check("a folder that could not be removed is remembered", r.status_code == 200 and pend["users"] == [jd["user"]["id"]]
      and (TMP / "vault" / jd["user"]["id"]).is_dir())
check("retry removes it and clears the list", account.retry_pending() == 0 and not (TMP / "vault" / jd["user"]["id"]).exists()
      and not (TMP / "pending_deletes.json").exists())

# ------------------------------------------------------------------------------------- invites keep no username
local.post("/admin/registration", json={"mode": "invite"}, headers=A)
code = local.post("/admin/invites", json={"label": "test"}, headers=A).json()["code"]
je = local.post("/api/auth/register", json={"username": "deluser.e", "password": PW, "invite_code": code}).json()
HE = {"Authorization": "Bearer " + je["token"]}
local.post("/api/me/delete-account", json={"password": PW, "confirm": "DELETE"}, headers=HE)
inv = [i for i in local.get("/admin/invites", headers=A).json() if i["label"] == "test"][0]
check("used invite stays used but forgets the username", inv["status"] == "used" and inv["used_by"] is None)

# ------------------------------------------------------------------------------------- the last account
local.post("/api/me/delete-account", json={"password": PW, "confirm": "DELETE"}, headers=HB)
check("server has no accounts left", local.get("/admin/users", headers=A).json() == [])
check("settings remember that accounts existed", json.loads((TMP / "settings.json").read_text()).get("accounts_existed") is True)
r = local.post("/api/auth/register", json={"username": "stranger1", "password": PW})
check("after the last account is deleted the mode still decides (invite needed, no 'first account' bypass)",
      r.status_code == 403 and r.json()["error"] == "invite_required")
local.post("/admin/registration", json={"mode": "closed"}, headers=A)
check("closed stays closed", local.post("/api/auth/register", json={"username": "stranger1", "password": PW}).status_code == 403)
local.post("/admin/registration", json={"mode": "open"}, headers=A)
check("open lets a new account in", local.post("/api/auth/register", json={"username": "newuser1", "password": PW}).status_code == 200)

# ------------------------------------------------------------------------------------- CLI usage text
import gymbuddy_cli  # noqa: E402
try:
    gymbuddy_cli.cmd_users(["delete"])
    check("CLI usage for a bad call", False)
except gymbuddy_cli.CliError as e:
    check("CLI usage lists delete", "delete <name> [--yes]" in str(e))

print(f"\n{'ALL PASSED' if not fails else str(len(fails)) + ' FAILED'}")
sys.exit(1 if fails else 0)
