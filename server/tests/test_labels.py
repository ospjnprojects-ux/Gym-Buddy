"""ADDENDUM F1.2 tests: server label reading + clean product photos (labels.py, label_parse.py, label_worker.py),
the /admin/labels + /control/labels API, CLI `gymbuddy labels`, MCP label_status and the barcode-spelling fix.

Unit tests use a FAKE worker (a small script written to the temp dir, run as a real subprocess with this Python), so no
OCR model is loaded. Temp data only (GYMBUDDY_DATA / GYMBUDDY_DB); the one real server started here listens on spare
port 8044 and is stopped by its own process handle. Never port 8000, never server/data.
Optional slow test with the REAL worker on tools/label_bench/photos: set GYMBUDDY_REAL_OCR=1.
Run: server\\.venv\\Scripts\\python.exe server\\tests\\test_labels.py"""
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
from pathlib import Path

TMP = Path(tempfile.mkdtemp(prefix="gblab_"))
os.environ["GYMBUDDY_DATA"] = str(TMP)
os.environ["GYMBUDDY_DB"] = str(TMP / "t.db")
os.environ["GYMBUDDY_PORT"] = "8043"          # nothing listens there: the CLI's offline fallback is exercised
SERVER = Path(__file__).resolve().parent.parent
REPO = SERVER.parent
sys.path.insert(0, str(SERVER))
# the label engine of this test run = this Python + the fake worker; the runner thread never starts by itself
(TMP / "settings.json").write_text(json.dumps({"labels": {"python": sys.executable, "start_delay_s": 3600}}),
                                   encoding="utf-8")

from fastapi.testclient import TestClient  # noqa: E402
import main  # noqa: E402
import labels as L  # noqa: E402
import label_parse as LP  # noqa: E402
import mcp_tools as T  # noqa: E402

fails = []
n_checks = 0


def check(name, cond):
    global n_checks
    n_checks += 1
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)


def wait_until(fn, timeout=20.0):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if fn():
            return True
        time.sleep(0.02)
    return False


FAKE = TMP / "fake_label_worker.py"
FAKE.write_text(r'''
import json, os, sys, time
job = json.load(open(sys.argv[1], encoding="utf-8"))
mode = os.environ.get("FAKE_LABEL_MODE", "ok")
res_path = job["result_path"]
def out(d):
    tmp = res_path + ".part"
    with open(tmp, "w", encoding="utf-8") as fh:
        fh.write(json.dumps(d))
    os.replace(tmp, res_path)
rec = os.environ.get("FAKE_LABEL_RECORD")
if rec:
    with open(rec, "a", encoding="utf-8") as fh:
        fh.write(json.dumps({"kind": job["kind"], "photos": job.get("photos"), "photo": job.get("photo"),
                             "isolated": sys.flags.isolated, "threads": job.get("threads")}) + "\n")
if mode == "crash":
    sys.exit(3)
if mode == "fail":
    out({"ok": False, "reason": "fake failure: model missing"}); sys.exit(2)
if mode == "garbage":
    open(res_path, "w").write("{not json"); sys.exit(0)
if mode == "hang":
    time.sleep(120); sys.exit(0)
if job["kind"] == "ocr":
    A = ["NUTRITION INFORMATION per 100 ml", "Energy (kcal) 40.8", "Protein (g) 0.0", "Carbohydrate (g) 10.2",
         "Total Sugars (g) 10", "Added Sugars (g) 9.8", "Total Fat (g) 0.0", "Sodium (mg) 2.34",
         "Serving size: 330 ml",
         "INGREDIENTS: Carbonated water, Sugar, Barley malt, Acidity regulator (INS 330), Preservative (INS 211)",
         "Allergen information: Contains barley", "8906144|5704807"]
    B = ["Energy (kcal) 40.8", "Protein (g) 0.0", "Carbohydrate (g) 102", "Total Sugars (g) 10",
         "Sodium (mg) 3.34", "INGREDIENTS: Carbonated water, Sugar"]
    def items(lines):
        return [{"box": [[10, 40 * i], [400, 40 * i], [400, 40 * i + 30], [10, 40 * i + 30]], "text": t,
                 "score": 0.95} for i, t in enumerate(lines)]
    photos = {r: {"items": items(A if r == "nutrition" else B), "seconds": 0.1, "size": [800, 600]}
              for r in job["photos"]}
    out({"ok": True, "engine": {"name": "fake-ocr", "version": "0.0", "model": "fake small", "runtime": "none",
                                "preprocessing": "none (raw photo)"}, "load_s": 0.0, "photos": photos, "peak_mb": 1})
else:
    W = b"RIFF\x24\x00\x00\x00WEBPVP8 " + b"\x00" * 40
    for n in ("cutout.webp", "clean.webp"):
        with open(os.path.join(job["out_dir"], n), "wb") as fh:
            fh.write(b"not an image at all" if mode == "badwebp" else W)
    out({"ok": True, "engine": {"name": "fake-rembg", "version": "0.0", "model": "u2net", "composite": "x"},
         "load_s": 0.0, "seconds": 0.1, "files": ["cutout.webp", "clean.webp"], "peak_mb": 1})
''', encoding="utf-8")

JPG = b"\xff\xd8\xff\xe0" + b"\x00" * 100
MIS = "034340570480"       # the F1.0 case: stored as a UPC-A, the label prints EAN-13 8906144570480
BC2 = "8906144570510"
NOPH = "8904089996464"


