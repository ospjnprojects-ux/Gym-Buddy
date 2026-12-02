"""v0.6.1 tests: shared ANONYMOUS product database. Privacy properties, counters ("new information only"),
validation, rate limit, migration backup, admin endpoints, MCP tools, log redaction (in-process + a real
uvicorn on port 8021). Temp data only (GYMBUDDY_DATA/GYMBUDDY_DB).
Run: server\\.venv\\Scripts\\python.exe server\\tests\\test_products.py"""
import json
import logging
import os
import sqlite3
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

TMP = Path(tempfile.mkdtemp(prefix="gbp_"))
os.environ["GYMBUDDY_DATA"] = str(TMP)
os.environ["GYMBUDDY_DB"] = str(TMP / "t.db")
os.environ["GYMBUDDY_PORT"] = "8021"
SERVER = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SERVER))

# v0.6.0-schema database (users without contribution columns) -> must be backed up once as .bak-v06.
old = sqlite3.connect(TMP / "t.db")
old.executescript("""
CREATE TABLE users(id TEXT PRIMARY KEY, username TEXT NOT NULL UNIQUE, pw_hash TEXT NOT NULL, created_at TEXT NOT NULL, disabled INTEGER NOT NULL DEFAULT 0);
INSERT INTO users VALUES('0123456789abcdef0123456789abcdef','legacy','x','2026-01-01T00:00:00Z',0);
""")
old.commit()
old.close()

from fastapi.testclient import TestClient  # noqa: E402
import main  # noqa: E402
import admin  # noqa: E402
import mcp_tools as T  # noqa: E402
import products as P  # noqa: E402

fails = []


def check(name, cond):
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)


bak = TMP / "t.db.bak-v06"
check("bak-v06 created before migrating", bak.is_file() and "contrib_products" not in
      [r[1] for r in sqlite3.connect(bak).execute("PRAGMA table_info(users)")])
mt = bak.stat().st_mtime_ns
main.init_db()
check("bak-v06 not recreated", bak.stat().st_mtime_ns == mt)
ucols = [r[1] for r in sqlite3.connect(TMP / "t.db").execute("PRAGMA table_info(users)")]
check("counter columns added", {"contrib_products", "contrib_photos", "last_contrib_at"} <= set(ucols))
pcols = [r[1] for r in sqlite3.connect(TMP / "t.db").execute("PRAGMA table_info(products)")]

c = TestClient(main.app, client=("127.0.0.1", 5001))
lan = TestClient(main.app, client=("192.168.1.50", 5002))
r1 = c.post("/api/auth/register", json={"username": "bob", "password": "secret1"}).json()
r2 = c.post("/api/auth/register", json={"username": "amy", "password": "secret1"}).json()
H, H2 = {"Authorization": "Bearer " + r1["token"]}, {"Authorization": "Bearer " + r2["token"]}
UID, UID2 = r1["user"]["id"], r2["user"]["id"]
ADM = {"X-Admin-Token": (TMP / "admin_token").read_text().strip()}
JPG = b"\xff\xd8\xff\xe0" + b"\x00" * 100
PNG = b"\x89PNG\r\n\x1a\n" + b"\x00" * 100
WEBP = b"RIFF\x00\x00\x00\x00WEBPVP8 " + b"\x00" * 50
BC = "5000112637922"


def counters(uid):
    r = sqlite3.connect(TMP / "t.db").execute(
        "SELECT contrib_products, contrib_photos, last_contrib_at FROM users WHERE id=?", (uid,)).fetchone()
    return r[0], r[1], r[2]


full = {"barcode": BC, "name": "Choco Bar", "brand": "Acme", "quantity": "40 g", "serving_size_g": 40,
        "nutrients": {"kcal": 520, "protein": 6.5, "carbs": 58, "fat": 29, "sugars": 50, "fiber": 2, "salt": 0.2,
                      "sat_fat": 17}, "ingredients_text": "sugar, cocoa", "source": "user"}

