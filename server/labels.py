"""Server label reading and clean product photos (ADDENDUM F1.2).

For the consented products the phones uploaded (data/products/<barcode>/{nutrition,ingredients,product}.*), the
server reads the label photos (OCR -> nutrition table, ingredients, allergens, additives, self-checks) and makes a
cut-out + a clean studio photo of the product. Outputs, next to the original photos (which are never modified):

  label.json    state processing -> ready | failed (+ plain reason); per-photo and merged results; engine name and
                version; timings; barcode check; second opinion against values the phone already stored
  cutout.webp   the product with an alpha mask (u2net)
  clean.webp    the cut-out on a soft neutral sweep with a contact shadow and a gentle bloom

How it runs (the laptop's RAM is tight):
  * a persisted job queue (data/labels_queue.json): a restart resumes; a job that was running goes back to queued;
  * ONE job at a time, in a background thread of the server;
  * a job starts only when free RAM >= the threshold for its kind (default 1500 MB OCR, 1200 MB cut-out) and the
    phones are not syncing; otherwise it waits with a growing back-off (30 s doubling to 15 min);
  * the work runs in a SUBPROCESS (label_worker.py) with a separate Python venv (default
    tools/label_bench/.venv), at below-normal priority, with a per-job timeout; the 0.5-1 GB it needs is freed when
    it exits. The server's own requirements stay unchanged. A failing, hanging or crashing worker only fails its job.
  * second opinion: when the products table already holds nutrition values (typed / confirmed on the phone), the
    server never overwrites them; its reading is saved as `server_read` with a per-field comparison. This module
    never writes to the database at all.

Settings (data/settings.json, key "labels"; every key optional):
  python, model_home, min_free_mb_read, min_free_mb_cutout, timeout_s, threads, priority (below_normal|idle|normal),
  auto_queue (queue a job when a phone uploads a photo; default false), start_delay_s.
Logs never contain barcodes (job ids only)."""
import json
import logging
import os
import re
import secrets
import shutil
import subprocess
import sys
import threading
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Callable, Dict, List, Optional

import label_parse as LP
import mcp_tools as T

log = logging.getLogger("gymbuddy")

KINDS = ("read", "cutout")
LABEL_ROLES = ("nutrition", "ingredients")
PHOTO_EXTS = ("jpg", "png", "webp")
BARCODE_RE = re.compile(r"[0-9]{8,14}")
HISTORY_KEEP = 200
QUEUE_MAX = 1000
WEBP_MAX = 25 * 1024 * 1024
REPO = T.BASE.parent
WORKER_SCRIPT = T.BASE / "label_worker.py"
_VENV_PY = Path("Scripts") / "python.exe" if sys.platform == "win32" else Path("bin") / "python"
DEFAULT_PYTHON = REPO / "tools" / "label_bench" / ".venv" / _VENV_PY
DEFAULT_MODEL_HOME = REPO / "tools" / "label_bench" / "models"
DEFAULTS = {"python": str(DEFAULT_PYTHON), "model_home": str(DEFAULT_MODEL_HOME), "min_free_mb_read": 1500,
            "min_free_mb_cutout": 1200, "timeout_s": 600, "threads": 2, "priority": "below_normal",
            "auto_queue": False, "start_delay_s": 20, "backoff_first_s": 30, "backoff_max_s": 900, "busy_wait_s": 30}
_NUM_LIMITS = {"min_free_mb_read": (0, 64000), "min_free_mb_cutout": (0, 64000), "timeout_s": (10, 7200),
               "threads": (0, 64), "start_delay_s": (0, 3600), "backoff_first_s": (1, 3600),
               "backoff_max_s": (1, 86400), "busy_wait_s": (1, 3600)}
PRIORITIES = {"below_normal": 0x00004000, "idle": 0x00000040, "normal": 0x00000020}   # Windows priority classes
CREATE_NO_WINDOW = 0x08000000


class JobFailed(Exception):
    """A job failure with a plain reason (shown to the owner; never contains a host path)."""


class Interrupted(Exception):
    """The server is stopping: the running job goes back to the queue."""


def _iso(ts: Optional[float] = None) -> str:
    return datetime.fromtimestamp(time.time() if ts is None else ts, timezone.utc).isoformat(
        timespec="seconds").replace("+00:00", "Z")