def make_product(data: Path, bc: str, roles=("nutrition", "ingredients", "product")):
    d = data / "products" / bc
    d.mkdir(parents=True, exist_ok=True)
    for r in roles:
        (d / f"{r}.jpg").write_bytes(JPG + r.encode())
    return d


def sha(p: Path) -> str:
    return hashlib.sha256(p.read_bytes()).hexdigest()


class Svc(L.LabelService):
    """The real service with config overrides (e.g. a 1 s timeout) for tests."""
    over: dict = {}

    def config(self):
        c = super().config()
        # the engine of every test run is THIS Python + the fake worker, never the optional label venv
        # (tools/label_bench/.venv exists on a developer machine but not on a fresh clone or CI)
        c["python"] = sys.executable
        c.update(self.over)
        return c


def new_svc(data: Path, ram=99999, busy=False, stored=None, clock=None, over=None) -> Svc:
    s = Svc(data_dir=data, free_ram_fn=(ram if callable(ram) else (lambda: ram)), busy_fn=lambda: busy,
            stored_fn=stored or (lambda bc: None), clock=clock or time.time, worker_script=FAKE)
    s.over = dict(over or {})
    return s


def mode(m):
    os.environ["FAKE_LABEL_MODE"] = m


# ===================================================================== label_parse units
print("== label_parse: GS1 barcodes")
check("GS1 check digit: UPC-A 034340570480 and EAN-13 8906144570480 are both VALID (a mis-scan, not a bad digit)",
      LP.gs1_ok(MIS) and LP.gs1_ok("8906144570480"))
check("GS1 check digit: wrong digit / EAN-8 / bad input", not LP.gs1_ok("8906144570481") and LP.gs1_ok("12345670")
      and not LP.gs1_ok("99999999") and not LP.gs1_ok("abc") and not LP.gs1_ok(None) and LP.gs1_ok("4006381333931"))
check("UPC-A <-> EAN-13 (leading 0) equivalence, only when valid",
      LP.gs1_equivalent("012345678905") == "0012345678905" and LP.gs1_equivalent("0012345678905") == "012345678905"
      and LP.gs1_equivalent("012345678901") is None and LP.gs1_equivalent("8906144570480") is None)
check("printed barcode found in an OCR box with a stray digit ('8906144|5704807')",
      LP.printed_barcodes(["8906144|5704807"]) == ["8906144570480"])
check("licence / phone numbers inside text are not taken for a barcode",
      LP.printed_barcodes(["fssat Lic. No.10014047000258", "Phone No.:040-2339 1221/2,040-42129999"]) == [])
bcx = LP.barcode_check(MIS, ["8906144570480"])
check("barcode_check flags the F1.0 mis-scan (and renames nothing)", bcx["mismatch"] and bcx["matches_label"] is False
      and "8906144570480" in bcx["note"] and "nothing was renamed" in bcx["note"])
check("barcode_check: matching label / no printed number / bad check digit",
      not LP.barcode_check("8906144570480", ["8906144570480"])["mismatch"]
      and LP.barcode_check("0012345678905", ["012345678905"])["matches_label"]
      and LP.barcode_check(BC2, [])["matches_label"] is None
      and "check digit" in LP.barcode_check("99999999", [])["note"])

print("== label_parse: merge rule (F1.0) and self-checks")
ok_p = {"nutrition": {"energy_kcal": 40.8, "protein_g": 0.0, "carbohydrate_g": 10.2, "fat_g": 0.0}}
ok_p["checks"] = LP.self_checks(ok_p["nutrition"])
bad_p = {"nutrition": {"energy_kcal": 40.8, "protein_g": 0.0, "carbohydrate_g": 102.0, "fat_g": 0.0, "sodium_mg": 5.0}}
bad_p["checks"] = LP.self_checks(bad_p["nutrition"])
check("self-checks: energy vs 4P+4C+9F passes / fails", LP.checks_pass(ok_p["checks"]) and not LP.checks_pass(bad_p["checks"]))
mg = LP.merge({"nutrition": ok_p, "ingredients": bad_p})
check("merge: agree -> kept; disagree -> the photo whose checks pass; only one has it -> taken",
      mg["nutrition"]["energy_kcal"] == 40.8 and mg["nutrition"]["carbohydrate_g"] == 10.2
      and mg["nutrition"]["sodium_mg"] == 5.0 and mg["conflicts"] == [] and LP.checks_pass(mg["checks"]))
p1 = {"nutrition": {"protein_g": 5.4}, "checks": []}
p2 = {"nutrition": {"protein_g": 1.4}, "checks": []}
mg2 = LP.merge({"nutrition": p1, "ingredients": p2})
check("merge: both pass and disagree -> left EMPTY and listed as a conflict (never guessed)",
      "protein_g" not in mg2["nutrition"] and mg2["conflicts"][0]["field"] == "protein_g")
check("merge of a single photo = that photo", LP.merge({"nutrition": ok_p})["nutrition"] == ok_p["nutrition"])
check("self-checks: sugars<=carb, added<=total, saturated<=fat, ranges",
      [c["ok"] for c in LP.self_checks({"total_sugars_g": 12, "carbohydrate_g": 10, "added_sugars_g": 13,
                                        "saturated_fat_g": 3, "fat_g": 2, "sodium_mg": 50000})][1:]
      == [False, False, False, False])
check("repair: a lost decimal point in energy is fixed AND noted", LP.repair(
    {"energy_kcal": 408, "protein_g": 0, "carbohydrate_g": 10.2, "fat_g": 0}) == ["energy 408 -> 40.8 (decimal point lost)"])
