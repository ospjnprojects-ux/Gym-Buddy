"""GymBuddy PROBLEM REPORTS and LABEL CORRECTIONS (ADDENDUM D2-A / D2-B, server half).

D2-A  POST /api/diagnostics      a phone sends crash / error / manual problem reports (device token, like /api/sync).
      Reports hold NO user content. The server never trusts the phone's redaction: every text field is cleaned and
      redacted again here (tokens, ids, paths with user names, barcode-like numbers, e-mail, URLs, IP addresses and
      this server's own addresses) BEFORE anything is stored, so the database, the API, the CLI, the MCP tool and the
      audit never see the raw text. Bodies are never logged. Idempotent per (device, client_id); grouped by fingerprint
      (first/last seen, count, app versions, devices); acknowledged per group (a new report re-opens a group);
      kept 90 days (by the time the server received them).
D2-B  POST /api/label-corrections a phone sends reading-vs-confirmed label values (product data, NO user data: no user
      id, device id or diary data is stored; the idempotency key is a one-way hash of user + client id). Accepted only
      for accounts that share product data (see has_consent()). `accuracy()` turns them into per-field accuracy,
      common character confusions (6<->9, 1<->7, ml<->l ...) and the worst labels.

All SQL goes through db.py connections handed in by the caller (the server's main.db(), or a read-only connection for
the CLI / MCP while the server is stopped)."""
import hashlib
import json
import logging
import math
import re
import sys
import threading
import time
from collections import Counter
from datetime import datetime, timedelta, timezone
from typing import Callable, Iterable, List, Optional
from urllib.parse import urlsplit

import db as _DB
import mcp_tools as T
import product_rules as PR

log = logging.getLogger("gymbuddy")

# ---------------------------------------------------------------- constants (wire limits: see CONTRACT D2)
MAX_REPORTS = 20                 # reports per POST /api/diagnostics
REPORT_MAX_BYTES = 32 * 1024     # one report, as JSON
MAX_CORRECTIONS = 10             # records per POST /api/label-corrections
CORRECTION_MAX_BYTES = 64 * 1024
DIAG_BODY_CAP = MAX_REPORTS * REPORT_MAX_BYTES + 16 * 1024
CORR_BODY_CAP = MAX_CORRECTIONS * CORRECTION_MAX_BYTES + 16 * 1024
RETENTION_DAYS = 90              # problem reports (by received_at)
REPORT_ROWS_CAP = 50000          # hard cap on stored reports (oldest dropped first)
CORR_ROWS_CAP = 100000           # hard cap on stored label corrections
DIAG_RATE = (20, 600)            # diagnostics calls per DEVICE per 10 minutes (also for local callers)
CORR_RATE = (20, 600)            # label-correction calls per USER per 10 minutes
KINDS = ("error", "crash", "manual")
FP_MAX, MSG_MAX, STACK_MAX, CRUMBS_MAX, CRUMB_NAME_MAX = 80, 500, 8000, 30, 80
CONSENT_HEADER = "x-gymbuddy-product-sharing"
DETAIL_OCCURRENCES = 20

CLIENT_ID_RE = re.compile(r"^[A-Za-z0-9._:-]{1,64}$")
FIELD_RE = re.compile(r"^[a-z0-9_]{1,40}$")
ROLE_RE = re.compile(r"^[a-z0-9_]{1,24}$")

_clock: Callable[[], datetime] = lambda: datetime.now(timezone.utc)   # tests patch this (retention)


def _now() -> datetime:
    return _clock()


def _iso(d: datetime) -> str:
    return d.astimezone(timezone.utc).isoformat(timespec="microseconds").replace("+00:00", "Z")


def _parse(s) -> Optional[datetime]:
    if not isinstance(s, str) or not s.strip() or len(s) > 40:
        return None
    try:
        d = datetime.fromisoformat(s.strip().replace("Z", "+00:00"))
    except ValueError:
        return None
    return (d if d.tzinfo else d.replace(tzinfo=timezone.utc)).astimezone(timezone.utc)


def _cutoff(now: Optional[datetime] = None) -> str:
    return _iso((now or _now()) - timedelta(days=RETENTION_DAYS))


# ------------------------------------------------------------------- schema
DIAG_REPORTS_DDL = """CREATE TABLE IF NOT EXISTS diag_reports (
    id INTEGER PRIMARY KEY AUTOINCREMENT, device_id TEXT NOT NULL, client_id TEXT NOT NULL,
    fingerprint TEXT NOT NULL, kind TEXT NOT NULL, app_version TEXT NOT NULL DEFAULT '', build INTEGER,
    android TEXT NOT NULL DEFAULT '', device_model TEXT NOT NULL DEFAULT '', screen TEXT NOT NULL DEFAULT '',
    error_type TEXT NOT NULL DEFAULT '', message TEXT NOT NULL DEFAULT '', stack TEXT NOT NULL DEFAULT '',
    breadcrumbs TEXT NOT NULL DEFAULT '[]', free_mb INTEGER, total_mb INTEGER,
    occurred_at TEXT NOT NULL, received_at TEXT NOT NULL, UNIQUE(device_id, client_id))"""
