"""0.13.0 tests (ADDENDUM Z, server): encrypted vault (items, changes paging, media), device sessions + revocation,
admin endpoints, MCP vault_stats, quota, rate limits, purge, redaction, migration from a pre-0.13 database and a
plaintext-marker leak audit (DB file, vault files, every response, in-process logs and a real uvicorn on port 8022).
Temp data only (GYMBUDDY_DATA/GYMBUDDY_DB), never port 8000 and never server/data.
Run: server\\.venv\\Scripts\\python.exe server\\tests\\test_vault.py"""
import base64
import hashlib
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

TMP = Path(tempfile.mkdtemp(prefix="gb131_"))
os.environ["GYMBUDDY_DATA"] = str(TMP)
os.environ["GYMBUDDY_DB"] = str(TMP / "t.db")
os.environ["GYMBUDDY_PORT"] = "8022"
SERVER = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SERVER))

fails = []
n_checks = 0


def check(name, cond):
    global n_checks
    n_checks += 1
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)


# ---------------------------------------- a pre-0.13 database: 4-column auth_tokens, one live token, no devices
OLD_TOKEN = "old-token-from-before-0.13.0-abcdefghijklmnop"
OLD_UID = "a" * 32
old = sqlite3.connect(TMP / "t.db")
old.executescript(f"""
CREATE TABLE users(id TEXT PRIMARY KEY, username TEXT NOT NULL UNIQUE, pw_hash TEXT NOT NULL, created_at TEXT NOT NULL,
  disabled INTEGER NOT NULL DEFAULT 0);
CREATE TABLE auth_tokens(token_hash TEXT PRIMARY KEY, user_id TEXT NOT NULL, created_at TEXT NOT NULL, expires_at TEXT NOT NULL);
INSERT INTO users(id,username,pw_hash,created_at) VALUES('{OLD_UID}','oldtimer','x','2026-01-01T00:00:00.000000Z');
INSERT INTO auth_tokens VALUES('{hashlib.sha256(OLD_TOKEN.encode()).hexdigest()}','{OLD_UID}','2026-01-02T00:00:00.000000Z','2099-01-01T00:00:00.000000Z');
""")
old.commit()
old.close()

from fastapi.testclient import TestClient  # noqa: E402
import main  # noqa: E402
import admin  # noqa: E402
import vault  # noqa: E402
import mcp_tools as T  # noqa: E402
from cryptography.hazmat.primitives.ciphers.aead import AESGCM  # noqa: E402

DBF = TMP / "t.db"
ADM = {"X-Admin-Token": (TMP / "admin_token").read_text().strip()}
local = TestClient(main.app, client=("127.0.0.1", 5001))
lan = TestClient(main.app, client=("192.168.1.50", 5002))
lan2 = TestClient(main.app, client=("192.168.1.51", 5003))

# ----------------------------------------------------------------------- migration
cols = [r[1] for r in sqlite3.connect(DBF).execute("PRAGMA table_info(auth_tokens)")]
check("migration: auth_tokens gained device_id, old columns kept", "device_id" in cols and "token_hash" in cols)
tabs = {r[0] for r in sqlite3.connect(DBF).execute("SELECT name FROM sqlite_master WHERE type='table'")}
check("migration: vault tables + devices exist", {"vault_items", "vault_meta", "vault_media", "devices"} <= tabs)
main.init_db()
main.init_db()
check("migration: init_db idempotent", True)
OLDH = {"Authorization": "Bearer " + OLD_TOKEN}
check("migration: pre-0.13 token still works", lan.get("/api/auth/me", headers=OLDH).json()["username"] == "oldtimer")
dv = lan.get("/api/devices", headers=OLDH).json()["devices"]
check("migration: token adopted lazily as one device row", len(dv) == 1 and dv[0]["name"] == "Earlier login"
      and dv[0]["current"] is True and dv[0]["created_at"] == "2026-01-02T00:00:00.000000Z")
lan.get("/api/auth/me", headers=OLDH)
check("migration: adopting twice does not duplicate", len(lan.get("/api/devices", headers=OLDH).json()["devices"]) == 1)
check("migration: old token can use the vault", lan.get("/api/vault/stats", headers=OLDH).status_code == 200)

# --------------------------------------------------------------------------- setup
r1 = local.post("/api/auth/register", json={"username": "bob", "password": "secret1", "device_name": "Pixel 8"}).json()
r2 = local.post("/api/auth/register", json={"username": "amy", "password": "secret1"}).json()
H, H2 = {"Authorization": "Bearer " + r1["token"]}, {"Authorization": "Bearer " + r2["token"]}
UID, UID2 = r1["user"]["id"], r2["user"]["id"]
check("register returns device {id,name}", r1["device"]["name"] == "Pixel 8" and len(r1["device"]["id"]) == 16
      and r2["device"]["name"] == "Unknown device")
check("existing auth shape kept (token + user)", set(r1) == {"token", "user", "device"} and set(r1["user"]) == {"id", "username"})
check("/api/auth/me shape unchanged", set(lan.get("/api/auth/me", headers=H).json()) == {"id", "username"})
lg = local.post("/api/auth/login", json={"username": "bob", "password": "secret1", "device_name": "Old iPad\x00\n"}).json()
check("login returns a second device, name sanitised", lg["device"]["name"] == "Old iPad" and lg["device"]["id"] != r1["device"]["id"])
long_name = local.post("/api/auth/login", json={"username": "bob", "password": "secret1", "device_name": "x" * 500}).json()
check("device name capped at 64", len(long_name["device"]["name"]) == 64)
hdr_name = local.post("/api/auth/login", json={"username": "bob", "password": "secret1"},
                      headers={"X-GymBuddy-Device-Name": "Header Phone"}).json()
