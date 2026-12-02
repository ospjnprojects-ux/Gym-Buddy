"""GymBuddy CONTROL LAYER (ADDENDUM C1, P1.2 - P1.4): operator accounts, device pairing, the /control API, audit.

Three kinds of caller, three doors:
  /admin/*    the owner's own tools on this PC: loopback + admin token + no proxy headers. UNCHANGED, and the only
              place operators are created, pairing codes are made and devices are approved / revoked.
  /control/*  a paired control client (the Windows panel, later Android and an iPad web page). Needs a Bearer
              DEVICE token, a power level (WATCH < CONTROL < FULL) that is re-read from the database on every
              call, and - for anything that is not a local process - remote_control_enabled=true plus the
              transport rules below. It mirrors /admin calls by calling the very same functions; it never
              exposes /admin itself, vault bodies or files from the data folder.
  /api/*      the phones' normal app API (untouched).

Transport rules (see classify()): a request is `local` (loopback peer, no proxy headers), `tunnel` (it carries
proxy/forwarding headers: Cloudflare/Tailscale/any reverse proxy in front of us) or `lan` (any other peer).
local is always allowed; lan and tunnel need remote_control_enabled (default OFF); tunnel must be https
(X-Forwarded-Proto / Cf-Visitor); lan (plain http) additionally needs allow_lan_http (default true).

Secrets: operator passwords are hashed (scrypt, see HASH_NAME) with a unique salt; pairing codes, claim secrets
and device tokens are stored only as SHA-256 hashes; nothing here ever logs a request body, a password, a token,
a code or a salt. Error answers are constant (no user enumeration). main is imported lazily because main imports
admin at its very end and admin imports this module."""
import hashlib
import hmac
import json
import logging
import re
import secrets
import threading
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Callable, List, Optional

from fastapi import APIRouter, BackgroundTasks, Depends, Header, HTTPException, Request
from fastapi.exceptions import RequestValidationError
from fastapi.routing import APIRoute
from pydantic import BaseModel, Field

import db as _DB

log = logging.getLogger("gymbuddy")

# ---------------------------------------------------------------- constants
HASH_NAME = "scrypt"                 # argon2-cffi is NOT installed in the venv; hashlib.scrypt is the fallback
SCRYPT_N, SCRYPT_R, SCRYPT_P, SCRYPT_LEN = 2 ** 15, 8, 1, 32
SCRYPT_MAXMEM = 128 * SCRYPT_N * SCRYPT_R * 2     # 64 MiB: twice what N=2**15,r=8 needs, so it never fails
MIN_PASSWORD = 10
MAX_PASSWORD = 256
LOCK_AFTER = 5                       # failures before the first lock
LOCK_FIRST_S = 60                    # then 60 s, 120 s, 240 s ... doubling, capped
LOCK_MAX_S = 3600
OPERATOR_RE = re.compile(r"^[a-z0-9_.-]{3,32}$")

PAIR_TTL_S = 300                     # a pairing code lives 5 minutes
PAIR_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"   # no 0/O, 1/I/L
PAIR_LEN = 10
PAIR_MAX_ACTIVE = 20
PENDING_TTL_S = 24 * 3600            # an unapproved device request is forgotten after a day

LEVELS = {"watch": 1, "control": 2, "full": 3}
TOKEN_PREFIX = "gbc_"
TOKEN_MAX_LEN = 200

RATE_IP = (240, 60)                  # control requests per client address (not for local processes)
RATE_DEVICE = (120, 60)              # per device token
RATE_PAIR = (10, 600)                # pair + claim attempts per address
RATE_FAIL = (20, 300)                # failed authentications per address, then 429
RATE_CODE_FAIL_GLOBAL = (60, 3600)   # bad pairing codes from everywhere together (brute-force brake)
DEVICE_TOUCH_S = 60
AUDIT_KEEP = 50000
AUDIT_MAX_N = 500

_plock = threading.Lock()            # serialises operator password checks so failure counters cannot be raced
_clock: Callable[[], datetime] = lambda: datetime.now(timezone.utc)   # tests patch this (lockout, expiry)


# ----------------------------------------------------------------- helpers
def _m():
    import main
    return main


def _A():
    import admin
    return admin


def _now() -> datetime:
    return _clock()


def _iso(d: datetime) -> str:
    return d.astimezone(timezone.utc).isoformat(timespec="microseconds").replace("+00:00", "Z")


def _parse(s: Optional[str]) -> Optional[datetime]:
    if not s:
        return None
    try:
        d = datetime.fromisoformat(str(s).replace("Z", "+00:00"))
    except ValueError:
        return None
    return d if d.tzinfo else d.replace(tzinfo=timezone.utc)


def sha(s: str, salt: str = "") -> str:
    return hashlib.sha256((salt + s).encode("utf-8")).hexdigest()


def _err(status: int, code: str, message: str, headers: Optional[dict] = None):
    return _m().ApiError(status, code, message, headers)