DIAG_GROUPS_DDL = """CREATE TABLE IF NOT EXISTS diag_groups (
    id TEXT PRIMARY KEY, fingerprint TEXT NOT NULL UNIQUE, created_at TEXT NOT NULL, acked_at TEXT)"""
LABEL_CORR_DDL = """CREATE TABLE IF NOT EXISTS label_corrections (
    id INTEGER PRIMARY KEY AUTOINCREMENT, dedupe_key TEXT NOT NULL UNIQUE, barcode TEXT NOT NULL,
    app_version TEXT NOT NULL DEFAULT '', engine TEXT NOT NULL DEFAULT '', photos TEXT NOT NULL DEFAULT '[]',
    parsed TEXT NOT NULL DEFAULT '{}', confirmed TEXT NOT NULL DEFAULT '{}', corrected TEXT NOT NULL DEFAULT '[]',
    occurred_at TEXT NOT NULL, received_at TEXT NOT NULL)"""
INDEXES = ("CREATE INDEX IF NOT EXISTS idx_diag_fp ON diag_reports(fingerprint, received_at)",
           "CREATE INDEX IF NOT EXISTS idx_diag_recv ON diag_reports(received_at)",
           "CREATE INDEX IF NOT EXISTS idx_lc_barcode ON label_corrections(barcode)")
TABLES = ("diag_reports", "diag_groups", "label_corrections")


def migrate(c) -> None:
    """Called by main.init_db inside its transaction. New tables + indexes only; nothing existing is touched.
    Idempotent (CREATE ... IF NOT EXISTS)."""
    _DB.migrate(c, [lambda c_, d=d: c_.execute(d) for d in (DIAG_REPORTS_DDL, DIAG_GROUPS_DDL, LABEL_CORR_DDL) + INDEXES])


def tables_ready(c) -> bool:
    return all(_DB.table_exists(c, t) for t in TABLES)


# ---------------------------------------------------------------- redaction
# Order matters: URLs before hosts/IPs, e-mail before tokens, ids before numbers.
_RX = (
    (re.compile(r"(?i)\bbearer\s+[A-Za-z0-9._~+/=-]+"), "Bearer <token>"),
    (re.compile(r"(?i)\b[a-z][a-z0-9+.-]{1,15}://[^\s'\"<>()\[\]{}]+"), "<url>"),
    (re.compile(r"(?i)[\w.+-]+@[\w-]+(?:\.[\w-]+)+"), "<email>"),
    (re.compile(r"(?i)\b([a-z]:[\\/]+(?:users|documents and settings)[\\/]+)[^\\/\s'\"]+"), r"\1<user>"),
    (re.compile(r"(?i)(/(?:home|users)/)[^/\s'\"]+"), r"\1<user>"),
    (re.compile(r"(?i)/(?:storage|sdcard|mnt)/[^\s'\"()]*"), "/storage/<path>"),
    (re.compile(r"(?i)/data/(?:user(?:_de)?/\d+|data)/[^\s'\"()]*"), "/data/<app>/<path>"),
    (re.compile(r"(?i)\b(password|passwd|pwd|pin|token|secret|api[_-]?key|access[_-]?key|private[_-]?key|recovery\w*|"
                r"authorization|cookie|x-admin-token|session[_-]?id)(['\"]?\s*[:=]\s*['\"]?)[^\s,'\";}&]+"),
     r"\1\2<redacted>"),
    (re.compile(r"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b"), "<id>"),
    (re.compile(r"\b[0-9a-fA-F]{16,}\b"), "<id>"),
    (re.compile(r"(?<![\w.])(?:\d{1,3}\.){3}\d{1,3}(?::\d{1,5})?(?![\w.])"), "<ip>"),
    (re.compile(r"(?<![\w:])(?:[0-9A-Fa-f]{0,4}:){4,7}[0-9A-Fa-f]{1,4}(?![\w:])"), "<ip>"),
    (re.compile(r"(?i)\b[a-z0-9-]+(?:\.[a-z0-9-]+)*\.(?:ts\.net|trycloudflare\.com|cfargotunnel\.com)\b"), "<host>"),
    (re.compile(r"\b(?=[A-Za-z0-9_-]*\d)(?=[A-Za-z0-9_-]*[A-Za-z])[A-Za-z0-9_-]{20,}\b"), "<token>"),
    (re.compile(r"\b[A-Za-z0-9_-]{40,}\b"), "<token>"),
    (re.compile(r"(?<![\d.])\d(?: ?\d){7,}(?!\d)"), "<number>"),       # barcodes (also spaced) and other long numbers
)
_CTRL = re.compile(r"[\x00-\x08\x0b-\x1f\x7f]")
_known = {"t": 0.0, "v": []}
_known_lock = threading.Lock()


def _known_secrets() -> List[str]:
    """This server's own addresses (LAN, Tailscale, public, tunnel host names) and the admin token, when the server
    modules are loaded (the HTTP server). Cached 60 s. Never raises."""
    with _known_lock:
        if time.monotonic() - _known["t"] < 60:
            return _known["v"]
    out: List[str] = []
    m = sys.modules.get("main")
    a = sys.modules.get("admin")
    try:
        if a is not None:
            tok = a._read_token()
            if len(tok) >= 8:
                out.append(tok)
    except Exception:
        pass
    if m is not None:
        urls = []
        try:
            urls += [x.get("url") for x in m.addresses()]
        except Exception:
            pass
        try:
            urls.append((m._TUN.status() or {}).get("url"))
        except Exception:
            pass
        for u in urls:
            try:
                h = urlsplit(str(u or "")).hostname
            except ValueError:
                h = None
            if h and len(h) >= 4:
                out.append(h)
    out = sorted(set(out), key=len, reverse=True)
    with _known_lock:
        _known.update(t=time.monotonic(), v=out)
    return out