check("device name also accepted from X-GymBuddy-Device-Name", hdr_name["device"]["name"] == "Header Phone")
HB = {"Authorization": "Bearer " + lg["token"]}

# ----------------------------------------------------------------- crypto helper (test side only)
KEY = AESGCM.generate_key(256)  # random per run; the server never sees it
MARKER = "PLAINTEXT-MARKER-" + os.urandom(6).hex()


def seal(plain: bytes, aad: bytes = b"") -> bytes:
    n = os.urandom(12)
    return n + AESGCM(KEY).encrypt(n, plain, aad)


def b64(b: bytes) -> str:
    return base64.b64encode(b).decode()


def iid(tag: str) -> str:
    return "I" + hashlib.sha256(tag.encode()).hexdigest()[:30]  # looks like a truncated HMAC


def put(items, h=H, client=lan):
    return client.put("/api/vault/items", json={"items": [{"id": i, "blob": b64(b)} for i, b in items]}, headers=h)


SEEN = []  # every response body the server produced in this test, for the leak audit


def rec(resp):
    SEEN.append(resp.content)
    return resp


# ------------------------------------------------------------------------------ auth + gate
check("vault needs a token (401)", lan.get("/api/vault/stats").status_code == 401
      and lan.put("/api/vault/items", json={"items": []}).status_code == 401
      and lan.get("/api/vault/changes").status_code == 401 and lan.get("/api/devices").status_code == 401)
(TMP / "version.json").write_text(json.dumps({"version": "0.13.0", "build": 20, "min_build": 16, "notes": "n"}))
check("min_build gate applies to the vault (426)",
      lan.get("/api/vault/stats", headers={**H, "X-GymBuddy-Build": "1"}).status_code == 426)
st0 = lan.get("/api/vault/stats", headers=H).json()
check("empty stats shape", st0 == {"items": 0, "bytes": 0, "media_bytes": 0, "last_seq": 0, "last_upload_at": None,
                                   "quota": vault.VAULT_QUOTA})
ch0 = lan.get("/api/vault/changes", headers=H).json()
check("empty changes shape", ch0 == {"items": [], "next_seq": 0, "more": False})

# ------------------------------------------------------------------------ items: round trip, seq, upsert
b1 = seal(json.dumps({"type": "workout", "id": "w1", "data": {"note": MARKER}}).encode(), b"u|i1|1")
b2 = seal(b"second item " + os.urandom(100))
b3 = seal(b"third item")
r = rec(put([(iid("a"), b1), (iid("b"), b2), (iid("c"), b3)]))
check("PUT items -> {accepted, seq_max}", r.status_code == 200 and r.json() == {"accepted": 3, "seq_max": 3})
g = rec(lan.get("/api/vault/changes?since=0", headers=H)).json()
check("round trip: bytes unchanged, ids + seq 1..3", [(x["id"], x["seq"], base64.b64decode(x["blob"])) for x in g["items"]]
      == [(iid("a"), 1, b1), (iid("b"), 2, b2), (iid("c"), 3, b3)] and g["next_seq"] == 3 and g["more"] is False)
b2v2 = seal(b"second item, newer")
r = put([(iid("b"), b2v2)])
check("upsert: newer seq wins, accepted 1", r.json() == {"accepted": 1, "seq_max": 4})
g = lan.get("/api/vault/changes?since=0", headers=H).json()
check("upsert: one row per id, latest blob only", [x["id"] for x in g["items"]] == [iid("a"), iid("c"), iid("b")]
      and base64.b64decode(g["items"][2]["blob"]) == b2v2 and g["items"][2]["seq"] == 4)
check("changes since=3 returns only the upserted item", [x["seq"] for x in lan.get("/api/vault/changes?since=3", headers=H).json()["items"]] == [4])
check("changes beyond the end: empty, next_seq = since", lan.get("/api/vault/changes?since=99", headers=H).json()
      == {"items": [], "next_seq": 99, "more": False})
check("same id twice in one request: last wins, each gets a seq", put([(iid("d"), b"first-version-xx"), (iid("d"), b"second-version-xx")]).json() == {"accepted": 2, "seq_max": 6}
      and base64.b64decode([x for x in lan.get("/api/vault/changes?since=4", headers=H).json()["items"]][0]["blob"]) == b"second-version-xx")
s = lan.get("/api/vault/stats", headers=H).json()
check("stats: items, bytes, last_seq, last_upload_at", s["items"] == 4 and s["last_seq"] == 6 and s["media_bytes"] == 0
      and s["bytes"] == len(b1) + len(b2v2) + len(b3) + len(b"second-version-xx") and s["last_upload_at"])
check("another user sees nothing of it", lan.get("/api/vault/changes", headers=H2).json()["items"] == []
      and lan.get("/api/vault/stats", headers=H2).json()["items"] == 0)
check("per-user seq (user 2 starts at 1)", put([(iid("a"), b"amy's own item")], H2).json() == {"accepted": 1, "seq_max": 1}
      and base64.b64decode(lan.get("/api/vault/changes", headers=H).json()["items"][0]["blob"]) == b1)
check("empty batch accepted", put([]).json() == {"accepted": 0, "seq_max": 6})

# paging
many = [(iid(f"p{i}"), seal(f"payload {i}".encode())) for i in range(250)]
for k in range(0, 250, 100):
    put(many[k:k + 100], H2)