cmpv = LP.compare({"kcal": 40.8, "carbs": 11.0, "salt": 0.00585, "protein": None, "fat": 1.0},
                  {"energy_kcal": 40.8, "carbohydrate_g": 10.2, "sodium_mg": 2.34, "protein_g": 0.0})
check("compare: agree / differ / only_server / only_stored; salt compared through sodium (x2.5/1000)",
      cmpv["kcal"]["verdict"] == "agree" and cmpv["carbs"]["verdict"] == "differ"
      and cmpv["salt"]["verdict"] == "agree" and cmpv["protein"]["verdict"] == "only_server"
      and cmpv["fat"]["verdict"] == "only_stored" and "sugars" not in cmpv)
check("worker output is cleaned defensively (bad boxes dropped, long text cut)",
      len(LP.clean_items([{"box": [[0, 0]] * 4, "text": "x" * 900}, {"box": "bad", "text": 1}, 7, None])) == 1
      and len(LP.clean_items([{"box": [[0, 0]] * 4, "text": "x" * 900}])[0]["text"]) == 500
      and LP.parse("garbage")["nutrition"] == {})
RAW = REPO / "tools" / "label_bench" / "raw"
TRUTH = REPO / "tools" / "label_bench" / "truth.json"
if (RAW / f"rapid_v6s__raw__{MIS}_nutrition.json").is_file() and TRUTH.is_file():
    truth = json.loads(TRUTH.read_text(encoding="utf-8"))["products"]
    good = tot = 0
    flagged = False
    for bc, tr in truth.items():
        per = {r: LP.parse(json.loads((RAW / f"rapid_v6s__raw__{bc}_{r}.json").read_text(encoding="utf-8"))["items"])
               for r in ("nutrition", "ingredients")}
        m_ = LP.merge(per)
        good += sum(1 for f, v in tr["nutrition"].items() if m_["nutrition"].get(f) is not None
                    and abs(m_["nutrition"][f] - v) < 1e-6)
        tot += len(tr["nutrition"])
        if bc == MIS:
            flagged = LP.barcode_check(bc, m_["printed_barcodes"])["mismatch"]
    check(f"recorded F1.0 OCR (PP-OCRv6 small, raw): merged parse {good}/{tot} = the benchmark's 26/27", good == 26 and tot == 27)
    check("recorded F1.0 OCR: the mis-scanned barcode of 034340570480 is flagged from the label", flagged)
else:
    print("SKIP recorded F1.0 OCR regression (tools/label_bench/raw not present)")

# ===================================================================== queue
print("== queue: enqueue, validation, persistence")
D1 = TMP / "unit1"
make_product(D1, MIS)
make_product(D1, BC2, roles=("nutrition",))
make_product(D1, NOPH, roles=())
(D1 / "products" / "not-a-barcode").mkdir(parents=True)
s1 = new_svc(D1)
r = s1.enqueue("read", barcode=MIS)
check("enqueue one barcode", r == {"queued": [MIS], "already_queued": [], "skipped": []})
check("the same job twice is not queued twice", s1.enqueue("read", barcode=MIS)["already_queued"] == [MIS])
r = s1.enqueue("read", all_products=True)
check("--all: only products with label photos, valid folders only", r["queued"] == [BC2] and r["already_queued"] == [MIS])
check("cut-out --all: only products with a product photo", s1.enqueue("cutout", all_products=True)["queued"] == [MIS])
bad = []
for args, exc in ((("read",), {"barcode": "12ab"}), (("read",), {}), (("read",), {"barcode": MIS, "all_products": True}),
                  (("scan",), {"barcode": MIS})):
    try:
        s1.enqueue(*args, **exc)
        bad.append(args)
    except ValueError:
        pass
check("bad requests refused (bad barcode, neither/both of barcode and all, unknown kind)", bad == [])
try:
    s1.enqueue("read", barcode=NOPH)
    nophoto = False
except LookupError as e:
    nophoto = "no label photo" in str(e)
check("a product without label photos -> LookupError (404)", nophoto)
qf = json.loads((D1 / "labels_queue.json").read_text(encoding="utf-8"))
check("queue persisted to data/labels_queue.json", [j["barcode"] for j in qf["jobs"]] == [MIS, BC2, MIS]
      and all(j["state"] == "queued" for j in qf["jobs"]))

print("== RAM gate + back-off + busy")
D2 = TMP / "unit2"
make_product(D2, MIS)
clk = [1_000_000.0]
ram = [1000]
s2 = new_svc(D2, ram=lambda: ram[0], clock=lambda: clk[0])
s2.enqueue("read", barcode=MIS)
s2.enqueue("cutout", barcode=MIS)
r = s2.run_once()
j0 = r[1]
check("free RAM 1000 MB < 1500 -> the read job waits (deferred, not failed)", r[0] == "deferred_ram"
      and j0["ram_waits"] == 1 and j0["not_before"] == clk[0] + 30 and "1000 MB free" in j0["note"])
qw = json.loads((D2 / "labels_queue.json").read_text())["jobs"]
check("cut-out needs 1200 MB: also waits at 1000 MB", qw[1]["kind"] == "cutout" and qw[1]["ram_waits"] == 1
      and qw[1]["state"] == "queued")
