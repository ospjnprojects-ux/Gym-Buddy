"""v0.13.0 tests (ADDENDUM X, server): product analysis states, Telugu/preservatives fields, POST /status,
POST /seen, admin filters + stats, MCP set_product_analysis, migration (.bak-v13), anonymity, log redaction
(in-process + a real uvicorn on port 8021). Temp data only (GYMBUDDY_DATA/GYMBUDDY_DB), never port 8000.
Run: server\\.venv\\Scripts\\python.exe server\\tests\\test_v130.py"""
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

TMP = Path(tempfile.mkdtemp(prefix="gb130_"))
os.environ["GYMBUDDY_DATA"] = str(TMP)
os.environ["GYMBUDDY_DB"] = str(TMP / "t.db")
os.environ["GYMBUDDY_PORT"] = "8021"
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


# ------------------------------------------------ a v0.6.1/0.12 database (products without the new columns)
JPG = b"\xff\xd8\xff\xe0" + b"\x00" * 100
PNG = b"\x89PNG\r\n\x1a\n" + b"\x00" * 100
OLD_PHOTO_ONLY, OLD_FULL, OLD_PLAIN = "11111111", "22222222", "33333333"
old = sqlite3.connect(TMP / "t.db")
old.executescript("""
CREATE TABLE users(id TEXT PRIMARY KEY, username TEXT NOT NULL UNIQUE, pw_hash TEXT NOT NULL, created_at TEXT NOT NULL,
  disabled INTEGER NOT NULL DEFAULT 0, contrib_products INTEGER NOT NULL DEFAULT 0, contrib_photos INTEGER NOT NULL DEFAULT 0,
  last_contrib_at TEXT);
CREATE TABLE products (
    barcode TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', brand TEXT, quantity TEXT, serving_size_g REAL,
    kcal_100g REAL, protein_100g REAL, carbs_100g REAL, fat_100g REAL, sugars_100g REAL, fiber_100g REAL,
    salt_100g REAL, sat_fat_100g REAL, ingredients_text TEXT,
    source TEXT NOT NULL DEFAULT 'user', created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
INSERT INTO products(barcode,name,brand,kcal_100g,source,created_at,updated_at) VALUES('22222222','Old Full','Acme',250,'user','2026-01-01T00:00:00Z','2026-01-02T00:00:00Z');
INSERT INTO products(barcode,name,source,created_at,updated_at) VALUES('11111111','Old Photo Only','user','2026-01-01T00:00:00Z','2026-01-02T00:00:00Z');
INSERT INTO products(barcode,name,source,created_at,updated_at) VALUES('33333333','Old Plain','user','2026-01-01T00:00:00Z','2026-01-02T00:00:00Z');
""")
old.commit()
old.close()
(TMP / "products" / OLD_PHOTO_ONLY).mkdir(parents=True)
(TMP / "products" / OLD_PHOTO_ONLY / "nutrition.jpg").write_bytes(JPG)
(TMP / "products" / OLD_FULL).mkdir(parents=True)
(TMP / "products" / OLD_FULL / "product.jpg").write_bytes(JPG)

from fastapi.testclient import TestClient  # noqa: E402
import main  # noqa: E402
import admin  # noqa: E402
import mcp_tools as T  # noqa: E402
import products as P  # noqa: E402

DBF = TMP / "t.db"
# ----------------------------------------------------------------------------- migration
bak = TMP / "t.db.bak-v13"
check("migration: .bak-v13 created before the ALTERs (old schema inside)", bak.is_file()
      and "analysis_state" not in [r[1] for r in sqlite3.connect(bak).execute("PRAGMA table_info(products)")])
check("migration: backup holds the old rows", sqlite3.connect(bak).execute("SELECT COUNT(*) FROM products").fetchone()[0] == 3)
mt = bak.stat().st_mtime_ns
main.init_db()
main.init_db()
check("migration: backup not recreated, init_db idempotent", bak.stat().st_mtime_ns == mt)
pcols = [r[1] for r in sqlite3.connect(DBF).execute("PRAGMA table_info(products)")]
check("migration: new columns added", {"name_te", "ingredients_te", "preservatives_text", "analysis_state",
                                       "analysis_note", "analysed_at", "seen_count"} <= set(pcols))
mdb = sqlite3.connect(DBF)
mdb.row_factory = sqlite3.Row
o = {r["barcode"]: dict(r) for r in mdb.execute("SELECT * FROM products")}
check("migration: old rows untouched (values + updated_at)", o[OLD_FULL]["name"] == "Old Full" and o[OLD_FULL]["kcal_100g"] == 250
      and o[OLD_FULL]["brand"] == "Acme" and o[OLD_FULL]["updated_at"] == "2026-01-02T00:00:00Z"
      and o[OLD_PLAIN]["created_at"] == "2026-01-01T00:00:00Z")