def valid_barcode(x) -> bool:
    return isinstance(x, str) and BARCODE_RE.fullmatch(x) is not None


# --------------------------------------------------------------------- settings
def _settings_file(data_dir: Path) -> dict:
    try:
        d = json.loads((data_dir / "settings.json").read_text(encoding="utf-8-sig"))
        return d if isinstance(d, dict) else {}
    except Exception:
        return {}


def config(data_dir: Optional[Path] = None) -> dict:
    """DEFAULTS merged with data/settings.json "labels" (bad values are ignored, never fatal)."""
    cfg = dict(DEFAULTS)
    raw = _settings_file(Path(data_dir or T.DATA)).get("labels")
    if isinstance(raw, dict):
        for k in ("python", "model_home"):
            if isinstance(raw.get(k), str) and raw[k].strip():
                p = Path(raw[k].strip())
                cfg[k] = str(p if p.is_absolute() else (REPO / p))
        for k, (lo, hi) in _NUM_LIMITS.items():
            v = raw.get(k)
            if isinstance(v, (int, float)) and not isinstance(v, bool) and lo <= v <= hi:
                cfg[k] = v
        if raw.get("priority") in PRIORITIES:
            cfg["priority"] = raw["priority"]
        if isinstance(raw.get("auto_queue"), bool):
            cfg["auto_queue"] = raw["auto_queue"]
    return cfg


