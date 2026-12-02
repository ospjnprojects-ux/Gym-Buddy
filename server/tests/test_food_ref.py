"""0.14.0 tests: ingredient database + shipped/typical dishes (food_rules.py, food_ref.py, MCP tools).
Validation, import (upsert, rejects, idempotence), paged delta with tombstones, admin edit/delete, auth
gates, privacy (no user data), log redaction, MCP tools (write gate, source/confidence required), a real
uvicorn on port 8025. Temp data only (GYMBUDDY_DATA/GYMBUDDY_DB).
Run: server\\.venv\\Scripts\\python.exe server\\tests\\test_food_ref.py"""
import copy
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

TMP = Path(tempfile.mkdtemp(prefix="gbf_"))
os.environ["GYMBUDDY_DATA"] = str(TMP)
os.environ["GYMBUDDY_DB"] = str(TMP / "t.db")
os.environ["GYMBUDDY_PORT"] = "8025"
SERVER = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SERVER))

from fastapi.testclient import TestClient  # noqa: E402
import main  # noqa: E402
import admin  # noqa: E402
import mcp_tools as T  # noqa: E402
import food_rules as FR  # noqa: E402

fails = []


def check(name, cond):
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)


c = TestClient(main.app, client=("127.0.0.1", 5001))
lan = TestClient(main.app, client=("192.168.1.50", 5002))
r1 = c.post("/api/auth/register", json={"username": "bob", "password": "secret1"}).json()
H = {"Authorization": "Bearer " + r1["token"]}
ADM = {"X-Admin-Token": (TMP / "admin_token").read_text().strip()}

# ------------------------------------------------------------ nutrient asset
doc = json.loads((SERVER / "data_assets" / "nutrients.json").read_text(encoding="utf-8"))
keys = [n["key"] for n in doc["nutrients"]]
check("nutrient asset: 35 unique keys with unit/group/max", len(keys) == 35 == len(set(keys)) and all(
    n["unit"] in ("g", "mg", "ug", "kcal") and n["group"] in ("macro", "mineral", "vitamin") and n["max"] > 0
    for n in doc["nutrients"]))
check("nutrient asset: required macros present", {"energy_kcal", "protein_g", "carbs_g", "fat_g", "fibre_g",
                                                  "vit_b12_ug", "vit_k_ug", "iodine_ug"} <= set(keys))
tables = {r[0] for r in sqlite3.connect(TMP / "t.db").execute("SELECT name FROM sqlite_master WHERE type='table'")}
check("tables created, no user column anywhere", {"ingredients", "dishes_ref", "food_ref_meta"} <= tables and not any(
    "user" in col[1] or "device" in col[1]
    for t in ("ingredients", "dishes_ref") for col in sqlite3.connect(TMP / "t.db").execute(f"PRAGMA table_info({t})")))


def ing(i="rice_raw", **kw):
    d = {"id": i, "names": {"en": "Rice, raw", "te": "బియ్యం", "aliases": ["biyyam", "chawal"]}, "group": "cereal",
         "state": "raw", "nutrients": {"energy_kcal": 345, "protein_g": 6.8, "carbs_g": 78.2, "fat_g": 0.5,
                                       "water_g": 10, "iron_mg": 0.7},
         "edible_pct": 100, "factors": {"yield": 2.5, "oil_absorption": {"deep_fried": 5}},
         "unit_weights": {"katori": 150, "spoon": 15}, "source": "IFCT 2017", "source_ref": "table 1 row A010",
         "confidence": "draft"}
    if i != "rice_raw" and "names" not in kw:
        d["names"] = {"en": "Item " + str(i), "te": None, "aliases": []}
    d.update(kw)
    return d


def imp(rows, path="/admin/ingredients/import", **q):
    return c.post(path + ("?dry_run=true" if q.get("dry_run") else ""), json=rows, headers=ADM)