seen_ids, since, pages = [], 0, 0
while True:
    g = rec(lan.get(f"/api/vault/changes?since={since}&limit=200", headers=H2)).json()
    seen_ids += [x["id"] for x in g["items"]]
    pages += 1
    since = g["next_seq"]
    if not g["more"]:
        break
check("paging: 251 items in 2 pages, more flag, no gaps", len(seen_ids) == 251 and pages == 2 and len(set(seen_ids)) == 251)
check("limit clamps to 200 and 1", len(lan.get("/api/vault/changes?limit=5000", headers=H2).json()["items"]) == 200
      and len(lan.get("/api/vault/changes?limit=0", headers=H2).json()["items"]) == 1
      and len(lan.get("/api/vault/changes?limit=-4&since=-7", headers=H2).json()["items"]) == 1)
big = [(iid(f"big{i}"), os.urandom(900 * 1024)) for i in range(12)]
for k in range(0, 12, 5):
    put(big[k:k + 5], H2)
g = lan.get("/api/vault/changes?since=251", headers=H2).json()
check("changes byte cap: page ends early with more=true", g["more"] is True and 1 <= len(g["items"]) < 12)

# validation
check("bad id rejected (400 bad_id)", put([("short", b"xxxxxxxx")]).status_code == 400
      and put([("has space in it!!", b"x" * 20)]).json()["error"] == "bad_id")
check("bad base64 rejected", lan.put("/api/vault/items", json={"items": [{"id": iid("z"), "blob": "***not base64***"}]},
                                     headers=H).json()["error"] == "bad_blob")
check("empty blob rejected", lan.put("/api/vault/items", json={"items": [{"id": iid("z"), "blob": ""}]}, headers=H).status_code == 400)
check("item > 1 MiB rejected (413)", put([(iid("huge"), b"x" * (1024 * 1024 + 1))]).status_code == 413)
check("item == 1 MiB accepted", put([(iid("exact"), b"x" * (1024 * 1024))]).status_code == 200)
check("> 100 items rejected (413)", put([(iid(f"m{i}"), b"abcdefgh") for i in range(101)]).status_code == 413)
check("100 items accepted", put([(iid(f"m{i}"), b"abcdefgh") for i in range(100)]).status_code == 200)
check("malformed body: 422 without echo", lan.put("/api/vault/items", json={"items": "nope"}, headers=H).status_code == 422)
check("whole request body cap (413 before parsing)", lan.put("/api/vault/items", content=b"{" + b" " * (vault.ITEMS_BODY_CAP + 10),
                                                            headers={**H, "Content-Type": "application/json"}).status_code == 413)
check("a failed batch writes nothing (atomic validation)",
      put([(iid("ok1"), b"abcdefgh"), ("bad id!", b"abcdefgh")]).status_code == 400
      and all(x["id"] != iid("ok1") for x in lan.get("/api/vault/changes?since=0&limit=200", headers=H).json()["items"]))

# ------------------------------------------------------------------------------------- quota
orig_q = vault.VAULT_QUOTA
with sqlite3.connect(DBF) as qdb:
    used_now = qdb.execute("SELECT COALESCE(SUM(size),0) FROM vault_items WHERE user_id=?", (UID,)).fetchone()[0]
vault.VAULT_QUOTA = used_now + 100
r = put([(iid("q1"), b"x" * 200)])
j = r.json()
check("quota: 507 quota_exceeded with quota + used", r.status_code == 507 and j["error"] == "quota_exceeded"
      and j["quota"] == used_now + 100 and j["used"] == used_now)
check("quota: a rejected batch stores nothing", lan.get("/api/vault/stats", headers=H).json()["bytes"] == used_now)
check("quota: a replacement that shrinks is allowed", put([(iid("exact"), b"y" * 1000)]).status_code == 200)
check("quota: item that fits is allowed", put([(iid("q2"), b"x" * 50)]).status_code == 200)
vault.VAULT_QUOTA = lan.get("/api/vault/stats", headers=H).json()["bytes"] + 100  # after the shrink: 100 bytes of room
mq = lan.put(f"/api/vault/media/{iid('mq')}", content=b"m" * 5000, headers=H)
check("quota: media counted too (507)", mq.status_code == 507 and mq.json()["error"] == "quota_exceeded")
check("quota: a rejected media upload leaves no partial file", not list((TMP / "vault" / UID).glob(".*.part")))
vault.VAULT_QUOTA = orig_q

# ------------------------------------------------------------------------------------- media
MID = "M" + hashlib.sha256(b"media1").hexdigest()[:30]
raw = AESGCM(KEY).encrypt(b"\x00" * 12, (MARKER.encode() + os.urandom(200000)), b"media")
raw = b"\x00" * 12 + raw
r = rec(lan.put(f"/api/vault/media/{MID}", content=raw, headers=H))
check("media: single PUT completes", r.status_code == 200 and r.json() == {"ok": True, "received": len(raw), "complete": True, "bytes": len(raw)})
g = rec(lan.get(f"/api/vault/media/{MID}", headers=H))
check("media: GET returns identical bytes", g.status_code == 200 and g.content == raw and g.headers["accept-ranges"] == "bytes"
      and g.headers["x-vault-complete"] == "1")
g = lan.get(f"/api/vault/media/{MID}", headers={**H, "Range": "bytes=10-99"})
check("media: Range -> 206 + exact slice", g.status_code == 206 and g.content == raw[10:100]
      and g.headers["content-range"] == f"bytes 10-99/{len(raw)}")
