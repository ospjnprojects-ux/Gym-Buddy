"""Q1 tests: POST /api/food/review, GET /admin/food/review, `gymbuddy review`, scripts/apply_food_review.py,
scripts/build_food_asset.py. Temp data only; real uvicorn on spare port 8027 (never 8000 / server/data).
Run: server\\.venv\\Scripts\\python.exe server\\tests\\test_food_review.py"""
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

TMP = Path(tempfile.mkdtemp(prefix="gbr_"))
os.environ["GYMBUDDY_DATA"] = str(TMP)
os.environ["GYMBUDDY_DB"] = str(TMP / "t.db")
os.environ["GYMBUDDY_PORT"] = "8027"
SERVER = Path(__file__).resolve().parent.parent
ROOT = SERVER.parent
sys.path.insert(0, str(SERVER))
sys.path.insert(0, str(ROOT / "scripts"))

from fastapi.testclient import TestClient  # noqa: E402
import main  # noqa: E402
import food_review as FRV  # noqa: E402
import apply_food_review as AP  # noqa: E402
import build_food_asset as BA  # noqa: E402

fails = []


def check(name, cond):
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)


def ans(i, item="rice", verdict="wrong", sug="బియ్యము", note="", at="2026-11-02T10:00:00Z", field="name_te", cid=None):
    return {"client_id": cid or f"cid-{i:08d}", "item_id": item, "field": field, "verdict": verdict,
            "suggestion": sug, "note": note, "at": at}


c = TestClient(main.app, client=("127.0.0.1", 5001))
r1 = c.post("/api/auth/register", json={"username": "bob", "password": "secret1"}).json()
r2 = c.post("/api/auth/register", json={"username": "amy", "password": "secret1"}).json()
H = {"Authorization": "Bearer " + r1["token"]}
H2 = {"Authorization": "Bearer " + r2["token"]}
ADM = {"X-Admin-Token": (TMP / "admin_token").read_text().strip()}

# ------------------------------------------------------------------ endpoint
check("table created by init_db", bool(sqlite3.connect(TMP / "t.db").execute(
    "SELECT 1 FROM sqlite_master WHERE name='food_review'").fetchone()))
check("401 without a token", c.post("/api/food/review", json={"answers": []}).status_code == 401)
r = c.post("/api/food/review", json={"answers": [ans(1), ans(2, "wheat", "correct", "")]}, headers=H)
check("store two answers", r.status_code == 200 and r.json() == {"ok": True, "stored": 2, "duplicates": 0})
r = c.post("/api/food/review", json={"answers": [ans(1), ans(3, "ragi", "unsure", "")]}, headers=H)
check("idempotent on (user, client_id)", r.json() == {"ok": True, "stored": 1, "duplicates": 1})
r = c.post("/api/food/review", json={"answers": [ans(1)]}, headers=H2)
check("same client_id from another user is its own row", r.json()["stored"] == 1)
check("empty batch ok", c.post("/api/food/review", json={"answers": []}, headers=H).json()["stored"] == 0)
bad = {
    "bad verdict": ans(9, verdict="maybe"), "bad field": ans(9, field="x"), "bad item": ans(9, item="Rice!"),
    "short client id": ans(9, cid="abc"), "html": ans(9, note="<b>x</b>"), "html suggestion": ans(9, sug="a>b"),
}
for name, a in bad.items():
    r = c.post("/api/food/review", json={"answers": [a]}, headers=H)
    check("rejected: " + name, r.status_code == 400 and r.json()["error"] == "bad_request")
r = c.post("/api/food/review", json={"answers": [ans(i) for i in range(FRV.MAX_ANSWERS + 1)]}, headers=H)
check("too many answers -> 413", r.status_code == 413)
r = c.post("/api/food/review", json={"answers": [ans(10, "barley", sug="క" * 500, note="n" * 900)]}, headers=H)
row = sqlite3.connect(TMP / "t.db").execute("SELECT suggestion, note FROM food_review WHERE client_id=?",
                                            ("cid-00000010",)).fetchone()