# ------------------------------------------------------------------ import
r = imp([ing(), ing("dal_toor", names={"en": "Toor dal", "te": "కందిపప్పు", "aliases": ["pappu", "kandipappu"]},
                    group="pulse", nutrients={"energy_kcal": 335, "protein_g": 22.3}, source="IFCT 2017",
                    confidence="verified")])
j = r.json()
check("import 2 rows", r.status_code == 200 and j["created"] == 2 and j["updated"] == 0 and not j["rejected"])
v_after = j["version"]
check("version bumped per row", v_after == 2)
j = imp([ing(), ing("dal_toor", names={"en": "Toor dal", "te": "కందిపప్పు", "aliases": ["pappu", "kandipappu"]},
                    group="pulse", nutrients={"energy_kcal": 335, "protein_g": 22.3}, source="IFCT 2017",
                    confidence="verified")]).json()
check("re-import identical = unchanged, version NOT bumped", j["unchanged"] == 2 and j["version"] == v_after)
chg = ing()
chg["nutrients"]["energy_kcal"] = 346
j = imp({"items": [chg]}).json()
check("changed row = updated (items wrapper accepted), version bumped", j["updated"] == 1 and j["version"] == v_after + 1)
check("dry run changes nothing", imp([ing(nutrients={"energy_kcal": 350})], dry_run=True).json()["updated"] == 1
      and c.get("/admin/ingredients/rice_raw", headers=ADM).json()["nutrients"]["energy_kcal"] == 346)

# ------------------------------------------------------------- validation
bad = [
    ing("Bad Id"), ing("x"), ing(group="stuff"), ing(state="burnt"), ing(source=None), ing(source="  "),
    ing(confidence=None), ing(confidence="great"), ing(names={"en": ""}), ing(names={"en": "a" * 121}),
    ing(names={"en": "ok", "aliases": ["a"] * 31}), ing(names={"en": "ok", "aliases": ["a" * 61]}),
    ing(names={"en": "ok", "aliases": "x"}), ing(names="rice"),
    ing(nutrients={"protein_g": -1}), ing(nutrients={"protein_g": 101}), ing(nutrients={"energy_kcal": 901}),
    ing(nutrients={"protein_g": "6"}), ing(nutrients={"protein_g": True}), ing(nutrients={"bogus": 1}),
    ing(nutrients={"protein_g": 50, "carbs_g": 50, "fat_g": 10, "water_g": 10}),
    ing(nutrients={"carbs_g": 10, "sugars_g": 20}), ing(nutrients={"carbs_g": 10, "fibre_g": 20}),
    ing(nutrients={"fat_g": 10, "sat_fat_g": 8, "mono_fat_g": 8, "poly_fat_g": 8}),
    ing(edible_pct=0), ing(edible_pct=101), ing(factors={"yield": 0}), ing(factors={"yield": 11}),
    ing(factors={"oil_absorption": {"raw": 1}}), ing(factors={"oil_absorption": {"deep_fried": 70}}),
    ing(factors={"nope": 1}), ing(factors={"cooked_of": "rice_raw"}), ing(unit_weights={"Katori": 5}),
    ing(unit_weights={"katori": 0}), ing(unit_weights={"k%d" % i: 1 for i in range(21)}),
    ing(extra_field=1), "text", ing(id=5),
]
j = imp(bad).json()
check("every invalid row rejected, none stored", len(j["rejected"]) == len(bad) and j["created"] == j["updated"] == 0)
check("rejects carry index and reasons", all(isinstance(x["reasons"], list) and x["reasons"] for x in j["rejected"])
      and [x["index"] for x in j["rejected"]] == list(range(len(bad))))
j = imp([ing("good_one", names={"en": "Good one"}), ing("bad one"), ing("good_one")]).json()
check("mixed batch: good applied, bad + duplicate id reported",
      j["created"] == 1 and len(j["rejected"]) == 2 and "duplicate" in j["rejected"][1]["reasons"][0])
nanb = json.dumps([ing("nan_one")]).replace("6.8", "NaN").encode()
check("NaN in a raw body is rejected", c.post("/admin/ingredients/import", content=nanb, headers={
    **ADM, "Content-Type": "application/json"}).json()["rejected"][0]["reasons"])