h = lan.head(f"/api/vault/media/{MID}", headers=H)
check("media: HEAD size + complete flags", h.status_code == 200 and h.headers["content-length"] == str(len(raw))
      and h.headers["x-vault-complete"] == "1" and h.headers["x-vault-received"] == str(len(raw)))
check("media: another user cannot read (404)", lan.get(f"/api/vault/media/{MID}", headers=H2).status_code == 404
      and lan.head(f"/api/vault/media/{MID}", headers=H2).status_code == 404)
check("media: bad id 400 on PUT, 404 on GET", lan.put("/api/vault/media/..%2Fx", content=b"abc", headers=H).status_code in (400, 404)
      and lan.put("/api/vault/media/short", content=b"abcdefgh", headers=H).status_code == 400
      and lan.get("/api/vault/media/short", headers=H).status_code == 404)
check("media: no traversal outside the user folder", not any(p.name == "evil" for p in TMP.rglob("evil"))
      and lan.put("/api/vault/media/..%5C..%5Cevil_file_name", content=b"abc", headers=H).status_code in (400, 404))
check("media: unknown id 404", lan.get(f"/api/vault/media/{iid('nothere')}", headers=H).status_code == 404)
check("media: file on disk is exactly the ciphertext", (TMP / "vault" / UID / MID).read_bytes() == raw)

# resumable chunked upload
CID = "C" + hashlib.sha256(b"chunks").hexdigest()[:30]
data = os.urandom(300_000)
CH = 100_000


def chunk(a, b, total=len(data), mid=CID, h=H, body=None):
    return lan.put(f"/api/vault/media/{mid}", content=data[a:b + 1] if body is None else body,
                   headers={**h, "Content-Range": f"bytes {a}-{b}/{total}"})


r = chunk(0, CH - 1)
check("chunk 1: received, not complete", r.json() == {"ok": True, "received": CH, "complete": False})
h = lan.head(f"/api/vault/media/{CID}", headers=H)
check("HEAD of a partial upload: received + complete=0", h.status_code == 200 and h.headers["x-vault-received"] == str(CH)
      and h.headers["x-vault-complete"] == "0")
check("GET of a partial upload is 404", lan.get(f"/api/vault/media/{CID}", headers=H).status_code == 404)
r = chunk(2 * CH, 3 * CH - 1)
check("out-of-order chunk: 409 offset_mismatch + received", r.status_code == 409 and r.json()["error"] == "offset_mismatch" and r.json()["received"] == CH)
r = chunk(CH, 2 * CH - 1, body=b"short")
check("wrong-length chunk: 400 and the earlier bytes survive", r.status_code == 400
      and lan.head(f"/api/vault/media/{CID}", headers=H).headers["x-vault-received"] == str(CH))
check("resume at 'received'", chunk(CH, 2 * CH - 1).json()["received"] == 2 * CH)
check("repeat of an already-stored chunk: 409 with received", chunk(CH, 2 * CH - 1).status_code == 409)
r = chunk(2 * CH, 3 * CH - 1)
check("final chunk completes + bytes", r.json() == {"ok": True, "received": 300_000, "complete": True, "bytes": 300_000})
check("chunked file identical", lan.get(f"/api/vault/media/{CID}", headers=H).content == data)
check("restart at offset 0 replaces a partial", chunk(0, CH - 1).json()["complete"] is False
      and chunk(0, CH - 1).json()["received"] == CH)
lan.delete(f"/api/vault/media/{CID}", headers=H)
check("DELETE media removes file, partial and row", lan.get(f"/api/vault/media/{CID}", headers=H).status_code == 404
      and lan.head(f"/api/vault/media/{CID}", headers=H).status_code == 404 and not list((TMP / "vault" / UID).glob(f".{CID}*")))
check("bad Content-Range 400", lan.put(f"/api/vault/media/{CID}", content=b"abcd", headers={**H, "Content-Range": "bytes 5-2/9"}).status_code == 400
      and lan.put(f"/api/vault/media/{CID}", content=b"abcd", headers={**H, "Content-Range": "garbage"}).status_code == 400)
orig_max = vault.MEDIA_MAX
vault.MEDIA_MAX = 1000
check("media over the per-file limit: 413", lan.put(f"/api/vault/media/{iid('lim')}", content=b"x" * 1001, headers=H).status_code == 413)
vault.MEDIA_MAX = orig_max
st = lan.get("/api/vault/stats", headers=H).json()
check("stats include media_bytes", st["media_bytes"] == len(raw))

# ------------------------------------------------------------------ device sessions + revocation
devs = lan.get("/api/devices", headers=H).json()["devices"]
names = sorted(d["name"] for d in devs)
check("GET /api/devices lists this user's live devices only", "Pixel 8" in names and "Old iPad" in names
      and "Unknown device" not in names and all(set(d) == {"id", "name", "created_at", "last_seen_at", "current"} for d in devs))
check("current flag marks the calling device", [d["name"] for d in devs if d["current"]] == ["Pixel 8"])
other = [d for d in devs if d["name"] == "Old iPad"][0]["id"]
check("cannot sign out someone else's device (404)", lan.delete(f"/api/devices/{other}", headers=H2).status_code == 404
      and lan.get("/api/auth/me", headers=HB).status_code == 200)