check("nothing ready before the back-off ends", s2.run_once() is None)
clk[0] += 31
r = s2.run_once()
check("back-off doubles (30 s -> 60 s)", r[0] == "deferred_ram" and r[1]["not_before"] == clk[0] + 60)
for _ in range(12):
    clk[0] += 10_000
    r = s2.run_once()
    if r and r[1]["kind"] == "read":
        last = r
check("back-off is capped at 15 minutes", last[1]["not_before"] - clk[0] == 900)
st = s2.status()
check("status shows the waiting job with its reason and next try", st["queue"][0]["waiting_until"]
      and "waiting for free memory" in st["queue"][0]["note"] and st["counts"]["queued"] == 2)
ram[0] = 1300
clk[0] += 10_000
mode("ok")
r = s2.run_once()
check("1300 MB free: the cut-out (1200) runs while the read (1500) keeps waiting",
      r[0] == "done" and r[1]["kind"] == "cutout")
s3 = new_svc(D2, busy=True, clock=lambda: clk[0])
clk[0] += 10_000
r = s3.run_once()
check("phones syncing -> the job waits (only when idle)", r[0] == "deferred_busy" and "syncing" in r[1]["note"])
s4 = new_svc(D2, ram=lambda: None, clock=lambda: clk[0])
clk[0] += 10_000
check("unknown free RAM does not block forever", s4.run_once()[0] == "done")

# ===================================================================== success paths
print("== read job with the fake worker: label.json, merge, barcode check, originals untouched")
D3 = TMP / "unit3"
pd = make_product(D3, MIS)
before = {p.name: sha(p) for p in pd.iterdir()}
rec = TMP / "record.jsonl"
os.environ["FAKE_LABEL_RECORD"] = str(rec)
s5 = new_svc(D3)
s5.enqueue("read", barcode=MIS)
mode("ok")
r = s5.run_once()
lab = json.loads((pd / "label.json").read_text(encoding="utf-8"))
check("job done, label.json state ready", r[0] == "done" and lab["state"] == "ready" and lab["reason"] is None)
check("per-photo results for both label photos", set(lab["photos"]) == {"nutrition", "ingredients"}
      and lab["photos"]["ingredients"]["nutrition"]["carbohydrate_g"] == 102.0)
check("merged per F1.0: carbohydrate from the photo whose checks pass (10.2, not 102)",
      lab["merged"]["nutrition"]["carbohydrate_g"] == 10.2 and lab["merged"]["nutrition"]["sodium_mg"] == 2.34
      and lab["merged"]["conflicts"] == [] and LP.checks_pass(lab["merged"]["checks"]))
check("ingredients, additives, allergens, serving", len(lab["merged"]["ingredients"]) == 5
      and lab["merged"]["additives"] == ["INS 211", "INS 330"] and lab["merged"]["allergens"] == ["barley"]
      and lab["merged"]["serving"].get("serving_size") == 330.0)
check("engine name/version, parser, timings recorded", lab["engine"]["name"] == "fake-ocr" and lab["engine"]["version"] == "0.0"
      and lab["parser"] == LP.PARSER_VERSION and "total_s" in lab["timings"] and lab["timings"]["photos"]["nutrition"] == 0.1)
check("barcode check: the label's EAN-13 differs from the stored UPC-A -> flagged, folder NOT renamed",
      lab["barcode_check"]["mismatch"] and pd.is_dir() and not (D3 / "products" / "8906144570480").exists())
check("no stored values -> the server reading is the primary result", lab["result"] == "primary"
      and "server_read" not in lab)
check("original photos byte-identical after the job", {p.name: sha(p) for p in pd.iterdir() if p.name != "label.json"} == before)
rj = [json.loads(x) for x in rec.read_text(encoding="utf-8").splitlines()]
check("worker ran isolated (-I), with both label photos and the thread cap", rj[-1]["isolated"] == 1
      and set(rj[-1]["photos"]) == {"nutrition", "ingredients"} and rj[-1]["threads"] == 2)
check("work folder cleaned after the job", not any((D3 / "labels_work").iterdir()))
check("the queue keeps the finished job in history", json.loads((D3 / "labels_queue.json").read_text())["history"][-1]["state"] == "done")

print("== second opinion: stored (phone) values are never overwritten")
stored = {"source": "user", "nutrients": {"kcal": 40.8, "carbs": 11.0, "protein": 0.0, "fat": 0.0, "sugars": None,
                                         "fiber": None, "salt": None, "sat_fat": None}}
s6 = new_svc(D3, stored=lambda bc: stored)
s6.enqueue("read", barcode=MIS)
s6.run_once()
lab = json.loads((pd / "label.json").read_text(encoding="utf-8"))
check("result = second_opinion; user_confirmed kept; server_read + comparison saved",
      lab["result"] == "second_opinion" and lab["user_confirmed"]["nutrients"]["carbs"] == 11.0
      and lab["server_read"]["carbohydrate_g"] == 10.2 and lab["comparison"]["carbs"]["verdict"] == "differ"
      and lab["comparison"]["kcal"]["verdict"] == "agree")
s7 = new_svc(D3)
s7.enqueue("read", barcode=MIS)
s7.run_once()
lab = json.loads((pd / "label.json").read_text(encoding="utf-8"))
check("user-confirmed values already in label.json survive a re-read", lab["result"] == "second_opinion"
      and lab["user_confirmed"]["nutrients"]["carbs"] == 11.0)