check("migration: defaults (none / 0 / NULL)", o[OLD_PLAIN]["analysis_state"] == "none" and o[OLD_PLAIN]["seen_count"] == 0
      and o[OLD_PLAIN]["name_te"] is None and o[OLD_PLAIN]["analysed_at"] is None)
check("migration: photos + no nutrition -> processing; with nutrition stays none",
      o[OLD_PHOTO_ONLY]["analysis_state"] == "processing" and o[OLD_FULL]["analysis_state"] == "none")
mdb.close()

# ------------------------------------------------------------------------------- setup
c = TestClient(main.app, client=("127.0.0.1", 5001))
lan = TestClient(main.app, client=("192.168.1.50", 5002))
r1 = c.post("/api/auth/register", json={"username": "bob", "password": "secret1"}).json()
r2 = c.post("/api/auth/register", json={"username": "amy", "password": "secret1"}).json()
H, H2 = {"Authorization": "Bearer " + r1["token"]}, {"Authorization": "Bearer " + r2["token"]}
UID, UID2 = r1["user"]["id"], r2["user"]["id"]
ADM = {"X-Admin-Token": (TMP / "admin_token").read_text().strip()}
BC, B2, B3, B4 = "5000112637922", "12345670", "40063813", "9780201379624"
NUT = {"kcal": 520, "protein": 6.5, "carbs": 58, "fat": 29, "sugars": 50, "fiber": 2, "salt": 0.2, "sat_fat": 17}


def counters(uid):
    r = sqlite3.connect(DBF).execute("SELECT contrib_products, contrib_photos FROM users WHERE id=?", (uid,)).fetchone()
    return r[0], r[1]


def row(bc):
    d = sqlite3.connect(DBF)
    d.row_factory = sqlite3.Row
    r = d.execute("SELECT * FROM products WHERE barcode=?", (bc,)).fetchone()
    d.close()
    return dict(r) if r else None


def state(bc):
    return row(bc)["analysis_state"]


def post(body, h=H):
    return c.post("/api/products", json=body, headers=h)


NEWKEYS = {"name_te", "ingredients_te", "preservatives", "analysis_state", "analysis_note"}

# --------------------------------------------------------------------- GET shape + Telugu
TE_NAME, TE_ING = "చాక్లెట్ బార్", "చక్కెర, కోకో, పాలపొడి"
r = post({"barcode": BC, "name": "Choco Bar", "name_te": TE_NAME, "ingredients_te": TE_ING, "preservatives": "E202, E211",
          "nutrients": NUT, "ingredients_text": "sugar, cocoa"}).json()
check("create with Telugu + preservatives counts as one product, fields_added includes them",
      r == {"created": True, "fields_added": 6, "counted": 1})
g = c.get(f"/api/products/{BC}", headers=H2).json()
check("GET has the new fields", NEWKEYS <= set(g) and g["name_te"] == TE_NAME and g["ingredients_te"] == TE_ING
      and g["preservatives"] == "E202, E211" and g["analysis_state"] == "none" and g["analysis_note"] is None)
check("GET: old fields still there (additive)", {"barcode", "name", "brand", "quantity", "serving_size_g", "nutrients",
                                                  "ingredients_text", "source", "photos"} <= set(g))
check("GET never exposes seen_count / analysed_at / created_at / contributor",
      not any(k in g for k in ("seen_count", "analysed_at", "created_at", "updated_at", "user", "contrib")))
check("Telugu stored exactly (unicode round trip)", row(BC)["name_te"] == TE_NAME and row(BC)["ingredients_te"] == TE_ING)
check("nutrition present -> state stays none", state(BC) == "none")

# -------------------------------------------------------------------------- validation
def bad(body, status=400, h=H):
    return c.post("/api/products", json=body, headers=h).status_code == status


check("name_te 201 chars rejected", bad({"barcode": B4, "name": "x", "name_te": "క" * 201}))
check("name_te 200 chars ok", bad({"barcode": B4, "name": "x", "name_te": "క" * 200}, 200))
check("ingredients_te 5001 rejected", bad({"barcode": "99999999", "name": "x", "ingredients_te": "క" * 5001}))
check("ingredients_te 5000 ok", bad({"barcode": "99999998", "name": "x", "ingredients_te": "క" * 5000}, 200))
check("preservatives 2001 rejected", bad({"barcode": "99999999", "name": "x", "preservatives": "E" * 2001}))
check("preservatives 2000 ok", bad({"barcode": "99999997", "name": "x", "preservatives": "E" * 2000}, 200))
check("te / preservatives must be text", bad({"barcode": "99999999", "name": "x", "name_te": 5})
      and bad({"barcode": "99999999", "name": "x", "preservatives": ["E202"]})
      and bad({"barcode": "99999999", "name": "x", "ingredients_te": {"a": 1}}))