check("unknown device 404", lan.delete("/api/devices/deadbeefdeadbeef", headers=H).status_code == 404)
r = lan.delete(f"/api/devices/{other}", headers=H)
check("DELETE /api/devices/{id} -> ok", r.status_code == 200 and r.json() == {"ok": True})
for label, resp in (("me", lan.get("/api/auth/me", headers=HB)), ("vault GET", lan.get("/api/vault/changes", headers=HB)),
                    ("vault PUT (early 401)", put([(iid("r1"), b"abcdefgh")], HB)),
                    ("media PUT", lan.put(f"/api/vault/media/{iid('r2')}", content=b"abc", headers=HB)),
                    ("devices", lan.get("/api/devices", headers=HB)), ("sync", lan.get("/api/workouts", headers=HB)),
                    ("DELETE vault", lan.request("DELETE", "/api/vault", json={"confirm": "PURGE"}, headers=HB))):
    j = resp.json()
    check(f"revoked device -> 401 device_revoked ({label})", resp.status_code == 401 and j.get("error") == "device_revoked"
          and resp.headers.get("www-authenticate") == "Bearer")
check("revoked device wrote nothing", lan.get("/api/vault/stats", headers=H).json()["last_seq"] == st["last_seq"])
check("other device unaffected", lan.get("/api/auth/me", headers=H).status_code == 200)
check("revoked device disappears from the list", [d["name"] for d in lan.get("/api/devices", headers=H).json()["devices"]] == ["Pixel 8", "Header Phone", "x" * 64] or
      "Old iPad" not in [d["name"] for d in lan.get("/api/devices", headers=H).json()["devices"]])
check("a plain bad token is still the old generic 401", lan.get("/api/auth/me", headers={"Authorization": "Bearer nope"}).json() == {"detail": "missing or invalid token"})
lgn = local.post("/api/auth/login", json={"username": "bob", "password": "secret1", "device_name": "Old iPad"}).json()
check("logging in again gives a fresh working device", lan.get("/api/vault/stats", headers={"Authorization": "Bearer " + lgn["token"]}).status_code == 200)
check("old revoked token stays revoked", lan.get("/api/auth/me", headers=HB).status_code == 401)
# self sign-out and logout
selfs = local.post("/api/auth/login", json={"username": "amy", "password": "secret1", "device_name": "Temp"}).json()
HS = {"Authorization": "Bearer " + selfs["token"]}
lan.delete(f"/api/devices/{selfs['device']['id']}", headers=HS)
check("a phone can sign itself out (then device_revoked)", lan.get("/api/auth/me", headers=HS).json()["error"] == "device_revoked")
lo = local.post("/api/auth/login", json={"username": "amy", "password": "secret1", "device_name": "Logout me"}).json()
HL = {"Authorization": "Bearer " + lo["token"]}
lan.post("/api/auth/logout", headers=HL)
check("logout: token dead and device gone from the list", lan.get("/api/auth/me", headers=HL).status_code == 401
      and "Logout me" not in [d["name"] for d in lan.get("/api/devices", headers=H2).json()["devices"]])
# last_seen_at is touched at most once a minute
did0 = r1["device"]["id"]
with sqlite3.connect(DBF) as dd:
    dd.execute("UPDATE devices SET last_seen_at='2020-01-01T00:00:00.000000Z' WHERE id=?", (did0,))
lan.get("/api/auth/me", headers=H)
ls1 = sqlite3.connect(DBF).execute("SELECT last_seen_at FROM devices WHERE id=?", (did0,)).fetchone()[0]
lan.get("/api/auth/me", headers=H)
ls2 = sqlite3.connect(DBF).execute("SELECT last_seen_at FROM devices WHERE id=?", (did0,)).fetchone()[0]
check("last_seen_at refreshed, then not rewritten within a minute", ls1 > "2025" and ls1 == ls2)
# password reset + disable revoke devices
tmp_user = local.post("/api/auth/register", json={"username": "cat", "password": "secret1", "device_name": "Cat phone"}).json()
HC = {"Authorization": "Bearer " + tmp_user["token"]}
local.post(f"/admin/users/{tmp_user['user']['id']}/reset-password", json={"password": "newpass1"}, headers=ADM)
check("admin password reset ends the session", lan.get("/api/auth/me", headers=HC).status_code == 401)

# --------------------------------------------------------------------------------- admin endpoints
check("admin endpoints are loopback + token only", lan.get("/admin/devices", headers=ADM).status_code == 403
      and local.get("/admin/devices").status_code == 403 and local.get("/admin/vault/stats").status_code == 403)
ad = local.get("/admin/devices?user=bob", headers=ADM).json()["devices"]
check("GET /admin/devices?user= by username", ad and all(d["username"] == "bob" and d["user_id"] == UID and d["revoked"] is False for d in ad)
      and {"id", "name", "created_at", "last_seen_at", "user_id", "username", "revoked", "revoked_at", "current"} == set(ad[0]))
check("admin devices: by user id, unknown user 404, all users", len(local.get(f"/admin/devices?user={UID}", headers=ADM).json()["devices"]) == len(ad)
      and local.get("/admin/devices?user=nobody", headers=ADM).status_code == 404
      and len(local.get("/admin/devices", headers=ADM).json()["devices"]) > len(ad))
