"""GymBuddy logbook (ADDENDUM L1): structured events, persisted JSONL, error capture, activity and stats.

Everything here is best effort and must NEVER break or slow a request: the request path only appends to an
in-memory deque and a queue; a daemon thread does the file I/O. Nothing in an event is ever a body, token,
barcode, vault id, PIN/recovery material or tunnel address (see scrub()).
Installed by admin.install(): ring/handler/excepthook there, the ASGI middleware via main.py."""
import collections
import contextvars
import hashlib
import json
import logging
import os
import queue
import re
import shutil
import sys
import threading
import time
import traceback
import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Optional

import mcp_tools as T

LEVELS = {"DEBUG": 10, "INFO": 20, "WARN": 30, "ERROR": 40}
CATS = ("http", "vault", "sync", "update", "tunnel", "admin", "food", "system")
RING_SIZE = 5000
KEEP_DAYS = 14
FILE_CAP = 8 * 1024 * 1024        # per day file
TOTAL_CAP = 64 * 1024 * 1024      # all event files together
MSG_MAX = 500
TRACE_MAX = 6000
ERRORS_MAX = 200
START = time.time()

LOG_DIR = T.DATA / "logs"
ERRORS_PATH = LOG_DIR / "errors.json"

_lock = threading.Lock()
_ring: collections.deque = collections.deque(maxlen=RING_SIZE)
_seq = 0
_q: "queue.Queue" = queue.Queue(maxsize=20000)
_writer: Optional[threading.Thread] = None
_dropped = 0
_errors: dict = {}            # id -> record
_errors_loaded = False
_errors_dirty = False
_recent: collections.deque = collections.deque(maxlen=100)
_inflight: dict = {}
_minutes: collections.deque = collections.deque(maxlen=30)   # [minute_epoch, count]
_totals = {"requests": 0, "errors": 0, "bytes_in": 0, "bytes_out": 0}
_uploads: collections.deque = collections.deque()           # (ts, bytes) vault uploads
_apk: collections.deque = collections.deque()               # ts of APK downloads
_current_scope: contextvars.ContextVar = contextvars.ContextVar("gb_scope", default=None)
_fail_hook = None   # tests: callable raising inside the writer


# ------------------------------------------------------------------ scrubbing
_SCRUBS = (
    (re.compile(r"(?i)\bbearer\s+[A-Za-z0-9._~+/=-]+"), "Bearer ***"),
    (re.compile(r"(?i)(x-admin-token|authorization|x-gymbuddy-device)(['\"]?\s*[:=]\s*['\"]?)[^\s,'\";}]+"), r"\1\2***"),
    (re.compile(r"(?i)\b(password|passwd|pw|pin|token|secret|recovery[_-]?\w*|code|key)(['\"]?\s*[:=]\s*['\"]?)[^\s,'\";}&]+"),
     r"\1\2***"),
    (re.compile(r"\b[0-9a-fA-F]{32}\b"), "*id*"),                                     # user/vault ids
    (re.compile(r"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b"), "*id*"),
    (re.compile(r"\b\d{8,14}\b"), "*num*"),                                           # barcodes
    (re.compile(r"\b(?=[A-Za-z0-9_-]*\d)[A-Za-z0-9_-]{24,}\b"), "*tok*"),             # opaque tokens / vault ids
    (re.compile(r"\b[A-Za-z0-9_-]{40,}\b"), "*tok*"),
)


def _admin():
    import admin  # late: admin imports main which imports admin
    return admin


_tok_cache = {"t": 0.0, "v": ""}


def _admin_token() -> str:
    if time.time() - _tok_cache["t"] > 5:
        try:
            v = _admin()._read_token()
            _tok_cache.update(t=time.time(), v=v if len(v) > 8 else "")
        except Exception:
            _tok_cache["t"] = time.time()
    return _tok_cache["v"]


def scrub(text) -> str:
    """admin.redact() first (barcodes in paths, vault media paths, tunnel address) then token/id/barcode patterns."""
    try:
        s = _admin().redact(str(text))
        tok = _admin_token()
        if tok:
            s = s.replace(tok, "***")
        for rx, rep in _SCRUBS:
            s = rx.sub(rep, s)
        return s
    except Exception:
        return "(unprintable)"


_SEG_ID = re.compile(r"^(?=.*\d)[A-Za-z0-9_-]{8,}$|^[0-9a-fA-F-]{16,}$")


