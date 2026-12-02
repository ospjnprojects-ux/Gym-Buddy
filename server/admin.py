"""GymBuddy control API (/admin/*), client tracking and the in-memory log buffer.

Every /admin route requires BOTH a loopback client address AND the X-Admin-Token header matching
the contents of <data>/admin_token. Installed into main.app via install(app)."""
import collections
import gc
import hashlib
import hmac
import json
import logging
import os
import re
import secrets
import threading
import time
from datetime import datetime, timedelta, timezone
from typing import Optional

from fastapi import APIRouter, BackgroundTasks, Depends, Header, HTTPException, Request
from pydantic import BaseModel

import main as m  # circular on purpose: only attributes are used, at call time
import account
import control
import db as _DB
import mcp_tools as T
import media
import products
import service
import food_ref
import food_review
import vault
import logbook
import labels
import reports

TOKEN_PATH = T.DATA / "admin_token"
LOOPBACK = {"127.0.0.1", "::1"}
# Reverse-proxy / tunnel headers: a request that carries any of them was forwarded by something, so it is
# not a genuine local admin call (defence in depth in case the server is ever exposed publicly).
# (v0.10.1: the full list, incl. every Tailscale-* header that Funnel adds, lives in main.FORWARD_HEADERS.)
FORWARD_HEADERS = ("x-forwarded-for", "x-forwarded-host", "x-forwarded-proto", "x-forwarded-port", "forwarded",
                   "x-real-ip", "cf-connecting-ip", "true-client-ip", "via")
CLIENT_WINDOW_S = 300
START = time.time()
log = logging.getLogger("gymbuddy")


# ---------------------------------------------------------------- admin token
def ensure_admin_token() -> None:
    T.DATA.mkdir(parents=True, exist_ok=True)
    if not TOKEN_PATH.is_file() or not TOKEN_PATH.read_text(encoding="utf-8").strip():
        TOKEN_PATH.write_text(secrets.token_urlsafe(32), encoding="utf-8")
        log.info("admin token created at %s", TOKEN_PATH)


def _read_token() -> str:
    try:
        return TOKEN_PATH.read_text(encoding="utf-8").strip()
    except OSError:
        return ""


def denied(host: str, header_names, token: Optional[str]) -> bool:
    """True when an /admin request must be refused: the peer is not loopback, ANY proxy/forwarding header
    (X-Forwarded-*, Forwarded, X-Real-IP, CF-Connecting-IP, Via, Tailscale-*, ...) is present, or the
    X-Admin-Token is missing/wrong. One answer for every failure mode."""
    if host not in LOOPBACK or m.headers_proxied(header_names):
        return True
    real = _read_token()
    return not (real and token and hmac.compare_digest(token.encode("utf-8", "replace"), real.encode("utf-8")))


def guard(request: Request, x_admin_token: Optional[str] = Header(None)) -> None:
    host = request.client.host if request.client else ""
    if denied(host, request.headers.keys(), x_admin_token):
        raise HTTPException(403, "forbidden")


router = APIRouter(prefix="/admin", dependencies=[Depends(guard)])


# ------------------------------------------------------------ client tracking
_clients: dict = {}
_user_seen: dict = {}
_clock = threading.Lock()