check("admin include_revoked shows the revoked one", any(d["revoked"] for d in local.get("/admin/devices?user=bob&include_revoked=true", headers=ADM).json()["devices"]))
victim = [d for d in ad if d["name"] == "Header Phone"][0]["id"]
HV = {"Authorization": "Bearer " + hdr_name["token"]}
check("victim works before admin revoke", lan.get("/api/vault/stats", headers=HV).status_code == 200)
r = local.post(f"/admin/devices/{victim}/revoke", headers=ADM)
check("POST /admin/devices/{id}/revoke -> ok", r.json() == {"ok": True})
check("admin-revoked device -> 401 device_revoked", lan.get("/api/vault/stats", headers=HV).json()["error"] == "device_revoked")
check("admin revoke unknown device 404", local.post("/admin/devices/nope/revoke", headers=ADM).status_code == 404)
vs = local.get("/admin/vault/stats", headers=ADM).json()
ub = [u for u in vs["users"] if u["username"] == "bob"][0]
check("admin vault stats: numbers only", set(ub) == {"user_id", "username", "items", "bytes", "media_bytes", "media_files", "last_seq",
                                                       "last_upload_at", "devices", "recovery"} and ub["recovery"] == {"exists": False, "locked": False}
      and ub["items"] == lan.get("/api/vault/stats", headers=H).json()["items"]
      and ub["media_files"] == 1 and set(vs) == {"users", "total", "quota"} and vs["total"]["items"] >= ub["items"])
au = [u for u in local.get("/admin/users", headers=ADM).json() if u["username"] == "bob"][0]
check("/admin/users carries vault numbers + device count", au["vault_items"] == ub["items"] and au["vault_bytes"] == ub["bytes"]
      and au["vault_media_bytes"] == ub["media_bytes"] and au["vault_last_upload_at"] == ub["last_upload_at"] and au["devices"] == ub["devices"])
check("admin vault stats never contain an id, blob or marker", iid("a") not in json.dumps(vs) and MID not in json.dumps(vs) and "blob" not in json.dumps(vs))

# -------------------------------------------------------------------------------- rate limits
main.limiter.reset()
orig_rate = main.RATE["vault"]
main.RATE["vault"] = (4, 60)
codes = [lan.get("/api/vault/stats", headers=H).status_code for _ in range(6)]
r = lan.get("/api/vault/stats", headers=H)
check("per-IP rate limit: 429 + Retry-After", codes[:4] == [200] * 4 and codes[4] == 429 and r.status_code == 429
      and int(r.headers["retry-after"]) >= 1)
check("per-IP limit does not hit other IPs", lan2.get("/api/vault/stats", headers=H).status_code == 200)
check("local owner tools never throttled", all(local.get("/api/vault/stats", headers=H).status_code == 200 for _ in range(8)))
main.RATE["vault"] = orig_rate
main.limiter.reset()
orig_user = main.VAULT_USER_RATE
main.VAULT_USER_RATE = (3, 60)
codes = [(lan if i % 2 else lan2).get("/api/vault/stats", headers=H).status_code for i in range(5)]
check("per-user rate limit across IPs: 429 error rate_limited", codes[:3] == [200] * 3 and codes[3:] == [429, 429]
      and lan.get("/api/vault/stats", headers=H).json()["error"] == "rate_limited")
check("per-user limit does not hit another user", lan.get("/api/vault/stats", headers=H2).status_code == 200)
main.VAULT_USER_RATE = orig_user
main.limiter.reset()

# ---------------------------------------------------------------------------------------- MCP
check("mcp: vault_stats is a READ tool, on by default", "vault_stats" in T.READ_TOOLS and T.default_config()["tools"]["vault_stats"]
      and len(T.ALL_TOOLS) == 32)
out = json.loads(T.run_tool("vault_stats", T.vault_stats, {}))
mb = [u for u in out if u["username"] == "bob"][0]
check("mcp vault_stats: per-user numbers", set(mb) == {"username", "items", "bytes", "media_files", "media_bytes", "last_seq",
                                                      "last_upload_at", "devices", "encrypted"} and mb["items"] == ub["items"]
      and mb["encrypted"] is True and mb["media_files"] == 1)
one = json.loads(T.run_tool("vault_stats", T.vault_stats, {"username": "amy"}))
check("mcp vault_stats: one user", len(one) == 1 and one[0]["username"] == "amy" and one[0]["items"] == 263)
tool_src = open(SERVER / "mcp_tools.py", encoding="utf-8").read() + open(SERVER / "gymbuddy_mcp.py", encoding="utf-8").read()
check("mcp: vault tables only touched with COUNT/SUM/last_*", "SELECT blob" not in tool_src.lower()
      and "vault_items" in tool_src and "item_id" not in tool_src.split("def vault_stats")[1].split("def list_exercise_library")[0])

# ---------------------------------------------------------------------------- purge
check("DELETE /api/vault needs confirm", lan.request("DELETE", "/api/vault", headers=H).status_code == 400
      and lan.request("DELETE", "/api/vault", json={"confirm": "yes"}, headers=H).json()["error"] == "confirm_required"
      and lan.request("DELETE", "/api/vault", json={"confirm": "purge"}, headers=H).status_code == 400
      and lan.get("/api/vault/stats", headers=H).json()["items"] > 0)
# the old readable-data purges must NOT touch the vault
before = lan.get("/api/vault/stats", headers=H2).json()
local.post("/admin/purge", json={"scope": "all", "confirm": True}, headers=ADM)
lan.post("/api/me/purge", headers=H2)
check("old purge paths (admin purge all, /api/me/purge) leave the vault untouched",
      lan.get("/api/vault/stats", headers=H2).json() == before and (TMP / "vault" / UID / MID).is_file())