# ------------------------------------------------------------------- free RAM
def free_ram_mb() -> Optional[int]:
    """Available physical memory in MB (Windows GlobalMemoryStatusEx, Linux MemAvailable); None if unknown."""
    try:
        if sys.platform == "win32":
            import ctypes
            from ctypes import wintypes

            class MEM(ctypes.Structure):
                _fields_ = [("dwLength", wintypes.DWORD), ("dwMemoryLoad", wintypes.DWORD),
                            ("ullTotalPhys", ctypes.c_ulonglong), ("ullAvailPhys", ctypes.c_ulonglong),
                            ("ullTotalPageFile", ctypes.c_ulonglong), ("ullAvailPageFile", ctypes.c_ulonglong),
                            ("ullTotalVirtual", ctypes.c_ulonglong), ("ullAvailVirtual", ctypes.c_ulonglong),
                            ("sullAvailExtendedVirtual", ctypes.c_ulonglong)]
            ms = MEM()
            ms.dwLength = ctypes.sizeof(MEM)
            if not ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(ms)):
                return None
            return int(ms.ullAvailPhys // (1024 * 1024))
        with open("/proc/meminfo") as fh:
            for line in fh:
                if line.startswith("MemAvailable:"):
                    return int(line.split()[1]) // 1024
    except Exception:
        pass
    return None


# ------------------------------------------------------------------- files
def _atomic_write_json(path: Path, d: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f".{path.name}.{secrets.token_hex(4)}.part")
    try:
        tmp.write_text(json.dumps(d, ensure_ascii=False, indent=1), encoding="utf-8")
        os.replace(tmp, path)
    finally:
        try:
            tmp.unlink()
        except OSError:
            pass


def _read_json(path: Path) -> Optional[dict]:
    try:
        d = json.loads(path.read_text(encoding="utf-8"))
        return d if isinstance(d, dict) else None
    except Exception:
        return None


def is_webp(data: bytes) -> bool:
    return len(data) >= 12 and data[:4] == b"RIFF" and data[8:12] == b"WEBP"


# ------------------------------------------------------- stored (phone) values
def stored_values_db(barcode: str) -> Optional[dict]:
    """Nutrition the products table already holds (typed / confirmed on the phone, or Open Food Facts):
    {"source", "nutrients": {kcal, protein, ...}} or None when the table has none. Read-only connection."""
    try:
        with T.connect() as c:
            r = c.execute("SELECT * FROM products WHERE barcode=?", (barcode,)).fetchone()
    except Exception:
        return None
    if r is None:
        return None
    nut = {k: r[k + "_100g"] for k in LP.DB_TO_LABEL}
    if all(v is None for v in nut.values()):
        return None
    return {"source": r["source"], "nutrients": nut}


# ------------------------------------------------------------------ service
class LabelService:
    """Queue + runner. Everything it knows lives in files (queue + label.json), so status can also be read by the CLI
    and the MCP process while the server is stopped (status_from_files)."""

    def __init__(self, data_dir: Optional[Path] = None, free_ram_fn: Callable[[], Optional[int]] = free_ram_mb,
                 busy_fn: Callable[[], bool] = lambda: False,
                 stored_fn: Callable[[str], Optional[dict]] = stored_values_db,
                 clock: Callable[[], float] = time.time, worker_script: Optional[Path] = None):
        self.data_dir = Path(data_dir or T.DATA)
        self.products_dir = self.data_dir / "products"
        self.queue_path = self.data_dir / "labels_queue.json"
        self.work_dir = self.data_dir / "labels_work"
        self.free_ram_fn, self.busy_fn, self.stored_fn, self.clock = free_ram_fn, busy_fn, stored_fn, clock
        self.worker_script = Path(worker_script or WORKER_SCRIPT)
        self._lock = threading.RLock()
        self._wake = threading.Event()
        self._stop = threading.Event()
        self._thread: Optional[threading.Thread] = None
        self._proc: Optional[subprocess.Popen] = None
        self._recovered = False

    # ---------------------------------------------------------- paths
    def photo(self, barcode: str, role: str) -> Optional[Path]:
        d = self.products_dir / barcode
        for ext in PHOTO_EXTS:
            p = d / f"{role}.{ext}"
            if p.is_file():
                return p
        return None

    def label_path(self, barcode: str) -> Path:
        return self.products_dir / barcode / "label.json"

    def read_label(self, barcode: str) -> Optional[dict]:
        return _read_json(self.label_path(barcode))

    def config(self) -> dict:
        return config(self.data_dir)

    # ---------------------------------------------------------- queue file
    def _load(self) -> dict:
        q = _read_json(self.queue_path) or {}
        jobs = q.get("jobs") if isinstance(q.get("jobs"), list) else []
        hist = q.get("history") if isinstance(q.get("history"), list) else []
        return {"version": 1, "jobs": [j for j in jobs if isinstance(j, dict)],
                "history": [j for j in hist if isinstance(j, dict)]}

    def _save(self, q: dict) -> None:
        q["history"] = q["history"][-HISTORY_KEEP:]
        _atomic_write_json(self.queue_path, q)

    def recover(self) -> int:
        """At start: a job that was running when the server stopped goes back to the queue (resumed)."""
        with self._lock:
            q = self._load()
            n = 0
            for j in q["jobs"]:
                if j.get("state") == "running":
                    j.update(state="queued", started_at=None, not_before=0, note="resumed after a server restart")
                    n += 1
            if n:
                self._save(q)
            self._recovered = True
        if n:
            log.info("label jobs: %d interrupted job(s) resumed", n)
        return n

    # ---------------------------------------------------------- enqueue
    def _can_run(self, barcode: str, kind: str) -> Optional[str]:
        if kind == "read":
            return None if any(self.photo(barcode, r) for r in LABEL_ROLES) else "no label photo"
        return None if self.photo(barcode, "product") else "no product photo"

    def candidates(self, kind: str) -> List[str]:
        if not self.products_dir.is_dir():
            return []
        return sorted(d.name for d in self.products_dir.iterdir()
                      if d.is_dir() and valid_barcode(d.name) and self._can_run(d.name, kind) is None)

    def enqueue(self, kind: str, barcode: Optional[str] = None, all_products: bool = False,
                source: str = "admin") -> dict:
        """Queue `kind` for one barcode or for every product that has the photos. ValueError = bad request,
        LookupError = nothing to work on for that barcode."""
        if kind not in KINDS:
            raise ValueError("kind must be read or cutout")
        if all_products == bool(barcode):
            raise ValueError("give either a barcode or all")
        if barcode is not None and not valid_barcode(barcode):
            raise ValueError("barcode must be 8-14 digits")
        targets = self.candidates(kind) if all_products else [barcode]
        if not all_products:
            why = self._can_run(barcode, kind)
            if why:
                raise LookupError(f"{why} for that product")
        out: dict = {"queued": [], "already_queued": [], "skipped": []}
        with self._lock:
            q = self._load()
            for bc in targets:
                if any(j["barcode"] == bc and j["kind"] == kind and j["state"] in ("queued", "running")
                       for j in q["jobs"]):
                    out["already_queued"].append(bc)
                    continue
                if len(q["jobs"]) >= QUEUE_MAX:
                    out["skipped"].append({"barcode": bc, "reason": "the queue is full"})
                    continue
                job = {"id": secrets.token_hex(6), "barcode": bc, "kind": kind, "state": "queued", "source": source,
                       "created_at": _iso(self.clock()), "started_at": None, "finished_at": None, "attempts": 0,
                       "ram_waits": 0, "not_before": 0, "note": None, "reason": None}
                q["jobs"].append(job)
                out["queued"].append(bc)
            if out["queued"]:
                self._save(q)
        if out["queued"]:
            log.info("label jobs queued: %d %s (%s)", len(out["queued"]), kind, source)
            self._wake.set()
        return out

    # ---------------------------------------------------------- one step
    def _finish(self, job_id: str, state: str, reason: Optional[str] = None, note: Optional[str] = None) -> None:
        with self._lock:
            q = self._load()
            for i, j in enumerate(q["jobs"]):
                if j["id"] == job_id:
                    j.update(state=state, finished_at=_iso(self.clock()), reason=reason, note=note)
                    q["history"].append(q["jobs"].pop(i))
                    break
            self._save(q)

    def _requeue(self, job_id: str, note: str) -> None:
        with self._lock:
            q = self._load()
            for j in q["jobs"]:
                if j["id"] == job_id:
                    j.update(state="queued", started_at=None, not_before=0, note=note)
            self._save(q)

    def run_once(self) -> Optional[tuple]:
        """Take at most one step: None (nothing ready), ("deferred_busy"|"deferred_ram", job), ("done"|"failed",
        job), ("interrupted", job). Never raises for a job problem."""
        if not self._recovered:
            self.recover()
        cfg = self.config()
        now = self.clock()
        with self._lock:
            q = self._load()
            if any(j.get("state") == "running" for j in q["jobs"]):
                return None  # another runner (never expected) holds a job
            ready = [j for j in q["jobs"] if j.get("state") == "queued" and (j.get("not_before") or 0) <= now]
            if not ready:
                return None
            try:
                busy = bool(self.busy_fn())
            except Exception:
                busy = False
            if busy:
                for j in ready:
                    j.update(not_before=now + cfg["busy_wait_s"], note="waiting: phones are syncing with the server")
                self._save(q)
                return ("deferred_busy", dict(ready[0]))
            try:
                free = self.free_ram_fn()
            except Exception:
                free = None
            job, waiting = None, []
            for j in ready:   # FIFO; a job that does not fit in the free RAM waits, a smaller one may go first
                need = cfg["min_free_mb_read" if j["kind"] == "read" else "min_free_mb_cutout"]
                if free is None or free >= need:
                    job = j
                    break
                j["ram_waits"] = int(j.get("ram_waits") or 0) + 1
                delay = min(cfg["backoff_first_s"] * 2 ** min(j["ram_waits"] - 1, 20), cfg["backoff_max_s"])
                j.update(not_before=now + delay,
                         note=f"waiting for free memory: {free} MB free, needs {need} MB (next try in {int(delay)} s)")
                waiting.append(j)
            if job is None:
                self._save(q)
                return ("deferred_ram", dict(waiting[0]))
            job.update(state="running", started_at=_iso(now), not_before=0, note=None,
                       attempts=int(job.get("attempts") or 0) + 1)
            self._save(q)
            job = dict(job)
        log.info("label job %s started (%s)", job["id"], job["kind"])
        t0 = time.perf_counter()
        try:
            if job["kind"] == "read":
                self._do_read(job, cfg)
            else:
                self._do_cutout(job, cfg)
        except Interrupted:
            self._requeue(job["id"], "interrupted by a server stop; will run again")
            log.info("label job %s interrupted; back in the queue", job["id"])
            return ("interrupted", job)
        except JobFailed as e:
            self._mark_failed(job, str(e))
            self._finish(job["id"], "failed", str(e))
            log.warning("label job %s failed: %s", job["id"], e)
            return ("failed", job)
        except Exception as e:  # a bug here must never take the server down
            reason = "the server could not process the result (" + type(e).__name__ + ")"
            try:
                self._mark_failed(job, reason)
            except Exception:
                pass
            self._finish(job["id"], "failed", reason)
            log.exception("label job %s crashed in the server", job["id"])
            return ("failed", job)
        self._finish(job["id"], "done", note=f"{time.perf_counter() - t0:.1f} s")
        log.info("label job %s done in %.1f s", job["id"], time.perf_counter() - t0)
        return ("done", job)

    # ---------------------------------------------------------- subprocess
    def _spawn(self, spec: dict, cfg: dict, job_id: str) -> dict:
        py = Path(cfg["python"])
        if not py.is_file():
            raise JobFailed("the label engine (its Python venv) was not found; see docs/SETUP.md, labels.python")
        if not self.worker_script.is_file():
            raise JobFailed("the label worker script is missing")
        work = self.work_dir / job_id
        shutil.rmtree(work, ignore_errors=True)
        work.mkdir(parents=True, exist_ok=True)
        spec = dict(spec, result_path=str(work / "result.json"), out_dir=str(work),
                    model_home=cfg["model_home"], threads=int(cfg["threads"]))
        (work / "job.json").write_text(json.dumps(spec), encoding="utf-8")
        env = {k: v for k, v in os.environ.items() if not k.upper().startswith("PYTHON")}
        if cfg["threads"]:
            env["OMP_NUM_THREADS"] = str(int(cfg["threads"]))
        kw: dict = {}
        if sys.platform == "win32":
            kw["creationflags"] = PRIORITIES[cfg["priority"]] | CREATE_NO_WINDOW
        elif cfg["priority"] != "normal":
            kw["preexec_fn"] = lambda: os.nice(10 if cfg["priority"] == "below_normal" else 19)
        out_f = open(work / "stdout.txt", "wb")
        err_f = open(work / "stderr.txt", "wb")
        try:
            with self._lock:
                if self._stop.is_set():
                    raise Interrupted()
                proc = subprocess.Popen([str(py), "-I", str(self.worker_script), str(work / "job.json")],
                                        stdin=subprocess.DEVNULL, stdout=out_f, stderr=err_f, cwd=str(work),
                                        env=env, **kw)
                self._proc = proc
            try:
                rc = proc.wait(timeout=cfg["timeout_s"])
            except subprocess.TimeoutExpired:
                proc.kill()   # our own child, by its handle (never by name)
                proc.wait(30)
                raise JobFailed(f"the job took longer than {int(cfg['timeout_s'])} s and was stopped")
            finally:
                with self._lock:
                    self._proc = None
        finally:
            out_f.close()
            err_f.close()
        if self._stop.is_set():
            raise Interrupted()
        res = _read_json(work / "result.json")
        if res is None:
            self._keep_stderr(work)
            if rc < 0 or rc > 255:   # killed by a signal / a Windows exception code such as 0xC0000005
                raise JobFailed("the label engine crashed")
            raise JobFailed(f"the label engine stopped without a result (exit code {rc})")
        if not res.get("ok"):
            reason = str(res.get("reason") or "the label engine reported a failure")[:300]
            raise JobFailed(reason)
        res["_work"] = str(work)
        return res

    def _keep_stderr(self, work: Path) -> None:
        """The last worker error output is kept in data/labels_work/last_failure.txt (never logged)."""
        try:
            data = (work / "stderr.txt").read_bytes()[-8000:]
            (self.work_dir / "last_failure.txt").write_bytes(data)
        except OSError:
            pass

    def _cleanup(self, res: Optional[dict]) -> None:
        if res and res.get("_work"):
            shutil.rmtree(res["_work"], ignore_errors=True)

    # ---------------------------------------------------------- read
    def _mark_failed(self, job: dict, reason: str) -> None:
        bc = job["barcode"]
        if not (self.products_dir / bc).is_dir():
            return
        lab = self.read_label(bc) or {"version": 1, "barcode": bc}
        if job["kind"] == "read":
            lab.update(state="failed", reason=reason, failed_at=_iso(self.clock()))
        else:
            lab["cutout"] = dict(lab.get("cutout") or {}, state="failed", reason=reason, failed_at=_iso(self.clock()))
            lab.setdefault("state", "none")
        lab["updated_at"] = _iso(self.clock())
        _atomic_write_json(self.label_path(bc), lab)

    def _do_read(self, job: dict, cfg: dict) -> None:
        bc = job["barcode"]
        photos = {r: self.photo(bc, r) for r in LABEL_ROLES}
        photos = {r: p for r, p in photos.items() if p}
        if not photos:
            raise JobFailed("no label photo for this product any more")
        lab = self.read_label(bc) or {"version": 1, "barcode": bc}
        lab.update(state="processing", reason=None, updated_at=_iso(self.clock()))
        lab.setdefault("version", 1)
        _atomic_write_json(self.label_path(bc), lab)
        t0 = time.perf_counter()
        res = self._spawn({"kind": "ocr", "photos": {r: str(p) for r, p in photos.items()}}, cfg, job["id"])
        try:
            wall = time.perf_counter() - t0
            raw = res.get("photos") if isinstance(res.get("photos"), dict) else {}
            per = {}
            for role in photos:
                ph = raw.get(role)
                if not isinstance(ph, dict):
                    raise JobFailed(f"the label engine returned nothing for the {role} photo")
                parsed = LP.parse(ph.get("items"))
                parsed["seconds"] = ph.get("seconds")
                parsed["size"] = ph.get("size")
                per[role] = parsed
            merged = LP.merge(per)
            stored = self.stored_fn(bc)
            lab = self.read_label(bc) or {"version": 1, "barcode": bc}
            keep = {k: lab[k] for k in ("cutout",) if k in lab}
            prev_user = lab.get("user_confirmed") if isinstance(lab.get("user_confirmed"), dict) else None
            now = _iso(self.clock())
            eng = res.get("engine") if isinstance(res.get("engine"), dict) else {}
            new = {"version": 1, "barcode": bc, "state": "ready", "reason": None, "updated_at": now, "read_at": now,
                   "parser": LP.PARSER_VERSION,
                   "engine": {k: eng.get(k) for k in ("name", "version", "model", "runtime", "preprocessing")},
                   "timings": {"model_load_s": res.get("load_s"), "total_s": round(wall, 2),
                               "photos": {r: per[r]["seconds"] for r in per}, "peak_mb": res.get("peak_mb")},
                   "photos": per, "merged": merged,
                   "barcode_check": LP.barcode_check(bc, merged["printed_barcodes"])}
            user = None
            if stored:
                user = {"source": "products_table:" + str(stored.get("source") or "user"),
                        "nutrients": stored["nutrients"]}
            elif prev_user and isinstance(prev_user.get("nutrients"), dict):
                user = prev_user   # e.g. written by the phone flow later (F1.3): kept, never overwritten
            if user:
                new.update(result="second_opinion", user_confirmed=user, server_read=merged["nutrition"],
                           comparison=LP.compare(user["nutrients"], merged["nutrition"]))
            else:
                new["result"] = "primary"
            new.update(keep)
            _atomic_write_json(self.label_path(bc), new)
        finally:
            self._cleanup(res)

    # ---------------------------------------------------------- cut-out
    def _do_cutout(self, job: dict, cfg: dict) -> None:
        bc = job["barcode"]
        photo = self.photo(bc, "product")
        if photo is None:
            raise JobFailed("no product photo for this product any more")
        lab = self.read_label(bc) or {"version": 1, "barcode": bc, "state": "none"}
        lab["cutout"] = dict(lab.get("cutout") or {}, state="processing", reason=None)
        lab["updated_at"] = _iso(self.clock())
        _atomic_write_json(self.label_path(bc), lab)
        t0 = time.perf_counter()
        res = self._spawn({"kind": "cutout", "photo": str(photo)}, cfg, job["id"])
        try:
            work = Path(res["_work"])
            outs = {}
            for name in ("cutout.webp", "clean.webp"):
                p = work / name
                if not p.is_file() or p.stat().st_size > WEBP_MAX or not is_webp(p.read_bytes()[:16]):
                    raise JobFailed(f"the label engine did not produce a valid {name}")
                outs[name] = p
            dest = self.products_dir / bc
            if not dest.is_dir():
                raise JobFailed("the product was deleted while the job ran")
            for name, p in outs.items():
                os.replace(p, dest / name)   # atomic: a reader sees the old file or the new one
            lab = self.read_label(bc) or {"version": 1, "barcode": bc, "state": "none"}
            eng = res.get("engine") if isinstance(res.get("engine"), dict) else {}
            lab["cutout"] = {"state": "ready", "reason": None, "at": _iso(self.clock()),
                             "engine": {k: eng.get(k) for k in ("name", "version", "model", "composite")},
                             "timings": {"model_load_s": res.get("load_s"), "mask_s": res.get("seconds"),
                                         "total_s": round(time.perf_counter() - t0, 2), "peak_mb": res.get("peak_mb")},
                             "files": ["cutout.webp", "clean.webp"]}
            lab["updated_at"] = _iso(self.clock())
            lab.setdefault("state", "none")
            _atomic_write_json(self.label_path(bc), lab)
        finally:
            self._cleanup(res)

    # ---------------------------------------------------------- thread
    def start(self) -> None:
        if self._thread and self._thread.is_alive():
            return
        self._stop.clear()
        self._thread = threading.Thread(target=self._loop, name="gymbuddy-labels", daemon=True)
        self._thread.start()

    def stop(self, timeout: float = 10.0) -> None:
        """Stop the runner; a running worker is killed (our own child, by handle) and its job goes back to queued."""
        self._stop.set()
        self._wake.set()
        with self._lock:
            proc = self._proc
        if proc is not None:
            try:
                proc.kill()
            except Exception:
                pass
        if self._thread:
            self._thread.join(timeout)

    def _loop(self) -> None:
        try:
            self.recover()
        except Exception:
            log.exception("label jobs: could not read the queue")
        delay = float(self.config().get("start_delay_s") or 0)
        if self._stop.wait(delay):
            return
        while not self._stop.is_set():
            try:
                r = self.run_once()
            except Exception:
                log.exception("label runner step failed")
                r = None
            if r is not None and r[0] in ("done", "failed"):
                continue
            self._wake.wait(5.0)
            self._wake.clear()

    def is_running(self) -> bool:
        return bool(self._thread and self._thread.is_alive())

    # ---------------------------------------------------------- views
    def _job_view(self, j: dict, now: float) -> dict:
        nb = j.get("not_before") or 0
        return {"id": j.get("id"), "barcode": j.get("barcode"), "kind": j.get("kind"), "state": j.get("state"),
                "source": j.get("source"), "created_at": j.get("created_at"), "started_at": j.get("started_at"),
                "finished_at": j.get("finished_at"), "attempts": j.get("attempts", 0),
                "ram_waits": j.get("ram_waits", 0), "waiting_until": _iso(nb) if nb > now else None,
                "note": j.get("note"), "reason": j.get("reason")}

    def status(self, paths: bool = False, live: bool = True) -> dict:
        cfg = self.config()
        now = self.clock()
        with self._lock:
            q = self._load()
        jobs = [self._job_view(j, now) for j in q["jobs"]]
        hist = [self._job_view(j, now) for j in reversed(q["history"][-20:])]
        prods = {"with_label_photos": 0, "with_product_photo": 0, "read_ready": 0, "read_failed": 0,
                 "cutout_ready": 0, "barcode_mismatch": []}
        if self.products_dir.is_dir():
            for d in sorted(self.products_dir.iterdir()):
                if not (d.is_dir() and valid_barcode(d.name)):
                    continue
                if any(self.photo(d.name, r) for r in LABEL_ROLES):
                    prods["with_label_photos"] += 1
                if self.photo(d.name, "product"):
                    prods["with_product_photo"] += 1
                lab = self.read_label(d.name)
                if lab:
                    prods["read_ready"] += lab.get("state") == "ready"
                    prods["read_failed"] += lab.get("state") == "failed"
                    prods["cutout_ready"] += (lab.get("cutout") or {}).get("state") == "ready"
                    if (lab.get("barcode_check") or {}).get("mismatch"):
                        prods["barcode_mismatch"].append(d.name)
        engine = {"found": Path(cfg["python"]).is_file() and self.worker_script.is_file(),
                  "ocr": "rapidocr PP-OCRv6 small (raw photo)", "cutout": "rembg u2net"}
        if paths:
            engine["python"] = cfg["python"]
            engine["model_home"] = cfg["model_home"]
        return {"runner": ("running" if self.is_running() else "stopped") if live else "unknown (read from files)",
                "engine": engine, "free_ram_mb": self.free_ram_fn() if live else free_ram_mb(),
                "settings": {k: cfg[k] for k in ("min_free_mb_read", "min_free_mb_cutout", "timeout_s", "threads",
                                                 "priority", "auto_queue")},
                "counts": {"queued": sum(j["state"] == "queued" for j in jobs),
                           "running": sum(j["state"] == "running" for j in jobs),
                           "done_recent": sum(j["state"] == "done" for j in hist),
                           "failed_recent": sum(j["state"] == "failed" for j in hist)},
                "queue": jobs, "recent": hist, "products": prods}

    def result(self, barcode: str) -> dict:
        if not valid_barcode(barcode):
            raise ValueError("barcode must be 8-14 digits")
        lab = self.read_label(barcode)
        d = self.products_dir / barcode
        if lab is None and not d.is_dir():
            raise LookupError("no such product")
        now = self.clock()
        with self._lock:
            q = self._load()
        jobs = [self._job_view(j, now) for j in q["jobs"] + q["history"][-50:] if j.get("barcode") == barcode]
        return {"barcode": barcode, "label": lab, "has_cutout": (d / "cutout.webp").is_file(),
                "has_clean": (d / "clean.webp").is_file(),
                "photos": {r: self.photo(barcode, r) is not None for r in T.PRODUCT_ROLES}, "jobs": jobs[-10:]}

    def image(self, barcode: str, which: str) -> Optional[Path]:
        if not valid_barcode(barcode) or which not in ("cutout", "clean"):
            return None
        p = self.products_dir / barcode / f"{which}.webp"
        return p if p.is_file() else None


# ---------------------------------------------------------- module singleton
_service: Optional[LabelService] = None
_svc_lock = threading.Lock()


def service() -> LabelService:
    global _service
    with _svc_lock:
        if _service is None:
            _service = LabelService()
        return _service


def start() -> None:
    try:
        service().start()
    except Exception:
        log.exception("label runner could not start")


def stop() -> None:
    if _service is not None:
        _service.stop()


def on_photo_stored(barcode: str, role: str) -> None:
    """Hook from products.py after a phone/admin upload: queue a job when labels.auto_queue is on. Never raises."""
    try:
        svc = service()
        if not svc.config().get("auto_queue"):
            return
        kind = "read" if role in LABEL_ROLES else "cutout" if role == "product" else None
        if kind:
            svc.enqueue(kind, barcode=barcode, source="upload")
    except Exception:
        log.warning("label auto-queue failed")


def status_from_files(barcode: Optional[str] = None) -> dict:
    """For the CLI (server stopped) and the MCP tool: the same view, read from the files only."""
    svc = LabelService()
    out = svc.status(paths=False, live=False)
    if barcode is not None:
        out["product"] = svc.result(barcode)
    return out


# --------------------------------------------------------------------- HTTP
def _body(body) -> tuple:
    if body is None:
        return None, False
    if not isinstance(body, dict):
        raise ValueError("body must be a JSON object")
    bc, al = body.get("barcode"), body.get("all", False)
    if bc is not None and not isinstance(bc, str):
        raise ValueError("barcode must be text")
    if not isinstance(al, bool):
        raise ValueError("all must be true or false")
    return bc, al


def trigger(kind: str, body, source: str) -> dict:
    """Shared by /admin/labels/{read,cutout} and /control/labels/{read,cutout}. Raises HTTPException."""
    from fastapi import HTTPException
    try:
        bc, al = _body(body)
        return service().enqueue(kind, barcode=bc, all_products=al, source=source)
    except ValueError as e:
        raise HTTPException(400, str(e))
    except LookupError as e:
        raise HTTPException(404, str(e))


def result_or_error(barcode: str) -> dict:
    from fastapi import HTTPException
    try:
        return service().result(barcode)
    except ValueError as e:
        raise HTTPException(400, str(e))
    except LookupError as e:
        raise HTTPException(404, str(e))


def make_admin_router(guard):
    from fastapi import APIRouter, Body, Depends, HTTPException
    from fastapi.responses import Response
    r = APIRouter(prefix="/admin/labels", dependencies=[Depends(guard)])

    @r.get("")
    def labels_status():
        return service().status(paths=True)

    @r.post("/read")
    def labels_read(body: Optional[dict] = Body(None)):
        return trigger("read", body, "admin")

    @r.post("/cutout")
    def labels_cutout(body: Optional[dict] = Body(None)):
        return trigger("cutout", body, "admin")

    @r.get("/{barcode}")
    def labels_one(barcode: str):
        return result_or_error(barcode)

    @r.get("/{barcode}/image/{which}")
    def labels_image(barcode: str, which: str):
        p = service().image(barcode, which)
        if p is None:
            raise HTTPException(404, "image not found")
        return Response(p.read_bytes(), media_type="image/webp",
                        headers={"X-Content-Type-Options": "nosniff", "Cache-Control": "private, no-store",
                                 "Content-Security-Policy": "default-src 'none'; sandbox"})

    return r