# --------------------------------------------------------- password hashing
def hash_password(pw: str) -> str:
    """scrypt$N$r$p$salt_hex$hash_hex - self-describing so the cost can be raised later; unique 16-byte salt."""
    salt = secrets.token_bytes(16)
    h = hashlib.scrypt(pw.encode("utf-8"), salt=salt, n=SCRYPT_N, r=SCRYPT_R, p=SCRYPT_P,
                       maxmem=SCRYPT_MAXMEM, dklen=SCRYPT_LEN)
    return f"{HASH_NAME}${SCRYPT_N}${SCRYPT_R}${SCRYPT_P}${salt.hex()}${h.hex()}"


def verify_password(pw: str, stored: str) -> bool:
    """Constant-time compare of the derived key. Never raises."""
    try:
        name, n, r, p, salt, h = stored.split("$")
        n, r, p = int(n), int(r), int(p)
        if name != HASH_NAME or n < SCRYPT_N or n > 2 ** 22 or n & (n - 1) or not (1 <= r <= 32) or not (1 <= p <= 16):
            return False
        want = bytes.fromhex(h)
        got = hashlib.scrypt(pw.encode("utf-8"), salt=bytes.fromhex(salt), n=n, r=r, p=p,
                             maxmem=128 * n * r * 2 + 1024 * 1024, dklen=len(want))
        return hmac.compare_digest(got, want)
    except Exception:
        return False


_DUMMY_HASH: Optional[str] = None


def _dummy_hash() -> str:
    """Verified against when the operator / code is unknown so every attempt costs one scrypt."""
    global _DUMMY_HASH
    if _DUMMY_HASH is None:
        _DUMMY_HASH = hash_password(secrets.token_urlsafe(16))
    return _DUMMY_HASH


def password_problem(pw) -> Optional[str]:
    if not isinstance(pw, str) or len(pw) < MIN_PASSWORD:
        return f"password must be at least {MIN_PASSWORD} characters"
    if len(pw) > MAX_PASSWORD:
        return f"password must be at most {MAX_PASSWORD} characters"
    if len(set(pw)) < 4:
        return "password is too repetitive"
    return None


def lock_seconds(failed: int) -> int:
    """0 below LOCK_AFTER failures, then 60 s, 120 s, 240 s ... capped at one hour."""
    if failed < LOCK_AFTER:
        return 0
    return min(LOCK_FIRST_S * 2 ** (failed - LOCK_AFTER), LOCK_MAX_S)


# ------------------------------------------------------------------- schema
OPERATORS_DDL = """CREATE TABLE IF NOT EXISTS operators (
    id TEXT PRIMARY KEY, name TEXT NOT NULL UNIQUE, pw_hash TEXT NOT NULL, created_at TEXT NOT NULL,
    disabled INTEGER NOT NULL DEFAULT 0, failed_count INTEGER NOT NULL DEFAULT 0, locked_until TEXT)"""
PAIRINGS_DDL = """CREATE TABLE IF NOT EXISTS control_pairings (
    code_hash TEXT PRIMARY KEY, created_at TEXT NOT NULL, expires_at TEXT NOT NULL, used_at TEXT)"""
DEVICES_DDL = """CREATE TABLE IF NOT EXISTS control_devices (
    id TEXT PRIMARY KEY, operator_id TEXT NOT NULL, name TEXT NOT NULL, requested_level TEXT NOT NULL,
    level TEXT, status TEXT NOT NULL DEFAULT 'pending', claim_hash TEXT, token_hash TEXT UNIQUE,
    created_at TEXT NOT NULL, approved_at TEXT, claimed_at TEXT, last_seen_at TEXT, revoked_at TEXT)"""
AUDIT_DDL = """CREATE TABLE IF NOT EXISTS control_audit (
    id INTEGER PRIMARY KEY AUTOINCREMENT, ts TEXT NOT NULL, device_id TEXT, operator_id TEXT,
    method TEXT NOT NULL, route TEXT NOT NULL, status INTEGER NOT NULL, client_kind TEXT NOT NULL)"""


def migrate(c) -> None:
    """Called by main.init_db inside its transaction. New tables only; nothing existing is touched."""
    for ddl in (OPERATORS_DDL, PAIRINGS_DDL, DEVICES_DDL, AUDIT_DDL):
        c.execute(ddl)


# ------------------------------------------------------------------ settings
def remote_enabled() -> bool:
    return _m().read_settings().get("remote_control_enabled") is True


def lan_http_allowed() -> bool:
    return _m().read_settings().get("allow_lan_http") is not False   # default true (home Wi-Fi)


def settings_view() -> dict:
    return {"remote_control_enabled": remote_enabled(), "allow_lan_http": lan_http_allowed()}


# ----------------------------------------------------------------- operators
def _op_view(r) -> dict:
    return {"id": r["id"], "name": r["name"], "created_at": r["created_at"], "disabled": bool(r["disabled"]),
            "failed_count": r["failed_count"], "locked_until": r["locked_until"]}


def norm_operator(name) -> str:
    return str(name or "").strip().lower()