seq_before = lan.get("/api/vault/stats", headers=H).json()["last_seq"]
r = lan.request("DELETE", "/api/vault", json={"confirm": "PURGE"}, headers=H)
j = r.json()
check("purge: ok + counts", r.status_code == 200 and j["ok"] is True and j["deleted_items"] > 0 and j["deleted_media"] == 1)
check("purge: items, media rows and files gone", lan.get("/api/vault/stats", headers=H).json()["items"] == 0
      and lan.get("/api/vault/stats", headers=H).json()["media_bytes"] == 0 and lan.get("/api/vault/changes", headers=H).json()["items"] == []
      and not (TMP / "vault" / UID).exists())
check("purge: last_seq kept (never goes backwards), other user untouched",
      lan.get("/api/vault/stats", headers=H).json()["last_seq"] == seq_before
      and lan.get("/api/vault/stats", headers=H2).json() == before)
check("after purge the vault works again with higher seq", put([(iid("again"), b"abcdefgh")]).json() == {"accepted": 1, "seq_max": seq_before + 1})
check("admin purge needs confirm + valid user", local.post(f"/admin/vault/{UID}/purge", json={}, headers=ADM).status_code == 400
      and local.post("/admin/vault/" + "f" * 32 + "/purge", json={"confirm": "PURGE"}, headers=ADM).status_code == 404)
r = local.post(f"/admin/vault/{UID}/purge", json={"confirm": "PURGE"}, headers=ADM).json()
check("admin purge of one user's vault", r["ok"] and r["deleted_items"] == 1 and lan.get("/api/vault/stats", headers=H).json()["items"] == 0
      and lan.get("/api/vault/stats", headers=H2).json() == before)

# ---------------------------------------------------------------- redaction (in process) + leak audit
put([(iid("leak"), seal(MARKER.encode()))])
LEAKMID = "L" + hashlib.sha256(b"leak").hexdigest()[:30]
lan.put(f"/api/vault/media/{LEAKMID}", content=seal(MARKER.encode() * 50), headers=H)
lan.get(f"/api/vault/media/{LEAKMID}", headers=H)
lan.get(f"/api/vault/media/{LEAKMID}", headers={**H, "Range": "bytes=0-9"})
lan.head(f"/api/vault/media/{LEAKMID}", headers=H)
lan.delete(f"/api/vault/media/{LEAKMID}", headers=H)
check("redact(): vault media paths", admin.redact(f'GET /api/vault/media/{LEAKMID} HTTP/1.1 200') == "GET /api/vault/media/* HTTP/1.1 200"
      and admin.redact("/api/products/123456") == "/api/products/*")
import logging  # noqa: E402
rec_log = logging.LogRecord("uvicorn.access", logging.INFO, "x", 1, '%s - "%s %s HTTP/1.1" %d',
                            ("1.2.3.4:5", "GET", f"/api/vault/media/{LEAKMID}", 200), None)
logging.getLogger("uvicorn.access").filters[0].filter(rec_log)
check("RedactFilter strips vault media ids from uvicorn access lines", LEAKMID not in rec_log.getMessage()
      and "/api/vault/media/*" in rec_log.getMessage())
ring_text = "\n".join(admin.ring.lines)
check("in-process log ring: no item id, media id or marker", LEAKMID not in ring_text and iid("leak") not in ring_text
      and MARKER not in ring_text and MID not in ring_text)
logs_resp = local.get("/admin/logs?n=2000", headers=ADM).text
check("/admin/logs: no ids or marker", LEAKMID not in logs_resp and MID not in logs_resp and MARKER not in logs_resp)
check("admin clients list holds no vault id", LEAKMID not in local.get("/admin/clients", headers=ADM).text)

# unhandled-error log path redacts too
logged = []


class Grab(logging.Handler):
    def emit(self, record):
        logged.append(record.getMessage())


gh = Grab()
logging.getLogger("gymbuddy").addHandler(gh)
orig_cu = vault.touch_device


def boom(*a, **k):
    raise RuntimeError("boom")


main.current_user  # noqa: B018
vault.touch_device = boom
try:
    TestClient(main.app, client=("192.168.1.50", 5002), raise_server_exceptions=False).get(f"/api/vault/media/{LEAKMID}", headers=H)
finally:
    vault.touch_device = orig_cu
logging.getLogger("gymbuddy").removeHandler(gh)
check("unhandled error log line has no media id", logged and all(LEAKMID not in x for x in logged))

# leak audit: marker (and ids) in the DB file(s), vault files, and every response
tail_files = [p for p in TMP.rglob("*") if p.is_file() and p.name != "admin_token"]
hits = [p for p in tail_files if MARKER.encode() in p.read_bytes()]
check("audit: marker is in NO file under the data dir (db, wal, journal, vault, logs)", not hits)
check("audit: scanner works (positive control finds a planted marker)", (lambda f: (f.write_bytes(b"xx" + MARKER.encode()), MARKER.encode() in f.read_bytes())[1])(TMP / "control.txt"))
(TMP / "control.txt").unlink()
check("audit: marker in no HTTP response body", not any(MARKER.encode() in b for b in SEEN) and SEEN)
dbtxt = DBF.read_bytes()
check("audit: db holds ciphertext only (no JSON field names of the plaintext envelope)",
      b'"type": "workout"' not in dbtxt and b'"note"' not in dbtxt)
put([(iid("again2"), b"abcdefgh")])
check("audit: item blob stored byte-for-byte what the client sent", sqlite3.connect(DBF).execute(
    "SELECT blob FROM vault_items WHERE user_id=? AND item_id=?", (UID, iid("again2"))).fetchone()[0] == b"abcdefgh")