check("not a list -> 400", c.post("/admin/ingredients/import", json={"a": 1}, headers=ADM).status_code == 400)
check("too many rows -> 400", imp([{}] * (FR.IMPORT_MAX + 1)).status_code == 400)
check("control characters stripped from names",
      imp([ing("ctrl_test", names={"en": "A\x00B\nC"})]).json()["created"] == 1
      and c.get("/admin/ingredients/ctrl_test", headers=ADM).json()["names"]["en"] == "ABC")
check("null values accepted (unknown) and stored as null", imp([ing("nulls", nutrients={"protein_g": None})]).json()[
    "created"] == 1 and c.get("/admin/ingredients/nulls", headers=ADM).json()["nutrients"]["protein_g"] is None)
check("zero is kept as zero (not unknown)", imp([ing("zeroes", nutrients={"fat_g": 0})]).json()["created"] == 1 and
      c.get("/admin/ingredients/zeroes", headers=ADM).json()["nutrients"]["fat_g"] == 0)
check("alias that repeats a name is dropped", imp([ing("dedupe", names={"en": "Rice", "aliases": ["rice", "Rice ", "x"]})]
                                                  ).json()["created"] == 1 and c.get(
    "/admin/ingredients/dedupe", headers=ADM).json()["names"]["aliases"] == ["x"])

# --------------------------------------------------------------- phone delta
d = c.get("/api/ingredients", headers=H)
check("phone delta needs Bearer", c.get("/api/ingredients").status_code == 401 and d.status_code == 200)
d = d.json()
rice = next(x for x in d["items"] if x["id"] == "rice_raw")
check("delta shape", set(d) == {"items", "more", "next_since", "version", "nutrient_list_version"}
      and rice["names"]["te"] == "బియ్యం" and rice["names"]["aliases"] == ["biyyam", "chawal"]
      and list(rice["nutrients"]) == keys and rice["nutrients"]["zinc_mg"] is None
      and rice["factors"]["yield"] == 2.5 and rice["unit_weights"]["katori"] == 150 and rice["deleted"] is False)
check("delta version = counter", d["version"] == FR.current_version(sqlite3.connect(TMP / "t.db"), "ingredients"))
seen, since, pages = [], 0, 0
while True:
    p = c.get(f"/api/ingredients?since={since}&limit=2", headers=H).json()
    pages += 1
    seen += [x["id"] for x in p["items"]]
    since = p["next_since"]
    if not p["more"]:
        break
check("paging by since covers every row exactly once", len(seen) == len(set(seen)) == d["version"] and pages >= 3 or
      len(seen) == len(set(seen)))
all_ids = {x["id"] for x in d["items"]}
check("paging saw the same ids", set(seen) == all_ids)
check("empty delta at head", c.get(f"/api/ingredients?since={d['version']}", headers=H).json()["items"] == [])
check("bad since -> 400/422", c.get("/api/ingredients?since=-1", headers=H).status_code == 400
      and c.get("/api/ingredients?since=x", headers=H).status_code == 422)
check("limit clamped", len(c.get("/api/ingredients?limit=100000", headers=H).json()["items"]) == len(all_ids))
check("/api/nutrients serves the asset", c.get("/api/nutrients", headers=H).json() == doc
      and c.get("/api/nutrients").status_code == 401)

# ----------------------------------------------------------------- admin
check("admin needs token", c.get("/admin/ingredients").status_code == 403
      and lan.get("/admin/ingredients", headers=ADM).status_code == 403
      and lan.post("/admin/ingredients/import", json=[], headers=ADM).status_code == 403
      and c.get("/admin/ingredients", headers={**ADM, "X-Forwarded-For": "1.2.3.4"}).status_code == 403)