def create_operator(name, password) -> dict:
    """Raises ValueError(message) for a bad name / password / duplicate. Caller must be a loopback admin call."""
    name = norm_operator(name)
    if not OPERATOR_RE.match(name):
        raise ValueError("operator name must be 3-32 characters: a-z 0-9 . _ -")
    prob = password_problem(password)
    if prob:
        raise ValueError(prob)
    pw = hash_password(password)  # slow: before the lock
    m = _m()
    with m._lock, m.db() as c:
        if c.execute("SELECT 1 FROM operators WHERE name=?", (name,)).fetchone():
            raise ValueError("an operator with that name already exists")
        c.execute("INSERT INTO operators(id,name,pw_hash,created_at) VALUES(?,?,?,?)",
                  (secrets.token_hex(8), name, pw, _iso(_now())))
        r = c.execute("SELECT * FROM operators WHERE name=?", (name,)).fetchone()
    log.info("operator created: %s", name)
    return _op_view(r)


def list_operators() -> List[dict]:
    with _m().db() as c:
        return [_op_view(r) for r in c.execute("SELECT * FROM operators ORDER BY created_at, name")]


def set_operator_disabled(name, disabled: bool) -> dict:
    m = _m()
    with m._lock, m.db() as c:
        r = c.execute("SELECT * FROM operators WHERE name=?", (norm_operator(name),)).fetchone()
        if r is None:
            raise LookupError("no such operator")
        c.execute("UPDATE operators SET disabled=? WHERE id=?", (int(bool(disabled)), r["id"]))
        r = c.execute("SELECT * FROM operators WHERE id=?", (r["id"],)).fetchone()
    log.info("operator %s %s", r["name"], "disabled" if disabled else "enabled")
    return _op_view(r)


# ------------------------------------------------------------------- pairing
def norm_code(code) -> str:
    return re.sub(r"[\s-]", "", str(code or "")).upper()


def _code_hash(code: str) -> str:
    return sha(norm_code(code), "gymbuddy-pair:")


def create_pairing() -> dict:
    """One-time pairing code, valid PAIR_TTL_S seconds, single use. Only its hash is stored."""
    m = _m()
    now = _now()
    code = "".join(secrets.choice(PAIR_ALPHABET) for _ in range(PAIR_LEN))
    with m._lock, m.db() as c:
        c.execute("DELETE FROM control_pairings WHERE expires_at < ?", (_iso(now - timedelta(days=1)),))
        c.execute("DELETE FROM control_devices WHERE status='pending' AND created_at < ?",
                  (_iso(now - timedelta(seconds=PENDING_TTL_S)),))
        active = c.execute("SELECT COUNT(*) FROM control_pairings WHERE used_at IS NULL AND expires_at > ?",
                           (_iso(now),)).fetchone()[0]
        if active >= PAIR_MAX_ACTIVE:
            raise ValueError("too many open pairing codes; wait for them to expire")
        c.execute("INSERT INTO control_pairings(code_hash,created_at,expires_at) VALUES(?,?,?)",
                  (_code_hash(code), _iso(now), _iso(now + timedelta(seconds=PAIR_TTL_S))))
    pretty = code[:5] + "-" + code[5:]
    addrs = [a["url"] for a in m.addresses()]
    payload = {"v": 1, "addresses": addrs, "code": code}
    log.info("pairing code created (valid %d s)", PAIR_TTL_S)  # the code itself is never logged
    return {"code": pretty, "expires_in_s": PAIR_TTL_S, "expires_at": _iso(now + timedelta(seconds=PAIR_TTL_S)),
            "addresses": addrs, "qr_payload": json.dumps(payload, separators=(",", ":"))}


def _pairing_valid(c, code: str) -> bool:
    r = c.execute("SELECT expires_at, used_at FROM control_pairings WHERE code_hash=?", (_code_hash(code),)).fetchone()
    return bool(r and not r["used_at"] and r["expires_at"] > _iso(_now()))


def _fail_pair():
    return _err(403, "pairing_failed", "pairing failed")   # one answer for every reason