def redact(text, limit: int = STACK_MAX, multiline: bool = True) -> str:
    """Server-side redaction of any text from a phone. Never raises; '' for non-strings."""
    if not isinstance(text, str):
        return ""
    s = text[: limit * 4]
    s = _CTRL.sub(" ", s) if multiline else re.sub(r"[\x00-\x1f\x7f]", " ", s)
    try:
        for i, (rx, rep) in enumerate(_RX):
            if i == 2:  # after bearer tokens and whole URLs: this server's own host names / IPs and the admin token
                for k in _known_secrets():
                    s = re.sub(re.escape(k), "<server>", s, flags=re.I)
            s = rx.sub(rep, s)
    except Exception:
        return "(unprintable)"
    return s.strip()[:limit]


def _short(x, limit: int, allowed: str) -> str:
    """Short single-line field: only `allowed` characters (others become '_'), then redacted."""
    if not isinstance(x, str):
        return ""
    s = re.sub(f"[^{allowed}]", "_", x.strip()[: limit * 2])
    return redact(s, limit, multiline=False)


def _int(x, lo: int, hi: int) -> Optional[int]:
    if isinstance(x, bool) or not isinstance(x, (int, float)) or not math.isfinite(x):
        return None
    v = int(x)
    return v if lo <= v <= hi else None


def _size(item) -> int:
    try:
        return len(json.dumps(item, ensure_ascii=False, separators=(",", ":")).encode("utf-8"))
    except (TypeError, ValueError):
        return 1 << 30


def group_id(fingerprint: str) -> str:
    return hashlib.sha256(("gymbuddy-diag:" + fingerprint).encode("utf-8")).hexdigest()[:12]


# ---------------------------------------------------------- D2-A: ingest
def clean_report(it, now: datetime) -> Optional[dict]:
    """One wire report -> a clean, redacted row, or None (rejected). Unknown keys are ignored."""
    if not isinstance(it, dict) or _size(it) > REPORT_MAX_BYTES:
        return None
    cid = it.get("client_id")
    if not isinstance(cid, str) or not CLIENT_ID_RE.match(cid.strip()):
        return None
    kind = it.get("kind")
    if kind not in KINDS:
        return None
    error_type = _short(it.get("error_type"), 80, r"\w.$<>:,\-\[\] ")
    screen = _short(it.get("screen"), 80, r"\w./:\-")
    fp = redact(it.get("fingerprint"), FP_MAX, multiline=False) or redact(f"{error_type}|{screen}", FP_MAX, False) or kind
    crumbs = []
    raw = it.get("breadcrumbs")
    for b in (raw if isinstance(raw, list) else [])[-CRUMBS_MAX:]:
        if not isinstance(b, dict):
            continue
        t = _parse(b.get("t"))
        crumbs.append({"t": _iso(t) if t else None, "kind": _short(b.get("kind"), 24, r"a-zA-Z0-9_.\-").lower() or "other",
                       "name": _short(b.get("name"), CRUMB_NAME_MAX, r"\w./:\-# ")})
    mem = it.get("memory") if isinstance(it.get("memory"), dict) else {}
    occ = _parse(it.get("occurred_at"))
    if occ is None or occ > now + timedelta(days=1):
        occ = now
    return {"client_id": cid.strip(), "fingerprint": fp, "kind": kind,
            "app_version": _short(it.get("app_version"), 24, r"\w.+\-"), "build": _int(it.get("build"), 0, 10 ** 9),
            "android": _short(it.get("android"), 24, r"\w. ()\-"), "device_model": _short(it.get("device_model"), 48, r"\w .()+\-"),
            "screen": screen, "error_type": error_type,
            "message": redact(it.get("message"), MSG_MAX), "stack": redact(it.get("stack"), STACK_MAX),
            "breadcrumbs": json.dumps(crumbs, ensure_ascii=False),
            "free_mb": _int(mem.get("free_mb"), 0, 10 ** 7), "total_mb": _int(mem.get("total_mb"), 0, 10 ** 7),
            "occurred_at": _iso(occ)}


_REPORT_COLS = ("device_id", "client_id", "fingerprint", "kind", "app_version", "build", "android", "device_model",
                "screen", "error_type", "message", "stack", "breadcrumbs", "free_mb", "total_mb", "occurred_at",
                "received_at")