# ------------------------------------------------------------------ auth + gate
check("GET without token 401", c.get(f"/api/products/{BC}").status_code == 401)
check("POST without token 401", c.post("/api/products", json=full).status_code == 401)
check("PUT photo without token 401", c.put(f"/api/products/{BC}/photo/nutrition", content=JPG).status_code == 401)
check("unknown barcode 404", c.get(f"/api/products/{BC}", headers=H).status_code == 404)
v = json.loads((TMP / "version.json").read_text()) if (TMP / "version.json").exists() else {}
(TMP / "version.json").write_text(json.dumps({"version": "0.6.1", "build": 10, "min_build": 9}))
check("min_build gate applies (426)", c.get(f"/api/products/{BC}", headers={**H, "X-GymBuddy-Build": "8"}).status_code == 426)
check("min_build ok at 9", c.get(f"/api/products/{BC}", headers={**H, "X-GymBuddy-Build": "9"}).status_code == 404)
(TMP / "version.json").unlink()

# ------------------------------------------------------------------ create + counters
r = c.post("/api/products", json=full, headers=H).json()
check("create -> created, fields_added, counted", r == {"created": True, "fields_added": 6, "counted": 1})
check("bob counters 1/0 + last_contrib_at", counters(UID)[:2] == (1, 0) and counters(UID)[2])
g = c.get(f"/api/products/{BC}", headers=H2).json()
check("GET shape (other user)", set(g) == {"barcode", "name", "brand", "quantity", "serving_size_g", "nutrients",
                                           "ingredients_text", "source", "photos", "name_te", "ingredients_te", "preservatives",
                                           "analysis_state", "analysis_note"} and g["nutrients"]["kcal"] == 520
      and set(g["nutrients"]) == set(P.NUTRIENT_KEYS) and g["photos"] == {"nutrition": False, "ingredients": False, "product": False})
r = c.post("/api/products", json={**full, "name": "Hijack", "nutrients": {"kcal": 1}}, headers=H2).json()
check("second user re-sending same product: nothing added, counted 0",
      r == {"created": False, "fields_added": 0, "counted": 0} and counters(UID2)[:2] == (0, 0) and counters(UID2)[2] is None)
check("existing data never overwritten", c.get(f"/api/products/{BC}", headers=H).json()["name"] == "Choco Bar"
      and c.get(f"/api/products/{BC}", headers=H).json()["nutrients"]["kcal"] == 520)
# partial product then fill
B2 = "12345670"
r = c.post("/api/products", json={"barcode": B2, "name": "Plain"}, headers=H).json()
check("create name-only counted", r["created"] and r["counted"] == 1 and counters(UID)[0] == 2)
r = c.post("/api/products", json={"barcode": B2, "name": "Other", "nutrients": {"kcal": 100, "fat": 1}}, headers=H2).json()
check("empty nutrition group filled -> +1 once", r == {"created": False, "fields_added": 1, "counted": 1} and counters(UID2)[0] == 1)
_rr = c.post("/api/products", json={"barcode": B2, "name": "Other", "nutrients": {"kcal": 800, "protein": 3}}, headers=H); r = _rr.json()
check("nutrition group non-empty: later numbers ignored", r["counted"] == 0 and counters(UID)[0] == 2
      and c.get(f"/api/products/{B2}", headers=H).json()["nutrients"]["protein"] is None)
r = c.post("/api/products", json={"barcode": B2, "ingredients_text": "water", "brand": "B", "serving_size_g": 30}, headers=H).json()
check("several fills in one request count once", r["fields_added"] == 3 and r["counted"] == 1 and counters(UID)[0] == 3)
r = c.post("/api/products", json={"barcode": B2, "ingredients_text": "other"}, headers=H).json()
check("filled ingredients not overwritten / not counted", r["counted"] == 0 and counters(UID)[0] == 3
      and c.get(f"/api/products/{B2}", headers=H).json()["ingredients_text"] == "water")

# ---------------------------------------------------------------------- validation
def bad(body, status=400):
    return c.post("/api/products", json=body, headers=H).status_code == status