def pair(code, operator, password, device_name, level, auto_approve: bool) -> dict:
    """Operator login + pairing in one step. Constant error for every failure (bad/used/expired code, unknown or
    disabled or locked operator, wrong password). Exactly one scrypt runs whatever the input. A wrong password
    counts against the operator (lockout) only when the pairing code itself was valid, so strangers who do not
    hold a code can neither guess passwords nor lock an operator out."""
    m = _m()
    name = norm_operator(operator)
    level = str(level or "watch").lower()
    if level not in LEVELS:
        level = "watch"
    dev_name = _m()._V.clean_device_name(device_name)
    now = _now()
    with _plock:
        with m.db() as c:
            code_ok = _pairing_valid(c, code)
            op = c.execute("SELECT * FROM operators WHERE name=?", (name,)).fetchone()
        usable = bool(op and code_ok)
        pw_ok = verify_password(password if isinstance(password, str) else "", op["pw_hash"] if usable else _dummy_hash())
        if not code_ok:
            raise _fail_pair()
        if op is None or op["disabled"]:
            raise _fail_pair()
        locked = _parse(op["locked_until"])
        if locked and locked > now:
            raise _fail_pair()
        if not pw_ok:
            fails = op["failed_count"] + 1
            until = lock_seconds(fails)
            with m._lock, m.db() as c:
                c.execute("UPDATE operators SET failed_count=?, locked_until=? WHERE id=?",
                          (fails, _iso(now + timedelta(seconds=until)) if until else None, op["id"]))
            log.warning("operator login failed (%d in a row)", fails)
            raise _fail_pair()
        with m._lock, m.db() as c:
            c.execute("UPDATE operators SET failed_count=0, locked_until=NULL WHERE id=?", (op["id"],))
            if c.execute("UPDATE control_pairings SET used_at=? WHERE code_hash=? AND used_at IS NULL AND expires_at>?",
                         (_iso(now), _code_hash(code), _iso(now))).rowcount != 1:
                raise _fail_pair()  # raced: somebody else used it first
            did = secrets.token_hex(8)
            claim = secrets.token_urlsafe(24)
            out = {"device_id": did, "claim_secret": claim, "status": "pending", "level": None}
            if auto_approve:
                token = TOKEN_PREFIX + secrets.token_urlsafe(32)
                c.execute("INSERT INTO control_devices(id,operator_id,name,requested_level,level,status,claim_hash,"
                          "token_hash,created_at,approved_at,claimed_at) VALUES(?,?,?,?,?,'approved',NULL,?,?,?,?)",
                          (did, op["id"], dev_name, level, level, sha(token), _iso(now), _iso(now), _iso(now)))
                out.update(status="approved", level=level, token=token)
                out.pop("claim_secret")
            else:
                c.execute("INSERT INTO control_devices(id,operator_id,name,requested_level,status,claim_hash,created_at) "
                          "VALUES(?,?,?,?,'pending',?,?)", (did, op["id"], dev_name, level, sha(claim), _iso(now)))
    log.info("device paired (%s, requested %s)", "approved on this PC" if auto_approve else "awaiting approval", level)
    return out


def claim(device_id, secret) -> dict:
    """The paired client polls this. pending -> {status: pending}; approved and not yet claimed -> the device token
    exactly once. Anything else (wrong secret, unknown, revoked, already claimed) -> one constant 403."""
    m = _m()
    did = str(device_id or "")[:64]
    sec = str(secret or "")[:200]
    with m._lock, m.db() as c:
        r = c.execute("SELECT d.*, o.disabled AS op_disabled FROM control_devices d "
                      "JOIN operators o ON o.id=d.operator_id WHERE d.id=?", (did,)).fetchone()
        want = r["claim_hash"] if r is not None and r["claim_hash"] else sha("no-such-claim")
        same = hmac.compare_digest(sha(sec).encode(), want.encode())
        if r is None or not same or r["op_disabled"] or r["status"] == "revoked":
            raise _err(403, "forbidden", "not available")
        if r["status"] == "pending":
            return {"status": "pending"}
        if r["token_hash"]:
            raise _err(403, "forbidden", "not available")  # the token was already handed out once
        token = TOKEN_PREFIX + secrets.token_urlsafe(32)
        now = _iso(_now())
        c.execute("UPDATE control_devices SET token_hash=?, claimed_at=?, claim_hash=NULL, last_seen_at=? WHERE id=?",
                  (sha(token), now, now, did))
    log.info("device token issued")
    return {"status": "approved", "level": r["level"], "token": token, "device_id": did}


def _dev_view(r) -> dict:
    return {"id": r["id"], "name": r["name"], "operator": r["operator"], "status": r["status"],
            "level": r["level"], "requested_level": r["requested_level"], "created_at": r["created_at"],
            "approved_at": r["approved_at"], "claimed": bool(r["claimed_at"]), "last_seen_at": r["last_seen_at"],
            "revoked_at": r["revoked_at"]}


_DEV_SELECT = ("SELECT d.*, o.name AS operator FROM control_devices d JOIN operators o ON o.id=d.operator_id")


def list_devices() -> List[dict]:
    with _m().db() as c:
        return [_dev_view(r) for r in c.execute(_DEV_SELECT + " ORDER BY d.created_at DESC")]


def _find_device(c, ref: str):
    ref = (ref or "").strip().lower()
    rows = c.execute(_DEV_SELECT + " WHERE d.id=? OR (? != '' AND d.id LIKE ? ESCAPE '\\')",
                     (ref, ref if len(ref) >= 4 else "", re.sub(r"[%_\\]", "", ref) + "%")).fetchall()
    exact = [r for r in rows if r["id"] == ref]
    rows = exact or rows
    if not rows:
        raise LookupError("no such device")
    if len(rows) > 1:
        raise ValueError("that id matches more than one device; type more of it")
    return rows[0]


def approve_device(ref: str, level: Optional[str] = None) -> dict:
    m = _m()
    if level is not None and str(level).lower() not in LEVELS:
        raise ValueError("level must be watch, control or full")
    with m._lock, m.db() as c:
        r = _find_device(c, ref)
        if r["status"] != "pending":
            raise ValueError(f"that device is {r['status']}, not pending")
        lv = str(level or r["requested_level"]).lower()
        c.execute("UPDATE control_devices SET status='approved', level=?, approved_at=? WHERE id=?",
                  (lv, _iso(_now()), r["id"]))
        r = c.execute(_DEV_SELECT + " WHERE d.id=?", (r["id"],)).fetchone()
    log.info("device %s approved at level %s", r["id"], lv)
    return _dev_view(r)