check("phone bearer is not admin", c.get("/admin/ingredients", headers=H).status_code == 403)
lst = c.get("/admin/ingredients?query=pappu", headers=ADM)
check("search matches alias", [x["id"] for x in lst.json()] == ["dal_toor"] and lst.headers["X-Total-Count"] == "1")
check("search matches Telugu", [x["id"] for x in c.get("/admin/ingredients?query=" + "బియ్యం", headers=ADM).json()] ==
      ["rice_raw"])
check("filter by group/confidence", [x["id"] for x in c.get("/admin/ingredients?group=pulse", headers=ADM).json()] ==
      ["dal_toor"] and all(x["confidence"] == "verified" for x in c.get(
          "/admin/ingredients?confidence=verified", headers=ADM).json())
      and c.get("/admin/ingredients?group=zzz", headers=ADM).status_code == 400)
check("LIKE wildcards are literal", c.get("/admin/ingredients?query=%25", headers=ADM).json() == [])
e = c.put("/admin/ingredients/rice_raw", json={"nutrients": {"zinc_mg": 1.2, "iron_mg": None}, "confidence": "verified"},
          headers=ADM)
ej = e.json()
check("edit merges nutrients, null clears, version moves", e.status_code == 200 and ej["nutrients"]["zinc_mg"] == 1.2
      and ej["nutrients"]["iron_mg"] is None and ej["nutrients"]["protein_g"] == 6.8 and ej["confidence"] == "verified"
      and ej["version"] > d["version"])
e = c.put("/admin/ingredients/rice_raw", json={"nutrients": {"protein_g": 500}}, headers=ADM)
check("edit validates (400 with reasons)", e.status_code == 400 and e.json()["reasons"])
check("edit of unknown id 404; id cannot be changed", c.put("/admin/ingredients/nope_x", json={}, headers=ADM).status_code
      == 404 and c.put("/admin/ingredients/rice_raw", json={"id": "other"}, headers=ADM).json()["id"] == "rice_raw")
check("names merge on edit", c.put("/admin/ingredients/rice_raw", json={"names": {"te": "అన్నం"}}, headers=ADM).json()[
    "names"]["en"] == "Rice, raw")

# ---------------------------------------------------------------- dishes
dish = {"id": "pappu", "names": {"en": "Pappu (dal)", "te": "పప్పు", "aliases": ["pappoo", "dal"]},
        "category": "pappu_dal", "ingredients": [{"ingredientId": "dal_toor", "rawG": 40}, {"ingredientId": "rice_raw",
                                                                                         "rawG": 5, "method": "boiled"}],
        "method": "pressure_cooked", "portion": {"unit": "katori", "grams": 150, "label_en": "1 katori"},
        "cooked_weight_g": 320, "source": "typical recipe, edit to match yours", "notes": "tempered with ghee"}
j = imp([dish], "/admin/dishes_ref/import").json()
check("dish import", j["created"] == 1 and not j["rejected"] and j["version"] == 1)
badd = [dict(dish, id="d2", ingredients=[{"ingredientId": "ghost_x", "rawG": 5}]),
        dict(dish, id="d3", ingredients=[]), dict(dish, id="d4", ingredients=[{"ingredientId": "rice_raw", "rawG": 0}]),
        dict(dish, id="d5", category="x"), dict(dish, id="d6", method="steamed!"), dict(dish, id="d7", source=None),
        dict(dish, id="d8", portion={"unit": "Katori", "grams": 5}), dict(dish, id="d9", portion={"grams": 5}),
        dict(dish, id="d10", ingredients=[{"ingredientId": "rice_raw", "rawG": 5, "method": "fried"}]),
        dict(dish, id="d11", ingredients=[{"ingredientId": "rice_raw", "rawG": 5, "x": 1}]),
        dict(dish, id="d12", ingredients=[{"ingredientId": "rice_raw", "rawG": 5}] * 41), dict(dish, id="d13", extra=1),
        dict(dish, id="d14", names={"en": "x", "aliases": ["a"] * 31})]
j = imp(badd, "/admin/dishes_ref/import").json()
check("bad dishes rejected with reasons (incl. unknown ingredient)", len(j["rejected"]) == len(badd) and
      "unknown ingredient" in " ".join(j["rejected"][0]["reasons"]))