print("== cut-out job")
s8 = new_svc(D3)
s8.enqueue("cutout", barcode=MIS)
r = s8.run_once()
lab = json.loads((pd / "label.json").read_text(encoding="utf-8"))
check("cutout.webp + clean.webp written next to the originals", r[0] == "done" and L.is_webp((pd / "cutout.webp").read_bytes())
      and L.is_webp((pd / "clean.webp").read_bytes()))
check("label.json cut-out section ready; the read result kept", lab["cutout"]["state"] == "ready"
      and lab["cutout"]["engine"]["model"] == "u2net" and lab["state"] == "ready" and lab["merged"])
check("originals still untouched", all(sha(pd / n) == h for n, h in before.items()))

# ===================================================================== failures
print("== failures never crash the server")
D4 = TMP / "unit4"
pd4 = make_product(D4, BC2)


def run_mode(m, kind="read", over=None, data=D4):
    s = new_svc(data, over=over)
    s.enqueue(kind, barcode=BC2)
    mode(m)
    t0 = time.monotonic()
    res = s.run_once()
    return s, res, time.monotonic() - t0


s, r, _ = run_mode("crash")
lab = json.loads((pd4 / "label.json").read_text(encoding="utf-8"))
check("worker exits without a result -> job failed with a plain reason; label.json failed",
      r[0] == "failed" and lab["state"] == "failed" and "stopped without a result (exit code 3)" in lab["reason"]
      and s.status()["recent"][0]["reason"] == lab["reason"])
check("worker error output kept in data/labels_work/last_failure.txt (not in the log)", (D4 / "labels_work" / "last_failure.txt").exists())
s, r, _ = run_mode("fail")
check("worker reports a failure -> its reason is kept", r[0] == "failed" and
      json.loads((pd4 / "label.json").read_text())["reason"] == "fake failure: model missing")
s, r, _ = run_mode("garbage")
check("unreadable worker result -> failed", r[0] == "failed" and "without a result" in json.loads((pd4 / "label.json").read_text())["reason"])
s, r, dt = run_mode("hang", over={"timeout_s": 1})
check("per-job timeout: a hanging worker is stopped (own child, by handle) and the job fails",
      r[0] == "failed" and "longer than 1 s" in json.loads((pd4 / "label.json").read_text())["reason"] and dt < 15
      and s._proc is None)
s, r, _ = run_mode("ok", over={"python": str(TMP / "no" / "python.exe")})
check("label engine missing -> failed, reason without a host path", r[0] == "failed"
      and "not found" in json.loads((pd4 / "label.json").read_text())["reason"]
      and str(TMP) not in json.loads((pd4 / "label.json").read_text())["reason"])
s, r, _ = run_mode("badwebp", kind="cutout")
lab = json.loads((pd4 / "label.json").read_text(encoding="utf-8"))
check("cut-out output that is not WebP is rejected; nothing written into the product folder",
      r[0] == "failed" and lab["cutout"]["state"] == "failed" and not (pd4 / "cutout.webp").exists()
      and not (pd4 / "clean.webp").exists())
s, r, _ = run_mode("ok")
check("after failures the next job runs normally", r[0] == "done" and json.loads((pd4 / "label.json").read_text())["state"] == "ready")
orig_parse = LP.parse
LP.parse = lambda items: 1 / 0
try:
    s, r, _ = run_mode("ok")
finally:
    LP.parse = orig_parse
check("a bug while processing the result fails the job, not the server", r[0] == "failed"
      and "ZeroDivisionError" in json.loads((pd4 / "label.json").read_text())["reason"])

# ===================================================================== one at a time, stop, restart
print("== one job at a time, stop, restart resume")
D5 = TMP / "unit5"
make_product(D5, MIS)
make_product(D5, BC2)
s9 = new_svc(D5)
s9.enqueue("read", barcode=MIS)
s9.enqueue("read", barcode=BC2)
mode("hang")
out9 = []
th = threading.Thread(target=lambda: out9.append(s9.run_once()))
th.start()
check("worker process started", wait_until(lambda: s9._proc is not None))
check("while a job runs no second job starts (one at a time)", s9.run_once() is None
      and [j["state"] for j in json.loads((D5 / "labels_queue.json").read_text())["jobs"]] == ["running", "queued"])
s9.stop()
th.join(20)
qj = json.loads((D5 / "labels_queue.json").read_text())["jobs"]
check("server stop: the running worker is stopped and its job goes back to the queue",
      out9 and out9[0][0] == "interrupted" and [j["state"] for j in qj] == ["queued", "queued"]
      and "interrupted" in qj[0]["note"])
# simulate a hard kill while running: the file says running, no process exists
qd = json.loads((D5 / "labels_queue.json").read_text())
qd["jobs"][0]["state"] = "running"
(D5 / "labels_queue.json").write_text(json.dumps(qd), encoding="utf-8")
mode("ok")
s10 = new_svc(D5)
r = s10.run_once()
qd = json.loads((D5 / "labels_queue.json").read_text())
check("restart: a job left 'running' is resumed and done; the next one stays queued",
      r[0] == "done" and r[1]["barcode"] == MIS and [j["barcode"] for j in qd["jobs"]] == [BC2]
      and qd["history"][-1]["note"] is not None)
check("restart: the second job also runs", s10.run_once()[0] == "done" and s10.run_once() is None)
s11 = new_svc(D5)
s11.over = {"start_delay_s": 0}
s11.enqueue("cutout", barcode=MIS)
s11.start()
ok_thread = wait_until(lambda: (D5 / "products" / MIS / "clean.webp").exists())
s11.stop()
check("the background runner thread picks up queued work and stops cleanly", ok_thread and not s11.is_running())