def revoke_device(ref: str) -> dict:
    """Takes effect on the very next call: the token lookup requires status='approved'."""
    m = _m()
    with m._lock, m.db() as c:
        r = _find_device(c, ref)
        if r["status"] != "revoked":
            c.execute("UPDATE control_devices SET status='revoked', revoked_at=? WHERE id=?", (_iso(_now()), r["id"]))
        r = c.execute(_DEV_SELECT + " WHERE d.id=?", (r["id"],)).fetchone()
    log.info("device %s revoked", r["id"])
    return _dev_view(r)


# ------------------------------------------------------------ authentication
def classify(request: Request) -> tuple:
    """-> (kind, https). `tunnel` = the request carries proxy/forwarding headers (Cloudflare, Tailscale, any reverse
    proxy). The headers decide, not the socket peer: uvicorn (proxy-headers on by default) rewrites the peer address
    of a request that comes through a local proxy to the real client's address, so the peer cannot be trusted to
    tell a tunnel from a LAN device. `local` = loopback peer and no proxy header; `lan` = any other peer without one.
    https is true only when every https signal present (X-Forwarded-Proto chain, Cf-Visitor) says https.
    Known limit: a device on the home network can add such headers itself; it gains nothing it could not do with a
    valid token, it only skips the 'plain http on the LAN' switch for itself."""
    m = _m()
    host = request.client.host if request.client else ""
    if not m.request_proxied(request):
        return ("local" if host in m.LOOPBACK else "lan"), False
    xfp = request.headers.get("x-forwarded-proto")
    cfv = request.headers.get("cf-visitor")
    signals = []
    if xfp is not None:
        signals.append(all(p.strip().lower() == "https" for p in xfp.split(",")))
    if cfv is not None:
        signals.append('"scheme":"https"' in cfv.replace(" ", "").lower())
    return "tunnel", bool(signals) and all(signals)


def _ip(request: Request) -> str:
    return _m().client_ip(request)


def _limit(request: Request, name: str, spec: tuple, key=None) -> None:
    m = _m()
    wait = m.limiter.hit((name, key if key is not None else _ip(request)), spec[0], spec[1])
    if wait:
        raise _err(429, "rate_limited", "too many requests, try again later", {"Retry-After": str(wait)})


def gate(request: Request) -> str:
    """Transport policy + per-address limits, run before anything else on every /control call (also the unauthenticated
    pair/claim ones). Returns the client kind."""
    m = _m()
    kind, https = classify(request)
    request.state.ctl_kind = kind
    if kind != "local":
        if not remote_enabled():
            raise _err(403, "forbidden", "not available")
        if kind == "tunnel" and not https:
            raise _err(403, "https_required", "remote control needs https")
        if kind == "lan" and not lan_http_allowed():
            raise _err(403, "https_required", "plain http on the local network is switched off")
        wait = m.limiter.check(("ctl_fail", _ip(request)), RATE_FAIL[0], RATE_FAIL[1])
        if wait:
            raise _err(429, "rate_limited", "too many failed attempts, try again later", {"Retry-After": str(wait)})
        _limit(request, "ctl_ip", RATE_IP)
    return kind


def note_failure(request: Request) -> None:
    if request.state.ctl_kind != "local":
        _m().limiter.hit(("ctl_fail", _ip(request)), RATE_FAIL[0], RATE_FAIL[1])


def authenticate(token: str) -> Optional[dict]:
    if not token or len(token) > TOKEN_MAX_LEN:
        return None
    with _m().db() as c:
        r = c.execute("SELECT d.id, d.operator_id, d.level, d.status, d.last_seen_at, d.name, o.name AS operator, "
                      "o.disabled AS op_disabled FROM control_devices d JOIN operators o ON o.id=d.operator_id "
                      "WHERE d.token_hash=?", (sha(token),)).fetchone()
        if r is None or r["status"] != "approved" or r["op_disabled"] or r["level"] not in LEVELS:
            return None
        now = _now()
        c.execute("UPDATE control_devices SET last_seen_at=? WHERE id=? AND (last_seen_at IS NULL OR last_seen_at<?)",
                  (_iso(now), r["id"], _iso(now - timedelta(seconds=DEVICE_TOUCH_S))))
    return {"device_id": r["id"], "operator_id": r["operator_id"], "operator": r["operator"],
            "device": r["name"], "level": r["level"]}


def _bearer(authorization: Optional[str]) -> str:
    parts = (authorization or "").split(None, 1)
    if len(parts) != 2 or parts[0].lower() != "bearer":
        return ""
    return parts[1].strip()