check("dish re-import unchanged", imp([dish], "/admin/dishes_ref/import").json()["unchanged"] == 1)
dd = c.get("/api/dishes_ref", headers=H).json()
pd = dd["items"][0]
check("phone dishes delta shape", pd["names"]["te"] == "పప్పు" and pd["ingredients"][1]["method"] == "boiled"
      and pd["portion"]["grams"] == 150 and pd["cooked_weight_g"] == 320 and pd["method"] == "pressure_cooked"
      and dd["version"] == 1 and not dd["more"])
check("dish edit", c.put("/admin/dishes_ref/pappu", json={"notes": "n2", "portion": {"unit": "plate", "grams": 300}},
                         headers=ADM).json()["portion"]["unit"] == "plate")
check("dish edit validates references", c.put("/admin/dishes_ref/pappu", json={
    "ingredients": [{"ingredientId": "ghost_x", "rawG": 1}]}, headers=ADM).status_code == 400)
check("dishes search + category", [x["id"] for x in c.get("/admin/dishes_ref?query=pappoo", headers=ADM).json()] ==
      ["pappu"] and c.get("/admin/dishes_ref?category=sweet", headers=ADM).json() == []
      and c.get("/admin/dishes_ref?category=zzz", headers=ADM).status_code == 400)

# ------------------------------------------------------ delete + tombstones
dv = c.get("/api/ingredients", headers=H).json()["version"]
x = c.delete("/admin/ingredients/dal_toor", headers=ADM)
check("delete of an ingredient used by a dish is refused (409)", x.status_code == 409 and x.json()["dishes"] == ["pappu"])
check("delete with force=true", c.delete("/admin/ingredients/dal_toor?force=true", headers=ADM).status_code == 200)
t = c.get(f"/api/ingredients?since={dv}", headers=H).json()["items"]
check("tombstone in the delta", len(t) == 1 and t[0] == {"id": "dal_toor", "version": dv + 1, "deleted": True})
check("deleted row gone from admin list/get, delete twice 404", c.get("/admin/ingredients/dal_toor", headers=ADM
                                                                       ).status_code == 404 and c.delete(
    "/admin/ingredients/dal_toor?force=true", headers=ADM).status_code == 404)
check("stats count the broken dish reference", c.get("/admin/ingredients/stats", headers=ADM).json()["dishes"][
    "broken_references"] == 1)
check("re-import resurrects a deleted id", imp([ing("dal_toor", group="pulse")]).json()["created"] == 1
      and c.get("/admin/ingredients/dal_toor", headers=ADM).status_code == 200)
check("dish delete + tombstone", c.delete("/admin/dishes_ref/pappu", headers=ADM).status_code == 200 and
      c.get("/api/dishes_ref?since=1", headers=H).json()["items"][0]["deleted"] is True)
st = c.get("/admin/ingredients/stats", headers=ADM).json()
check("stats shape", st["ingredients"]["total"] >= 5 and set(st["ingredients"]["by_confidence"]) >= set(FR.CONFIDENCE)
      and st["nutrient_count"] == 35 and st["versions"]["ingredients"] >= 10 and "avg_known_nutrients" in st["ingredients"])

# ----------------------------------------------------------- body cap
check("huge import body refused", c.post("/admin/ingredients/import", content=b"[" + b"1," * 5_000_000 + b"1]",
                                         headers={**ADM, "Content-Type": "application/json"}).status_code in (400, 413))

# ------------------------------------------------------------ privacy / logs
cols = {t: [r[1] for r in sqlite3.connect(TMP / "t.db").execute(f"PRAGMA table_info({t})")]
        for t in ("ingredients", "dishes_ref", "food_ref_meta")}
check("no user/device/ip columns", not any(any(w in col for w in ("user", "device", "ip", "token"))
                                           for cs in cols.values() for col in cs))