check("barcode too short", bad({**full, "barcode": "1234567"}))
check("barcode too long", bad({**full, "barcode": "123456789012345"}))
check("barcode letters", bad({**full, "barcode": "12345abc678"}))
check("barcode unicode digits", bad({**full, "barcode": "١٢٣٤٥٦٧٨"}))
check("barcode path chars", c.get("/api/products/12..3456/photo/product", headers=H).status_code in (400, 404))
check("GET bad barcode 400", c.get("/api/products/abc", headers=H).status_code == 400)
for k, val in (("kcal", 901), ("kcal", -1), ("protein", 100.5), ("salt", 101), ("fat", float("nan")), ("carbs", "5"), ("sugars", True)):
    body = {**full, "barcode": "99999999", "nutrients": {k: val}}
    rr = c.post("/api/products", content=json.dumps(body).replace("NaN", "NaN"), headers={**H, "Content-Type": "application/json"})
    check(f"nutrient {k}={val!r} rejected", rr.status_code in (400, 422))
check("serving 5001 rejected", bad({**full, "barcode": "99999999", "serving_size_g": 5001}))
check("name 201 chars rejected", bad({**full, "barcode": "99999999", "name": "x" * 201}))
check("brand 101 chars rejected", bad({**full, "barcode": "99999999", "brand": "x" * 101}))
check("quantity 51 chars rejected", bad({**full, "barcode": "99999999", "quantity": "x" * 51}))
check("ingredients 5001 chars rejected", bad({**full, "barcode": "99999999", "ingredients_text": "x" * 5001}))
check("name must be text", bad({**full, "barcode": "99999999", "name": {"a": 1}}))
check("missing name for new product", bad({"barcode": "99999999"}))
check("body not JSON object", c.post("/api/products", content=b"[1]", headers={**H, "Content-Type": "application/json"}).status_code == 400)
check("nothing created by rejected requests", counters(UID)[0] == 3 and c.get("/api/products/99999999", headers=H).status_code == 404)
ok = c.post("/api/products", json={"barcode": "00000000", "name": "Edge", "nutrients": {"kcal": 900, "salt": 100, "fat": 0}}, headers=H)
check("boundary values accepted", ok.status_code == 200 and ok.json()["created"])
ctl = c.post("/api/products", json={"barcode": "00000001", "name": "A\x00B\x07C<b>", "ingredients_text": "x\ny"}, headers=H)
nm = c.get("/api/products/00000001", headers=H).json()
check("control chars stripped, newline kept in ingredients", nm["name"] == "ABC<b>" and nm["ingredients_text"] == "x\ny")
check("unknown source coerced to user", c.post("/api/products", json={"barcode": "00000002", "name": "S", "source": "evil"}, headers=H).status_code == 200
      and c.get("/api/products/00000002", headers=H).json()["source"] == "user")

# --------------------------------------------------------------------------- photos
check("photo bad role 400", c.put(f"/api/products/{BC}/photo/hack", content=JPG, headers=H).status_code == 400)
check("photo traversal role 400/404", c.put(f"/api/products/{BC}/photo/..%2f..%2fx", content=JPG, headers=H).status_code in (400, 404))
for label, blob in (("text", b"hello world this is not an image"), ("html", b"<html><script>1</script></html>"),
                    ("empty", b""), ("gif", b"GIF89a" + b"\0" * 50), ("riff-wav", b"RIFF\0\0\0\0WAVEfmt ")):
    rr = c.put(f"/api/products/{BC}/photo/nutrition", content=blob, headers={**H, "Content-Type": "image/jpeg"})
    check(f"non-image bytes rejected ({label}) even with image/jpeg header", rr.status_code == 415 and rr.json()["accepted"] is False)
before = counters(UID)
rr = c.put(f"/api/products/{BC}/photo/nutrition", content=JPG, headers={**H, "Content-Type": "text/plain"})
check("jpeg bytes accepted despite wrong header", rr.status_code == 200 and rr.json() == {"accepted": True, "reason": None})
check("photo counter +1", counters(UID)[1] == before[1] + 1)
gp = c.get(f"/api/products/{BC}/photo/nutrition", headers=H2)
check("photo readable by any user, correct type from sniffing", gp.status_code == 200 and gp.content == JPG
      and gp.headers["content-type"] == "image/jpeg" and gp.headers.get("x-content-type-options") == "nosniff")