def open_gate(request: Request) -> None:
    """Dependency of the unauthenticated pair / claim routes."""
    gate(request)
    if request.state.ctl_kind != "local":
        wait = _m().limiter.check(("ctl_code_fail",), RATE_CODE_FAIL_GLOBAL[0], RATE_CODE_FAIL_GLOBAL[1])
        if wait:
            raise _err(429, "rate_limited", "too many failed pairing attempts, try again later", {"Retry-After": str(wait)})
        _limit(request, "ctl_pair", RATE_PAIR)


def need(level: str):
    """Dependency factory: a valid, approved device whose level is at least `level` (re-read from the database on every
    call, so a revoke or a level change applies at once)."""
    rank = LEVELS[level]

    def dep(request: Request, authorization: Optional[str] = Header(None)) -> dict:
        gate(request)
        ctl = authenticate(_bearer(authorization))
        if ctl is None:
            note_failure(request)
            raise _err(401, "unauthorized", "missing or invalid device token", {"WWW-Authenticate": "Bearer"})
        request.state.ctl_device, request.state.ctl_operator = ctl["device_id"], ctl["operator_id"]
        _limit(request, "ctl_dev", RATE_DEVICE, ctl["device_id"])
        if LEVELS[ctl["level"]] < rank:
            raise _err(403, "level_too_low", f"this device may not do that (needs {level})")
        return ctl

    return dep


# --------------------------------------------------------------------- audit
def audit_write(device_id, operator_id, method: str, route: str, status: int, kind: str) -> None:
    """One row per control call. Route is the route TEMPLATE; no bodies, queries, tokens or ids. Never raises."""
    if method.upper() in ("GET", "HEAD") and int(status) < 400:
        return  # routine successful reads (the panel polls every 2 s) would evict the changes and refusals within hours
    try:
        m = _m()
        with m._lock, m.db() as c:
            cur = c.execute("INSERT INTO control_audit(ts,device_id,operator_id,method,route,status,client_kind) "
                            "VALUES(?,?,?,?,?,?,?)",
                            (_iso(_now()), device_id, operator_id, method[:10], route[:120], int(status), kind))
            if cur.lastrowid % 500 == 0:
                c.execute("DELETE FROM control_audit WHERE id <= ?", (cur.lastrowid - AUDIT_KEEP,))
    except Exception:
        pass  # the audit must never break the request; the failure shows in the server console elsewhere


def audit_list(n: int = 100) -> dict:
    n = max(1, min(int(n), AUDIT_MAX_N))
    with _m().db() as c:
        rows = c.execute("SELECT a.id, a.ts, a.method, a.route, a.status, a.client_kind, d.name AS device, "
                         "o.name AS operator FROM control_audit a LEFT JOIN control_devices d ON d.id=a.device_id "
                         "LEFT JOIN operators o ON o.id=a.operator_id ORDER BY a.id DESC LIMIT ?", (n,)).fetchall()
    return {"audit": [{"id": r["id"], "ts": r["ts"], "device": r["device"], "operator": r["operator"],
                       "method": r["method"], "route": r["route"], "status": r["status"],
                       "client_kind": r["client_kind"]} for r in rows]}


class AuditedRoute(APIRoute):
    """Every route of the /control router writes an audit row, also for refusals (answers are no-store: see main)."""

    def get_route_handler(self):
        orig = super().get_route_handler()
        template = self.path

        async def handler(request: Request):
            status = 500
            try:
                resp = await orig(request)
                status = resp.status_code
                return resp
            except HTTPException as e:
                status = e.status_code
                raise
            except RequestValidationError:
                status = 422
                raise
            except Exception as e:
                status = getattr(e, "status", 500) if isinstance(getattr(e, "status", None), int) else 500
                raise
            finally:
                st = request.state
                audit_write(getattr(st, "ctl_device", None), getattr(st, "ctl_operator", None), request.method,
                            template, status, getattr(st, "ctl_kind", None) or classify(request)[0])

        return handler


# ------------------------------------------------------------------ models
class PairBody(BaseModel):
    code: str = Field(max_length=40)
    operator: str = Field(max_length=64)
    password: str = Field(max_length=MAX_PASSWORD)
    device_name: Optional[str] = Field(default=None, max_length=64)
    level: str = Field(default="watch", pattern="^(watch|control|full|WATCH|CONTROL|FULL)$")


class RegBody(BaseModel):
    mode: str


class InviteBody(BaseModel):
    label: str = ""
    expires_in_hours: Optional[float] = None


class DisabledBody(BaseModel):
    disabled: bool


class PwBody(BaseModel):
    password: str


class DeleteUserBody(BaseModel):
    confirm: str


class PurgeBody(BaseModel):
    scope: str
    user_id: Optional[str] = None
    confirm: bool = False


class ClaimBody(BaseModel):
    device_id: str = Field(max_length=64)
    claim_secret: str = Field(max_length=200)


# ------------------------------------------------------------ /control router
router = APIRouter(prefix="/control", route_class=AuditedRoute)
WATCH, CONTROL, FULL = need("watch"), need("control"), need("full")