def _iso(ts: float) -> str:
    return datetime.fromtimestamp(ts, timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")


def _activity(path: str) -> str:
    if path.startswith(("/api/sync", "/api/products", "/api/ingredients", "/api/dishes_ref", "/api/nutrients",
                      "/api/food")):
        return "syncing"
    if path.startswith("/download/"):
        return "updating"
    if path.startswith("/api/version"):
        return "checking"
    if path == "/" or path == "/qr.png":
        return "browsing"
    return "idle"


def _bearer_user(auth: Optional[str]) -> Optional[str]:
    parts = (auth or "").split(None, 1)
    if len(parts) != 2 or parts[0].lower() != "bearer":
        return None
    try:
        with m.db() as c:
            r = c.execute("""SELECT u.username, u.disabled, t.expires_at FROM auth_tokens t
                             JOIN users u ON u.id=t.user_id WHERE t.token_hash=?""",
                          (m.tok_hash(parts[1].strip()),)).fetchone()
    except _DB.Error:
        return None
    if r is None or r["disabled"] or r["expires_at"] < m.now_iso():
        return None
    return r["username"]


def track(request: Request) -> None:
    path = request.url.path
    if path.startswith(("/admin", "/control")):
        return  # the control GUI/CLI and paired control panels are never phone clients
    ip = m.client_ip(request)
    ua = request.headers.get("user-agent", "")[:300]
    dev = request.headers.get("x-gymbuddy-device", "").strip()[:64]
    if ip in LOOPBACK and path == "/api/health" and not dev and not ua.startswith("GymBuddy/"):
        return  # local health probes (CLI/GUI) are not devices
    cid = dev or hashlib.sha1(f"{ip}|{ua}".encode()).hexdigest()[:12]
    kind = "app" if (ua.startswith("GymBuddy/") or dev) else "browser" if "Mozilla" in ua else "other"
    user = _bearer_user(request.headers.get("authorization")) if "authorization" in request.headers else None
    now = time.time()
    with _clock:
        c = _clients.setdefault(cid, {"id": cid, "requests": 0, "username": None,
                                      "app_version": None, "app_build": None})
        mv = re.match(r"GymBuddy/(\S+)", ua)
        if mv:
            c["app_version"] = mv.group(1)  # sticky: pings without the header keep the last known value
        hb = request.headers.get("x-gymbuddy-build", "").strip()
        if re.fullmatch(r"\d{1,9}", hb):
            c["app_build"] = int(hb)
        c.update(kind=kind, ip=ip, user_agent=ua, last_seen=now, activity=_activity(path))
        c["requests"] += 1
        if user:
            c["username"] = user  # sticky: unauthenticated pings (health, version) keep the last known user
            _user_seen[user] = now
        if len(_clients) > 500:
            for k in [k for k, v in _clients.items() if now - v["last_seen"] > 3600]:
                del _clients[k]
            if len(_clients) > 2000:  # an attacker spraying device ids must not grow memory without bound
                for k in sorted(_clients, key=lambda k: _clients[k]["last_seen"])[:len(_clients) - 1000]:
                    del _clients[k]
        if len(_user_seen) > 5000:
            _user_seen.clear()


def active_clients() -> list:
    now = time.time()
    with _clock:
        rows = [dict(v) for v in _clients.values() if now - v["last_seen"] <= CLIENT_WINDOW_S]
    rows.sort(key=lambda v: -v["last_seen"])
    return [{"id": v["id"], "kind": v["kind"], "username": v["username"], "ip": v["ip"],
             "user_agent": v["user_agent"], "last_seen": _iso(v["last_seen"]),
             "activity": v["activity"] if now - v["last_seen"] < 30 else "idle",
             "requests": v["requests"], "app_version": v.get("app_version"),
             "app_build": v.get("app_build")} for v in rows]


# --------------------------------------------------------------------- logs
_PRODUCT_PATH_RE = re.compile(r"/api/products\S*")
_FOOD_REF_RE = re.compile(r"/api/(ingredients|dishes_ref)\S*")  # delta cursors (?since=) are not logged either
_VAULT_PATH_RE = re.compile(r"/api/vault/media/\S*")  # opaque vault ids are never logged either
_TUNNEL_RE = re.compile(r"https://[a-z0-9-]+\.trycloudflare\.com", re.I)  # the tunnel address is a secret-ish


def redact(text: str) -> str:
    """Barcodes and photo roles must never appear next to an IP: /api/products... -> /api/products/*"""
    return _TUNNEL_RE.sub("https://*.trycloudflare.com",
                          _VAULT_PATH_RE.sub("/api/vault/media/*", _FOOD_REF_RE.sub(r"/api/\1/*", _PRODUCT_PATH_RE.sub("/api/products/*", text))))


_SENSITIVE_HINTS = ("/api/products", "/api/ingredients", "/api/dishes_ref", "/api/vault/media/", "trycloudflare")


def _redact_arg(a):
    return redact(a) if isinstance(a, str) else a


class RedactFilter(logging.Filter):
    """On the logger itself (not just the ring), so console/file handlers get redacted lines too.

    ROOT CAUSE of the old 'Logging error ... TypeError: cannot unpack non-iterable NoneType' noise: this filter
    used to set record.args = None after redacting the whole message. uvicorn's AccessFormatter (the console/file
    formatter of uvicorn.access) unpacks record.args as a 5-tuple (client, method, path, http_version, status),
    so every redacted access line (HEAD/GET /api/vault/media/*, /api/products/* ...) made the handler raise.
    Fix: keep the args STRUCTURE and redact the string members in place."""

    def filter(self, record: logging.LogRecord) -> bool:
        try:
            args = record.args
            if isinstance(args, tuple) and args:
                if any(isinstance(a, str) and any(h in a for h in _SENSITIVE_HINTS) for a in args):
                    record.args = tuple(_redact_arg(a) for a in args)
            elif isinstance(args, dict) and args:
                record.args = {k: _redact_arg(v) for k, v in args.items()}
            if isinstance(record.msg, str) and any(h in record.msg for h in _SENSITIVE_HINTS):
                record.msg = redact(record.msg)
        except Exception:
            pass
        return True


class RingHandler(logging.Handler):
    def __init__(self, size: int = 2000):
        super().__init__(logging.INFO)
        self.lines: collections.deque = collections.deque(maxlen=size)
        self.setFormatter(logging.Formatter("%(asctime)s %(levelname)s %(name)s: %(message)s"))

    def emit(self, record: logging.LogRecord) -> None:
        try:
            self.lines.append(logbook.scrub(self.format(record)))
        except Exception:
            pass


ring = RingHandler()


def install(app) -> None:
    ensure_admin_token()
    for name in ("uvicorn.access", "uvicorn.error", "gymbuddy"):
        lg = logging.getLogger(name)
        if not any(isinstance(f, RedactFilter) for f in lg.filters):
            lg.addFilter(RedactFilter())
        if ring not in lg.handlers:
            lg.addHandler(ring)
    log.setLevel(logging.INFO)
    logbook.install()

    @app.middleware("http")
    async def _track(request: Request, call_next):
        try:
            track(request)
        except Exception:
            pass  # tracking must never break a request
        return await call_next(request)

    app.include_router(router)
    app.include_router(control.make_admin_router(guard))  # C1: operators, pairing, devices, remote on/off, audit
    app.include_router(control.router)  # C1: /control/* for paired control devices (never /admin)
    app.include_router(products.make_admin_router(guard, m.db, m._lock, m.now_iso))
    app.include_router(food_ref.make_admin_router(guard, m.db, m._lock, m.now_iso))
    app.include_router(food_review.make_admin_router(guard, m.db))
    app.include_router(vault.make_admin_router(guard, m.db, m._lock, m.now_iso))
    app.include_router(labels.make_admin_router(guard))  # F1.2: label reading + clean product photos
    app.include_router(reports.make_admin_router(guard))  # D2: problem reports + label-reading accuracy
    labels.service().busy_fn = phones_busy
    app.on_event("startup")(labels.start)    # the runner thread (one job at a time, RAM-gated)
    app.on_event("shutdown")(labels.stop)    # a running worker is stopped; its job resumes after restart
    account.install(app)  # finish removing folders of deleted accounts that failed earlier
    log.info("GymBuddy control API ready (data dir %s)", T.DATA)


def phones_busy(window_s: float = 20.0) -> bool:
    """F1.2 'only when idle': a phone synced or downloaded in the last `window_s` seconds."""
    now = time.time()
    with _clock:
        return any(now - v["last_seen"] < window_s and v.get("activity") in ("syncing", "updating")
                   for v in _clients.values())


# ----------------------------------------------------------------- endpoints
def _feedback_new() -> int:
    with m.db() as c:
        return c.execute("SELECT COUNT(*) FROM feedback WHERE deleted=0 AND status='new'").fetchone()[0]


def _media_bytes() -> int:
    with m.db() as c:
        return media.total_bytes(c)


@router.get("/status")
def status():
    v = m.read_version()
    cfg = T.read_config()
    ts = m.tailscale_info()
    return {"running": True, "version": v["version"], "uptime_s": int(time.time() - START),
            "port": m.PORT, "lan_url": f"http://{m.detect_lan_ip()}:{m.PORT}",
            "tailscale": {k: ts[k] for k in ("installed", "state", "ip", "dns_name", "url", "name_url", "funnel")},
            "addresses": m.addresses(),
            "registration": m.registration_state()["mode"],
            "devices_connected": len(active_clients()),
            "feedback_new": _feedback_new(), "media_bytes": _media_bytes(),
            "mcp": {"enabled": cfg["enabled"], "tools": cfg["tools"],
                    "writes_enabled": cfg["writes_enabled"]},
            "apk": {"published": m.APK_PATH.is_file(), "version": v["version"], "build": v["build"]}}


# ------------------------------------------------------------ Cloudflare tunnel (v0.14)
@router.get("/tunnel")
def tunnel_get():
    return m._TUN.status()


@router.post("/tunnel/start")
def tunnel_start():
    return m._TUN.start(m.PORT)


@router.post("/tunnel/stop")
def tunnel_stop():
    return m._TUN.stop()


# ------------------------------------------------- registration + invite codes (v0.10.1)
class RegBody(BaseModel):
    mode: str


@router.get("/registration")
def registration_get():
    st = m.registration_state()
    with m.db() as c:
        n = sum(1 for r in c.execute("SELECT * FROM invites") if m.invite_status(r) == "active")
    return {**st, "modes": list(m.REG_MODES), "active_invites": n}


@router.post("/registration")
def registration_set(body: RegBody):
    if body.mode not in m.REG_MODES:
        raise HTTPException(400, "mode must be open, invite or closed")
    m.update_settings({"registration": body.mode})  # an explicit choice always wins over the default
    log.info("registration mode set to %s", body.mode)
    return registration_get()


class InviteBody(BaseModel):
    label: str = ""
    expires_in_hours: Optional[float] = None


@router.get("/invites")
def invites_list():
    with m.db() as c:
        return [m.invite_view(r) for r in c.execute("SELECT * FROM invites ORDER BY created_at DESC, id")]


@router.post("/invites")
def invites_create(body: Optional[InviteBody] = None):
    body = body or InviteBody()
    exp = None
    if body.expires_in_hours is not None:
        h = body.expires_in_hours
        if not (h == h and 0 < h <= 24 * 365):
            raise HTTPException(400, "expires_in_hours must be between 0 and 8760")
        exp = m.norm_ts((datetime.now(timezone.utc) + timedelta(hours=h)).isoformat())
    label = "".join(ch for ch in body.label if ch >= " ")[:60].strip()
    with m._lock, m.db() as c:
        inv = m.create_invite(c, label, exp)
    log.info("invite created (id %s)", inv["id"])  # the code itself is never logged
    return inv


@router.post("/invites/{iid}/revoke")
@router.delete("/invites/{iid}")
def invites_revoke(iid: str):
    with m._lock, m.db() as c:
        r = c.execute("SELECT * FROM invites WHERE id=?", (iid,)).fetchone()
        if r is None:
            raise HTTPException(404, "no such invite")
        if not r["revoked_at"]:
            c.execute("UPDATE invites SET revoked_at=? WHERE id=?", (m.now_iso(), iid))
        r = c.execute("SELECT * FROM invites WHERE id=?", (iid,)).fetchone()
    log.info("invite %s revoked", iid)
    return m.invite_view(r)


@router.get("/clients")
def clients():
    return active_clients()


def _exit_server() -> None:
    import uvicorn
    time.sleep(0.3)
    servers = [o for o in gc.get_objects() if isinstance(o, uvicorn.Server)]
    if not servers:
        log.warning("shutdown requested but no uvicorn server found")
        return
    log.info("shutdown requested via control API")
    try:
        m._TUN.stop()  # the tunnel is useless without the server; stops by its own PID only
    except Exception:
        pass
    for s in servers:
        s.should_exit = True
    threading.Timer(8.0, lambda: os._exit(0)).start()  # last resort if graceful stop hangs


@router.post("/shutdown")
def shutdown(bg: BackgroundTasks):
    bg.add_task(_exit_server)
    return {"ok": True}


class McpPatch(BaseModel):
    enabled: Optional[bool] = None
    writes_enabled: Optional[bool] = None
    tools: Optional[dict] = None


@router.get("/mcp")
def mcp_get():
    return T.read_config()


@router.post("/mcp")
def mcp_set(body: McpPatch):
    try:
        cfg = T.update_config(body.model_dump(exclude_none=True))
    except ValueError as e:
        raise HTTPException(400, str(e))
    log.info("MCP config updated: enabled=%s writes=%s", cfg["enabled"], cfg["writes_enabled"])
    return cfg


@router.get("/mcp/log")
def mcp_log(n: int = 100):
    return T.read_log(max(1, min(n, 1000)))


# --------------------------------------------------------------------- users
def _user_row(c, uid: str):
    r = c.execute("SELECT id, username FROM users WHERE id=?", (uid,)).fetchone()
    if r is None:
        raise HTTPException(404, "no such user")
    return r


@router.get("/users")
def users():
    with m.db() as c:
        out = []
        for r in c.execute("SELECT * FROM users ORDER BY created_at"):
            cnt = lambda t: c.execute(f"SELECT COUNT(*) FROM {t} WHERE user_id=? AND deleted=0",
                                      (r["id"],)).fetchone()[0]
            sc = T.session_counts(c, r["id"])
            seen = c.execute("SELECT MAX(created_at) FROM auth_tokens WHERE user_id=?",
                             (r["id"],)).fetchone()[0]
            mem = _user_seen.get(r["username"])
            vs = vault.stats_for(c, r["id"])  # numbers only (0.13.0)
            out.append({"vault_items": vs["items"], "vault_bytes": vs["bytes"], "vault_media_bytes": vs["media_bytes"],
                        "vault_last_upload_at": vs["last_upload_at"],
                        "recovery_exists": vault.recovery_summary(c, r["id"])["exists"],
                        "recovery_locked": vault.recovery_summary(c, r["id"])["locked"],
                        "devices": c.execute("SELECT COUNT(*) FROM devices WHERE user_id=? AND revoked_at IS NULL",
                                             (r["id"],)).fetchone()[0],
                        "id": r["id"], "username": r["username"], "created_at": r["created_at"],
                        "last_seen": _iso(mem) if mem else seen,
                        "notes": cnt("notes"), "sessions": sc["sessions"], "planned": sc["planned"],
                        "running": sc["running"], "done": sc["done"], "routines": cnt("routines"),
                        "disabled": bool(r["disabled"]), "contrib_products": r["contrib_products"],
                        "contrib_photos": r["contrib_photos"], "last_contrib_at": r["last_contrib_at"],
                        "feedback_new": c.execute("SELECT COUNT(*) FROM feedback WHERE user_id=? AND deleted=0 "
                                                  "AND status='new'", (r["id"],)).fetchone()[0]})
    return out


class PwBody(BaseModel):
    password: str


class DisabledBody(BaseModel):
    disabled: bool


@router.post("/users/{uid}/reset-password")
def reset_password(uid: str, body: PwBody):
    if not 6 <= len(body.password) <= 256:
        raise HTTPException(400, "password must be 6-256 characters")
    pw = m.hash_pw(body.password)
    with m._lock, m.db() as c:
        u = _user_row(c, uid)
        c.execute("UPDATE users SET pw_hash=? WHERE id=?", (pw, uid))
        c.execute("DELETE FROM auth_tokens WHERE user_id=?", (uid,))  # old sessions must re-login
        vault.revoke_user_devices(c, uid, m.now_iso())
    log.info("password reset for user %s", u["username"])
    return {"ok": True}


@router.post("/users/{uid}/disabled")
def set_disabled(uid: str, body: DisabledBody):
    with m._lock, m.db() as c:
        u = _user_row(c, uid)
        c.execute("UPDATE users SET disabled=? WHERE id=?", (int(body.disabled), uid))
        if body.disabled:
            c.execute("DELETE FROM auth_tokens WHERE user_id=?", (uid,))
            vault.revoke_user_devices(c, uid, m.now_iso())
    log.info("user %s %s", u["username"], "disabled" if body.disabled else "enabled")
    return {"ok": True, "disabled": body.disabled}


class DeleteUserBody(BaseModel):
    confirm: str


def forget_user(username: str) -> None:
    """A deleted account leaves the in-memory client list and 'last seen' table (nothing is persisted there)."""
    with _clock:
        _user_seen.pop(username, None)
        for c in _clients.values():
            if c.get("username") == username:
                c["username"] = None


@router.post("/users/{uid}/delete")
def delete_user(uid: str, body: DeleteUserBody):
    """Delete an account and everything tied to it, exactly like the phone's 'Delete my account'
    (account.py). The server owner's own door: no password, but the typed word."""
    if body.confirm != account.CONFIRM_WORD:
        raise HTTPException(400, "confirm must be DELETE")
    res = account.delete_account(uid, by="server owner")
    if res is None:
        raise HTTPException(404, "no such user")
    return res


# --------------------------------------------------------------------- purge
class PurgeBody(BaseModel):
    scope: str
    user_id: Optional[str] = None
    confirm: bool = False


def _purge_uids(scope: str, user_id: Optional[str]):
    if scope == "all":
        return None
    if scope != "user":
        raise HTTPException(400, "scope must be 'all' or 'user'")
    if not user_id:
        raise HTTPException(400, "user_id required for scope 'user'")
    with m.db() as c:
        _user_row(c, user_id)
    return [user_id]


@router.get("/purge/preview")
def purge_preview(user_id: Optional[str] = None):
    """Counts a purge would delete: one user (user_id) or everyone (omitted)."""
    uids = _purge_uids("user" if user_id else "all", user_id)
    with m.db() as c:
        return media.purge_preview(c, uids)


@router.post("/purge")
def purge(body: PurgeBody):
    if body.confirm is not True:
        raise HTTPException(400, "confirm must be true")
    uids = _purge_uids(body.scope, body.user_id)
    with m._lock, m.db() as c:
        res = media.purge(c, uids)
    log.info("purge executed: scope=%s %s", body.scope, res["deleted"])
    return res


# -------------------------------------------------------------- backup, logs
@router.post("/backup")
def backup():
    dest = service.manual_backup(T.DATA, m.DB_PATH)
    try:
        shown = dest.relative_to(T.BASE.parent).as_posix()
    except ValueError:
        shown = str(dest)
    log.info("backup written: %s", shown)
    return {"path": shown}


@router.get("/backups")
def backups():
    return {"backups": service.list_backups(T.DATA), "keep_daily": service.KEEP_DAILY,
            "last_error": m._BACKUP_JOB.last_error}


@router.get("/logs")
def logs(n: int = 200, level: Optional[str] = None, cat: Optional[str] = None, since: int = 0,
         q: Optional[str] = None):
    """`lines` (plain text ring, unchanged) + L1 structured `events` and `next_seq` (poll with since=next_seq)."""
    n = max(1, min(n, 2000))
    if level is not None and level.upper() not in logbook.LEVELS:
        raise HTTPException(400, "level must be DEBUG, INFO, WARN or ERROR")
    if cat is not None and cat not in logbook.CATS:
        raise HTTPException(400, "cat must be one of " + ", ".join(logbook.CATS))
    events, nxt = logbook.query(n, level, cat, since, q)
    return {"lines": list(ring.lines)[-n:], "events": events, "next_seq": nxt}


@router.get("/errors")
def errors_get():
    return logbook.errors_list()


@router.post("/errors/ack_all")
def errors_ack_all():
    return {"ok": True, "acked": logbook.errors_ack_all()}


@router.get("/errors/{eid}")
def error_get(eid: str):
    e = logbook.error_get(eid)
    if e is None:
        raise HTTPException(404, "no such error")
    return e


@router.post("/errors/{eid}/ack")
def error_ack(eid: str):
    if not logbook.error_ack(eid):
        raise HTTPException(404, "no such error")
    return {"ok": True}


@router.get("/activity")
def activity_get():
    return logbook.activity()


@router.get("/stats")
def stats_get():
    return logbook.stats(len(active_clients()))


# ------------------------------------------------- feedback, check-ins, media
def _voice(raw) -> list:
    try:
        v = json.loads(raw or "[]")
    except ValueError:
        return []
    return v if isinstance(v, list) else []


@router.get("/feedback")
def feedback(user_id: Optional[str] = None, status: Optional[str] = None):
    if status is not None and status not in T.FEEDBACK_STATUSES:
        raise HTTPException(400, "status must be new, seen or done")
    q = ("SELECT f.*, u.username FROM feedback f JOIN users u ON u.id=f.user_id WHERE f.deleted=0")
    a: list = []
    if user_id:
        q += " AND f.user_id=?"
        a.append(user_id)
    if status:
        q += " AND f.status=?"
        a.append(status)
    with m.db() as c:
        rows = c.execute(q + " ORDER BY f.created_at DESC", a).fetchall()
    return [{"user_id": r["user_id"], "username": r["username"], "id": r["id"], "kind": r["kind"],
             "message": r["message"], "voice": _voice(r["voice"]), "app_version": r["app_version"],
             "screen": r["screen"], "created_at": r["created_at"], "status": r["status"]} for r in rows]


class StatusBody(BaseModel):
    status: str


@router.post("/feedback/{user_id}/{fid}/status")
def feedback_status(user_id: str, fid: str, body: StatusBody):
    if body.status not in T.FEEDBACK_STATUSES:
        raise HTTPException(400, "status must be new, seen or done")
    with m._lock, m.db() as c:
        # server_modified (not updated_at) moves so the phone receives the change on its next sync
        n = c.execute("UPDATE feedback SET status=?, server_modified=? WHERE user_id=? AND id=?",
                      (body.status, m.now_iso(), user_id, fid)).rowcount
    if not n:
        raise HTTPException(404, "no such feedback")
    return {"ok": True, "status": body.status}


@router.get("/checkins")
def checkins(user_id: Optional[str] = None, limit: int = 50):
    limit = max(1, min(limit, 500))
    q = ("SELECT w.*, u.username FROM workouts w JOIN users u ON u.id=w.user_id "
         "WHERE w.deleted=0 AND w.extra LIKE '%\"checkin\"%'")
    a: list = []
    if user_id:
        q += " AND w.user_id=?"
        a.append(user_id)
    with m.db() as c:
        rows = c.execute(q + " ORDER BY COALESCE(NULLIF(w.start_at,''), w.date, w.updated_at) DESC", a).fetchall()
    out = []
    for r in rows:
        try:
            ci = T.clean_checkin(json.loads(r["extra"] or "{}").get("checkin"))
        except (ValueError, AttributeError):
            continue
        if not T.checkin_nonempty(ci):
            continue
        out.append({"user_id": r["user_id"], "username": r["username"], "workout_id": r["id"], "name": r["name"],
                    "date": r["date"], "body_weight_kg": ci["body_weight_kg"], "note": ci["note"],
                    "photos": ci["photos"], "voice": ci["voice"], "videos": ci["videos"]})
        if len(out) >= limit:
            break
    return out


@router.get("/media/{user_id}/{mid}")
@router.head("/media/{user_id}/{mid}")
def admin_media(user_id: str, mid: str, request: Request):
    if not media.valid_uid(user_id) or not media.valid_id(mid):
        raise HTTPException(404, "media not found")
    with m.db() as c:
        r = c.execute("SELECT mime FROM media WHERE user_id=? AND id=?", (user_id, mid.lower())).fetchone()
    if r is None:
        raise HTTPException(404, "media not found")
    return media.serve(request, media.path_for(user_id, mid), r["mime"])