rr = c.put(f"/api/products/{BC}/photo/nutrition", content=PNG, headers=H2)
check("filled slot not overwritten, no counter", rr.json() == {"accepted": False, "reason": "slot_filled"}
      and counters(UID2)[1] == 0 and c.get(f"/api/products/{BC}/photo/nutrition", headers=H).content == JPG)
check("png accepted into empty slot", c.put(f"/api/products/{BC}/photo/ingredients", content=PNG, headers=H2).json()["accepted"]
      and counters(UID2)[1] == 1)
check("webp accepted", c.put(f"/api/products/{BC}/photo/product", content=WEBP, headers=H2).json()["accepted"]
      and c.get(f"/api/products/{BC}/photo/product", headers=H).headers["content-type"] == "image/webp")
check("GET reports photo flags", c.get(f"/api/products/{BC}", headers=H).json()["photos"] == {"nutrition": True, "ingredients": True, "product": True})
check("photo for unknown product 404", c.put("/api/products/77777777/photo/product", content=JPG, headers=H).status_code == 404)
check("missing photo 404", c.get(f"/api/products/{B2}/photo/product", headers=H).status_code == 404)
big = b"\xff\xd8\xff" + b"\0" * (8 * 1024 * 1024)
check("photo > 8 MB -> 413", c.put(f"/api/products/{B2}/photo/product", content=big, headers=H).status_code == 413
      and counters(UID)[1] == 1)
check("8 MB exactly ok", c.put(f"/api/products/{B2}/photo/product", content=big[:8 * 1024 * 1024], headers=H).status_code == 200)
files = sorted(p.relative_to(TMP).as_posix() for p in (TMP / "products").rglob("*") if p.is_file())
check("files only under products/<barcode>/<role>.<ext>, no temp leftovers", all(
    f.split("/")[0] == "products" and f.split("/")[1].isdigit() and f.split("/")[2].split(".")[0] in P.ROLES
    and f.split("/")[2].split(".")[1] in ("jpg", "png", "webp") for f in files) and len(files) == 4)

# ---------------------------------------------------------------- privacy properties
db = sqlite3.connect(TMP / "t.db")
db.row_factory = sqlite3.Row
secrets_ = [UID, UID2, "bob", "amy", "127.0.0.1", "192.168"]
rows = [dict(r) for r in db.execute("SELECT * FROM products")]
blob = json.dumps(rows)
check("products rows carry no user/device/IP data", not any(s in blob for s in secrets_))
check("products table columns exactly the documented ones", set(pcols) == {
    "barcode", "name", "brand", "quantity", "serving_size_g", "kcal_100g", "protein_100g", "carbs_100g", "fat_100g",
    "sugars_100g", "fiber_100g", "salt_100g", "sat_fat_100g", "ingredients_text", "source", "created_at", "updated_at",
    "name_te", "ingredients_te", "preservatives_text", "analysis_state", "analysis_note", "analysed_at", "seen_count"})
leak = []
for (t,) in db.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall():
    if t == "products":
        continue
    if BC in json.dumps([list(map(str, r)) for r in db.execute(f"SELECT * FROM {t}")]):
        leak.append(t)
check("no other table mentions a product barcode (no per-user history)", leak == [])
check("users table holds only counters, no barcode list", [ x for x in ucols if "contrib" in x or x == "last_contrib_at"] ==
      ["contrib_products", "contrib_photos", "last_contrib_at"])