# the server exposes no key endpoint: every route under vault/devices is known
def _all_paths(routes):
    for rt in routes:
        inner = getattr(rt, "original_router", None)
        if inner is not None:
            yield from _all_paths(inner.routes)
        elif getattr(rt, "path", None):
            yield rt.path


paths = sorted({p for p in _all_paths(main.app.routes) if "vault" in p or "device" in p})
check("route table: no key/phrase endpoint exists (recovery guard routes are the 0.13.1 set)", paths == sorted([
    "/api/vault/items", "/api/vault/changes", "/api/vault/stats", "/api/vault", "/api/vault/media/{mid}",
    "/api/devices", "/api/devices/{did}", "/admin/devices", "/admin/devices/{did}/revoke", "/admin/vault/stats",
    "/admin/vault/{user_id}/purge", "/api/vault/recovery", "/api/vault/recovery/unlock", "/api/vault/recovery/status",
    "/admin/vault/{user_id}/recovery/unlock"]) and not any(w in "".join(paths).lower() for w in ("key", "phrase", "secret")))

# --------------------------------------------------------- real server on 8022 (access log end to end)
smoke = Path(tempfile.mkdtemp(prefix="gb131_s_"))
env = dict(os.environ, GYMBUDDY_DATA=str(smoke), GYMBUDDY_DB=str(smoke / "s.db"), GYMBUDDY_PORT="8022")
logf = smoke / "server.log"
py = SERVER / ".venv" / "Scripts" / "python.exe"
LIVE_MARK = "LIVE-MARKER-" + os.urandom(6).hex()
LIVE_ITEM = "LIVEITEM" + os.urandom(8).hex()
LIVE_MEDIA = "LIVEMEDIA" + os.urandom(8).hex()
with open(logf, "wb") as lf:
    proc = subprocess.Popen([str(py if py.is_file() else sys.executable), "-m", "uvicorn", "main:app", "--host", "127.0.0.1",
                             "--port", "8022", "--log-level", "info"], cwd=str(SERVER), env=env, stdout=lf, stderr=lf)
    try:
        base = "http://127.0.0.1:8022"
        for _ in range(120):
            try:
                urllib.request.urlopen(base + "/api/health", timeout=1)
                break
            except Exception:
                time.sleep(0.25)

        def call(method, path, body=None, headers=None):
            req = urllib.request.Request(base + path, data=body, method=method, headers=headers or {})
            try:
                with urllib.request.urlopen(req, timeout=15) as rr:
                    return rr.status, rr.read()
            except urllib.error.HTTPError as ex:
                return ex.code, ex.read()

        s_, b_ = call("POST", "/api/auth/register", json.dumps({"username": "zed", "password": "secret1", "device_name": "Live"}).encode(),
                      {"Content-Type": "application/json"})
        th = {"Authorization": "Bearer " + json.loads(b_)["token"], "Content-Type": "application/json"}
        live_blob = seal(LIVE_MARK.encode())
        s1, _ = call("PUT", "/api/vault/items", json.dumps({"items": [{"id": LIVE_ITEM, "blob": b64(live_blob)}]}).encode(), th)
        s2, b2_ = call("GET", "/api/vault/changes?since=0", None, th)
        s3, _ = call("PUT", f"/api/vault/media/{LIVE_MEDIA}", seal(LIVE_MARK.encode() * 20), {**th, "Content-Type": "application/octet-stream"})
        s4, b4_ = call("GET", f"/api/vault/media/{LIVE_MEDIA}", None, th)
        s5, _ = call("GET", f"/api/vault/media/{LIVE_MEDIA}", None, {**th, "Range": "bytes=0-5"})
        s6, _ = call("DELETE", f"/api/vault/media/{LIVE_MEDIA}", None, th)
        s7, b7_ = call("GET", "/api/devices", None, th)
        tok = (smoke / "admin_token").read_text().strip()
        s8, b8_ = call("GET", "/admin/logs?n=2000", None, {"X-Admin-Token": tok})
        s9, b9_ = call("GET", "/admin/vault/stats", None, {"X-Admin-Token": tok})
        check("live: items + media round trip over real HTTP", (s1, s2, s3, s4, s5, s6, s7) == (200, 200, 200, 200, 206, 200, 200)
              and base64.b64decode(json.loads(b2_)["items"][0]["blob"]) == live_blob and json.loads(b7_)["devices"][0]["name"] == "Live")
        check("live: admin vault stats", s9 == 200 and json.loads(b9_)["total"]["items"] == 1)
        time.sleep(0.5)
        live_log = logf.read_text(errors="replace")
        check("live: server.log has the requests but redacts the media id", "/api/vault/media/*" in live_log and LIVE_MEDIA not in live_log)
        check("live: no item id, media id or marker in the log, /admin/logs or any response",
              LIVE_ITEM not in live_log and LIVE_MARK not in live_log and LIVE_ITEM not in b8_.decode() and LIVE_MEDIA not in b8_.decode()
              and LIVE_MARK.encode() not in b2_ + b4_ + b7_ + b8_ + b9_)
    finally:
        proc.terminate()  # our own child, by handle (never by image name)
        try:
            proc.wait(timeout=10)
        except Exception:
            proc.kill()
live_files = [p for p in smoke.rglob("*") if p.is_file() and p.name != "admin_token"]
check("live: marker in no file of the real server's data dir", not any(LIVE_MARK.encode() in p.read_bytes() for p in live_files))

print(f"\n{n_checks - len(fails)}/{n_checks} checks passed")
if fails:
    print("FAILED:", *fails, sep="\n  ")
    sys.exit(1)