def ingest_reports(c, device_id: str, items: list, now: Optional[datetime] = None) -> dict:
    """Store a batch (caller holds the write lock + transaction). -> {accepted, duplicates, rejected}."""
    now = now or _now()
    rec = _iso(now)
    acc = dup = rej = 0
    for it in items:
        r = clean_report(it, now)
        if r is None:
            rej += 1
            continue
        # the phone's client id is only an idempotency key: stored as a one-way hash, never as sent
        r.update(device_id=str(device_id), received_at=rec,
                 client_id=hashlib.sha256(("gymbuddy-diag-cid:" + r["client_id"]).encode("utf-8")).hexdigest()[:32])
        cur = c.execute(f"INSERT OR IGNORE INTO diag_reports({','.join(_REPORT_COLS)}) "
                        f"VALUES({','.join('?' * len(_REPORT_COLS))})", [r[k] for k in _REPORT_COLS])
        if cur.rowcount != 1:
            dup += 1
            continue
        acc += 1
        c.execute("INSERT OR IGNORE INTO diag_groups(id, fingerprint, created_at) VALUES(?,?,?)",
                  (group_id(r["fingerprint"]), r["fingerprint"], rec))
    prune(c, now)
    return {"accepted": acc, "duplicates": dup, "rejected": rej}


def prune(c, now: Optional[datetime] = None) -> int:
    """Retention: reports older than RETENTION_DAYS (received) go, then groups without reports; hard row cap."""
    n = c.execute("DELETE FROM diag_reports WHERE received_at < ?", (_cutoff(now),)).rowcount
    total = c.execute("SELECT COUNT(*) FROM diag_reports").fetchone()[0]
    if total > REPORT_ROWS_CAP:
        n += c.execute("DELETE FROM diag_reports WHERE id IN (SELECT id FROM diag_reports ORDER BY id LIMIT ?)",
                       (total - REPORT_ROWS_CAP,)).rowcount
    if n:
        c.execute("DELETE FROM diag_groups WHERE fingerprint NOT IN (SELECT DISTINCT fingerprint FROM diag_reports)")
    return n


# ---------------------------------------------------------- D2-A: read
def _vkey(v: str):
    return [int(p) if p.isdigit() else p for p in re.split(r"(\d+)", v or "")]


def _group_rows(c, now: Optional[datetime] = None) -> List[dict]:
    if not tables_ready(c):
        return []
    rows = c.execute("SELECT fingerprint, COUNT(*) AS n, MIN(occurred_at) AS first_seen, MAX(occurred_at) AS last_seen, "
                     "MAX(received_at) AS last_received, MAX(id) AS last_id, COUNT(DISTINCT device_id) AS devices, "
                     "GROUP_CONCAT(DISTINCT app_version) AS versions FROM diag_reports WHERE received_at >= ? "
                     "GROUP BY fingerprint", (_cutoff(now),)).fetchall()
    out = []
    for g in rows:
        last = c.execute("SELECT kind, error_type, message, screen FROM diag_reports WHERE id=?", (g["last_id"],)).fetchone()
        grp = c.execute("SELECT id, acked_at FROM diag_groups WHERE fingerprint=?", (g["fingerprint"],)).fetchone()
        acked_at = grp["acked_at"] if grp else None
        out.append({"id": grp["id"] if grp else group_id(g["fingerprint"]), "fingerprint": g["fingerprint"],
                    "kind": last["kind"], "error_type": last["error_type"], "message": last["message"],
                    "screen": last["screen"], "first_seen": g["first_seen"], "last_seen": g["last_seen"],
                    "last_received": g["last_received"], "count": g["n"], "devices": g["devices"],
                    "app_versions": sorted({v for v in (g["versions"] or "").split(",") if v}, key=_vkey),
                    "acked": bool(acked_at and acked_at >= g["last_received"]), "acked_at": acked_at})
    out.sort(key=lambda r: (r["last_seen"] or "", r["last_received"] or ""), reverse=True)
    return out


def list_view(c, now: Optional[datetime] = None) -> dict:
    """{reports: [groups, newest first, acked ones included with acked=true], unacked, total, retention_days}."""
    g = _group_rows(c, now)
    return {"reports": g, "unacked": sum(1 for r in g if not r["acked"]), "total": len(g),
            "retention_days": RETENTION_DAYS}


def _find_group(c, rid: str, now=None) -> Optional[dict]:
    rid = str(rid or "").strip().lower()
    if not re.fullmatch(r"[0-9a-f]{4,12}", rid):
        return None
    hits = [g for g in _group_rows(c, now) if g["id"] == rid or (len(rid) >= 6 and g["id"].startswith(rid))]
    exact = [g for g in hits if g["id"] == rid]
    hits = exact or hits
    return hits[0] if len(hits) == 1 else None


def detail(c, rid: str, now: Optional[datetime] = None) -> Optional[dict]:
    """One group with the latest stack + breadcrumbs, the last occurrences and where it happens."""
    g = _find_group(c, rid, now)
    if g is None:
        return None
    rows = c.execute("SELECT * FROM diag_reports WHERE fingerprint=? AND received_at >= ? ORDER BY id DESC",
                     (g["fingerprint"], _cutoff(now))).fetchall()
    latest = rows[0]
    try:
        crumbs = json.loads(latest["breadcrumbs"] or "[]")
    except ValueError:
        crumbs = []
    cnt = lambda col: [{"value": k, "count": v} for k, v in Counter(r[col] or "-" for r in rows).most_common(10)]  # noqa: E731
    return {**g, "stack": latest["stack"], "breadcrumbs": crumbs,
            "memory": {"free_mb": latest["free_mb"], "total_mb": latest["total_mb"]},
            "occurrences": [{"occurred_at": r["occurred_at"], "received_at": r["received_at"], "kind": r["kind"],
                             "app_version": r["app_version"], "build": r["build"], "android": r["android"],
                             "device_model": r["device_model"], "screen": r["screen"]} for r in rows[:DETAIL_OCCURRENCES]],
            "android_versions": cnt("android"), "device_models": cnt("device_model"), "screens": cnt("screen")}