def route_of(scope) -> str:
    """Route TEMPLATE (e.g. /api/vault/media/{mid}); for unmatched paths a path with id-like segments starred."""
    r = scope.get("route") if scope else None
    tpl = getattr(r, "path", None)
    if tpl:
        return tpl
    path = (scope.get("path") if scope else "") or "/"
    segs = ["*" if _SEG_ID.match(s) else s for s in path.split("/")]
    return scrub("/".join(segs))[:120]


def cat_of(path: str) -> str:
    if path.startswith("/api/vault"):
        return "vault"
    if path.startswith(("/api/sync", "/api/auth")):
        return "sync"
    if path.startswith(("/download", "/api/version")):
        return "update"
    if path.startswith(("/admin", "/control")):
        return "admin"
    if path.startswith(("/api/products", "/api/ingredients", "/api/dishes_ref", "/api/nutrients",
                      "/api/food")):
        return "food"
    return "http"


def client_kind(scope) -> str:
    try:
        client = scope.get("client")
        host = client[0] if client else ""
        names = [k.decode("latin-1").lower() for k, _ in scope.get("headers") or []]
        import main as m
        if m.headers_proxied(names):
            return "tunnel"
        return "local" if host in ("127.0.0.1", "::1") else "lan"
    except Exception:
        return "lan"


# --------------------------------------------------------------------- events
def _now_iso() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")


def emit(level: str, cat: str, msg, _trusted: bool = False, **extra) -> Optional[dict]:
    """Record one event. Never raises, never blocks (queue is non-blocking; a full queue drops file writes only)."""
    global _seq, _dropped
    try:
        level = level if level in LEVELS else "INFO"
        ev = {"seq": 0, "ts": _now_iso(), "level": level, "cat": cat if cat in CATS else "system",
              "msg": (str(msg) if _trusted else scrub(msg))[:MSG_MAX]}
        for k, v in extra.items():
            if v is not None:
                ev[k] = v
        with _lock:
            _seq += 1
            ev["seq"] = _seq
            _ring.append(ev)
        try:
            _q.put_nowait(ev)
        except queue.Full:
            _dropped += 1
        _ensure_writer()
        return ev
    except Exception:
        return None


def _ensure_writer() -> None:
    global _writer
    if _writer is not None and _writer.is_alive():
        return
    with _lock:
        if _writer is not None and _writer.is_alive():
            return
        _writer = threading.Thread(target=_write_loop, name="gb-logwriter", daemon=True)
        _writer.start()


def _day_file(day: str) -> Path:
    return LOG_DIR / f"events-{day}.jsonl"


def _prune() -> None:
    """Keep KEEP_DAYS days and TOTAL_CAP bytes (oldest go first)."""
    try:
        files = sorted(LOG_DIR.glob("events-*.jsonl"))
        cutoff = (datetime.now(timezone.utc) - timedelta(days=KEEP_DAYS)).strftime("%Y-%m-%d")
        for f in list(files):
            if f.stem[len("events-"):] < cutoff:
                f.unlink(missing_ok=True)
                files.remove(f)
        total = sum(f.stat().st_size for f in files if f.exists())
        while total > TOTAL_CAP and len(files) > 1:
            f = files.pop(0)
            total -= f.stat().st_size
            f.unlink(missing_ok=True)
    except Exception:
        pass


def _write_loop() -> None:
    last_prune = 0.0
    sizes: dict = {}
    while True:
        try:
            batch = [_q.get()]
            time.sleep(0.05)   # coalesce bursts into one file write
            while len(batch) < 500:
                try:
                    batch.append(_q.get_nowait())
                except queue.Empty:
                    break
            if _fail_hook:
                _fail_hook()
            LOG_DIR.mkdir(parents=True, exist_ok=True)
            by_day: dict = {}
            for ev in batch:
                if ev.get("_skip"):
                    continue
                by_day.setdefault(ev["ts"][:10], []).append(ev)
            for day, evs in by_day.items():
                f = _day_file(day)
                size = sizes.get(day)
                if size is None:
                    size = f.stat().st_size if f.exists() else 0
                lines = []
                for ev in evs:
                    line = json.dumps(ev, ensure_ascii=False, separators=(",", ":")) + "\n"
                    if size + len(line) > FILE_CAP:
                        continue   # size cap: drop rather than grow without bound
                    size += len(line)
                    lines.append(line)
                if lines:
                    with open(f, "a", encoding="utf-8", newline="\n") as fh:
                        fh.write("".join(lines))
                sizes[day] = size
            if time.time() - last_prune > 600:
                last_prune = time.time()
                sizes.clear()
                _prune()
            _flush_errors()
        except Exception:
            time.sleep(0.2)   # a failing disk must not spin or kill the thread