# ===================================================================== API
print("== /admin/labels and the products API")
local = TestClient(main.app, client=("127.0.0.1", 5000))
lan = TestClient(main.app, client=("192.168.1.50", 5001))
H = {"X-Admin-Token": (TMP / "admin_token").read_text().strip()}
SVC = L.service()
SVC.worker_script = FAKE
SVC.free_ram_fn = lambda: 99999
reg = local.post("/api/auth/register", json={"username": "bob", "password": "secret1"}).json()
UH = {"Authorization": "Bearer " + reg["token"]}
P1 = "0012345678905"          # EAN-13 with a leading 0 (= UPC-A 012345678905)
r = local.post("/api/products", json={"barcode": P1, "name": "Zero Cola", "nutrients": {"kcal": 40, "carbs": 11.0}},
               headers=UH)
check("phone creates a product", r.status_code == 200 and r.json()["created"])
check("barcode fix: the UPC-A spelling finds the EAN-13 product", local.get("/api/products/012345678905", headers=UH).json()
      .get("barcode") == P1)
r = local.post("/api/products", json={"barcode": "012345678905", "name": "Dup", "brand": "Acme"}, headers=UH).json()
check("barcode fix: the other spelling does not create a duplicate (fills the same product)", r["created"] is False
      and r["fields_added"] == 1 and local.get(f"/api/products/{P1}", headers=UH).json()["brand"] == "Acme")
with main.db() as c:
    check("barcode fix: still one row, nothing renamed", c.execute("SELECT COUNT(*) FROM products WHERE barcode IN (?,?)",
                                                                   (P1, "012345678905")).fetchone()[0] == 1)
check("barcode fix: an invalid check digit is never mapped", local.get("/api/products/012345678901", headers=UH).status_code == 404)
r = local.put("/api/products/012345678905/photo/nutrition", content=JPG, headers=UH)
check("barcode fix: a photo sent under the other spelling lands in the product's folder",
      r.json()["accepted"] and (TMP / "products" / P1 / "nutrition.jpg").is_file()
      and not (TMP / "products" / "012345678905").exists())
st = local.post("/api/products/status", json={"barcodes": ["012345678905"]}, headers=UH).json()
check("barcode fix: status answers with the spelling asked for", st["items"][0]["barcode"] == "012345678905")
check("auto-queue is OFF by default: an upload queues nothing", SVC.status()["counts"]["queued"] == 0)
local.put(f"/api/products/{P1}/photo/ingredients", content=JPG, headers=UH)
local.put(f"/api/products/{P1}/photo/product", content=JPG, headers=UH)

check("admin: no token -> 403; LAN -> 403", local.get("/admin/labels").status_code == 403
      and lan.get("/admin/labels", headers=H).status_code == 403)
a = local.get("/admin/labels", headers=H).json()
check("admin status: engine path, thresholds, counts, products", a["engine"]["python"] == sys.executable
      and a["settings"]["min_free_mb_read"] == 1500 and a["settings"]["min_free_mb_cutout"] == 1200
      and a["products"]["with_label_photos"] == 1 and a["runner"] == "stopped")
check("admin: queue a read", local.post("/admin/labels/read", json={"barcode": P1}, headers=H).json()["queued"] == [P1])
check("admin: bad barcode 400, unknown product 404, empty body 400",
      local.post("/admin/labels/read", json={"barcode": "12x"}, headers=H).status_code == 400
      and local.post("/admin/labels/read", json={"barcode": "12345670"}, headers=H).status_code == 404
      and local.post("/admin/labels/read", headers=H).status_code == 400)
check("admin: --all cut-out", local.post("/admin/labels/cutout", json={"all": True}, headers=H).json()["queued"] == [P1])
import admin  # noqa: E402
check("idle rule: a phone that just synced makes the server 'busy' (jobs wait)", admin.phones_busy()
      and SVC.run_once()[0] == "deferred_busy")
SVC.busy_fn = lambda: False
q_ = SVC._load()          # the busy deferral set a 30 s wait: clear it instead of sleeping
for j_ in q_["jobs"]:
    j_["not_before"] = 0
SVC._save(q_)
mode("ok")
SVC.run_once()
SVC.run_once()
one =local.get(f"/admin/labels/{P1}", headers=H).json()
with main.db() as c:
    row = c.execute("SELECT kcal_100g, carbs_100g, updated_at FROM products WHERE barcode=?", (P1,)).fetchone()
check("admin result: label.json, files, jobs", one["label"]["state"] == "ready" and one["has_cutout"] and one["has_clean"]
      and {j["kind"] for j in one["jobs"]} == {"read", "cutout"})
check("second opinion from the products table: stored values kept in the DB, server reading saved as server_read",
      one["label"]["result"] == "second_opinion" and one["label"]["user_confirmed"]["source"] == "products_table:user"
      and row["kcal_100g"] == 40 and row["carbs_100g"] == 11.0 and one["label"]["comparison"]["carbs"]["verdict"] == "differ")
img = local.get(f"/admin/labels/{P1}/image/clean", headers=H)
check("admin image route serves clean.webp (admin only)", img.status_code == 200 and img.headers["content-type"] == "image/webp"
      and local.get(f"/admin/labels/{P1}/image/other", headers=H).status_code == 404
      and local.get(f"/admin/labels/{P1}/image/clean").status_code == 403)
check("admin: unknown product result -> 404", local.get("/admin/labels/12345670", headers=H).status_code == 404)