def ack(c, rid: str, now: Optional[datetime] = None) -> bool:
    g = _find_group(c, rid, now)
    if g is None:
        return False
    c.execute("UPDATE diag_groups SET acked_at=? WHERE id=?", (_iso(now or _now()), g["id"]))
    return True


def ack_all(c, now: Optional[datetime] = None) -> int:
    open_ = [g["id"] for g in _group_rows(c, now) if not g["acked"]]
    ts = _iso(now or _now())
    for gid in open_:
        c.execute("UPDATE diag_groups SET acked_at=? WHERE id=?", (ts, gid))
    return len(open_)


def export_text(c, include_acked: bool = False, now: Optional[datetime] = None) -> str:
    """Plain text, redacted (it is built only from stored, already redacted rows), ready to paste into a chat."""
    now = now or _now()
    groups = [g for g in _group_rows(c, now) if include_acked or not g["acked"]]
    out = [f"GymBuddy problem reports, exported {_iso(now)[:19]}Z ({len(groups)} group(s), "
           f"{'all' if include_acked else 'unacknowledged only'}; redacted, no user content)"]
    if not groups:
        out.append("No problem reports.")
    for g in groups:
        d = detail(c, g["id"], now) or g
        out.append("")
        out.append(f"== [{g['id']}] {g['kind']} {g['error_type'] or '-'}   x{g['count']} on {g['devices']} device(s)"
                   + ("   (acknowledged)" if g["acked"] else ""))
        out.append(f"first {g['first_seen'][:19]}   last {g['last_seen'][:19]}   app versions: "
                   + (", ".join(g["app_versions"]) or "-"))
        out.append(f"screen: {g['screen'] or '-'}   fingerprint: {g['fingerprint']}")
        if d.get("android_versions"):
            out.append("android: " + ", ".join(f"{x['value']} x{x['count']}" for x in d["android_versions"])
                       + "   devices: " + ", ".join(f"{x['value']} x{x['count']}" for x in d["device_models"]))
        out.append(f"message: {g['message'] or '-'}")
        if d.get("stack"):
            out.append("stack (latest):")
            out.extend("    " + ln for ln in d["stack"].splitlines()[:60])
        if d.get("breadcrumbs"):
            out.append("breadcrumbs (oldest first): " + " > ".join(
                f"{b['kind']}:{b['name']}" for b in d["breadcrumbs"]))
        mem = d.get("memory") or {}
        if mem.get("free_mb") is not None:
            out.append(f"memory: {mem['free_mb']} MB free of {mem.get('total_mb') or '?'} MB")
    return "\n".join(out) + "\n"


# ---------------------------------------------------------- D2-B: label corrections
def has_consent(c, user_id: str, headers) -> bool:
    """The server keeps NO consent setting: product-sharing consent lives on the phone (products.py accepts what a
    consenting phone sends). So a label correction is accepted when the phone states the consent on the call
    (header X-GymBuddy-Product-Sharing: on) or the account has already shared product data through the consented
    product path (users.last_contrib_at set by products.py)."""
    try:
        if str(headers.get(CONSENT_HEADER, "")).strip().lower() in ("on", "1", "true", "yes"):
            return True
    except Exception:
        pass
    r = c.execute("SELECT last_contrib_at FROM users WHERE id=?", (user_id,)).fetchone()
    return bool(r and r["last_contrib_at"])


def _val(v):
    """parsed/confirmed values: number | string | null (bools and odd types become null)."""
    if v is None or isinstance(v, bool):
        return None
    if isinstance(v, (int, float)):
        return v if math.isfinite(v) and abs(v) < 1e9 else None
    if isinstance(v, str):
        s = _CTRL.sub(" ", v).strip()[:120]
        return s or None
    return None


def _fields(d) -> Optional[dict]:
    if d is None:
        return {}
    if not isinstance(d, dict) or len(d) > 80:
        return None
    return {k: _val(v) for k, v in d.items() if isinstance(k, str) and FIELD_RE.match(k)}