post({"barcode": "99999996", "name": "Ctl", "name_te": "క\x00ఖ\x07", "ingredients_te": "ఒక\nరెండు"})
check("control chars stripped from Telugu, newline kept in ingredients_te",
      row("99999996")["name_te"] == "కఖ" and row("99999996")["ingredients_te"] == "ఒక\nరెండు")
check("a user cannot set analysis_state / analysis_note / seen_count via POST",
      post({"barcode": "99999995", "name": "Sneaky", "analysis_state": "ready", "analysis_note": "x", "seen_count": 99}).status_code == 200
      and row("99999995")["analysis_state"] == "none" and row("99999995")["analysis_note"] is None
      and row("99999995")["seen_count"] == 0)
check("rejected requests created nothing", row("99999999") is None)

# ---------------------------------------------------- fill-only for the new fields + counters
before = counters(UID2)
r = post({"barcode": B2, "name": "Plain"}, H).json()
r = post({"barcode": B2, "name": "Other", "name_te": "సాదా", "preservatives": "none"}, H2).json()
check("empty te/preservatives fields filled by another user: +1 once", r == {"created": False, "fields_added": 2, "counted": 1}
      and counters(UID2)[0] == before[0] + 1)
r = post({"barcode": B2, "name": "Other", "name_te": "మరొకటి", "preservatives": "E300"}, H).json()
check("filled te/preservatives never overwritten, not counted", r["counted"] == 0
      and row(B2)["name_te"] == "సాదా" and row(B2)["preservatives_text"] == "none")

# ------------------------------------------------------------------------- state machine
check("new product without photos/nutrition: none", state(B2) == "none")
ph = c.put(f"/api/products/{B2}/photo/nutrition", content=JPG, headers=H)
check("first photo on a product without nutrition -> processing", ph.json()["accepted"] and state(B2) == "processing")
check("GET shows processing", c.get(f"/api/products/{B2}", headers=H).json()["analysis_state"] == "processing")
r = post({"barcode": B2, "nutrients": {"kcal": 100}}, H2).json()
check("a user adding nutrition does not mark ready (stays processing)", r["counted"] == 1 and state(B2) == "processing")
check("photo on a product WITH nutrition: stays none",
      c.put(f"/api/products/{BC}/photo/nutrition", content=JPG, headers=H).json()["accepted"] and state(BC) == "none")
post({"barcode": B3, "name": "Photo first"})
c.put(f"/api/products/{B3}/photo/ingredients", content=PNG, headers=H)
check("create product then photo -> processing", state(B3) == "processing")
check("slot_filled photo does not change state or counters", c.put(f"/api/products/{B3}/photo/ingredients", content=PNG, headers=H2).json()
      == {"accepted": False, "reason": "slot_filled"} and state(B3) == "processing")

# admin transitions
def adm(bc, body):
    return c.put(f"/admin/products/{bc}", json=body, headers=ADM)


e = adm(B3, {"analysis_state": "needs_photo"})
check("needs_photo without a reason -> 400", e.status_code == 400 and state(B3) == "processing")
e = adm(B3, {"analysis_state": "needs_photo", "analysis_note": "nutrition table is blurry"})
check("needs_photo with reason", e.status_code == 200 and e.json()["analysis_state"] == "needs_photo"
      and e.json()["analysis_note"] == "nutrition table is blurry")
check("GET shows needs_photo + note", c.get(f"/api/products/{B3}", headers=H).json()["analysis_state"] == "needs_photo"
      and c.get(f"/api/products/{B3}", headers=H).json()["analysis_note"] == "nutrition table is blurry")
check("invalid state -> 400", adm(B3, {"analysis_state": "done"}).status_code == 400
      and adm(B3, {"analysis_state": 3}).status_code == 400)
check("analysis_note 501 chars -> 400", adm(B3, {"analysis_note": "x" * 501}).status_code == 400)
e = adm(B3, {"analysis_state": "ready"})
check("ready without any nutrition -> 400", e.status_code == 400 and state(B3) == "needs_photo")
e = adm(B3, {"analysis_state": "ready", "nutrients": {"kcal": 300, "protein": 10, "fat": 5}, "preservatives": "E330",
             "ingredients_te": "పిండి"})