@router.post("/pair")
def control_pair(body: PairBody, request: Request, _g: None = Depends(open_gate)):
    """Pair a new control device. Local requests are approved on the spot (the operator is sitting at this PC);
    anything else waits for `gymbuddy devices approve`, then collects its token with /control/pair/claim."""
    try:
        out = pair(body.code, body.operator, body.password, body.device_name, body.level,
                   auto_approve=request.state.ctl_kind == "local")
    except Exception:
        if request.state.ctl_kind != "local":  # a typo at this PC never feeds the brake that guards remote pairing
            note_failure(request)
            _m().limiter.hit(("ctl_code_fail",), RATE_CODE_FAIL_GLOBAL[0], RATE_CODE_FAIL_GLOBAL[1])
        raise
    return out


@router.post("/pair/claim")
def control_claim(body: ClaimBody, request: Request, _g: None = Depends(open_gate)):
    try:
        return claim(body.device_id, body.claim_secret)
    except Exception:
        note_failure(request)
        raise


# ---- WATCH: read only
@router.get("/me")
def control_me(ctl: dict = Depends(WATCH)):
    return {"device": ctl["device"], "operator": ctl["operator"], "level": ctl["level"]}


@router.get("/status", dependencies=[Depends(WATCH)])
def control_status():
    return _A().status()


@router.get("/logs", dependencies=[Depends(WATCH)])
def control_logs(n: int = 200, level: Optional[str] = None, cat: Optional[str] = None, since: int = 0,
                 q: Optional[str] = None):
    return _A().logs(n, level, cat, since, q)


@router.get("/errors", dependencies=[Depends(WATCH)])
def control_errors():
    return _A().errors_get()


@router.get("/errors/{eid}", dependencies=[Depends(WATCH)])
def control_error(eid: str):
    return _A().error_get(eid)


@router.get("/activity", dependencies=[Depends(WATCH)])
def control_activity():
    return _A().activity_get()


@router.get("/stats", dependencies=[Depends(WATCH)])
def control_stats():
    return _A().stats_get()


@router.get("/users", dependencies=[Depends(WATCH)])
def control_users():
    return _A().users()


@router.get("/audit", dependencies=[Depends(WATCH)])
def control_audit(n: int = 100):
    return audit_list(n)


# ---- F1.2 label reading: status/results = WATCH, queueing a job = CONTROL (host paths are never shown here)
def _L():
    import labels
    return labels


class LabelsBody(BaseModel):
    barcode: Optional[str] = Field(default=None, max_length=14)
    all: bool = False


@router.get("/labels", dependencies=[Depends(WATCH)])
def control_labels():
    return _L().service().status(paths=False)


@router.get("/labels/{barcode}", dependencies=[Depends(WATCH)])
def control_label(barcode: str):
    return _L().result_or_error(barcode)


@router.get("/labels/{barcode}/image/{which}", dependencies=[Depends(WATCH)])
def control_label_image(barcode: str, which: str):
    """Product and label photos for the remote panel (same headers as /admin): nutrition, ingredients, product,
    plus the server-made cutout and clean photos. Read-only; nothing here reveals a host path."""
    from fastapi.responses import Response
    L = _L()
    import products as P
    p = None
    if which in ("cutout", "clean"):
        p = L.service().image(barcode, which)
    elif which in P.ROLES and L.valid_barcode(barcode):
        p = P.photo_file(barcode, which)
        if p is None:
            eq = L.LP.gs1_equivalent(barcode)
            p = P.photo_file(eq, which) if eq else None
    if p is None:
        raise HTTPException(404, "image not found")
    media = {"jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png", "webp": "image/webp"}.get(
        p.suffix.lstrip(".").lower(), "application/octet-stream")
    return Response(p.read_bytes(), media_type=media,
                    headers={"X-Content-Type-Options": "nosniff", "Cache-Control": "private, no-store",
                             "Content-Security-Policy": "default-src 'none'; sandbox"})


@router.post("/labels/read", dependencies=[Depends(CONTROL)])
def control_labels_read(body: Optional[LabelsBody] = None):
    return _L().trigger("read", body.model_dump() if body else None, "control")


@router.post("/labels/cutout", dependencies=[Depends(CONTROL)])
def control_labels_cutout(body: Optional[LabelsBody] = None):
    return _L().trigger("cutout", body.model_dump() if body else None, "control")


# ---- D2 problem reports from the phones: read = WATCH, acknowledge = CONTROL (stored redacted; no host paths)
def _R():
    import reports
    return reports


@router.get("/reports", dependencies=[Depends(WATCH)])
def control_reports():
    return _R().server_list()


@router.get("/reports/{rid}", dependencies=[Depends(WATCH)])
def control_report(rid: str):
    return _R().server_detail(rid)


@router.post("/reports/ack_all", dependencies=[Depends(CONTROL)])
def control_reports_ack_all():
    return _R().server_ack_all()


@router.post("/reports/{rid}/ack", dependencies=[Depends(CONTROL)])
def control_report_ack(rid: str):
    return _R().server_ack(rid)


# ---- CONTROL: acknowledge, backup, tunnel, registration, invites
@router.post("/errors/ack_all", dependencies=[Depends(CONTROL)])
def control_errors_ack_all():
    return _A().errors_ack_all()