logging.getLogger("uvicorn.access").handle(logging.LogRecord(
    "uvicorn.access", logging.INFO, "", 0, '%s - "%s %s HTTP/%s" %d',
    ("10.0.0.7:5555", "GET", "/api/ingredients?since=345&limit=200", "1.1", 200), None))
ln = "\n".join(admin.ring.lines)
check("ring buffer redacts food-ref cursors", "since=345" not in ln and "/api/ingredients/*" in ln)
check("/admin/logs redacted", "since=345" not in json.dumps(c.get("/admin/logs?n=500", headers=ADM).json()))
cl = json.dumps(c.get("/admin/clients", headers=ADM).json())
c.get("/api/dishes_ref?since=7", headers={**H, "User-Agent": "GymBuddy/0.14.0"})
check("client tracking holds no cursor", "since=7" not in json.dumps(c.get("/admin/clients", headers=ADM).json()) and
      "since" not in cl)

# ------------------------------------------------------------ rate limit
main.limiter.reset()
codes = [lan.get("/api/nutrients", headers=H).status_code for _ in range(302)]
check("phone food-ref endpoints share the products rate limit (300/min/IP)", codes[:300].count(200) == 300 and
      codes[300] == 429)
main.limiter.reset()

# ------------------------------------------------------------------- MCP
J = lambda name, fn, args: json.loads(T.run_tool(name, fn, args))  # noqa: E731


def blocked(name, fn, args):
    try:
        T.run_tool(name, fn, args)
    except T.McpError as ex:
        return str(ex)
    return None


check("MCP tools registered: 2 read, 1 write", {"search_ingredients", "get_ingredient"} <= set(T.READ_TOOLS)
      and "set_ingredient_nutrients" in T.WRITE_TOOLS and T.default_config()["tools"]["set_ingredient_nutrients"] is False)
check("search_ingredients by alias", [x["id"] for x in J("search_ingredients", T.search_ingredients, {"query": "chawal"})]
      == ["rice_raw"])
check("search filters validated", blocked("search_ingredients", T.search_ingredients, {"group": "zzz"}) is not None)
g = J("get_ingredient", T.get_ingredient, {"ingredient_id": "rice_raw"})
check("get_ingredient shape", g["id"] == "rice_raw" and list(g["nutrients"]) == keys)
check("get_ingredient unknown / bad id", blocked("get_ingredient", T.get_ingredient, {"ingredient_id": "nope_x"})
      and blocked("get_ingredient", T.get_ingredient, {"ingredient_id": "../etc"}))
W = dict(ingredient_id="rice_raw", nutrients={"zinc_mg": 1.3}, source="USDA FDC 169756", confidence="draft")
check("write tool blocked by default", "write access is off" in (blocked("set_ingredient_nutrients",
                                                                        T.set_ingredient_nutrients, W) or ""))
T.update_config({"writes_enabled": True})
check("write tool still off until toggled", "turned off" in (blocked("set_ingredient_nutrients",
                                                                     T.set_ingredient_nutrients, W) or ""))
T.update_config({"tools": {"set_ingredient_nutrients": True}})
res = J("set_ingredient_nutrients", T.set_ingredient_nutrients, W)
check("write merges + stores source and confidence", res["result"] == "updated" and
      res["ingredient"]["nutrients"]["zinc_mg"] == 1.3 and res["ingredient"]["nutrients"]["protein_g"] == 6.8
      and res["ingredient"]["source"] == "USDA FDC 169756" and res["ingredient"]["confidence"] == "draft")
check("write is visible to the phone delta", any(x["id"] == "rice_raw" and x["version"] == res["ingredient"]["version"]
                                                 for x in c.get("/api/ingredients?limit=500", headers=H).json()["items"]))
for label, patch in (("no source", {"source": ""}), ("source missing", {"source": None}),
                     ("no confidence", {"confidence": None}), ("verified refused", {"confidence": "verified"}),
                     ("bad value", {"nutrients": {"zinc_mg": 5000}}), ("empty nutrients", {"nutrients": {}}),
                     ("unknown key", {"nutrients": {"zzz": 1}}), ("bad id", {"ingredient_id": "A B"})):
    check("MCP write rejects: " + label, blocked("set_ingredient_nutrients", T.set_ingredient_nutrients, {**W, **patch}))