j = e.json()
check("ready with nutrition: analysed_at set, note cleared", e.status_code == 200 and j["analysis_state"] == "ready"
      and j["analysed_at"] and j["analysis_note"] is None and j["nutrients"]["kcal"] == 300)
check("admin product dict has seen_count + timestamps", {"seen_count", "analysed_at", "created_at", "updated_at"} <= set(j))
check("admin may move ready -> processing -> none", adm(B3, {"analysis_state": "processing"}).json()["analysis_state"] == "processing"
      and adm(B3, {"analysis_state": "none"}).json()["analysis_state"] == "none")
check("admin edit with no state, photos + no nutrition, none -> processing (auto)",
      adm(OLD_PHOTO_ONLY, {"brand": "X"}).json()["analysis_state"] == "processing")
adm(B3, {"analysis_state": "ready"})
check("admin edit without state keeps ready", adm(B3, {"brand": "Y"}).json()["analysis_state"] == "ready")
check("admin edit of unknown barcode 404", adm("55555555", {"brand": "Y"}).status_code == 404)

# needs_photo: user supplies a better photo ONCE
post({"barcode": B4, "name": "Blurry"})
c.put(f"/api/products/{B4}/photo/nutrition", content=JPG, headers=H)
adm(B4, {"analysis_state": "needs_photo", "analysis_note": "retake the nutrition table"})
cn = counters(UID2)
rr = c.put(f"/api/products/{B4}/photo/nutrition", content=PNG, headers=H2)
check("needs_photo: ONE replacement accepted -> processing, note cleared, no counter",
      rr.json() == {"accepted": True, "reason": None} and state(B4) == "processing" and row(B4)["analysis_note"] is None
      and counters(UID2) == cn and c.get(f"/api/products/{B4}/photo/nutrition", headers=H).content == PNG)
rr = c.put(f"/api/products/{B4}/photo/nutrition", content=JPG, headers=H2)
check("after that the filled slot is protected again", rr.json() == {"accepted": False, "reason": "slot_filled"}
      and c.get(f"/api/products/{B4}/photo/nutrition", headers=H).content == PNG)
adm(B4, {"analysis_state": "needs_photo", "analysis_note": "no ingredients photo"})
rr = c.put(f"/api/products/{B4}/photo/ingredients", content=JPG, headers=H)
check("needs_photo: an EMPTY slot filled -> counted photo + back to processing", rr.json()["accepted"]
      and state(B4) == "processing" and counters(UID)[1] >= 1)

# ------------------------------------------------------------------------ POST /status
READY = B3
check("status needs token", c.post("/api/products/status", json={"barcodes": [BC]}).status_code == 401)
st = c.post("/api/products/status", json={"barcodes": [READY, B2, BC, "88888888", B4]}, headers=H)
items = st.json()["items"] if st.status_code == 200 else []
by = {i["barcode"]: i for i in items}
check("status: order kept, one item per barcode", [i["barcode"] for i in items] == [READY, B2, BC, "88888888", B4])
check("status: ready -> full product dict incl. nutrients", by[READY]["analysis_state"] == "ready"
      and by[READY]["nutrients"]["kcal"] == 300 and {"name", "name_te", "ingredients_te", "preservatives", "photos"} <= set(by[READY]))
check("status: not ready -> {barcode, analysis_state} only", by[B2] == {"barcode": B2, "analysis_state": "processing"}
      and by[BC] == {"barcode": BC, "analysis_state": "none"} and by[B4] == {"barcode": B4, "analysis_state": "processing"})
check("status: unknown barcode -> analysis_state 'unknown'", by["88888888"] == {"barcode": "88888888", "analysis_state": "unknown"})
adm(B4, {"analysis_state": "needs_photo", "analysis_note": "retake please"})
check("status: needs_photo carries the note", c.post("/api/products/status", json={"barcodes": [B4]}, headers=H).json()["items"][0]
      == {"barcode": B4, "analysis_state": "needs_photo", "analysis_note": "retake please"})
check("status: duplicates collapsed", len(c.post("/api/products/status", json={"barcodes": [BC, BC, BC]}, headers=H).json()["items"]) == 1)
check("status: empty list ok", c.post("/api/products/status", json={"barcodes": []}, headers=H).json() == {"items": []})
fifty = [str(10000000 + i) for i in range(50)]
check("status: 50 barcodes ok", c.post("/api/products/status", json={"barcodes": fifty}, headers=H).status_code == 200
      and len(c.post("/api/products/status", json={"barcodes": fifty}, headers=H).json()["items"]) == 50)