print("== /control/labels: WATCH reads, CONTROL queues, audited")
local.post("/admin/operators", headers=H, json={"name": "owner", "password": "correct horse battery"})
TOK = {}
for lv in ("watch", "control"):
    code = local.post("/admin/control/pairing", headers=H).json()["code"]
    TOK[lv] = local.post("/control/pair", json={"code": code, "operator": "owner", "password": "correct horse battery",
                                                "device_name": lv + "-dev", "level": lv}).json()["token"]
B = {k: {"Authorization": "Bearer " + v} for k, v in TOK.items()}
w = local.get("/control/labels", headers=B["watch"])
check("WATCH: status 200 and no host paths", w.status_code == 200 and "python" not in w.json()["engine"]
      and sys.executable not in w.text and str(TMP) not in w.text)
check("WATCH: one product's result", local.get(f"/control/labels/{P1}", headers=B["watch"]).json()["label"]["state"] == "ready")
rw = local.post("/control/labels/read", json={"barcode": P1}, headers=B["watch"])
check("WATCH may not queue a job (403 level_too_low)", rw.status_code == 403 and rw.json()["error"] == "level_too_low")
rc_ = local.post("/control/labels/read", json={"barcode": P1}, headers=B["control"])
check("CONTROL queues a job", rc_.status_code == 200 and rc_.json()["queued"] == [P1]
      and SVC.status()["queue"][-1]["source"] == "control")
check("CONTROL: an over-long barcode is refused by validation (422)", local.post("/control/labels/cutout", json={"barcode": "1" * 20},
                                                             headers=B["control"]).status_code == 422)
check("no token -> 401", local.get("/control/labels").status_code == 401)
ci = local.get(f"/control/labels/{P1}/image/clean", headers=B["watch"])
check("WATCH reads the server-made clean photo over /control (webp, no-store, sandboxed)", ci.status_code == 200
      and ci.headers["content-type"] == "image/webp" and "no-store" in ci.headers["cache-control"]
      and "sandbox" in ci.headers["content-security-policy"] and L.is_webp(ci.content))
check("/control image: unknown kind and no token are refused", local.get(f"/control/labels/{P1}/image/other", headers=B["watch"]).status_code == 404
      and local.get(f"/control/labels/{P1}/image/clean").status_code == 401)
aud = local.get("/admin/control/audit?n=50", headers=H).json()["audit"]
routes = [(x["route"], x["status"]) for x in aud]
check("audit: the queued job and the refusal are logged; successful reads are not",
      ("/control/labels/read", 200) in routes and ("/control/labels/read", 403) in routes
      and not any(rt == "/control/labels" and s_ == 200 for rt, s_ in routes))

print("== auto-queue, admin delete")
(TMP / "settings.json").write_text(json.dumps({"labels": {"python": sys.executable, "start_delay_s": 3600,
                                                          "auto_queue": True}}), encoding="utf-8")
P2 = "4006381333931"
local.post("/api/products", json={"barcode": P2, "name": "Pen"}, headers=UH)
local.put(f"/api/products/{P2}/photo/product", content=JPG, headers=UH)
q = SVC.status()["queue"]
check("auto_queue on: a product photo upload queues a cut-out", any(j["barcode"] == P2 and j["kind"] == "cutout"
                                                                    and j["source"] == "upload" for j in q))
(TMP / "settings.json").write_text(json.dumps({"labels": {"python": sys.executable, "start_delay_s": 3600}}),
                                   encoding="utf-8")
check("admin product delete also removes label.json / cutout / clean and the folder",
      local.delete(f"/admin/products/{P1}", headers=H).status_code == 200 and not (TMP / "products" / P1).exists())

print("== MCP label_status (status only)")
check("MCP: label_status is a READ tool, on by default; tool count 32", "label_status" in T.READ_TOOLS
      and T.default_config()["tools"]["label_status"] and len(T.ALL_TOOLS) == 32 and "label_status" not in T.WRITE_TOOLS)
ms = json.loads(T.run_tool("label_status", T.label_status, {}))
check("MCP: status from files (queue, counts, products)", "queue" in ms and ms["counts"]["queued"] >= 1
      and ms["runner"].startswith("unknown"))
shutil.copytree(D3 / "products" / MIS, TMP / "products" / MIS)
mp = json.loads(T.run_tool("label_status", T.label_status, {"barcode": MIS}))
check("MCP: one product's result, raw OCR lines left out", mp["product"]["label"]["barcode_check"]["mismatch"]
      and all("lines" not in ph for ph in mp["product"]["label"]["photos"].values()))
try:
    T.label_status("12x")
    mcp_bad = False
except T.McpError:
    mcp_bad = True
check("MCP: bad barcode refused", mcp_bad)
src = (SERVER / "gymbuddy_mcp.py").read_text(encoding="utf-8")
check("MCP server registers label_status and no label write tool", "def label_status(" in src
      and "labels/read" not in src and "enqueue" not in src)

# ===================================================================== CLI
print("== CLI: gymbuddy labels")
PY = sys.executable


def cli(*a, env=None):
    p = subprocess.run([PY, str(SERVER / "gymbuddy_cli.py"), "labels", *a], env=env or dict(os.environ),
                       capture_output=True, text=True, timeout=90)
    return p.returncode, p.stdout + p.stderr


rc, out = cli("status")
check("cli offline: status falls back to the files", rc == 0 and "server not running" in out and "Queue:" in out
      and "barcode on the label differs" in out and MIS in out)