check("MCP create needs name_en + group", blocked("set_ingredient_nutrients", T.set_ingredient_nutrients,
                                                  {**W, "ingredient_id": "new_item"}) is not None)
res = J("set_ingredient_nutrients", T.set_ingredient_nutrients, {**W, "ingredient_id": "new_item", "name_en": "New item",
                                                                 "group": "other", "aliases": ["nn"],
                                                                 "source_ref": "https://example.org/x"})
check("MCP create", res["result"] == "created" and res["ingredient"]["names"]["aliases"] == ["nn"] and
      res["ingredient"]["source_ref"] == "https://example.org/x")
log = (TMP / "mcp_log.jsonl").read_text(encoding="utf-8")
check("MCP calls are logged", "set_ingredient_nutrients" in log)
T.update_config({"writes_enabled": False})

# ----------------------------------------------------- existing DB migrates
old = TMP / "old.db"
oc = sqlite3.connect(old)
oc.execute("CREATE TABLE users(id TEXT PRIMARY KEY, username TEXT NOT NULL UNIQUE, pw_hash TEXT NOT NULL, "
           "created_at TEXT NOT NULL, disabled INTEGER NOT NULL DEFAULT 0)")
oc.commit()
oc.close()
chk = subprocess.run([sys.executable, "-c",
                      "import sqlite3,main;print(sorted(r[0] for r in sqlite3.connect(main.DB_PATH).execute("
                      "\"select name from sqlite_master where name in ('ingredients','dishes_ref')\")))"],
                     cwd=str(SERVER), env=dict(os.environ, GYMBUDDY_DATA=str(TMP / "m"), GYMBUDDY_DB=str(old)),
                     capture_output=True, text=True)
check("older database gains the tables on start", "['dishes_ref', 'ingredients']" in chk.stdout)

# ---------------------------------------------------- real server on 8025
smoke = Path(tempfile.mkdtemp(prefix="gbf_s_"))
env = dict(os.environ, GYMBUDDY_DATA=str(smoke), GYMBUDDY_DB=str(smoke / "s.db"), GYMBUDDY_PORT="8025")
logf = smoke / "server.log"
py = SERVER / ".venv" / "Scripts" / "python.exe"
with open(logf, "wb") as lf:
    proc = subprocess.Popen([str(py if py.is_file() else sys.executable), "-m", "uvicorn", "main:app", "--host",
                             "127.0.0.1", "--port", "8025", "--log-level", "info"], cwd=str(SERVER), env=env,
                            stdout=lf, stderr=lf)
    try:
        base = "http://127.0.0.1:8025"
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
        th = {"Authorization": "Bearer " + json.loads(b)["token"]}
        tok = (smoke / "admin_token").read_text().strip()
        ah = {"X-Admin-Token": tok, "Content-Type": "application/json"}
        s1, b1 = call("POST", "/admin/ingredients/import", json.dumps([ing()]).encode(), ah)
        s2, b2 = call("GET", "/api/ingredients?since=0&limit=10", None, th)
        check("live: import + phone delta", s1 == 200 and s2 == 200 and json.loads(b2)["items"][0]["id"] == "rice_raw")
        s, b = call("GET", "/admin/logs?n=500", None, {"X-Admin-Token": tok})
        check("live: ring redacted", "/api/ingredients/*" in "\n".join(json.loads(b)["lines"]) and
              "since=0" not in "\n".join(json.loads(b)["lines"]))
    finally:
        proc.terminate()  # only the PID started here
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()
text = logf.read_text(errors="ignore")
check("live: console/access log redacted", "/api/ingredients/*" in text and "since=0" not in text)

print(f"\n{len(fails)} failed" if fails else "\nALL PASSED")
sys.exit(1 if fails else 0)