def clean_correction(it, now: datetime) -> Optional[dict]:
    if not isinstance(it, dict) or _size(it) > CORRECTION_MAX_BYTES:
        return None
    cid = it.get("client_id")
    bc = it.get("barcode")
    if not isinstance(cid, str) or not CLIENT_ID_RE.match(cid.strip()) or not PR.valid_barcode(bc):
        return None
    parsed, confirmed = _fields(it.get("parsed")), _fields(it.get("confirmed"))
    if parsed is None or confirmed is None:
        return None
    corr = it.get("corrected")
    corrected = sorted({f for f in (corr if isinstance(corr, list) else []) if isinstance(f, str) and FIELD_RE.match(f)})[:80]
    photos = []
    for p in (it.get("photos") if isinstance(it.get("photos"), list) else [])[:6]:
        if not isinstance(p, dict):
            continue
        role = p.get("role") if isinstance(p.get("role"), str) and ROLE_RE.match(p.get("role")) else "unknown"
        lines = []
        for ln in (p.get("lines") if isinstance(p.get("lines"), list) else [])[:400]:
            if not isinstance(ln, dict) or not isinstance(ln.get("text"), str):
                continue
            cf = ln.get("conf")
            cf = float(cf) if isinstance(cf, (int, float)) and not isinstance(cf, bool) and math.isfinite(cf) and 0 <= cf <= 1 else None
            lines.append({"text": _CTRL.sub(" ", ln["text"])[:300], "conf": cf})
        photos.append({"role": role, "lines": lines})
    occ = _parse(it.get("occurred_at"))
    if occ is None or occ > now + timedelta(days=1):
        occ = now
    clean_s = lambda x, n: re.sub(r"[^\w.+\- ]", "_", x.strip())[:n] if isinstance(x, str) else ""  # noqa: E731
    return {"client_id": cid.strip(), "barcode": bc, "app_version": clean_s(it.get("app_version"), 24),
            "engine": clean_s(it.get("engine"), 40), "photos": photos, "parsed": parsed, "confirmed": confirmed,
            "corrected": corrected, "occurred_at": _iso(occ)}


def ingest_corrections(c, user_id: str, items: list, now: Optional[datetime] = None) -> dict:
    """-> {accepted, duplicates, rejected}. No user or device is stored; the dedupe key is one-way."""
    now = now or _now()
    acc = dup = rej = 0
    for it in items:
        r = clean_correction(it, now)
        if r is None:
            rej += 1
            continue
        key = hashlib.sha256(f"gymbuddy-lc|{user_id}|{r['client_id']}".encode("utf-8")).hexdigest()
        cur = c.execute("INSERT OR IGNORE INTO label_corrections(dedupe_key, barcode, app_version, engine, photos, parsed, "
                        "confirmed, corrected, occurred_at, received_at) VALUES(?,?,?,?,?,?,?,?,?,?)",
                        (key, r["barcode"], r["app_version"], r["engine"], json.dumps(r["photos"], ensure_ascii=False),
                         json.dumps(r["parsed"], ensure_ascii=False), json.dumps(r["confirmed"], ensure_ascii=False),
                         json.dumps(r["corrected"]), r["occurred_at"], _iso(now)))
        if cur.rowcount == 1:
            acc += 1
        else:
            dup += 1
    total = c.execute("SELECT COUNT(*) FROM label_corrections").fetchone()[0]
    if total > CORR_ROWS_CAP:
        c.execute("DELETE FROM label_corrections WHERE id IN (SELECT id FROM label_corrections ORDER BY id LIMIT ?)",
                  (total - CORR_ROWS_CAP,))
    return {"accepted": acc, "duplicates": dup, "rejected": rej}


def corrections_summary(c) -> dict:
    if not tables_ready(c):
        return {"records": 0, "labels": 0, "latest_at": None}
    r = c.execute("SELECT COUNT(*) AS n, COUNT(DISTINCT barcode) AS b, MAX(received_at) AS last FROM label_corrections").fetchone()
    return {"records": r["n"], "labels": r["b"], "latest_at": r["last"]}


# ---------------------------------------------------------- D2-B: accuracy
_NUMUNIT = re.compile(r"^\s*([0-9]+(?:[.,][0-9]+)?|[.,][0-9]+)\s*([a-zA-Zµ%]+)?\s*$")


def canon(v) -> str:
    if isinstance(v, bool) or v is None:
        return ""
    if isinstance(v, (int, float)):
        return ("%.6f" % v).rstrip("0").rstrip(".") if v != int(v) else str(int(v))
    return re.sub(r"\s+", " ", str(v).strip())


def same(a, b) -> bool:
    if isinstance(a, (int, float)) and isinstance(b, (int, float)) and not isinstance(a, bool) and not isinstance(b, bool):
        return abs(a - b) <= 1e-9 * max(1.0, abs(a), abs(b))
    return canon(a).lower() == canon(b).lower()


def _pair(x: str, y: str) -> str:
    a, b = sorted((x, y))
    return f"{a}<->{b}"


def confusions(read, truth) -> List[str]:
    """What went wrong between a read value and the confirmed one: unit swaps (l<->ml), lost decimal points, and
    character confusions at the same position (6<->9, 1<->7, 0<->O ...)."""
    sa, sb = canon(read), canon(truth)
    out: List[str] = []
    ma, mb = _NUMUNIT.match(sa), _NUMUNIT.match(sb)
    if ma and mb:
        ua, ub = (ma.group(2) or "").lower(), (mb.group(2) or "").lower()
        if ua != ub and ua and ub:
            out.append(_pair(ua, ub))
        sa, sb = ma.group(1).replace(",", "."), mb.group(1).replace(",", ".")
        try:
            if float(sa) == float(sb):
                return out
        except ValueError:
            pass
    if sa == sb:
        return out
    if sa.replace(".", "").lstrip("0") == sb.replace(".", "").lstrip("0") and sa.replace(".", "") != "":
        out.append("decimal point")
        return out
    if len(sa) == len(sb):
        out.extend(_pair(x, y) for x, y in zip(sa, sb) if x != y)
    elif abs(len(sa) - len(sb)) == 1:
        out.append("digit missing/extra")
    else:
        out.append("other")
    return out