check("long text is cut to the limits, Telugu kept", r.status_code == 200 and len(row[0]) == FRV.MAX_SUGGESTION
      and len(row[1]) == FRV.MAX_NOTE and row[0].startswith("క"))
r = c.post("/api/food/review", json={"answers": [ans(11, "barley", verdict="correct", sug="should drop")]}, headers=H)
row = sqlite3.connect(TMP / "t.db").execute("SELECT suggestion FROM food_review WHERE client_id='cid-00000011'").fetchone()
check("only 'wrong' keeps a suggestion", row[0] == "")
check("malformed body -> 4xx", c.post("/api/food/review", json={"nope": 1}, headers=H).status_code in (400, 422))

# ------------------------------------------------------------------ admin aggregate
check("admin needs the token", c.get("/admin/food/review").status_code in (401, 403))
check("admin refuses a LAN client", TestClient(main.app, client=("192.168.1.50", 5)).get(
    "/admin/food/review", headers=ADM).status_code == 403)
j = c.get("/admin/food/review", headers=ADM).json()
rice = next(i for i in j["items"] if i["item_id"] == "rice")
check("aggregate: 2 users both said wrong with the same suggestion", rice["counts"]["wrong"] == 2 and
      rice["suggestions"] == [{"text": "బియ్యము", "count": 2, "users": 2}])
check("aggregate shape", {"answers", "users", "items"} <= set(j) and j["users"] == 2 and
      set(rice) >= {"item_id", "field", "counts", "suggestions", "notes", "latest"})
# a user's later answer replaces the earlier one in the counts
c.post("/api/food/review", json={"answers": [ans(20, "rice", "correct", "", at="2026-11-03T10:00:00Z")]}, headers=H)
rice = next(i for i in c.get("/admin/food/review?item_id=rice", headers=ADM).json()["items"])
check("latest answer per user wins", rice["counts"] == {"correct": 1, "wrong": 1, "unsure": 0} and
      rice["latest"]["verdict"] == "correct")
check("filters", all(i["item_id"] == "rice" for i in c.get("/admin/food/review?item_id=rice", headers=ADM).json()["items"])
      and c.get("/admin/food/review?field=bogus", headers=ADM).status_code == 400)

# ------------------------------------------------------------------ logbook: no ids/tokens/answer text
logs = c.get("/admin/logs?n=500", headers=ADM).text
check("logbook has the route, no token / client id / answer text",
      "/api/food/review" in logs and r1["token"] not in logs and "cid-0000" not in logs and "బియ్యము" not in logs)
ev = [e for e in c.get("/admin/logs?n=500&cat=food", headers=ADM).json()["events"] if "food/review" in json.dumps(e)]
check("food/review requests are in category 'food'", len(ev) > 0)