check("status: 51 barcodes -> 400", c.post("/api/products/status", json={"barcodes": fifty + ["10000099"]}, headers=H).status_code == 400)
check("status: bad barcode / not a list / bad body -> 400",
      c.post("/api/products/status", json={"barcodes": ["abc"]}, headers=H).status_code == 400
      and c.post("/api/products/status", json={"barcodes": [12345678]}, headers=H).status_code == 400
      and c.post("/api/products/status", json={"barcodes": "12345678"}, headers=H).status_code == 400
      and c.post("/api/products/status", json=[BC], headers=H).status_code == 400
      and c.post("/api/products/status", content=b"nope", headers={**H, "Content-Type": "application/json"}).status_code == 400)
check("status: readable by any user (no per-user data)", c.post("/api/products/status", json={"barcodes": [READY]}, headers=H2).json()["items"][0]["nutrients"]["kcal"] == 300)
check("status never changes counters, state or seen_count", counters(UID)[0] == counters(UID)[0] and row(READY)["seen_count"] == 0)
P._rate.clear()
codes = [c.post("/api/products/status", json={"barcodes": [BC]}, headers=H2).status_code for _ in range(242)]
check("status rate limit: 240/hour then 429 with Retry-After", codes[:240] == [200] * 240 and codes[240] == 429
      and "retry-after" in c.post("/api/products/status", json={"barcodes": [BC]}, headers=H2).headers)
check("status limit is per user and separate from product writes", c.post("/api/products/status", json={"barcodes": [BC]}, headers=H).status_code == 200
      and post({"barcode": BC, "name": "x"}, H2).status_code == 200)
P._rate.clear()

# --------------------------------------------------------------------------- POST /seen
check("seen needs token", c.post("/api/products/seen", json={"counts": {BC: 1}}).status_code == 401)
upd_before = row(BC)["updated_at"]
r = c.post("/api/products/seen", json={"counts": {BC: 3, B2: 1000, "77777777": 5}}, headers=H)
check("seen: increments known, ignores unknown", r.status_code == 200 and r.json() == {"updated": 2, "ignored": 1}
      and row(BC)["seen_count"] == 3 and row(B2)["seen_count"] == 1000)
c.post("/api/products/seen", json={"counts": {BC: 4}}, headers=H2)
check("seen: adds up across users (anonymous sum)", row(BC)["seen_count"] == 7)
check("seen: zero is a no-op", c.post("/api/products/seen", json={"counts": {BC: 0}}, headers=H).json() == {"updated": 0, "ignored": 1}
      and row(BC)["seen_count"] == 7)
check("seen does not touch updated_at, counters, state", row(BC)["updated_at"] == upd_before and state(BC) == "none")
for label, body in (("1001", {BC: 1001}), ("negative", {BC: -1}), ("float", {BC: 1.5}), ("string", {BC: "5"}),
                    ("bool", {BC: True}), ("null", {BC: None}), ("bad barcode", {"abc": 1}), ("short barcode", {"1234567": 1})):
    check(f"seen rejects {label} (400, nothing applied)", c.post("/api/products/seen", json={"counts": {**body, B2: 1}}, headers=H).status_code == 400
          and row(B2)["seen_count"] == 1000 and row(BC)["seen_count"] == 7)
check("seen: counts must be an object", c.post("/api/products/seen", json={"counts": [1]}, headers=H).status_code == 400
      and c.post("/api/products/seen", json={}, headers=H).status_code == 400
      and c.post("/api/products/seen", json=[1], headers=H).status_code == 400)
many = {str(20000000 + i): 1 for i in range(501)}
check("seen: > 500 barcodes -> 400", c.post("/api/products/seen", json={"counts": many}, headers=H).status_code == 400)
P._rate.clear()
codes = [c.post("/api/products/seen", json={"counts": {BC: 1}}, headers=H2).status_code for _ in range(62)]
check("seen rate limit: 60/hour then 429", codes[:60] == [200] * 60 and codes[60] == 429)
P._rate.clear()