def _pct(n: int, d: int) -> Optional[float]:
    return round(100.0 * n / d, 1) if d else None


def compute_accuracy(records: Iterable[dict], top: int = 15) -> dict:
    """records: dicts with barcode, parsed, confirmed, corrected, occurred_at. Per field a verdict per record:
    'right' (read and equal to the confirmed value, not marked corrected), 'corrected' (read but changed or cleared by
    the user, or marked corrected), 'empty' (not read, the user filled it). Fields empty on both sides are skipped."""
    fields: dict = {}
    months: dict = {}
    conf = Counter()
    labels: dict = {}
    n = 0
    for r in records:
        n += 1
        p, cf, corr = r.get("parsed") or {}, r.get("confirmed") or {}, set(r.get("corrected") or [])
        lab = labels.setdefault(r.get("barcode") or "?", {"barcode": r.get("barcode") or "?", "records": 0, "right": 0,
                                                            "corrected": 0, "empty": 0, "wrong_fields": Counter()})
        lab["records"] += 1
        mon = months.setdefault((r.get("occurred_at") or "")[:7] or "unknown", {"right": 0, "corrected": 0, "empty": 0})
        for f in sorted(set(p) | set(cf) | corr):
            pv, cv = p.get(f), cf.get(f)
            if pv is None and cv is None:
                continue
            if pv is None:
                v = "empty"
            elif f in corr or cv is None or not same(pv, cv):
                v = "corrected"
                if cv is not None:
                    conf.update(confusions(pv, cv))
            else:
                v = "right"
            fields.setdefault(f, {"right": 0, "corrected": 0, "empty": 0})[v] += 1
            mon[v] += 1
            lab[v] += 1
            if v != "right":
                lab["wrong_fields"][f] += 1

    def row(d):
        t = d["right"] + d["corrected"] + d["empty"]
        return {**d, "total": t, "right_pct": _pct(d["right"], t)}

    per_field = sorted(({"field": f, **row(d)} for f, d in fields.items()), key=lambda x: (-x["total"], x["field"]))
    overall = row({k: sum(d[k] for d in fields.values()) for k in ("right", "corrected", "empty")})
    worst = []
    for lab in labels.values():
        t = lab["right"] + lab["corrected"] + lab["empty"]
        wrong = lab["corrected"] + lab["empty"]
        if wrong:
            worst.append({"barcode": lab["barcode"], "records": lab["records"], "fields": t, "right": lab["right"],
                          "corrected": lab["corrected"], "empty": lab["empty"], "wrong_pct": _pct(wrong, t),
                          "wrong_fields": [f for f, _ in lab["wrong_fields"].most_common(8)]})
    worst.sort(key=lambda x: (-(x["wrong_pct"] or 0), -(x["corrected"] + x["empty"]), x["barcode"]))
    return {"records": n, "labels": len(labels), "overall": overall, "fields": per_field,
            "by_month": [{"month": k, **row(v)} for k, v in sorted(months.items())],
            "confusions": [{"pair": k, "count": v} for k, v in conf.most_common(top)],
            "worst_labels": worst[:10]}


def accuracy(c) -> dict:
    recs = []
    if tables_ready(c):
        for r in c.execute("SELECT barcode, parsed, confirmed, corrected, occurred_at FROM label_corrections ORDER BY id"):
            try:
                recs.append({"barcode": r["barcode"], "parsed": json.loads(r["parsed"] or "{}"),
                             "confirmed": json.loads(r["confirmed"] or "{}"),
                             "corrected": json.loads(r["corrected"] or "[]"), "occurred_at": r["occurred_at"]})
            except ValueError:
                continue
    return compute_accuracy(recs)


def accuracy_text(a: dict) -> str:
    f = lambda v: "-" if v is None else f"{v:g}%"  # noqa: E731
    out = [f"Label reading accuracy: {a['records']} confirmed reading(s) of {a['labels']} label(s)"]
    if not a["records"]:
        out.append("No label corrections yet (they arrive from phones that share product data).")
        return "\n".join(out) + "\n"
    o = a["overall"]
    out.append(f"Overall: {o['right']} read right, {o['corrected']} corrected, {o['empty']} left empty "
               f"({f(o['right_pct'])} right of {o['total']} fields)")
    out.append("")
    out.append(f"{'field':<22}{'right':>7}{'corrected':>11}{'empty':>7}{'total':>7}{'right %':>9}")
    for r in a["fields"]:
        out.append(f"{r['field']:<22}{r['right']:>7}{r['corrected']:>11}{r['empty']:>7}{r['total']:>7}{f(r['right_pct']):>9}")
    if len(a["by_month"]) > 0:
        out.append("")
        out.append("Over time (month: right / corrected / empty, right %):")
        for m_ in a["by_month"]:
            out.append(f"  {m_['month']:<8} {m_['right']} / {m_['corrected']} / {m_['empty']}   {f(m_['right_pct'])}")
    out.append("")
    out.append("Common confusions (read <-> confirmed): " + (", ".join(
        f"{c_['pair']} x{c_['count']}" for c_ in a["confusions"]) or "none"))
    out.append("")
    out.append("Worst labels:" if a["worst_labels"] else "Worst labels: none (every field was read right)")
    for w in a["worst_labels"]:
        out.append(f"  {w['barcode']:<14} {f(w['wrong_pct'])} wrong of {w['fields']} fields in {w['records']} reading(s): "
                   + ", ".join(w["wrong_fields"]))
    return "\n".join(out) + "\n"