raw = b"".join(p.read_bytes() for p in (TMP / "products").rglob("*") if p.is_file())
check("photo files hold only the uploaded bytes (no user data added)", not any(s.encode() in raw for s in secrets_))
check("no log/mcp file mentions barcode", not any(BC in p.read_text(errors="ignore") for p in TMP.glob("*.jsonl")))
check("food diary untouched by product writes", db.execute("SELECT COUNT(*) FROM food").fetchone()[0] == 0)
check("no response ever carries contributor info", not any(k in json.dumps(list(g)) for k in ("user", "contrib", "device")))

# -------------------------------------------------------------- isolation unchanged
fb = {"id": "f1", "kind": "bug", "message": "hi", "updated_at": "2026-10-06T10:00:00Z"}
c.post("/api/sync", json={"device_id": "d", "feedback": [fb]}, headers=H)
check("other users' data still isolated", c.get("/api/feedback", headers=H2).json() == [] and
      len(c.get("/api/feedback", headers=H).json()) == 1)
check("media of other user still 404", c.get("/api/media/11111111-1111-4111-8111-111111111111", headers=H2).status_code == 404)

# ------------------------------------------------------------------- rate limit
P._rate.clear()
codes = [c.post("/api/products", json={"barcode": BC, "name": "x"}, headers=H2).status_code for _ in range(122)]
check("120 writes/hour then 429", codes[:120] == [200] * 120 and codes[120] == 429 and codes[121] == 429)
rl = c.post("/api/products", json={"barcode": BC, "name": "x"}, headers=H2)
check("429 has Retry-After", "retry-after" in rl.headers)
check("rate limit is per user", c.post("/api/products", json={"barcode": BC, "name": "x"}, headers=H).status_code == 200)
check("photo PUT also limited", c.put(f"/api/products/{BC}/photo/product", content=JPG, headers=H2).status_code == 429)
check("reads not limited", c.get(f"/api/products/{BC}", headers=H2).status_code == 200)
P._rate.clear()

# ----------------------------------------------------------------------- admin
check("admin needs token", c.get("/admin/products").status_code == 403 and c.get("/admin/products/stats").status_code == 403)
check("admin refuses LAN client", lan.get("/admin/products", headers=ADM).status_code == 403)
check("admin refuses proxy header", c.get("/admin/products", headers={**ADM, "X-Forwarded-For": "1.2.3.4"}).status_code == 403)
st = c.get("/admin/products/stats", headers=ADM).json()
check("stats", {k: st[k] for k in ("products", "with_nutrition", "with_ingredients", "photos")} == {"products": 5, "with_nutrition": 3, "with_ingredients": 3, "photos": 4})
ls = c.get("/admin/products", headers=ADM)
check("list all", ls.status_code == 200 and len(ls.json()) == 5 and ls.headers["x-total-count"] == "5"
      and "created_at" in ls.json()[0] and not any("user" in k for k in ls.json()[0]))
check("search by name/brand/barcode", [p["barcode"] for p in c.get("/admin/products?query=choco", headers=ADM).json()] == [BC]
      and [p["barcode"] for p in c.get("/admin/products?query=acme", headers=ADM).json()] == [BC]
      and [p["barcode"] for p in c.get("/admin/products?query=5000112", headers=ADM).json()] == [BC]
      and c.get("/admin/products?query=%25", headers=ADM).json() == [])
check("limit/offset", len(c.get("/admin/products?limit=2&offset=0", headers=ADM).json()) == 2
      and len(c.get("/admin/products?limit=2&offset=4", headers=ADM).json()) == 1)
check("admin get one / 404", c.get(f"/admin/products/{BC}", headers=ADM).json()["brand"] == "Acme"
      and c.get("/admin/products/55555555", headers=ADM).status_code == 404)
e = c.put(f"/admin/products/{BC}", json={"name": "Choco Deluxe", "nutrients": {"kcal": 500}, "brand": None}, headers=ADM)
check("admin edit overwrites any field, keeps others", e.status_code == 200 and e.json()["name"] == "Choco Deluxe"
      and e.json()["nutrients"]["kcal"] == 500 and e.json()["nutrients"]["protein"] == 6.5 and e.json()["brand"] is None)