@router.post("/errors/{eid}/ack", dependencies=[Depends(CONTROL)])
def control_error_ack(eid: str):
    return _A().error_ack(eid)


@router.post("/backup", dependencies=[Depends(CONTROL)])
def control_backup():
    res = _A().backup()
    return {"ok": True, "name": Path(str(res["path"])).name}   # the file name only, never a path on the host


@router.get("/backups", dependencies=[Depends(CONTROL)])
def control_backups():
    return _A().backups()


@router.get("/tunnel", dependencies=[Depends(CONTROL)])
def control_tunnel():
    return _A().tunnel_get()


@router.post("/tunnel/start", dependencies=[Depends(CONTROL)])
def control_tunnel_start():
    return _A().tunnel_start()


@router.post("/tunnel/stop", dependencies=[Depends(CONTROL)])
def control_tunnel_stop():
    return _A().tunnel_stop()


@router.get("/registration", dependencies=[Depends(CONTROL)])
def control_registration():
    return _A().registration_get()


@router.post("/registration", dependencies=[Depends(CONTROL)])
def control_registration_set(body: RegBody):
    return _A().registration_set(body)


@router.get("/invites", dependencies=[Depends(CONTROL)])
def control_invites():
    return _A().invites_list()


@router.post("/invites", dependencies=[Depends(CONTROL)])
def control_invites_create(body: Optional[InviteBody] = None):
    return _A().invites_create(body)


@router.post("/invites/{iid}/revoke", dependencies=[Depends(CONTROL)])
def control_invites_revoke(iid: str):
    return _A().invites_revoke(iid)


# ---- FULL: users, shutdown, purge
@router.post("/users/{uid}/disabled", dependencies=[Depends(FULL)])
def control_user_disabled(uid: str, body: DisabledBody):
    return _A().set_disabled(uid, body)


@router.post("/users/{uid}/reset-password", dependencies=[Depends(FULL)])
def control_user_reset(uid: str, body: PwBody):
    return _A().reset_password(uid, body)


@router.post("/users/{uid}/delete", dependencies=[Depends(FULL)])
def control_user_delete(uid: str, body: DeleteUserBody):
    return _A().delete_user(uid, body)


@router.post("/shutdown", dependencies=[Depends(FULL)])
def control_shutdown(bg: BackgroundTasks):
    return _A().shutdown(bg)


@router.get("/purge/preview", dependencies=[Depends(FULL)])
def control_purge_preview(user_id: Optional[str] = None):
    return _A().purge_preview(user_id)


@router.post("/purge", dependencies=[Depends(FULL)])
def control_purge(body: PurgeBody):
    return _A().purge(body)


# -------------------------------------------------------------- /admin side
class OperatorBody(BaseModel):
    name: str
    password: str


class DisabledFlag(BaseModel):
    disabled: bool


class ApproveBody(BaseModel):
    level: Optional[str] = None


class SettingsBody(BaseModel):
    remote_control_enabled: Optional[bool] = None
    allow_lan_http: Optional[bool] = None


def make_admin_router(guard) -> APIRouter:
    """Loopback + admin token + proxy-header deny (the existing guard): the only way to create operators and pairing
    codes, approve or revoke devices, and flip remote control."""
    r = APIRouter(prefix="/admin", dependencies=[Depends(guard)])

    @r.get("/control/settings")
    def settings_get():
        return settings_view()

    @r.post("/control/settings")
    def settings_set(body: SettingsBody):
        patch = {k: v for k, v in body.model_dump().items() if v is not None}
        if patch:
            _m().update_settings(patch)
            log.info("control settings changed: %s", ", ".join(f"{k}={v}" for k, v in patch.items()))
        return settings_view()

    @r.get("/operators")
    def operators_list():
        return list_operators()

    @r.post("/operators")
    def operators_add(body: OperatorBody):
        try:
            return create_operator(body.name, body.password)
        except ValueError as e:
            raise HTTPException(400, str(e))

    @r.post("/operators/{name}/disabled")
    def operators_disabled(name: str, body: DisabledFlag):
        try:
            return set_operator_disabled(name, body.disabled)
        except LookupError as e:
            raise HTTPException(404, str(e))

    @r.post("/control/pairing")
    def pairing_create():
        try:
            return create_pairing()
        except ValueError as e:
            raise HTTPException(429, str(e))

    @r.get("/control/panels")
    def devices_list():
        return list_devices()

    @r.post("/control/panels/{ref}/approve")
    def devices_approve(ref: str, body: Optional[ApproveBody] = None):
        try:
            return approve_device(ref, body.level if body else None)
        except LookupError as e:
            raise HTTPException(404, str(e))
        except ValueError as e:
            raise HTTPException(400, str(e))

    @r.post("/control/panels/{ref}/revoke")
    def devices_revoke(ref: str):
        try:
            return revoke_device(ref)
        except LookupError as e:
            raise HTTPException(404, str(e))
        except ValueError as e:
            raise HTTPException(400, str(e))

    @r.get("/control/audit")
    def audit_get(n: int = 100):
        return audit_list(n)

    return r