# ---------------------------------------------------------- read-only access (CLI / MCP, server stopped)
def open_ro():
    """Read-only connection to the database file (FileNotFoundError when there is none)."""
    if not T.DB_PATH.is_file():
        raise FileNotFoundError(str(T.DB_PATH))
    return _DB.connect(T.DB_PATH, read_only=True, timeout=5, busy_timeout_ms=5000)


# ---------------------------------------------------------- HTTP (phones, /admin; /control lives in control.py)
def _m():
    import main
    return main


def server_list() -> dict:
    m = _m()
    with m._lock, m.db() as c:
        prune(c)
        return list_view(c)


def server_detail(rid: str) -> dict:
    from fastapi import HTTPException
    with _m().db() as c:
        d = detail(c, rid)
    if d is None:
        raise HTTPException(404, "no such report")
    return d


def server_ack(rid: str) -> dict:
    from fastapi import HTTPException
    m = _m()
    with m._lock, m.db() as c:
        ok = ack(c, rid)
    if not ok:
        raise HTTPException(404, "no such report")
    log.info("problem report group acknowledged")
    return {"ok": True}


def server_ack_all() -> dict:
    m = _m()
    with m._lock, m.db() as c:
        n = ack_all(c)
    log.info("problem reports acknowledged: %d group(s)", n)
    return {"ok": True, "acked": n}


async def _json_body(request, key: str, cap: int):
    m = _m()
    try:
        body = await request.json()
    except Exception:
        raise m.ApiError(400, "bad_request", "body must be JSON")
    items = body.get(key) if isinstance(body, dict) else None
    if not isinstance(items, list):
        raise m.ApiError(400, "bad_request", f"{key} must be a list")
    if len(items) > cap:
        raise m.ApiError(400, "too_many", f"at most {cap} {key} per request")
    return items


def _rate(key, spec, message: str) -> None:
    m = _m()
    wait = m.limiter.hit(key, spec[0], spec[1])
    if wait:
        raise m.ApiError(429, "rate_limited", message, {"Retry-After": str(wait)})


def make_router(user_dep, db, lock):
    """Phone routes. `user_dep` = main.sync_user (Bearer device token, 401 / device_revoked, min-build 426)."""
    from fastapi import APIRouter, Depends, Request
    r = APIRouter(prefix="/api")

    @r.post("/diagnostics")
    async def post_diagnostics(request: Request, user: dict = Depends(user_dep)):
        _rate(("diag", user.get("device_id") or user["id"]), DIAG_RATE,
              "too many problem reports from this phone, try again later")
        items = await _json_body(request, "reports", MAX_REPORTS)
        _known_secrets()   # warm the address cache (may ask Tailscale/the tunnel) BEFORE taking the write lock
        with lock, db() as c:
            res = ingest_reports(c, user.get("device_id") or ("user:" + user["id"]), items)
        log.info("problem reports received: %d accepted, %d duplicates, %d rejected",
                 res["accepted"], res["duplicates"], res["rejected"])   # counts only, never a body
        return res

    @r.post("/label-corrections")
    async def post_label_corrections(request: Request, user: dict = Depends(user_dep)):
        _rate(("labelcorr", user["id"]), CORR_RATE, "too many label corrections, try again later")
        with db() as c:
            ok = has_consent(c, user["id"], request.headers)
        if not ok:
            raise _m().ApiError(403, "no_consent", "label corrections are accepted only when sharing product data "
                                                   "with this server is switched on in the app")
        items = await _json_body(request, "records", MAX_CORRECTIONS)
        with lock, db() as c:
            res = ingest_corrections(c, user["id"], items)
        log.info("label corrections received: %d accepted, %d duplicates, %d rejected",
                 res["accepted"], res["duplicates"], res["rejected"])
        return res

    return r


def make_admin_router(guard):
    """Loopback + admin token (the existing guard). Mirrors /control/reports and adds export + label accuracy."""
    from fastapi import APIRouter, Depends
    r = APIRouter(prefix="/admin", dependencies=[Depends(guard)])

    @r.get("/reports")
    def admin_reports():
        return server_list()

    @r.get("/reports/export")
    def admin_reports_export(all: bool = False):
        with _m().db() as c:
            return {"text": export_text(c, include_acked=all)}

    @r.post("/reports/ack_all")
    def admin_reports_ack_all():
        return server_ack_all()

    @r.get("/reports/{rid}")
    def admin_report(rid: str):
        return server_detail(rid)

    @r.post("/reports/{rid}/ack")
    def admin_report_ack(rid: str):
        return server_ack(rid)

    @r.get("/label-corrections")
    def admin_corrections():
        with _m().db() as c:
            return corrections_summary(c)

    @r.get("/label-corrections/accuracy")
    def admin_corrections_accuracy():
        with _m().db() as c:
            return accuracy(c)

    return r