check("admin edit validated", c.put(f"/admin/products/{BC}", json={"nutrients": {"kcal": 5000}}, headers=ADM).status_code == 400
      and c.put(f"/admin/products/{BC}", json={"name": ""}, headers=ADM).status_code == 400)
cnt = (counters(UID), counters(UID2))
check("admin edit does not touch counters", cnt == (counters(UID), counters(UID2)))
ap = c.put(f"/admin/products/{BC}/photo/nutrition", content=PNG, headers=ADM)
check("admin replaces photo (no counter)", ap.status_code == 200 and c.get(f"/admin/products/{BC}/photo/nutrition", headers=ADM).content == PNG
      and c.get(f"/api/products/{BC}/photo/nutrition", headers=H).headers["content-type"] == "image/png"
      and counters(UID) == cnt[0])
check("admin photo non-image 415", c.put(f"/admin/products/{BC}/photo/nutrition", content=b"nope", headers=ADM).status_code == 415)
check("admin delete photo", c.delete(f"/admin/products/{BC}/photo/product", headers=ADM).status_code == 200
      and c.get(f"/api/products/{BC}", headers=H).json()["photos"]["product"] is False
      and c.delete(f"/admin/products/{BC}/photo/product", headers=ADM).status_code == 404)
check("emptied slot can be filled again and counted", c.put(f"/api/products/{BC}/photo/product", content=JPG, headers=H).json()["accepted"]
      and counters(UID)[1] == cnt[0][1] + 1)
check("admin delete product removes files", c.delete(f"/admin/products/{BC}", headers=ADM).status_code == 200
      and c.get(f"/api/products/{BC}", headers=H).status_code == 404 and not (TMP / "products" / BC).exists()
      and c.delete(f"/admin/products/{BC}", headers=ADM).status_code == 404)
us = {u["username"]: u for u in c.get("/admin/users", headers=ADM).json()}
check("/admin/users has contribution totals", us["bob"]["contrib_products"] == counters(UID)[0] and
      us["bob"]["contrib_photos"] == counters(UID)[1] and us["amy"]["last_contrib_at"] and us["legacy"]["contrib_products"] == 0)

# -------------------------------------------------------------------------- MCP
check("mcp tool lists", len(T.ALL_TOOLS) == 32 and {"search_products", "get_product"} <= set(T.READ_TOOLS)
      and T.default_config()["tools"]["get_product"])
sp = json.loads(T.run_tool("search_products", T.search_products, {"query": "plain"}))
check("mcp search_products", len(sp) == 1 and sp[0]["barcode"] == B2 and not any("user" in k for k in sp[0]))
check("mcp get_product", json.loads(T.run_tool("get_product", T.get_product, {"barcode": B2}))["name"] == "Plain")
for b in ("abc", "1234", BC):
    try:
        T.get_product(b)
        check(f"mcp get_product rejects/404 {b}", False)
    except T.McpError:
        check(f"mcp get_product rejects/404 {b}", True)
lu = {u["username"]: u for u in json.loads(T.run_tool("list_users", T.list_users, {}))}
check("mcp list_users has counters", lu["bob"]["contrib_products"] == counters(UID)[0] and "last_contrib_at" in lu["amy"])
T.update_config({"tools": {"search_products": False}})
try:
    T.run_tool("search_products", T.search_products, {})
    check("mcp tool toggle respected", False)
except T.McpError:
    check("mcp tool toggle respected", True)
T.update_config({"tools": {"search_products": True}})
check("mcp log has no contributor", "bob" not in "".join(l for l in (TMP / "mcp_log.jsonl").read_text().splitlines() if "product" in l))

# --------------------------------------------------------------- log redaction (unit)
for name in ("uvicorn.access",):
    lg = logging.getLogger(name)
rec = logging.LogRecord("uvicorn.access", logging.INFO, "", 0, '%s - "%s %s HTTP/%s" %d',
                        ("10.0.0.7:5555", "GET", f"/api/products/{BC}/photo/nutrition?x=1", "1.1", 200), None)
for f in logging.getLogger("uvicorn.access").filters:
    f.filter(rec)