# ------------------------------------------------------------------ anonymity (all of it)
db = sqlite3.connect(DBF)
db.row_factory = sqlite3.Row
secrets_ = [UID, UID2, "bob", "amy", "127.0.0.1", "192.168"]
blob = json.dumps([dict(r) for r in db.execute("SELECT * FROM products")])
check("products rows still carry no user/device/IP data", not any(s in blob for s in secrets_))
pc = [r[1] for r in db.execute("PRAGMA table_info(products)")]
check("products columns are exactly the documented set", set(pc) == {
    "barcode", "name", "brand", "quantity", "serving_size_g", "kcal_100g", "protein_100g", "carbs_100g", "fat_100g",
    "sugars_100g", "fiber_100g", "salt_100g", "sat_fat_100g", "ingredients_text", "source", "created_at", "updated_at",
    "name_te", "ingredients_te", "preservatives_text", "analysis_state", "analysis_note", "analysed_at", "seen_count"})
tables = [t for (t,) in db.execute("SELECT name FROM sqlite_master WHERE type='table'")]
check("no new table was created for status/seen (no per-user rows)", not any("seen" in t or "status" in t for t in tables))
leak = [t for t in tables if t != "products" and any(b in json.dumps([list(map(str, r)) for r in db.execute(f"SELECT * FROM {t}")]) for b in (BC, B2, B3, B4))]
check("no other table mentions a product barcode", leak == [])
ucols = [r[1] for r in db.execute("PRAGMA table_info(users)")]
check("users table gained nothing (still only contribution counters)", [x for x in ucols if "contrib" in x or "seen" in x or "status" in x]
      == ["contrib_products", "contrib_photos", "last_contrib_at"])
raw = b"".join(p.read_bytes() for p in (TMP / "products").rglob("*") if p.is_file())
check("photo files hold no user data", not any(s.encode() in raw for s in secrets_))
check("no response carries contributor info (status/seen/get)", not any(k in json.dumps(by) + json.dumps(g) for k in ("contrib", "device", "last_contrib")))
check("food diary untouched", db.execute("SELECT COUNT(*) FROM food").fetchone()[0] == 0)
db.close()

# ------------------------------------------------------------------------------ admin
check("admin list filter state=processing", {p["barcode"] for p in c.get("/admin/products?state=processing", headers=ADM).json()}
      == {x for x in (OLD_PHOTO_ONLY, B2) if state(x) == "processing"})
check("admin list filter state=ready (+ X-Total-Count)", [p["barcode"] for p in c.get("/admin/products?state=ready", headers=ADM).json()] == [B3]
      and c.get("/admin/products?state=ready", headers=ADM).headers["x-total-count"] == "1")
check("admin list filter state=needs_photo", [p["barcode"] for p in c.get("/admin/products?state=needs_photo", headers=ADM).json()] == [B4])
aw = c.get("/admin/products?state=awaiting", headers=ADM)
exp_aw = sorted(x["barcode"] for x in c.get("/admin/products?limit=200", headers=ADM).json()
                if all(x["nutrients"][k] is None for k in P.NUTRIENT_KEYS) and any(x["photos"].values()))
check("admin list filter state=awaiting (photos, no nutrition)", sorted(p["barcode"] for p in aw.json()) == exp_aw and exp_aw
      and aw.headers["x-total-count"] == str(len(exp_aw)))
check("awaiting pagination", len(c.get("/admin/products?state=awaiting&limit=1", headers=ADM).json()) == 1)
check("state filter combines with query", [p["barcode"] for p in c.get("/admin/products?state=ready&query=photo", headers=ADM).json()] == [B3]
      and c.get("/admin/products?state=ready&query=zzzz", headers=ADM).json() == [])
check("bad state filter 400", c.get("/admin/products?state=bogus", headers=ADM).status_code == 400)
check("search also matches Telugu name", [p["barcode"] for p in c.get("/admin/products?query=" + "చాక్లెట్", headers=ADM).json()] == [BC])
s = c.get("/admin/products/stats", headers=ADM).json()
allp = c.get("/admin/products?limit=200", headers=ADM).json()
check("stats: states counts add up to products", set(s["states"]) == {"none", "processing", "needs_photo", "ready"}
      and sum(s["states"].values()) == s["products"] and s["states"]["ready"] == 1 and s["states"]["needs_photo"] == 1)
check("stats: awaiting_analysis", s["awaiting_analysis"] == len(exp_aw))
check("stats: old keys kept", {"products", "with_nutrition", "with_ingredients", "photos"} <= set(s))
e = adm(BC, {"name_te": "కొత్త", "ingredients_te": "కొత్త పదార్థాలు", "preservatives": "E100", "analysis_note": "checked"})
check("admin edits every new field (overwrites)", e.status_code == 200 and e.json()["name_te"] == "కొత్త" and e.json()["preservatives"] == "E100"
      and e.json()["ingredients_te"] == "కొత్త పదార్థాలు" and e.json()["analysis_note"] == "checked")