def flush(timeout: float = 3.0) -> None:
    """Wait until the queue is drained (tests / shutdown)."""
    end = time.time() + timeout
    while time.time() < end and not _q.empty():
        time.sleep(0.01)
    time.sleep(0.05)


def query(n: int = 200, level: Optional[str] = None, cat: Optional[str] = None, since: int = 0, q: Optional[str] = None):
    n = max(1, min(int(n), 2000))
    mn = LEVELS.get((level or "").upper(), LEVELS["INFO"] if level is None else 0)
    ql = (q or "").lower()
    with _lock:
        snap = list(_ring)
        nxt = _seq
    out = [e for e in snap if e["seq"] > since and LEVELS[e["level"]] >= mn and (not cat or e["cat"] == cat)
           and (not ql or ql in e["msg"].lower() or ql in e.get("route", "").lower())]
    return out[-n:], nxt


# --------------------------------------------------------------------- errors
def _load_errors() -> None:
    global _errors_loaded
    if _errors_loaded:
        return
    _errors_loaded = True
    try:
        data = json.loads(ERRORS_PATH.read_text(encoding="utf-8"))
        for e in data.get("errors", []):
            _errors[e["id"]] = e
    except Exception:
        pass


def _flush_errors() -> None:
    global _errors_dirty
    if not _errors_dirty:
        return
    try:
        with _lock:
            payload = json.dumps({"errors": list(_errors.values())}, ensure_ascii=False)
            _errors_dirty = False
        LOG_DIR.mkdir(parents=True, exist_ok=True)
        tmp = ERRORS_PATH.with_name(f"errors.{uuid.uuid4().hex[:8]}.tmp")
        tmp.write_text(payload, encoding="utf-8")
        os.replace(tmp, ERRORS_PATH)
    except Exception:
        _errors_dirty = True


def _top_frame(tb) -> str:
    last = None
    for fr in traceback.extract_tb(tb) if tb is not None else []:
        last = fr
    return f"{os.path.basename(last.filename)}:{last.name}:{last.lineno}" if last else "-"


def capture_exception(exc: BaseException, route: str = "", status: int = 500, cat: str = "system",
                      level: str = "ERROR", message: Optional[str] = None) -> Optional[dict]:
    """Once per fingerprint (exception type + route template + top frame): count++ and last_seen on repeats."""
    global _errors_dirty
    try:
        if getattr(exc, "_gb_captured", False):
            return None
        try:
            exc._gb_captured = True
        except Exception:
            pass
        tname = type(exc).__name__
        frame = _top_frame(exc.__traceback__)
        fp = hashlib.sha1(f"{tname}|{route}|{frame}".encode()).hexdigest()[:16]
        trace = scrub("".join(traceback.format_exception(type(exc), exc, exc.__traceback__)))[-TRACE_MAX:]
        msg = scrub(message or f"{tname}: {exc}")[:MSG_MAX]
        now = _now_iso()
        with _lock:
            _load_errors()
            rec = next((e for e in _errors.values() if e["fingerprint"] == fp), None)
            if rec is None:
                rec = {"id": fp, "fingerprint": fp, "first_seen": now, "last_seen": now, "count": 1,
                       "level": level, "cat": cat, "message": msg, "route": route, "status": status,
                       "acked": False, "trace": trace}
                _errors[fp] = rec
                if len(_errors) > ERRORS_MAX:
                    for k in sorted(_errors, key=lambda k: _errors[k]["last_seen"])[:len(_errors) - ERRORS_MAX]:
                        del _errors[k]
            else:
                rec.update(last_seen=now, count=rec["count"] + 1, message=msg, trace=trace, acked=False)
            _errors_dirty = True
        emit(level, cat, f"{tname} on {route or '-'} (count {rec['count']})", route=route or None, status=status)
        _kick_flush()
        return rec
    except Exception:
        return None


def errors_list() -> dict:
    with _lock:
        _load_errors()
        rows = sorted(_errors.values(), key=lambda e: e["last_seen"], reverse=True)
        out = [{k: v for k, v in e.items() if k != "trace"} for e in rows]
        unacked = sum(1 for e in rows if not e["acked"])
    return {"errors": out, "unacked": unacked}


def error_get(eid: str) -> Optional[dict]:
    with _lock:
        _load_errors()
        e = _errors.get(eid)
        return dict(e) if e else None