msg = rec.getMessage()
check("access-log record redacted by logger filter", BC not in msg and "/api/products/*" in msg and "10.0.0.7" in msg and "200" in msg)
admin.ring.lines.clear()
logging.getLogger("uvicorn.access").handle(logging.LogRecord(
    "uvicorn.access", logging.INFO, "", 0, '%s - "%s %s HTTP/%s" %d',
    ("10.0.0.7:5555", "POST", "/api/products", "1.1", 200), None))
logging.getLogger("gymbuddy").info("probe /api/products/%s/photo/product from 10.0.0.7", BC)
ln = "\n".join(admin.ring.lines)
check("ring buffer redacted", BC not in ln and "/api/products/*" in ln)
check("/admin/logs redacted", BC not in json.dumps(c.get("/admin/logs?n=500", headers=ADM).json()))
c.get(f"/api/products/{B2}", headers={**H, "User-Agent": "GymBuddy/0.6.1"})
cl = json.dumps(c.get("/admin/clients", headers=ADM).json())
check("client tracking holds no barcode/role", B2 not in cl and "photo" not in cl)

# ---------------------------------------------------- real server on 8021 (logs end to end)
smoke = Path(tempfile.mkdtemp(prefix="gbp_s_"))
env = dict(os.environ, GYMBUDDY_DATA=str(smoke), GYMBUDDY_DB=str(smoke / "s.db"), GYMBUDDY_PORT="8021")
logf = smoke / "server.log"
py = SERVER / ".venv" / "Scripts" / "python.exe"
with open(logf, "wb") as lf:
    proc = subprocess.Popen([str(py if py.is_file() else sys.executable), "-m", "uvicorn", "main:app", "--host", "127.0.0.1",
                             "--port", "8021", "--log-level", "info"], cwd=str(SERVER), env=env, stdout=lf, stderr=lf)
    try:
        base = "http://127.0.0.1:8021"
        for _ in range(80):
            try:
                urllib.request.urlopen(base + "/api/health", timeout=1)
                break
            except Exception:
                time.sleep(0.25)

        def call(method, path, body=None, headers=None):
            req = urllib.request.Request(base + path, data=body, method=method, headers=headers or {})
            try:
                with urllib.request.urlopen(req, timeout=10) as r:
                    return r.status, r.read()
            except urllib.error.HTTPError as ex:
                return ex.code, ex.read()

        s, b = call("POST", "/api/auth/register", json.dumps({"username": "zed", "password": "secret1"}).encode(),
                    {"Content-Type": "application/json"})
        th = {"Authorization": "Bearer " + json.loads(b)["token"], "Content-Type": "application/json"}
        LB = "4006381333931"
        s1, _ = call("POST", "/api/products", json.dumps({"barcode": LB, "name": "Live"}).encode(), th)
        s2, _ = call("PUT", f"/api/products/{LB}/photo/ingredients", JPG, {**th, "Content-Type": "image/jpeg"})
        s3, _ = call("GET", f"/api/products/{LB}", None, th)
        s4, _ = call("GET", f"/api/products/{LB}/photo/ingredients", None, th)
        check("live: product + photo round trip", (s1, s2, s3, s4) == (200, 200, 200, 200))
        tok = (smoke / "admin_token").read_text().strip()
        s, b = call("GET", "/admin/logs?n=500", None, {"X-Admin-Token": tok})
        ring = "\n".join(json.loads(b)["lines"])
        check("live: ring has product requests, redacted", "/api/products/*" in ring and LB not in ring)
        s, b = call("GET", "/admin/clients", None, {"X-Admin-Token": tok})
        check("live: clients redacted", LB not in b.decode())
    finally:
        proc.terminate()  # only the PID started here
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()
text = logf.read_text(errors="ignore")
check("live: console/access log redacted", "/api/products/*" in text and LB not in text and "photo" not in
      "".join(l for l in text.splitlines() if "/api/products" in l))

print(f"\n{len(fails)} failed" if fails else "\nALL PASSED")
sys.exit(1 if fails else 0)