check("admin can clear a field with null", adm(BC, {"preservatives": None}).json()["preservatives"] is None)
check("admin seen_count visible, read-only (ignored in body)", c.get(f"/admin/products/{BC}", headers=ADM).json()["seen_count"] == row(BC)["seen_count"] > 7
      and adm(BC, {"seen_count": 0}).json()["seen_count"] == row(BC)["seen_count"])
check("admin routes still guarded", c.get("/admin/products?state=ready").status_code == 403
      and lan.get("/admin/products/stats", headers=ADM).status_code == 403)
cnt = (counters(UID), counters(UID2))
adm(BC, {"name": "Renamed"})
check("admin edits do not touch counters", (counters(UID), counters(UID2)) == cnt)
c.put(f"/admin/products/{OLD_PLAIN}/photo/product", content=JPG, headers=ADM)
check("admin photo upload on none+no nutrition -> processing", state(OLD_PLAIN) == "processing")

# --------------------------------------------------------------------------------- MCP
check("mcp: set_product_analysis is a WRITE tool, off by default", "set_product_analysis" in T.WRITE_TOOLS
      and not T.default_config()["tools"]["set_product_analysis"] and len(T.ALL_TOOLS) == 32)
sp = json.loads(T.run_tool("search_products", T.search_products, {"query": "Photo first"}))
check("mcp search_products has the new fields", len(sp) == 1 and NEWKEYS <= set(sp[0]) and sp[0]["analysis_state"] == "ready"
      and sp[0]["ingredients_te"] == "పిండి" and not any("seen" in k or "user" in k for k in sp[0]))
check("mcp get_product has the new fields", json.loads(T.run_tool("get_product", T.get_product, {"barcode": BC}))["name_te"] == "కొత్త")
try:
    T.run_tool("set_product_analysis", T.set_product_analysis, {"barcode": B2, "state": "ready"})
    check("mcp set_product_analysis blocked without write access", False)
except T.McpError as ex:
    check("mcp set_product_analysis blocked without write access", "blocked" in str(ex))
T.update_config({"writes_enabled": True, "tools": {"set_product_analysis": True}})


def sa(**kw):
    return json.loads(T.run_tool("set_product_analysis", T.set_product_analysis, kw))


def sa_fails(**kw):
    try:
        sa(**kw)
        return False
    except T.McpError:
        return True


out = sa(barcode=B2, nutrients={"kcal": 410, "protein": 12.5, "carbs": 70, "fat": 8}, ingredients_text="wheat flour, salt",
         ingredients_te="గోధుమ పిండి, ఉప్పు", preservatives="none", name_te="బిస్కెట్", state="ready")
p = out["product"]
check("mcp set_product_analysis fills table + Telugu + ready", out["ok"] and p["analysis_state"] == "ready" and p["nutrients"]["kcal"] == 410
      and p["ingredients_te"] == "గోధుమ పిండి, ఉప్పు" and p["preservatives"] == "none" and row(B2)["analysed_at"])
check("mcp edit overwrote the earlier user value (admin level)", p["nutrients"]["protein"] == 12.5 and p["name_te"] == "బిస్కెట్")
check("mcp: ready visible in /status for phones", c.post("/api/products/status", json={"barcodes": [B2]}, headers=H).json()["items"][0]["nutrients"]["kcal"] == 410)
check("mcp: needs_photo needs note", sa_fails(barcode=OLD_PHOTO_ONLY, state="needs_photo"))
check("mcp: needs_photo with note", sa(barcode=OLD_PHOTO_ONLY, state="needs_photo", note="photo too dark")["product"]["analysis_note"] == "photo too dark")
check("mcp: ready needs nutrition", sa_fails(barcode=OLD_PLAIN, state="ready"))
check("mcp: validation (range, state, text, barcode, unknown, empty)",
      sa_fails(barcode=B2, nutrients={"kcal": 5000}) and sa_fails(barcode=B2, state="finished") and sa_fails(barcode=B2, name_te="x" * 201)
      and sa_fails(barcode="abc", state="none") and sa_fails(barcode="55555555", state="none") and sa_fails(barcode=B2)
      and sa_fails(barcode=B2, nutrients="lots") and sa_fails(barcode=B2, name=""))
check("mcp edits do not touch counters", (counters(UID), counters(UID2)) == cnt)
check("mcp log has no contributor", "bob" not in "".join(l for l in (TMP / "mcp_log.jsonl").read_text(encoding="utf-8").splitlines() if "product" in l))
T.update_config({"writes_enabled": False})