def error_ack(eid: str) -> bool:
    global _errors_dirty
    with _lock:
        _load_errors()
        e = _errors.get(eid)
        if not e:
            return False
        e["acked"] = True
        _errors_dirty = True
    _kick_flush()
    return True


def errors_ack_all() -> int:
    global _errors_dirty
    with _lock:
        _load_errors()
        n = 0
        for e in _errors.values():
            if not e["acked"]:
                e["acked"] = True
                n += 1
        _errors_dirty = True
    _kick_flush()
    return n


def _kick_flush() -> None:
    """errors.json is written by the writer thread; wake it with a harmless item."""
    try:
        _q.put_nowait({"ts": _now_iso(), "seq": 0, "level": "DEBUG", "cat": "system", "msg": "flush", "_skip": True})
    except Exception:
        pass
    _ensure_writer()


class ErrorLogHandler(logging.Handler):
    """Turns log records into events (cat by logger text) and records exc_info ones as errors."""

    def __init__(self):
        super().__init__(logging.INFO)

    def emit(self, record: logging.LogRecord) -> None:
        try:
            lvl = "ERROR" if record.levelno >= 40 else "WARN" if record.levelno >= 30 else \
                "INFO" if record.levelno >= 20 else "DEBUG"
            text = record.getMessage()
            low = text.lower()
            cat = ("tunnel" if "tunnel" in low else "vault" if "vault" in low else
                   "admin" if any(w in low for w in ("invite", "registration", "password", "purge", "backup",
                                                     "mcp", "shutdown", "control api", "disabled", "enabled")) else
                   "system")
            route = None
            sc = _current_scope.get()
            if sc is not None:
                route = route_of(sc)
            emit(lvl, cat, text, route=route)
            if record.exc_info and record.exc_info[1] is not None and record.levelno >= 40:
                capture_exception(record.exc_info[1], route=route or "", cat=cat, message=text)
        except Exception:
            pass