# ------------------------------------------------------------------ build_food_asset
src = TMP / "src"
src.mkdir()
ings = [
    {"id": "rice", "name_en": "Rice", "name_te_draft": "బియ్యం", "te_transliteration": "biyyam", "aliases": ["vari"],
     "group": "cereals & millets", "native_or_introduced": "native to India (x)", "availability": "year-round",
     "scientific_name": "Oryza sativa", "ifct_code": "A015", "ifct_name": "Rice", "ifct_match": "close",
     "ifct_url": "https://example.org/x", "confidence": "verified-by-source", "notes": "fine", "sources": [{"a": 1}]},
    {"id": "rajma", "name_en": "Rajma", "name_te_draft": "రాజ్మా", "te_transliteration": "rajma", "aliases": [],
     "group": "pulses/dals (pappu)", "native_or_introduced": "introduced (Americas)", "availability": "year-round",
     "scientific_name": "P. vulgaris", "ifct_code": "B019", "ifct_name": "Rajmah", "ifct_match": "close",
     "ifct_url": "u", "confidence": "verified-by-source", "notes": "Telugu name uncertain - owner review."},
    {"id": "mackerel", "name_en": "Mackerel", "name_te_draft": "", "te_transliteration": "", "aliases": [],
     "group": "meat/fish/poultry", "native_or_introduced": "unsure", "availability": "year-round",
     "scientific_name": "R. kanagurta", "ifct_code": "P034", "ifct_name": "Mackerel", "ifct_match": "exact",
     "ifct_url": "u", "confidence": "verified-by-source", "notes": ""},
    {"id": "salt", "name_en": "Salt", "name_te_draft": "ఉప్పు", "te_transliteration": "uppu", "aliases": [],
     "group": "spices & condiments", "native_or_introduced": "mineral", "availability": "year-round",
     "scientific_name": None, "ifct_code": None, "ifct_name": None, "ifct_match": "none", "ifct_url": None,
     "confidence": "draft", "notes": "No IFCT 2017 row."},
]
dishes = [{"id": "pappu", "name_en": "Pappu", "name_te": "పప్పు", "te_transliteration": "pappu", "status": "x",
           "description": None, "key_ingredient_ids": []}]
(src / "ingredients_natural.json").write_bytes(json.dumps(ings, ensure_ascii=False, indent=1).encode("utf-8"))
(src / "dishes_to_define.json").write_bytes(json.dumps(dishes, ensure_ascii=False, indent=1).encode("utf-8"))
out = TMP / "assets"
rep = BA.build(src, out, "2026-11-02")
a1 = (out / "ingredients.json").read_bytes()
doc = json.loads(a1.decode("utf-8"))
check("asset: counts and flags", rep["ingredients"] == 4 and rep["dishes"] == 1 and rep["uncertain"] == 2 and
      [i["uncertain"] for i in doc["items"]] == [False, True, True, False])
check("asset: no BOM, valid, version/generated/count, origin derived, no sources/notes",
      not a1.startswith(b"\xef\xbb\xbf") and doc["version"] == 1 and doc["generated"] == "2026-11-02" and
      doc["count"] == 4 and [i["origin"] for i in doc["items"]] == ["native", "introduced", "unsure", "na"] and
      "sources" not in doc["items"][0] and "notes" not in doc["items"][0])
BA.build(src, out, "2026-11-02")
check("asset: rebuild is byte-identical (stable)", (out / "ingredients.json").read_bytes() == a1)
dd = json.loads((out / "dishes_to_define.json").read_text(encoding="utf-8"))
check("dishes asset", dd["count"] == 1 and dd["items"][0]["name_te"] == "పప్పు")
real = ROOT / "app" / "assets" / "food" / "ingredients.json"
if real.exists():
    rd = json.loads(real.read_text(encoding="utf-8"))
    check("shipped asset: 184 items, unique ids, valid", rd["count"] == 184 == len(rd["items"]) and
          len({i["id"] for i in rd["items"]}) == 184)

# ------------------------------------------------------------------ apply logic (pure)


def entry(item, counts, sugs=(), notes=(), field="name_te"):
    return {"item_id": item, "field": field,
            "counts": {"correct": counts[0], "wrong": counts[1], "unsure": counts[2]},
            "suggestions": [{"text": t, "count": n, "users": n} for t, n in sugs],
            "notes": [{"text": t, "count": 1} for t in notes], "latest": {}}