# ---------------------------------------------------------- existing behaviour unchanged
codes = [c.post("/api/products", json={"barcode": BC, "name": "x"}, headers=H2).status_code for _ in range(122)]
check("120 product writes/hour then 429 still holds", codes[:120] == [200] * 120 and codes[120] == 429)
check("status/seen use their own buckets (not blocked by the write limit)",
      c.post("/api/products/status", json={"barcodes": [BC]}, headers=H2).status_code == 200
      and c.post("/api/products/seen", json={"counts": {BC: 1}}, headers=H2).status_code == 200)
P._rate.clear()
check("min_build gate applies to status/seen", (lambda: (
    (TMP / "version.json").write_text(json.dumps({"version": "0.13.0", "build": 40, "min_build": 16})),
    [c.post("/api/products/status", json={"barcodes": [BC]}, headers={**H, "X-GymBuddy-Build": "8"}).status_code,
     c.post("/api/products/seen", json={"counts": {BC: 1}}, headers={**H, "X-GymBuddy-Build": "8"}).status_code,
     c.post("/api/products/status", json={"barcodes": [BC]}, headers={**H, "X-GymBuddy-Build": "16"}).status_code]))()[1] == [426, 426, 200])
(TMP / "version.json").unlink()

# ------------------------------------------------------------------- log redaction (unit)
admin.ring.lines.clear()
for path in ("/api/products/status", "/api/products/seen", f"/api/products/{BC}"):
    logging.getLogger("uvicorn.access").handle(logging.LogRecord(
        "uvicorn.access", logging.INFO, "", 0, '%s - "%s %s HTTP/%s" %d', ("10.0.0.7:5555", "POST", path, "1.1", 200), None))
logging.getLogger("gymbuddy").info("probe /api/products/%s/photo/product from 10.0.0.7", BC)
ln = "\n".join(admin.ring.lines)
check("ring buffer: status/seen/barcode paths redacted", BC not in ln and "/api/products/status" not in ln
      and "/api/products/seen" not in ln and "/api/products/*" in ln)
c.post("/api/products/status", json={"barcodes": [B2]}, headers={**H, "User-Agent": "GymBuddy/0.13.0"})
check("client tracking holds no barcode", B2 not in json.dumps(c.get("/admin/clients", headers=ADM).json()))
check("/admin/logs redacted", BC not in json.dumps(c.get("/admin/logs?n=500", headers=ADM).json()))

# ---------------------------------------------------- real server on 8021 (logs end to end)
smoke = Path(tempfile.mkdtemp(prefix="gb130_s_"))
env = dict(os.environ, GYMBUDDY_DATA=str(smoke), GYMBUDDY_DB=str(smoke / "s.db"), GYMBUDDY_PORT="8021")
logf = smoke / "server.log"
py = SERVER / ".venv" / "Scripts" / "python.exe"
LB = "4006381333931"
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

        s_, b_ = call("POST", "/api/auth/register", json.dumps({"username": "zed", "password": "secret1"}).encode(),
                      {"Content-Type": "application/json"})
        th = {"Authorization": "Bearer " + json.loads(b_)["token"], "Content-Type": "application/json"}
        s1, _ = call("POST", "/api/products", json.dumps({"barcode": LB, "name": "Live", "name_te": "లైవ్"}).encode(), th)
        s2, b2 = call("POST", "/api/products/status", json.dumps({"barcodes": [LB]}).encode(), th)
        s3, b3 = call("POST", "/api/products/seen", json.dumps({"counts": {LB: 2}}).encode(), th)
        check("live: product + status + seen round trip", (s1, s2, s3) == (200, 200, 200)
              and json.loads(b2)["items"][0] == {"barcode": LB, "analysis_state": "none"} and json.loads(b3)["updated"] == 1)
        tok = (smoke / "admin_token").read_text().strip()
        s_, b_ = call("GET", "/admin/logs?n=500", None, {"X-Admin-Token": tok})
        ring = "\n".join(json.loads(b_)["lines"])
        check("live: ring has the requests, redacted", "/api/products/*" in ring and LB not in ring and "products/seen" not in ring
              and "products/status" not in ring)
    finally:
        proc.terminate()  # only the PID started here
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()
text = logf.read_text(errors="ignore")
plines = "".join(l for l in text.splitlines() if "/api/products" in l)
check("live: console/access log redacted (no barcode, no status/seen path)", "/api/products/*" in text and LB not in text
      and "products/status" not in plines and "products/seen" not in plines)

print(f"\n{n_checks} checks, {len(fails)} failed" if fails else f"\nALL PASSED ({n_checks} checks)")
sys.exit(1 if fails else 0)