rc, out = cli("show", MIS)
check("cli offline: show prints the merged table, checks, ingredients and the barcode warning", rc == 0
      and "State: ready" in out and "carbohydrate_g" in out and "WARNING Barcode" in out and "Additives: INS 211" in out)
rc, out = cli("read", MIS)
check("cli offline: read needs the running server (exit 1, plain message)", rc == 1 and "not running" in out)
rc, out = cli("bogus")
check("cli: usage on a bad subcommand", rc == 1 and "usage: gymbuddy labels" in out)
SMOKE = TMP / "smoke"
make_product(SMOKE, MIS)
(SMOKE / "settings.json").write_text(json.dumps({"labels": {"python": sys.executable, "start_delay_s": 3600}}),
                                     encoding="utf-8")
env = dict(os.environ, GYMBUDDY_DATA=str(SMOKE), GYMBUDDY_DB=str(SMOKE / "s.db"), GYMBUDDY_PORT="8044",
           GYMBUDDY_BACKUP_DELAY="100000")
proc = subprocess.Popen([PY, "-m", "uvicorn", "main:app", "--host", "127.0.0.1", "--port", "8044", "--log-level", "warning"],
                        cwd=str(SERVER), env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    def up():
        try:
            with urllib.request.urlopen("http://127.0.0.1:8044/api/health", timeout=1) as r_:
                return r_.status == 200
        except Exception:
            return False
    check("live server on spare port 8044 started", wait_until(up, 60))
    rc, out = cli("read", MIS, env=env)
    check("cli live: read <barcode> queues a job", rc == 0 and f"Queued 1 label reading job(s): {MIS}" in out)
    rc, out = cli("read", MIS, env=env)
    check("cli live: a second read says already queued", rc == 0 and "Already in the queue" in out)
    rc, out = cli("cutout", "--all", env=env)
    check("cli live: cutout --all", rc == 0 and "Queued 1 cut-out job(s)" in out)
    rc, out = cli("status", env=env)
    check("cli live: status shows the runner, engine path and the queue", rc == 0 and "runner running" in out
          and "engine python" in out and "2 queued" in out)
    rc, out = cli("show", "12345670", env=env)
    check("cli live: show of an unknown product -> exit 1 with the reason", rc == 1 and "404" in out)
finally:
    proc.terminate()   # our own child, by handle
    proc.wait(20)

# ===================================================================== optional real OCR
print("== optional slow test with the REAL worker")
PHOTOS = REPO / "tools" / "label_bench" / "photos"
if os.environ.get("GYMBUDDY_REAL_OCR") != "1":
    print("SKIP real OCR (set GYMBUDDY_REAL_OCR=1 to run the real worker on tools/label_bench/photos)")
elif not (PHOTOS / f"{MIS}_nutrition.jpg").is_file() or not L.DEFAULT_PYTHON.is_file():
    print("SKIP real OCR (benchmark photos or the label venv not present)")
else:
    DR = TMP / "real"
    d = DR / "products" / MIS
    d.mkdir(parents=True)
    for role in ("nutrition", "ingredients", "product"):
        shutil.copy2(PHOTOS / f"{MIS}_{role}.jpg", d / f"{role}.jpg")
    before = {p.name: sha(p) for p in d.iterdir()}
    real = L.LabelService(data_dir=DR)        # default engine path, real worker, real free-RAM gate
    real.enqueue("read", barcode=MIS)
    real.enqueue("cutout", barcode=MIS)
    results = []
    for _ in range(2):
        t0 = time.monotonic()
        results.append((real.run_once(), round(time.monotonic() - t0, 1)))
    print("   real runs:", [(r_[0][0], r_[0][1]["kind"], s_) for r_, s_ in results if r_])
    if any(r_ and r_[0] == "deferred_ram" for r_, _ in results):
        print(f"SKIP real OCR: not enough free RAM right now ({L.free_ram_mb()} MB); nothing failed")
    else:
        lab = json.loads((d / "label.json").read_text(encoding="utf-8"))
        print("   engine:", lab.get("engine"), "timings:", lab.get("timings"), "cutout:", (lab.get("cutout") or {}).get("timings"))
        check("REAL: read done, energy 40.8 kcal and carbohydrate 10.2 g read from the Coolberg label",
              lab["state"] == "ready" and lab["merged"]["nutrition"].get("energy_kcal") == 40.8
              and lab["merged"]["nutrition"].get("carbohydrate_g") == 10.2 and lab["engine"]["model"] == "PP-OCRv6 small")
        check("REAL: the printed EAN differs from the stored barcode -> flagged", lab["barcode_check"]["mismatch"])
        from PIL import Image
        cut = Image.open(d / "cutout.webp")
        clean = Image.open(d / "clean.webp")
        check("REAL: cutout.webp has alpha, clean.webp is 1024x1024", cut.mode == "RGBA" and clean.size == (1024, 1024)
              and lab["cutout"]["state"] == "ready")
        check("REAL: original photos unchanged", all(sha(d / n) == h for n, h in before.items()))
        shutil.copy2(d / "clean.webp", TMP / "real_clean.webp")
        print("   clean photo kept for viewing:", TMP / "real_clean.webp")

print()
print(f"{n_checks - len(fails)}/{n_checks} checks passed")
print("FAILED: " + (", ".join(fails) if fails else "none"))
os.environ.pop("FAKE_LABEL_MODE", None)
sys.exit(1 if fails else 0)