rev = {"answers": 9, "users": 1, "items": [
    entry("rice", (0, 1, 0), [("బియ్యము | biyyamu", 1)], ["also called vari annam, paddy rice"]),
    entry("rajma", (1, 0, 0)),
    entry("mackerel", (0, 1, 0)),                                    # wrong, no suggestion -> conflict
    entry("salt", (1, 1, 0), [("ఉప్పూ", 1)]),                         # correct vs wrong -> conflict
    entry("ghost", (1, 0, 0)),                                       # unknown id
    entry("rice", (0, 1, 0), field="fact", notes=["origin doubt"]),
]}
pl = AP.plan(ings, rev)
dec = {d["id"]: d for d in pl["decisions"]}
check("rename: one wrong + suggestion from the single owner is enough",
      dec["rice"]["action"] == "rename" and dec["rice"]["set"]["name_te_draft"] == "బియ్యము" and
      dec["rice"]["set"]["te_transliteration"] == "biyyamu" and dec["rice"]["set"]["confidence"] == "verified-by-owner")
check("aliases from 'also called' note (split, deduped)", dec["rice"]["alias_add"] == ["vari annam", "paddy rice"])
check("correct -> verified-by-owner only", dec["rajma"]["action"] == "verify" and dec["rajma"]["set"] ==
      {"confidence": "verified-by-owner"})
check("wrong without suggestion is a conflict", dec["mackerel"]["conflict"] and dec["mackerel"]["action"] == "none")
check("correct vs wrong is a conflict", dec["salt"]["conflict"] and dec["salt"]["action"] == "none")
check("unknown ids and fact doubts are listed, not applied", pl["unknown"] == ["ghost"] and len(pl["facts"]) == 1)
tie = AP.decide(ings[0], entry("rice", (0, 2, 0), [("అ", 1), ("ఆ", 1)]))
lead = AP.decide(ings[0], entry("rice", (0, 3, 0), [("అ", 2), ("ఆ", 1)]))
check("tied suggestions conflict; a clear leader wins", tie["conflict"] and lead["action"] == "rename" and
      lead["set"]["name_te_draft"] == "అ")
new = AP.apply_plan(ings, pl)
check("apply_plan touches only the four fields and does not mutate the input", ings[0]["name_te_draft"] == "బియ్యం" and
      new[0]["name_te_draft"] == "బియ్యము" and new[0]["aliases"] == ["vari", "vari annam", "paddy rice"] and
      new[0]["notes"] == ings[0]["notes"] and new[1]["confidence"] == "verified-by-owner" and
      new[2] == ings[2] and new[3] == ings[3])
txt = AP.render_changes(pl, False)
check("changes report lists changes, conflicts, facts, unknowns", all(s in txt for s in (
    "dry run", "## Changes", "బియ్యము", "## Conflicts", "mackerel", "## Fact doubts", "ghost")))

# CLI wiring: dry run writes only review_changes.md; --apply rewrites json + asset + names md
docs = TMP / "docs"
docs.mkdir()
for f in ("ingredients_natural.json", "dishes_to_define.json"):
    (docs / f).write_bytes((src / f).read_bytes())
(docs / "FOOD_NAMES_REVIEW.md").write_text("# Food names review\nheader line\n\n## cereals & millets\n- old\n\n"
                                           "## Sources used\n\n- a source\n", encoding="utf-8")
(TMP / "export.json").write_text(json.dumps(rev, ensure_ascii=False), encoding="utf-8")
before = (docs / "ingredients_natural.json").read_bytes()
assets2 = TMP / "assets2"
rc = AP.main(["--from", str(TMP / "export.json"), "--docs", str(docs), "--asset-dir", str(assets2)])
check("dry run: report written, data untouched, no asset", rc == 0 and (docs / "review_changes.md").exists() and
      (docs / "ingredients_natural.json").read_bytes() == before and not assets2.exists())
rc = AP.main(["--from", str(TMP / "export.json"), "--docs", str(docs), "--asset-dir", str(assets2), "--apply"])
after = json.loads((docs / "ingredients_natural.json").read_text(encoding="utf-8"))
md = (docs / "FOOD_NAMES_REVIEW.md").read_text(encoding="utf-8")
ad = json.loads((assets2 / "ingredients.json").read_text(encoding="utf-8"))
check("--apply: json updated, asset regenerated, names md regenerated",
      rc == 0 and after[0]["name_te_draft"] == "బియ్యము" and ad["items"][0]["name_te_draft"] == "బియ్యము" and
      "- Rice / బియ్యము / biyyamu /" in md and "## Sources used" in md and "header line" in md and
      "[VERIFIED BY OWNER]" in md and "- old" not in md)