# ------------------------------------------------------------------- activity
def _bump_minute(now: float) -> None:
    m = int(now // 60)
    if _minutes and _minutes[-1][0] == m:
        _minutes[-1][1] += 1
    else:
        _minutes.append([m, 1])


def activity() -> dict:
    now = time.time()
    with _lock:
        inflight = [{"id": k, "method": v["method"], "route": route_of(v["scope"]), "started": v["started_iso"],
                     "elapsed_ms": int((now - v["t0"]) * 1000), "client_kind": v["client_kind"],
                     "bytes_in": v["bytes_in"]} for k, v in _inflight.items()]
        recent = list(_recent)[::-1]
        cur = int(now // 60)
        have = {m: c for m, c in _minutes}
        per_minute = [have.get(cur - 29 + i, 0) for i in range(30)]
        totals = dict(_totals)
        hour = now - 3600
        while _uploads and _uploads[0][0] < hour:
            _uploads.popleft()
        while _apk and _apk[0] < hour:
            _apk.popleft()
        up_b, up_n = sum(b for _, b in _uploads), len(_uploads)
        apk_n = len(_apk)
    try:
        import main as m
        tun = m._TUN.status().get("state", "unknown")
    except Exception:
        tun = "unknown"
    return {"in_flight": inflight, "recent": recent, "per_minute": per_minute, "totals": totals,
            "uploads": {"vault_bytes_last_hour": up_b, "vault_items_last_hour": up_n},
            "jobs": {"tunnel": {"state": tun}, "apk_downloads_last_hour": apk_n}}


class LogbookMiddleware:
    """Pure ASGI, outermost. Counts bytes, times the request, records the http event + activity, captures
    unhandled exceptions. Every bookkeeping step is inside try/except: it can never break a request."""

    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        if scope.get("type") != "http":
            return await self.app(scope, receive, send)
        t0 = time.time()
        rid = uuid.uuid4().hex[:8]
        info = {"status": 0, "in": 0, "out": 0}
        method = scope.get("method", "GET")
        path = scope.get("path") or "/"
        is_admin = path.lower().lstrip("/").startswith(("admin", "control"))
        entry = None
        try:
            kind = client_kind(scope)
            entry = {"method": method, "scope": scope, "t0": t0,
                     "started_iso": _now_iso(), "client_kind": kind, "bytes_in": 0}
            if not is_admin:
                with _lock:
                    _inflight[rid] = entry
                    if len(_inflight) > 500:
                        _inflight.pop(next(iter(_inflight)), None)
            tok = _current_scope.set(scope)
        except Exception:
            tok = None
            kind = "lan"

        async def recv():
            msg = await receive()
            try:
                if msg.get("type") == "http.request":
                    info["in"] += len(msg.get("body") or b"")
                    if entry is not None:
                        entry["bytes_in"] = info["in"]
            except Exception:
                pass
            return msg

        async def snd(msg):
            try:
                t = msg.get("type")
                if t == "http.response.start":
                    info["status"] = msg.get("status", 0)
                elif t == "http.response.body":
                    info["out"] += len(msg.get("body") or b"")
            except Exception:
                pass
            await send(msg)

        exc = None
        try:
            await self.app(scope, recv, snd)
        except BaseException as e:  # noqa: BLE001
            exc = e
            raise
        finally:
            try:
                self._finish(scope, rid, entry, method, path, is_admin, kind, info, t0, exc)
            except Exception:
                pass
            try:
                if tok is not None:
                    _current_scope.reset(tok)
            except Exception:
                pass

    @staticmethod
    def _finish(scope, rid, entry, method, path, is_admin, kind, info, t0, exc):
        ms = int((time.time() - t0) * 1000)
        status = info["status"] or (500 if exc is not None else 0)
        route = route_of(scope)
        with _lock:
            _inflight.pop(rid, None)
        if exc is not None and not isinstance(exc, (KeyboardInterrupt, SystemExit)):
            capture_exception(exc, route=route, status=500, cat=cat_of(path))
        if is_admin:
            if method != "GET" or status >= 400:   # the console polls GETs every 2 s; mutations are worth a line
                emit("WARN" if status >= 400 else "INFO", "admin", f"{method} {route} {status}", route=route, status=status, ms=ms,
                     client_kind=kind)
            return
        now = time.time()
        with _lock:
            _totals["requests"] += 1
            if status >= 500:
                _totals["errors"] += 1
            _totals["bytes_in"] += info["in"]
            _totals["bytes_out"] += info["out"]
            _bump_minute(now)
            _recent.append({"ts": _now_iso(), "method": method, "route": route, "status": status, "ms": ms,
                            "bytes_in": info["in"], "bytes_out": info["out"], "client_kind": kind})
            if method in ("POST", "PUT") and path.startswith("/api/vault") and 0 < status < 300 and info["in"] > 0:
                _uploads.append((now, info["in"]))
            if method == "GET" and path.startswith("/download/") and status == 200:
                _apk.append(now)
        lvl = "ERROR" if status >= 500 else "WARN" if status >= 400 else "INFO"
        if path == "/api/health" and status < 400:
            lvl = "DEBUG"
        emit(lvl, cat_of(path), f"{method} {route} {status} {ms}ms", True, route=route, status=status, ms=ms,
             client_kind=kind, bytes_in=info["in"], bytes_out=info["out"])


# ---------------------------------------------------------------------- stats
_dir_cache: dict = {}
_cpu_last = {"t": time.time(), "cpu": time.process_time(), "host": None}


def _dir_mb(p: Path) -> float:
    ent = _dir_cache.get(str(p))
    if ent and time.time() - ent[0] < 30:
        return ent[1]
    total = 0
    try:
        for root, _d, files in os.walk(p):
            for f in files:
                try:
                    total += os.path.getsize(os.path.join(root, f))
                except OSError:
                    pass
    except Exception:
        pass
    v = round(total / 1048576, 2)
    _dir_cache[str(p)] = (time.time(), v)
    return v


def _rss_mb() -> Optional[float]:
    try:
        import psutil  # optional
        return round(psutil.Process().memory_info().rss / 1048576, 1)
    except Exception:
        pass
    try:
        if sys.platform == "win32":
            import ctypes
            from ctypes import wintypes

            class PMC(ctypes.Structure):
                _fields_ = [("cb", wintypes.DWORD), ("PageFaultCount", wintypes.DWORD),
                            ("PeakWorkingSetSize", ctypes.c_size_t), ("WorkingSetSize", ctypes.c_size_t),
                            ("QuotaPeakPagedPoolUsage", ctypes.c_size_t), ("QuotaPagedPoolUsage", ctypes.c_size_t),
                            ("QuotaPeakNonPagedPoolUsage", ctypes.c_size_t), ("QuotaNonPagedPoolUsage", ctypes.c_size_t),
                            ("PagefileUsage", ctypes.c_size_t), ("PeakPagefileUsage", ctypes.c_size_t)]
            pmc = PMC()
            pmc.cb = ctypes.sizeof(PMC)
            k = ctypes.windll.kernel32
            k.GetCurrentProcess.restype = wintypes.HANDLE
            ctypes.windll.psapi.GetProcessMemoryInfo.argtypes = [wintypes.HANDLE, ctypes.POINTER(PMC), wintypes.DWORD]
            if ctypes.windll.psapi.GetProcessMemoryInfo(k.GetCurrentProcess(), ctypes.byref(pmc), pmc.cb):
                return round(pmc.WorkingSetSize / 1048576, 1)
        else:
            for line in open("/proc/self/status"):
                if line.startswith("VmRSS:"):
                    return round(int(line.split()[1]) / 1024, 1)
    except Exception:
        pass
    return None


def _host() -> dict:
    out = {"cpu_pct": None, "ram_used_gb": None, "ram_total_gb": None}
    try:
        import psutil
        vm = psutil.virtual_memory()
        return {"cpu_pct": psutil.cpu_percent(interval=None), "ram_used_gb": round((vm.total - vm.available) / 2**30, 2),
                "ram_total_gb": round(vm.total / 2**30, 2)}
    except Exception:
        pass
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
            ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(ms))
            out["ram_total_gb"] = round(ms.ullTotalPhys / 2**30, 2)
            out["ram_used_gb"] = round((ms.ullTotalPhys - ms.ullAvailPhys) / 2**30, 2)

            class FT(ctypes.Structure):
                _fields_ = [("lo", wintypes.DWORD), ("hi", wintypes.DWORD)]
            idle, kern, user = FT(), FT(), FT()
            ctypes.windll.kernel32.GetSystemTimes(ctypes.byref(idle), ctypes.byref(kern), ctypes.byref(user))
            val = lambda f: (f.hi << 32) | f.lo
            cur = (val(idle), val(kern) + val(user))
            prev = _cpu_last["host"]
            _cpu_last["host"] = cur
            if prev and cur[1] > prev[1]:
                out["cpu_pct"] = round(100.0 * (1 - (cur[0] - prev[0]) / (cur[1] - prev[1])), 1)
        else:
            mem = {}
            for line in open("/proc/meminfo"):
                k, v = line.split(":")
                mem[k] = int(v.split()[0])
            out["ram_total_gb"] = round(mem["MemTotal"] / 2**20, 2)
            out["ram_used_gb"] = round((mem["MemTotal"] - mem["MemAvailable"]) / 2**20, 2)
    except Exception:
        pass
    return out


def stats(devices_connected: int = 0) -> dict:
    now, cpu = time.time(), time.process_time()
    dt = max(now - _cpu_last["t"], 1e-3)
    cpu_pct = round(100.0 * (cpu - _cpu_last["cpu"]) / dt, 1)
    _cpu_last.update(t=now, cpu=cpu)
    try:
        import psutil
        cpu_pct = round(psutil.Process().cpu_percent(interval=None), 1)
    except Exception:
        pass
    try:
        db = sum(Path(str(T.DB_PATH) + s).stat().st_size for s in ("", "-wal", "-shm")
                 if Path(str(T.DB_PATH) + s).exists()) / 1048576
    except Exception:
        db = 0.0
    try:
        free = round(shutil.disk_usage(T.DATA).free / 2**30, 2)
    except Exception:
        free = None
    import vault, media
    return {"uptime_s": int(now - START), "pid": os.getpid(), "cpu_pct": cpu_pct, "rss_mb": _rss_mb(),
            "threads": threading.active_count(), "db_mb": round(db, 2), "vault_mb": _dir_mb(vault.VAULT_DIR),
            "media_mb": _dir_mb(media.MEDIA_DIR), "disk_free_gb": free, "host": _host(),
            "devices_connected": devices_connected}


# -------------------------------------------------------------------- install
_installed = False
_handler = ErrorLogHandler()


def install() -> None:
    """Hook loggers + thread/unraisable exceptions. Idempotent; the middleware is added by main.py."""
    global _installed
    if _installed:
        return
    _installed = True
    for name in ("gymbuddy", "uvicorn.error"):
        lg = logging.getLogger(name)
        if _handler not in lg.handlers:
            lg.addHandler(_handler)
    prev = threading.excepthook

    def hook(args):
        try:
            if args.exc_value is not None and args.exc_type is not SystemExit:
                capture_exception(args.exc_value, route=f"thread:{getattr(args.thread, 'name', '?')}", cat="system")
        except Exception:
            pass
        prev(args)

    threading.excepthook = hook
    _ensure_writer()