# ------------------------------------------------------------------ live server on 8027 + CLI
smoke = Path(tempfile.mkdtemp(prefix="gbr_s_"))
env = dict(os.environ, GYMBUDDY_DATA=str(smoke), GYMBUDDY_DB=str(smoke / "s.db"), GYMBUDDY_PORT="8027")
py = SERVER / ".venv" / "Scripts" / "python.exe"
py = str(py if py.is_file() else sys.executable)
with open(smoke / "server.log", "wb") as lf:
    proc = subprocess.Popen([py, "-m", "uvicorn", "main:app", "--host", "127.0.0.1", "--port", "8027"],
                            cwd=str(SERVER), env=env, stdout=lf, stderr=lf)
    try:
        base = "http://127.0.0.1:8027"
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
        body = json.dumps({"answers": [ans(1, "rice", "wrong", "బియ్యము", "also called vari"),
                                       ans(2, "wheat", "correct", "")]}, ensure_ascii=False).encode("utf-8")
        s1, b1 = call("POST", "/api/food/review", body, th)
        s2, b2 = call("POST", "/api/food/review", body, th)
        check("live: store, then duplicates", s1 == 200 and json.loads(b1) == {"ok": True, "stored": 2, "duplicates": 0}
              and json.loads(b2) == {"ok": True, "stored": 0, "duplicates": 2})
        tok = (smoke / "admin_token").read_text().strip()
        s3, b3 = call("GET", "/admin/food/review", None, {"X-Admin-Token": tok})
        j3 = json.loads(b3)
        check("live: admin aggregate", s3 == 200 and j3["answers"] == 2 and
              next(i for i in j3["items"] if i["item_id"] == "rice")["suggestions"][0]["text"] == "బియ్యము")
        cli_env = dict(env, PYTHONIOENCODING="utf-8")
        exp = smoke / "exp.json"
        p = subprocess.run([py, str(SERVER / "gymbuddy_cli.py"), "review", "--export", str(exp)], env=cli_env,
                           capture_output=True, text=True, encoding="utf-8")
        check("CLI: review --export writes the aggregate", p.returncode == 0 and
              json.loads(exp.read_text(encoding="utf-8"))["answers"] == 2)
        p = subprocess.run([py, str(SERVER / "gymbuddy_cli.py"), "review", "--item", "rice"], env=cli_env,
                           capture_output=True, text=True, encoding="utf-8")
        check("CLI: review --item prints the row", p.returncode == 0 and "rice" in p.stdout and "wrong 1" in p.stdout
              and "wheat" not in p.stdout)
        # the apply tool can read the live server
        ap = subprocess.run([py, str(ROOT / "scripts" / "apply_food_review.py"), "--docs", str(docs), "--asset-dir",
                             str(TMP / "assets3"), "--port", "8027", "--data-dir", str(smoke)], env=cli_env,
                            capture_output=True, text=True, encoding="utf-8")
        check("apply tool: dry run reads the live admin API", ap.returncode == 0 and "Dry run" in ap.stdout)
        s, lg = call("GET", "/admin/logs?n=500", None, {"X-Admin-Token": tok})
        check("live: logbook has no answer text, token or client id", s == 200 and json.loads(b)["token"] not in
              lg.decode("utf-8") and b"cid-0000" not in lg and "బియ్యము".encode("utf-8") not in lg and
              "బియ్యము" not in lg.decode("utf-8", "ignore"))
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=10)
        except Exception:
            proc.kill()

print("\n%d failed" % len(fails) if fails else "\nALL PASSED")
sys.exit(1 if fails else 0)
