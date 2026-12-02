"""GymBuddy server: storage + APK hosting + version info. Run: uvicorn main:app --host 0.0.0.0 --port 8000"""
import hashlib
import hmac
import html
import io
import ipaddress
import logging
import json
import os
import re
import secrets
import shutil
import socket
import subprocess
import sys
import threading
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, List, Optional

import qrcode
from fastapi import Depends, FastAPI, Header, HTTPException, Request
from fastapi.responses import FileResponse, HTMLResponse, JSONResponse, Response
from pydantic import BaseModel, ConfigDict

import db as _DB
import control as _CTL
import mcp_tools as _T
import products as _P
import food_rules as _FR
import food_ref
import food_review
import reports as _RPT
import tailscale as _TS
import vault as _V
from mcp_tools import (BASE, DATA, DB_PATH, _bool, _fin, derive_status,  # noqa: F401
                       normalize_exercise, with_summary)  # data dir honours GYMBUDDY_DATA; DB honours GYMBUDDY_DB

APK_DIR = DATA / "apk"
APK_PATH = APK_DIR / "gymbuddy.apk"
VERSION_JSON = DATA / "version.json"
PORT = int(os.environ.get("GYMBUDDY_PORT", "8000"))

DATA.mkdir(parents=True, exist_ok=True)
APK_DIR.mkdir(parents=True, exist_ok=True)

# the interactive docs / OpenAPI schema would hand an internet attacker a map of every route
app = FastAPI(title="GymBuddy Server", docs_url=None, redoc_url=None, openapi_url=None)
_lock = threading.Lock()
_log = logging.getLogger("gymbuddy")
_mono = time.monotonic  # tests patch this: rate limits never depend on the wall clock

LOOPBACK = {"127.0.0.1", "::1"}
# Anything that sits in front of the server (Tailscale Funnel, a reverse proxy, a CDN) adds at least one of
# these. A request carrying one was NOT made by a local process, whatever its socket address says.
FORWARD_HEADERS = ("x-forwarded-for", "x-forwarded-host", "x-forwarded-proto", "x-forwarded-port",
                   "forwarded", "x-real-ip", "cf-connecting-ip", "true-client-ip", "via")


def headers_proxied(names) -> bool:
    for n in names:
        n = n.lower()
        if n in FORWARD_HEADERS or n.startswith("tailscale-"):
            return True
    return False


def request_proxied(request: Request) -> bool:
    return headers_proxied(request.headers.keys())


def client_ip(request: Request) -> str:
    """Address used for per-IP limits/tracking. Behind Funnel the socket peer is 127.0.0.1, so the RIGHTMOST
    X-Forwarded-For entry (appended by the trusted local proxy, never by the client) is used."""
    host = request.client.host if request.client else ""
    if host in LOOPBACK and request_proxied(request):
        xff = ",".join(request.headers.getlist("x-forwarded-for"))
        for part in reversed([x.strip() for x in xff.split(",") if x.strip()]):
            try:
                return str(ipaddress.ip_address(part.strip("[]")))
            except ValueError:
                break
        return "proxied-unknown"
    return host


def is_local_direct(request: Request) -> bool:
    """A genuine local process (the owner's GUI/CLI/tests): loopback peer and no proxy headers."""
    host = request.client.host if request.client else ""
    return host in LOOPBACK and not request_proxied(request)


class _Limiter:
    """In-memory sliding window per key (never persisted). hit() records the attempt."""

    def __init__(self):
        self._h: dict = {}
        self._l = threading.Lock()

    def hit(self, key, limit: int, window: float) -> int:
        """0 when allowed, else the seconds until a slot frees up."""
        now = _mono()
        with self._l:
            if len(self._h) > 20000:  # bound memory against key-spraying
                for k in [k for k, (q, w) in self._h.items() if not q or now - q[-1] > w]:
                    del self._h[k]
                if len(self._h) > 20000:
                    self._h.clear()
            q, _ = self._h.setdefault(key, ([], window))
            self._h[key] = (q, window)
            while q and now - q[0] >= window:
                q.pop(0)
            if len(q) >= limit:
                return int(window - (now - q[0])) + 1
            q.append(now)
            return 0

    def check(self, key, limit: int, window: float) -> int:
        """Like hit() but records nothing: 0 when the key still has room, else the seconds until a slot frees."""
        now = _mono()
        with self._l:
            ent = self._h.get(key)
            if not ent:
                return 0
            q, w = ent
            live = [t for t in q if now - t < window]
            if len(live) >= limit:
                return int(window - (now - live[0])) + 1
            return 0

    def reset(self):
        with self._l:
            self._h.clear()


limiter = _Limiter()
RATE = {  # name -> (hits, seconds); per client IP
    "register": (5, 3600), "login": (20, 60), "sync": (240, 60), "products": (300, 60),
    "qr": (60, 60), "public": (300, 60), "vault": (600, 60),
    "account_delete": (20, 3600)}  # POST /api/me/delete-account (plus 5 tries per account per 15 min)
VAULT_USER_RATE = (300, 60)  # backup requests per signed-in user (all IPs together)
INVITE_FAIL_GLOBAL = (100, 3600)  # wrong invite codes, all IPs together (brute-force brake)


def rate_limit(request: Request, name: str) -> None:
    if is_local_direct(request):
        return  # the owner's own tools are never throttled
    n, w = RATE[name]
    wait = limiter.hit((name, client_ip(request)), n, w)
    if wait:
        raise HTTPException(429, "too many requests, try again later", headers={"Retry-After": str(wait)})


# ---------------------------------------------------------------- time utils
def now_iso() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="microseconds").replace("+00:00", "Z")


def parse_ts(s: Optional[str]) -> Optional[datetime]:
    if not s:
        return None
    try:
        d = datetime.fromisoformat(str(s).strip().replace("Z", "+00:00"))
    except ValueError:
        return None
    if d.tzinfo is None:
        d = d.replace(tzinfo=timezone.utc)
    return d.astimezone(timezone.utc)


def norm_ts(s: Optional[str]) -> Optional[str]:
    d = parse_ts(s)
    return d.isoformat(timespec="microseconds").replace("+00:00", "Z") if d else None


# ------------------------------------------------------------------ database
def db() -> "_DB.Connection":
    """A connection to the (current) database file, rows readable by name. All access goes through db.py."""
    return _DB.connect(DB_PATH)


TABLES = {
    "notes": """id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
        title TEXT NOT NULL DEFAULT '', body TEXT NOT NULL DEFAULT '',
        updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id)""",
    "workouts": """id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
        name TEXT NOT NULL DEFAULT '', routine_id TEXT,
        date TEXT, day TEXT, start_at TEXT, end_at TEXT,
        status TEXT NOT NULL DEFAULT '',
        start_lat REAL, start_lon REAL, end_lat REAL, end_lon REAL,
        estimated_min INTEGER, gym_id TEXT, gym_name TEXT, gym_lat REAL, gym_lon REAL,
        at_gym INTEGER NOT NULL DEFAULT 0, manual INTEGER NOT NULL DEFAULT 0,
        extra TEXT NOT NULL DEFAULT '{}',
        description TEXT NOT NULL DEFAULT '', color TEXT, icon TEXT,
        exercises TEXT NOT NULL DEFAULT '[]', updated_at TEXT NOT NULL,
        deleted INTEGER NOT NULL DEFAULT 0, device_id TEXT,
        server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id)""",
    "routines": """id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
        name TEXT NOT NULL DEFAULT '', exercises TEXT NOT NULL DEFAULT '[]',
        description TEXT NOT NULL DEFAULT '', color TEXT, icon TEXT, extra TEXT NOT NULL DEFAULT '{}',
        updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id)""",
    "day_marks": """date TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
        kind TEXT NOT NULL DEFAULT 'other', reason TEXT NOT NULL DEFAULT '', note TEXT NOT NULL DEFAULT '',
        updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id, date)""",
    "gyms": """id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
        name TEXT NOT NULL DEFAULT '', lat REAL, lon REAL, radius_m INTEGER NOT NULL DEFAULT 150,
        kind TEXT NOT NULL DEFAULT 'gym',
        updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id)""",
    "machines": """id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
        name TEXT NOT NULL DEFAULT '', kind TEXT NOT NULL DEFAULT 'none', location_id TEXT,
        description TEXT NOT NULL DEFAULT '', muscles TEXT NOT NULL DEFAULT '[]', icon TEXT,
        weight TEXT NOT NULL DEFAULT '{}', cardio TEXT, settings_note TEXT NOT NULL DEFAULT '',
        extra TEXT NOT NULL DEFAULT '{}',
        updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id)""",
    "exercise_defs": """id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
        name TEXT NOT NULL DEFAULT '', type TEXT NOT NULL DEFAULT 'strength', machine_id TEXT,
        muscles TEXT NOT NULL DEFAULT '[]', description TEXT NOT NULL DEFAULT '',
        aliases TEXT NOT NULL DEFAULT '[]', extra TEXT NOT NULL DEFAULT '{}',
        updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id)""",
    "feedback": """id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
        kind TEXT NOT NULL DEFAULT 'other', message TEXT NOT NULL DEFAULT '',
        voice TEXT NOT NULL DEFAULT '[]', app_version TEXT NOT NULL DEFAULT '', screen TEXT,
        created_at TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT 'new',
        updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id)""",
    "food": """id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
        date TEXT NOT NULL DEFAULT '', time TEXT NOT NULL DEFAULT '', meal TEXT NOT NULL DEFAULT 'other',
        name TEXT NOT NULL DEFAULT '', quantity TEXT, calories REAL NOT NULL DEFAULT 0,
        protein_g REAL, carbs_g REAL, fat_g REAL, barcode TEXT, source TEXT NOT NULL DEFAULT 'manual',
        extra TEXT NOT NULL DEFAULT '{}',
        updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id)""",
}
INVITES_DDL = """CREATE TABLE IF NOT EXISTS invites (
    id TEXT PRIMARY KEY, code_hash TEXT NOT NULL UNIQUE, hint TEXT NOT NULL DEFAULT '', label TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL, expires_at TEXT, used_at TEXT, used_by TEXT, revoked_at TEXT)"""
MEDIA_DDL = """CREATE TABLE IF NOT EXISTS media (
    user_id TEXT NOT NULL, id TEXT NOT NULL, kind TEXT NOT NULL, mime TEXT NOT NULL DEFAULT '',
    bytes INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL, PRIMARY KEY(user_id, id))"""

W05_COLS = (("estimated_min", "INTEGER"), ("gym_id", "TEXT"), ("gym_name", "TEXT"), ("gym_lat", "REAL"),
            ("gym_lon", "REAL"), ("at_gym", "INTEGER NOT NULL DEFAULT 0"),
            ("manual", "INTEGER NOT NULL DEFAULT 0"), ("extra", "TEXT NOT NULL DEFAULT '{}'"))


V07_COLS = {"gyms": (("kind", "TEXT NOT NULL DEFAULT 'gym'"),),
            "workouts": (("description", "TEXT NOT NULL DEFAULT ''"), ("color", "TEXT"), ("icon", "TEXT")),
            "routines": (("description", "TEXT NOT NULL DEFAULT ''"), ("color", "TEXT"), ("icon", "TEXT"),
                         ("extra", "TEXT NOT NULL DEFAULT '{}'"))}
# 0.17.0 (ADDENDUM G1-B): food entries keep sugars_g/fiber_g/salt_g/sat_fat_g/grams/portion and unknown keys
FOOD_EXTRA_COL = ("extra", "TEXT NOT NULL DEFAULT '{}'")


def _cols(c, t) -> List[str]:
    return _DB.columns(c, t)


def init_db() -> None:
    """Create tables; migrate pre-auth tables in place (rows kept, user_id '' = unowned)."""
    c = _DB.connect(DB_PATH, autocommit=True, row=False)  # autocommit; one explicit transaction below
    try:
        old = [t for t in TABLES if _cols(c, t) and "user_id" not in _cols(c, t)]
        bak = DB_PATH.with_name(DB_PATH.name + ".bak-v02")
        if old and not bak.exists():  # back up the pre-auth database once, before touching it
            shutil.copy2(DB_PATH, bak)
        winfo = list(c.execute("PRAGMA table_info(workouts)"))  # (cid, name, type, notnull, ...)
        need03 = bool(winfo) and ("status" not in [r[1] for r in winfo]
                                  or any(r[1] == "start_at" and r[3] for r in winfo))
        bak03 = DB_PATH.with_name(DB_PATH.name + ".bak-v03")
        if need03 and not bak03.exists():  # v0.4 migration: back up the v0.3 database once
            shutil.copy2(DB_PATH, bak03)
        had_data = any(_cols(c, t) for t in ("notes", "workouts", "routines"))
        need05 = had_data and (not _cols(c, "gyms") or "extra" not in _cols(c, "workouts"))
        bak04 = DB_PATH.with_name(DB_PATH.name + ".bak-v04")
        if need05 and not bak04.exists():  # v0.5 migration (gyms + new session columns): back up once
            shutil.copy2(DB_PATH, bak04)
        need06 = had_data and not _cols(c, "feedback")
        bak05 = DB_PATH.with_name(DB_PATH.name + ".bak-v05")
        if need06 and not bak05.exists():  # v0.6 migration (feedback, food, media tables): back up once
            shutil.copy2(DB_PATH, bak05)
        ucols = _cols(c, "users")
        need07 = bool(ucols) and "contrib_products" not in ucols
        bak06 = DB_PATH.with_name(DB_PATH.name + ".bak-v06")
        if need07 and not bak06.exists():  # v0.6.1 migration (products + contribution counters): back up once
            shutil.copy2(DB_PATH, bak06)
        need08 = bool(_cols(c, "routines")) and ("color" not in _cols(c, "routines")
                                                 or not _cols(c, "day_marks"))
        bak07 = DB_PATH.with_name(DB_PATH.name + ".bak-v07")
        if need08 and not bak07.exists():  # v0.7 migration (descriptions/color/icon + day_marks): back up once
            shutil.copy2(DB_PATH, bak07)
        need09 = bool(_cols(c, "routines")) and (not _cols(c, "machines") or not _cols(c, "exercise_defs")
                                                 or "kind" not in _cols(c, "gyms"))
        bak08 = DB_PATH.with_name(DB_PATH.name + ".bak-v08")
        if need09 and not bak08.exists():  # v0.8 migration (machines, exercise_defs, gyms.kind): back up once
            shutil.copy2(DB_PATH, bak08)
        pcols0 = _cols(c, "products")
        need13 = bool(pcols0) and "analysis_state" not in pcols0
        bak13 = DB_PATH.with_name(DB_PATH.name + ".bak-v13")
        if need13 and not bak13.exists():  # v0.13 migration (product analysis columns): back up once
            shutil.copy2(DB_PATH, bak13)
        fcols0 = _cols(c, "food")
        need17 = bool(fcols0) and "user_id" in fcols0 and FOOD_EXTRA_COL[0] not in fcols0
        bak17 = DB_PATH.with_name(DB_PATH.name + ".bak-v17")
        if need17 and not bak17.exists():  # 0.17.0 migration (food.extra column): back up once
            shutil.copy2(DB_PATH, bak17)
        c.execute("BEGIN IMMEDIATE")
        c.execute("""CREATE TABLE IF NOT EXISTS users (
            id TEXT PRIMARY KEY, username TEXT NOT NULL UNIQUE, pw_hash TEXT NOT NULL,
            created_at TEXT NOT NULL)""")
        c.execute("""CREATE TABLE IF NOT EXISTS auth_tokens (
            token_hash TEXT PRIMARY KEY, user_id TEXT NOT NULL, created_at TEXT NOT NULL,
            expires_at TEXT NOT NULL)""")
        if "disabled" not in _cols(c, "users"):
            c.execute("ALTER TABLE users ADD COLUMN disabled INTEGER NOT NULL DEFAULT 0")
        for t, ddl in TABLES.items():
            have = _cols(c, t)
            if not have:
                c.execute(f"CREATE TABLE {t} ({ddl})")
            elif "user_id" not in have:  # rebuild with composite key
                c.execute(f"ALTER TABLE {t} RENAME TO {t}_old")
                c.execute(f"CREATE TABLE {t} ({ddl})")
                common = ",".join(x for x in have if x in _cols(c, t))
                c.execute(f"INSERT INTO {t}({common}) SELECT {common} FROM {t}_old")
                c.execute(f"DROP TABLE {t}_old")
            if t == "workouts":
                for col, typ in (("name", "TEXT NOT NULL DEFAULT ''"), ("routine_id", "TEXT"),
                                 ("status", "TEXT NOT NULL DEFAULT ''")) + W05_COLS:
                    if col not in _cols(c, t):
                        c.execute(f"ALTER TABLE {t} ADD COLUMN {col} {typ}")
                if any(r[1] == "start_at" and r[3] for r in c.execute("PRAGMA table_info(workouts)")):
                    # start_at must be nullable (planned sessions): rebuild, every row preserved
                    c.execute(f"ALTER TABLE {t} RENAME TO {t}_old")
                    c.execute(f"CREATE TABLE {t} ({ddl})")
                    common = ",".join(x for x in _cols(c, f"{t}_old") if x in _cols(c, t))
                    c.execute(f"INSERT INTO {t}({common}) SELECT {common} FROM {t}_old")
                    c.execute(f"DROP TABLE {t}_old")
                # fill/repair status for legacy rows (empty or unknown value -> derived)
                c.execute("UPDATE workouts SET status = CASE WHEN end_at IS NOT NULL AND end_at != '' THEN 'done' "
                          "WHEN start_at IS NOT NULL AND start_at != '' THEN 'running' ELSE 'planned' END "
                          "WHERE status NOT IN ('planned','running','done')")
            for col, typ in V07_COLS.get(t, ()):
                if col not in _cols(c, t):
                    c.execute(f"ALTER TABLE {t} ADD COLUMN {col} {typ}")
            if t == "food":
                _DB.add_column(c, "food", *FOOD_EXTRA_COL)  # additive; old rows read back as '{}'
            c.execute(f"CREATE INDEX IF NOT EXISTS idx_{t}_upd ON {t}(user_id, updated_at)")
            c.execute(f"CREATE INDEX IF NOT EXISTS idx_{t}_srv ON {t}(user_id, server_modified)")
        c.execute(MEDIA_DDL)
        for col, typ in _P.USER_CONTRIB_COLS:
            if col not in _cols(c, "users"):
                c.execute(f"ALTER TABLE users ADD COLUMN {col} {typ}")
        c.execute(_P.PRODUCTS_DDL)
        for col, typ in _P.PR.PRODUCTS_V13_COLS:
            if col not in _cols(c, "products"):
                c.execute(f"ALTER TABLE products ADD COLUMN {col} {typ}")
        if need13:  # old rows keep every value; only the NEW state column is derived once from the photo files
            nut = " AND ".join(f"{x} IS NULL" for x in _P.NUTRIENT_COL.values())
            for (bc,) in c.execute(f"SELECT barcode FROM products WHERE {nut}").fetchall():
                if any(_P.photo_file(bc, role) for role in _P.ROLES):
                    c.execute("UPDATE products SET analysis_state='processing' WHERE barcode=?", (bc,))
        _FR.ensure_tables(c)  # 0.14.0: ingredient + dish reference tables (new tables only)
        food_review.ensure_tables(c)  # 0.14.0 Q1: name-check answers (new table only)
        c.execute(INVITES_DDL)
        _V.migrate(c, _cols)  # 0.13.0: vault tables, devices, auth_tokens.device_id (additive)
        _CTL.migrate(c)  # ADDENDUM C1: operators, control pairings/devices, audit (new tables only)
        _RPT.migrate(c)  # ADDENDUM D2: problem reports, report groups, label corrections (new tables only)
        c.execute("COMMIT")
    except BaseException:
        if c.in_transaction:
            c.execute("ROLLBACK")
        raise
    finally:
        c.close()


init_db()


# ---------------------------------------------------------------------- auth
TOKEN_DAYS = 90
SCRYPT = dict(n=2 ** 14, r=8, p=1, maxmem=64 * 1024 * 1024)
USERNAME_RE = re.compile(r"^[a-z0-9_.]{3,32}$")
_fails: dict = {}  # (username, ip) -> monotonic timestamps of recent failed logins


def hash_pw(pw: str, salt: Optional[bytes] = None) -> str:
    salt = salt or secrets.token_bytes(16)
    return f"scrypt${salt.hex()}${hashlib.scrypt(pw.encode(), salt=salt, **SCRYPT).hex()}"


def check_pw(pw: str, stored: str) -> bool:
    try:
        _, salt, h = stored.split("$")
        got = hashlib.scrypt(pw.encode(), salt=bytes.fromhex(salt), **SCRYPT)
        return hmac.compare_digest(got, bytes.fromhex(h))
    except Exception:
        return False


_DUMMY = hash_pw("dummy-password")  # equalises timing for unknown usernames


def tok_hash(tok: str) -> str:
    return hashlib.sha256(tok.encode()).hexdigest()


def issue_token_device(c, user_id: str, device_name=None) -> tuple:
    """New login = new token + new device row (the phone names itself). -> (token, device_id)."""
    tok = secrets.token_urlsafe(32)
    exp = datetime.now(timezone.utc) + timedelta(days=TOKEN_DAYS)
    now = now_iso()
    c.execute("DELETE FROM auth_tokens WHERE expires_at < ?", (now,))
    c.execute("DELETE FROM devices WHERE id NOT IN (SELECT device_id FROM auth_tokens WHERE device_id IS NOT NULL)")
    did = _V.new_device(c, user_id, device_name, now)
    c.execute("INSERT INTO auth_tokens(token_hash,user_id,created_at,expires_at,device_id) VALUES(?,?,?,?,?)",
              (tok_hash(tok), user_id, now, norm_ts(exp.isoformat()), did))
    return tok, did


def issue_token(c, user_id: str, device_name=None) -> str:
    return issue_token_device(c, user_id, device_name)[0]


def device_name_of(cred, request: Request):
    return getattr(cred, "device_name", None) or request.headers.get("x-gymbuddy-device-name")


def _bearer(authorization: Optional[str]) -> str:
    parts = (authorization or "").split(None, 1)
    if len(parts) != 2 or parts[0].lower() != "bearer" or not parts[1].strip():
        raise HTTPException(401, "missing or invalid token", headers={"WWW-Authenticate": "Bearer"})
    return parts[1].strip()


def device_revoked() -> "ApiError":
    return ApiError(401, "device_revoked", "this phone was signed out; log in again",
                    {"WWW-Authenticate": "Bearer"})


def current_user(authorization: Optional[str] = Header(None)) -> dict:
    th = tok_hash(_bearer(authorization))
    now = now_iso()
    with db() as c:
        r = c.execute("""SELECT u.id, u.username, u.disabled, t.expires_at, t.created_at AS tcreated, t.device_id
                         FROM auth_tokens t JOIN users u ON u.id=t.user_id WHERE t.token_hash=?""", (th,)).fetchone()
        if r is None or r["disabled"] or r["expires_at"] < now:
            raise HTTPException(401, "missing or invalid token", headers={"WWW-Authenticate": "Bearer"})
        did = r["device_id"]
        if did is None:  # a token from before 0.13.0: adopt it as a device row on first use
            with _lock:
                did = c.execute("SELECT device_id FROM auth_tokens WHERE token_hash=?", (th,)).fetchone()[0]
                if did is None:
                    did = _V.new_device(c, r["id"], "Earlier login", now, created=r["tcreated"])
                    c.execute("UPDATE auth_tokens SET device_id=? WHERE token_hash=?", (did, th))
        d = c.execute("SELECT revoked_at FROM devices WHERE id=?", (did,)).fetchone()
        if d is not None and d["revoked_at"]:
            raise device_revoked()
        if d is not None:
            _V.touch_device(c, did, now)
    return {"id": r["id"], "username": r["username"], "device_id": did}


def vault_user(request: Request, user: dict = Depends(current_user)) -> dict:
    """Backup endpoints: valid token (401 / device_revoked), own rate limits (not the shared 'sync' bucket),
    then the minimum-build gate (426)."""
    rate_limit(request, "vault")
    if not is_local_direct(request):
        wait = limiter.hit(("vault_user", user["id"]), VAULT_USER_RATE[0], VAULT_USER_RATE[1])
        if wait:
            raise ApiError(429, "rate_limited", "too many backup requests, try again shortly",
                           {"Retry-After": str(wait)})
    mb = read_version()["min_build"]
    b = client_build(request)
    if b is not None and b < mb:
        raise UpdateRequired(mb)
    return user


class UpdateRequired(Exception):
    def __init__(self, min_build: int):
        self.min_build = min_build


@app.exception_handler(UpdateRequired)
async def _update_required(request: Request, exc: UpdateRequired):
    return JSONResponse({"error": "update_required", "min_build": exc.min_build,
                         "message": "Please update Gym Buddy"}, status_code=426)


def client_build(request: Request) -> Optional[int]:
    """X-GymBuddy-Build, else the build mapped from the User-Agent version (via history), else None."""
    h = request.headers.get("x-gymbuddy-build", "").strip()
    if re.fullmatch(r"\d{1,9}", h):
        return int(h)
    mo = re.match(r"GymBuddy/(\d+(?:\.\d+)*)", request.headers.get("user-agent", ""))
    if mo:
        v = read_version()
        known = {e["version"]: e["build"] for e in v["history"]}
        known.setdefault(str(v["version"]), v["build"])
        return known.get(mo.group(1))
    return None


def sync_user(request: Request, user: dict = Depends(current_user)) -> dict:
    """Authenticated data endpoints: valid token first (401), then the minimum-build gate (426).
    Unknown client build is allowed. Public/auth endpoints do not use this."""
    p = request.url.path
    rate_limit(request, "products" if p.startswith(("/api/products", "/api/ingredients", "/api/dishes_ref",
                                                    "/api/nutrients")) else "sync")
    mb = read_version()["min_build"]
    b = client_build(request)
    if b is not None and b < mb:
        raise UpdateRequired(mb)
    return user


class Credentials(BaseModel):
    username: str
    password: str
    device_name: Optional[str] = None  # 0.13.0: the phone names itself ("Pixel 8") for the Devices list


class RegisterBody(Credentials):
    invite_code: Optional[str] = None


class ApiError(Exception):
    """Clear JSON error: {"error": code, "message": text}."""

    def __init__(self, status: int, code: str, message: str, headers: Optional[dict] = None):
        self.status, self.code, self.message, self.headers = status, code, message, headers


@app.exception_handler(ApiError)
async def _api_error(request: Request, exc: ApiError):
    return JSONResponse({"error": exc.code, "message": exc.message, "detail": exc.message},
                        status_code=exc.status, headers=exc.headers)


# ------------------------------------------------- settings, registration, invites (v0.10.1)
SETTINGS_PATH = DATA / "settings.json"
REG_MODES = ("open", "invite", "closed")
INVITE_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"  # no 0/O, 1/I/L: 31 symbols
INVITE_LEN = 8
_settings_lock = threading.Lock()


def read_settings() -> dict:
    try:
        d = json.loads(SETTINGS_PATH.read_text(encoding="utf-8-sig"))
        return d if isinstance(d, dict) else {}
    except Exception:
        return {}


def _write_settings(d: dict) -> None:
    DATA.mkdir(parents=True, exist_ok=True)
    tmp = SETTINGS_PATH.with_name(SETTINGS_PATH.name + ".tmp")
    tmp.write_text(json.dumps(d, indent=2), encoding="utf-8")
    os.replace(tmp, SETTINGS_PATH)


def update_settings(patch: dict) -> dict:
    with _settings_lock:
        d = read_settings()
        d.update(patch)
        _write_settings(d)
        return d


def note_public_seen() -> None:
    """First time a public (Funnel) address exists: remember it so the DEFAULT mode becomes 'invite'."""
    with _settings_lock:
        d = read_settings()
        if not d.get("public_seen"):
            d["public_seen"] = True
            _write_settings(d)


def public_url() -> Optional[str]:
    f = tailscale_info().get("funnel") or {}
    return f.get("url") if f.get("active") else None


def registration_state(public_hint: bool = False) -> dict:
    """{"mode", "explicit", "public_seen"}. The owner's explicit choice always wins; otherwise the default is
    'open' until a public address has ever been seen (or this very request came through a proxy), then 'invite'."""
    s = read_settings()
    if s.get("registration") in REG_MODES:
        return {"mode": s["registration"], "explicit": True, "public_seen": bool(s.get("public_seen"))}
    seen = bool(s.get("public_seen"))
    if not seen and (public_hint or public_url()):
        note_public_seen()
        seen = True
    return {"mode": "invite" if seen else "open", "explicit": False, "public_seen": seen}


def registration_mode(public_hint: bool = False) -> str:
    return registration_state(public_hint)["mode"]


def norm_invite(code) -> str:
    return re.sub(r"[\s-]", "", str(code or "")).upper()


def invite_hash(code: str) -> str:
    return hashlib.sha256(("gymbuddy-invite:" + code).encode()).hexdigest()


def invite_status(r) -> str:
    if r["revoked_at"]:
        return "revoked"
    if r["used_at"]:
        return "used"
    if r["expires_at"] and r["expires_at"] <= now_iso():
        return "expired"
    return "active"


def invite_view(r) -> dict:
    return {"id": r["id"], "hint": r["hint"], "label": r["label"], "created_at": r["created_at"],
            "expires_at": r["expires_at"], "status": invite_status(r), "used_at": r["used_at"],
            "used_by": r["used_by"], "revoked_at": r["revoked_at"]}


def create_invite(c, label: str = "", expires_at: Optional[str] = None) -> dict:
    code = "".join(secrets.choice(INVITE_ALPHABET) for _ in range(INVITE_LEN))
    iid = secrets.token_hex(8)
    c.execute("INSERT INTO invites(id,code_hash,hint,label,created_at,expires_at) VALUES(?,?,?,?,?,?)",
              (iid, invite_hash(code), code[:2] + "*" * (INVITE_LEN - 2), label, now_iso(), expires_at))
    r = c.execute("SELECT * FROM invites WHERE id=?", (iid,)).fetchone()
    return {**invite_view(r), "code": code}


def consume_invite(c, code: str, username: str) -> bool:
    """Single use, atomic: the UPDATE only matches an unused, unrevoked, unexpired code."""
    if len(code) != INVITE_LEN or any(ch not in INVITE_ALPHABET for ch in code):
        return False
    ts = now_iso()
    return c.execute("UPDATE invites SET used_at=?, used_by=? WHERE code_hash=? AND used_at IS NULL "
                     "AND revoked_at IS NULL AND (expires_at IS NULL OR expires_at > ?)",
                     (ts, username, invite_hash(code), ts)).rowcount == 1


def _gate_registration(c, mode: str, code: str, name: str, users_exist: bool) -> None:
    """Raises ApiError unless this registration may proceed; consumes the invite when one is needed."""
    if not users_exist:
        return  # the very first account is always allowed
    if mode == "closed":
        raise ApiError(403, "registration_closed", "registration is closed on this server")
    if mode == "invite":
        if not code:
            raise ApiError(403, "invite_required", "an invite code is required to create an account")
        if not consume_invite(c, code, name):
            raise ApiError(403, "invite_invalid", "that invite code is not valid")


@app.post("/api/auth/register")
def register(cred: RegisterBody, request: Request):
    rate_limit(request, "register")
    name = cred.username.strip().lower()
    if not USERNAME_RE.match(name):
        raise HTTPException(400, "username must be 3-32 chars of a-z 0-9 _ .")
    if not 6 <= len(cred.password) <= 256:
        raise HTTPException(400, "password must be 6-256 characters")
    proxied = request_proxied(request)
    mode = registration_mode(public_hint=proxied)
    code = norm_invite(cred.invite_code)
    had_accounts = bool(read_settings().get("accounts_existed"))  # the last account was deleted (account.py)
    with db() as c:
        users_exist = had_accounts or c.execute("SELECT 1 FROM users LIMIT 1").fetchone() is not None
    if users_exist and mode == "closed":  # cheap refusals before the expensive password hash
        raise ApiError(403, "registration_closed", "registration is closed on this server")
    if users_exist and mode == "invite" and not code:
        raise ApiError(403, "invite_required", "an invite code is required to create an account")
    pw = hash_pw(cred.password)
    with _lock, db() as c:
        first = c.execute("SELECT COUNT(*) FROM users").fetchone()[0] == 0
        try:
            _gate_registration(c, registration_mode(public_hint=proxied), code, name, not first or had_accounts)
        except ApiError as e:
            if e.code == "invite_invalid":
                wait = limiter.hit(("invite_fail",), INVITE_FAIL_GLOBAL[0], INVITE_FAIL_GLOBAL[1])
                if wait:
                    raise ApiError(429, "too_many_attempts", "too many wrong invite codes, try again later",
                                   {"Retry-After": str(wait)})
            raise
        if c.execute("SELECT 1 FROM users WHERE username=?", (name,)).fetchone():
            raise HTTPException(409, "username already taken")  # rolls back: the invite is not consumed
        uid = secrets.token_hex(16)
        c.execute("INSERT INTO users(id,username,pw_hash,created_at) VALUES(?,?,?,?)", (uid, name, pw, now_iso()))
        if first and not proxied:  # the first LOCAL account claims all pre-auth (unowned) rows; never a stranger
            for t in TABLES:
                c.execute(f"UPDATE {t} SET user_id=? WHERE user_id IS NULL OR user_id=''", (uid,))
        tok, did = issue_token_device(c, uid, device_name_of(cred, request))
    return {"token": tok, "user": {"id": uid, "username": name},
            "device": {"id": did, "name": _V.clean_device_name(device_name_of(cred, request))}}


@app.post("/api/auth/login")
def login(cred: Credentials, request: Request):
    rate_limit(request, "login")  # per IP, on top of the per-username limit below
    name = cred.username.strip().lower()
    key = (name, client_ip(request))
    now = _mono()
    with _lock:
        if len(_fails) > 10000:
            for k in [k for k, v in _fails.items() if not v or now - v[-1] >= 60]:
                del _fails[k]
        recent = _fails[key] = [t for t in _fails.get(key, []) if now - t < 60]
        if len(recent) >= 5:
            raise HTTPException(429, "too many failed logins, try again in a minute",
                                headers={"Retry-After": "60"})
    with db() as c:
        u = c.execute("SELECT id, username, pw_hash, disabled FROM users WHERE username=?", (name,)).fetchone()
        good = check_pw(cred.password[:256], u["pw_hash"] if u else _DUMMY)
        if u is None or not good:
            with _lock:
                _fails.setdefault(key, []).append(now)
            raise HTTPException(401, "invalid username or password")
        if u["disabled"]:
            raise HTTPException(403, "this account has been disabled by the server owner")
        tok, did = issue_token_device(c, u["id"], device_name_of(cred, request))
    with _lock:
        _fails.pop(key, None)
    return {"token": tok, "user": {"id": u["id"], "username": u["username"]},
            "device": {"id": did, "name": _V.clean_device_name(device_name_of(cred, request))}}


@app.get("/api/auth/me")
def me(user: dict = Depends(current_user)):
    return {"id": user["id"], "username": user["username"]}


@app.post("/api/auth/logout")
def logout(authorization: Optional[str] = Header(None), user: dict = Depends(current_user)):
    with db() as c:
        c.execute("DELETE FROM auth_tokens WHERE token_hash=?", (tok_hash(_bearer(authorization)),))
        if user.get("device_id"):
            c.execute("DELETE FROM devices WHERE id=?", (user["device_id"],))
    return {"ok": True}


def row_to_note(r: _DB.Row) -> dict:
    return {
        "id": r["id"],
        "title": r["title"],
        "body": r["body"],
        "updated_at": r["updated_at"],
        "deleted": bool(r["deleted"]),
    }


# -------------------------------------------------------------- LAN IP logic
_BAD_WORDS = ("vethernet", "virtualbox", "vmware", "hyper-v", "bluetooth", "loopback",
              "vpn", "tap-", "wsl", "docker", "host-only", "tailscale", "zerotier")


def _windows_candidates() -> List[tuple]:
    """Parse ipconfig -> [(score, ip)]; Wi-Fi adapters score best."""
    try:
        # CREATE_NO_WINDOW: the GUI runs this server under pythonw (no console); without the flag
        # every ipconfig call would flash a console window.
        out = subprocess.run(["ipconfig"], capture_output=True, text=True, timeout=5, errors="ignore",
                             creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0)).stdout
    except Exception:
        return []
    cands = []
    blocks = re.split(r"\r?\n(?=\S)", out)
    for blk in blocks:
        header = blk.splitlines()[0].lower() if blk.strip() else ""
        if "adapter" not in header:
            continue
        if any(w in header for w in _BAD_WORDS):
            continue
        if "disconnected" in blk.lower() and "ipv4" not in blk.lower():
            continue
        m = re.search(r"IPv4[^:]*:\s*([0-9.]+)", blk)
        if not m:
            continue
        ip = m.group(1)
        score = _score_ip(ip)
        if re.search(r"wi-?fi|wireless|wlan|802\.11", header):
            score += 100
        if re.search(r"default gateway[ .]*:\s*\d", blk, re.I):
            score += 5
        cands.append((score, ip))
    return cands


def _score_ip(ip: str) -> int:
    if ip.startswith("169.254.") or ip.startswith("127.") or ip == "0.0.0.0":
        return -100
    if ip.startswith("192.168."):
        return 30
    if ip.startswith("10."):
        return 20
    if re.match(r"172\.(1[6-9]|2\d|3[01])\.", ip):
        return 10
    return 1


_ip_cache: tuple = (0.0, "")


def detect_lan_ip() -> str:
    """Cached for 30 s: the GUI polls /admin/status every 2 s and each call used to spawn ipconfig."""
    global _ip_cache
    override = os.environ.get("GYMBUDDY_HOST_IP", "").strip()
    if override:
        return override
    now = time.monotonic()
    if _ip_cache[1] and now - _ip_cache[0] < 30:
        return _ip_cache[1]
    ip = _detect_lan_ip()
    _ip_cache = (now, ip)
    return ip


def _detect_lan_ip() -> str:
    cands: List[tuple] = []
    if sys.platform.startswith("win"):
        cands += _windows_candidates()
    if not cands:
        ips = set()
        try:
            s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            s.connect(("8.8.8.8", 80))
            ips.add(s.getsockname()[0])
            s.close()
        except Exception:
            pass
        try:
            for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
                ips.add(info[4][0])
        except Exception:
            pass
        cands = [(_score_ip(ip), ip) for ip in ips]
    cands = [c for c in cands if c[0] > 0]
    if not cands:
        return "127.0.0.1"
    cands.sort(key=lambda c: -c[0])
    return cands[0][1]


def landing_url() -> str:
    return f"http://{detect_lan_ip()}:{PORT}/"


import tunnel as _tunnel  # noqa: E402
_TUN = _tunnel.manager


def tailscale_info() -> dict:
    return _TS.info(PORT)


def addresses(private: bool = True) -> list:
    """The server's own URLs: LAN always, Tailscale only when it is running, public only while Funnel is on
    (no secrets). private=False (a request that came through Funnel) returns the public address ONLY: the
    internet never learns the LAN or tailnet IPs."""
    t = tailscale_info()
    f = t.get("funnel") or {}
    pub = f.get("url") if f.get("active") else None
    if pub:
        note_public_seen()
    out = []
    if private:
        out.append({"kind": "lan", "url": f"http://{detect_lan_ip()}:{PORT}"})
        if t["url"]:
            out.append({"kind": "tailscale", "url": t["url"]})
    if pub:
        out.append({"kind": "public", "url": pub})
    tun = _TUN.running_url()
    if tun:
        note_public_seen()  # a tunnel is a public address too: new accounts default to invite-only
        if private:
            out.append({"kind": "tunnel", "url": tun})
    return out


@app.get("/api/addresses")
def api_addresses(request: Request):
    rate_limit(request, "public")
    return {"addresses": addresses(private=not request_proxied(request))}


# ------------------------------------------------------------------- version
def _clean_history(h) -> list:
    """Cumulative changelog passthrough: newest first, last 20 well-formed entries."""
    out = []
    if isinstance(h, list):
        for x in h:
            if isinstance(x, dict) and isinstance(x.get("version"), str) and isinstance(x.get("build"), int):
                lst = lambda k: x[k] if isinstance(x.get(k), list) and all(isinstance(i, str) for i in x[k]) else []
                out.append({**x, "major": lst("major"), "minor": lst("minor")})
    out.sort(key=lambda e: -e["build"])
    return out[:20]


def read_version() -> dict:
    v = {"version": "0.1.0", "build": 1, "apk_url": "/download/gymbuddy.apk", "notes": ""}
    data: Any = None
    try:
        if VERSION_JSON.exists():
            data = json.loads(VERSION_JSON.read_text(encoding="utf-8-sig"))
            if isinstance(data, dict):
                v.update({k: data[k] for k in ("version", "build", "apk_url", "notes", "sha256", "size")
                          if data.get(k) not in (None, "")})
    except Exception:
        pass
    mb = data.get("min_build") if isinstance(data, dict) else None
    v["min_build"] = mb if isinstance(mb, int) and not isinstance(mb, bool) and mb >= 0 else 1
    v["history"] = _clean_history(data.get("history") if isinstance(data, dict) else None)
    for k in ("major", "minor"):  # release-note lists, verbatim; [] if missing or wrong type
        lst = data.get(k) if isinstance(data, dict) else None
        v[k] = lst if isinstance(lst, list) and all(isinstance(x, str) for x in lst) else []
    if "sha256" not in v or "size" not in v:  # compute from the APK file
        info = apk_info()
        if info:
            v.setdefault("sha256", info[0])
            v.setdefault("size", info[1])
    return v


_apk_cache: dict = {}


def apk_info() -> Optional[tuple]:
    """(sha256, size) of the APK, cached by mtime+size."""
    try:
        st = APK_PATH.stat()
    except OSError:
        return None
    key = (st.st_mtime_ns, st.st_size)
    if _apk_cache.get("key") != key:
        h = hashlib.sha256()
        with open(APK_PATH, "rb") as f:
            for chunk in iter(lambda: f.read(1 << 20), b""):
                h.update(chunk)
        _apk_cache.update(key=key, val=(h.hexdigest(), st.st_size))
    return _apk_cache["val"]


# ----------------------------------------------------------------- endpoints
@app.get("/api/health")
def health():
    return {"ok": True, "server": "gymbuddy", "time": now_iso()}


@app.get("/api/version")
def version():
    return read_version()


@app.get("/download/gymbuddy.apk")
def download_apk():
    if not APK_PATH.is_file():
        return JSONResponse({"error": "apk not found"}, status_code=404)
    return FileResponse(APK_PATH, media_type="application/vnd.android.package-archive",
                        filename="gymbuddy.apk")


@app.get("/qr.png")
def qr_png(request: Request, via: str = "lan"):
    rate_limit(request, "qr")
    proxied = request_proxied(request)
    pub = public_url()
    if via == "tunnel" and not proxied:
        tun = _TUN.running_url()
        if not tun:
            return JSONResponse({"error": "not_available", "message": "no tunnel is running"}, status_code=404)
        img = qrcode.make(tun + "/", box_size=10, border=2)
        buf = io.BytesIO()
        img.save(buf, format="PNG")
        return Response(buf.getvalue(), media_type="image/png", headers={"Cache-Control": "no-store"})
    if via == "public" or proxied:  # a stranger never gets a LAN/tailnet QR
        if not pub:
            return JSONResponse({"error": "not_available", "message": "no public address is active"},
                                status_code=404)
        target = pub + "/"
    else:
        target = landing_url()
        if via == "tailscale":
            t = tailscale_info()
            if t["url"]:
                target = t["url"] + "/"
    img = qrcode.make(target, box_size=10, border=2)
    buf = io.BytesIO()
    img.save(buf, format="PNG")
    return Response(buf.getvalue(), media_type="image/png",
                    headers={"Cache-Control": "no-store"})


class Note(BaseModel):
    id: str
    title: str = ""
    body: str = ""
    updated_at: str
    deleted: bool = False


def clean_exercise(raw) -> Optional[dict]:
    """Lenient: coerce bad fields to defaults, keep unknown keys; drop only non-dict garbage.
    Cardio exercises get type/cardio and never a fake set_list."""
    return normalize_exercise(raw)


class Workout(BaseModel):
    model_config = ConfigDict(extra="allow")  # unknown keys are preserved (forward compatibility)
    id: str
    name: str = ""
    routine_id: Optional[str] = None
    date: Optional[str] = None
    day: Optional[str] = None
    start_at: Optional[str] = None
    end_at: Optional[str] = None
    status: Optional[str] = None  # planned | running | done; missing/unknown -> derived
    start_lat: Optional[float] = None
    start_lon: Optional[float] = None
    end_lat: Optional[float] = None
    end_lon: Optional[float] = None
    estimated_min: Any = None
    gym_id: Any = None
    gym_name: Any = None
    gym_lat: Any = None
    gym_lon: Any = None
    at_gym: Any = False
    manual: Any = False
    description: Any = ""
    color: Any = None
    icon: Any = None
    exercises: List[Any] = []  # validated leniently in clean_exercise
    updated_at: str
    deleted: bool = False


class Gym(BaseModel):
    id: str
    name: str = ""
    lat: Any = None
    lon: Any = None
    radius_m: Any = 150
    kind: Any = "gym"
    updated_at: str
    deleted: bool = False


class Feedback(BaseModel):
    """status is deliberately NOT a field: it is server-owned, whatever a phone sends is ignored."""
    id: str
    kind: Any = "other"
    message: Any = ""
    voice: Any = []
    app_version: Any = ""
    screen: Any = None
    created_at: Any = None
    updated_at: str
    deleted: bool = False


class Food(BaseModel):
    """Old keys are typed columns; the G1-B keys (sugars_g, fiber_g, salt_g, sat_fat_g, grams, portion) and any
    unknown key are kept in the `extra` JSON column (clean_food_extra) and sent back on every read."""
    model_config = ConfigDict(extra="allow")  # unknown keys are preserved (forward compatibility)
    id: str
    date: Any = None
    time: Any = None
    meal: Any = None
    name: Any = ""
    quantity: Any = None
    calories: Any = 0
    protein_g: Any = None
    carbs_g: Any = None
    fat_g: Any = None
    barcode: Any = None
    source: Any = None
    updated_at: str
    deleted: bool = False


class Routine(BaseModel):
    """A SESSION in the v0.7 glossary (reusable plan). Wire key stays 'routines'."""
    model_config = ConfigDict(extra="allow")  # e.g. estimated_min and future keys are preserved
    id: str
    name: str = ""
    description: Any = ""
    color: Any = None
    icon: Any = None
    exercises: List[Any] = []
    updated_at: str
    deleted: bool = False


class DayMark(BaseModel):
    date: str
    kind: Any = "other"
    reason: Any = ""
    note: Any = ""
    updated_at: str
    deleted: bool = False


class Machine(BaseModel):
    model_config = ConfigDict(extra="allow")  # unknown keys preserved
    id: str
    name: Any = ""
    kind: Any = None
    location_id: Any = None
    description: Any = ""
    muscles: Any = []
    icon: Any = None
    weight: Any = None
    cardio: Any = None
    settings_note: Any = ""
    updated_at: str
    deleted: bool = False


class ExerciseDef(BaseModel):
    model_config = ConfigDict(extra="allow")
    id: str
    name: Any = ""
    type: Any = None
    machine_id: Any = None
    muscles: Any = []
    description: Any = ""
    aliases: Any = []
    updated_at: str
    deleted: bool = False


class SyncRequest(BaseModel):
    device_id: str = ""
    since: Optional[str] = None
    notes: List[Note] = []
    workouts: List[Workout] = []
    routines: List[Routine] = []
    gyms: List[Gym] = []
    feedback: List["Feedback"] = []
    food: List["Food"] = []
    day_marks: List[DayMark] = []
    machines: List[Machine] = []
    exercise_defs: List[ExerciseDef] = []


def _exercises(r: _DB.Row) -> list:
    try:
        v = json.loads(r["exercises"] or "[]")
    except ValueError:
        return []
    # read-time derivation of set_list for old rows
    return [with_summary(e) for e in v if isinstance(e, dict)] if isinstance(v, list) else []


def row_to_workout(r: _DB.Row) -> dict:
    d = {k: r[k] for k in ("id", "name", "routine_id", "date", "day", "start_at", "end_at",
                           "start_lat", "start_lon", "end_lat", "end_lon", "updated_at")}
    d["status"] = derive_status(r["status"], r["start_at"], r["end_at"])
    d.update(estimated_min=r["estimated_min"], gym_id=r["gym_id"], gym_name=r["gym_name"],
             gym_lat=r["gym_lat"], gym_lon=r["gym_lon"], at_gym=bool(r["at_gym"]), manual=bool(r["manual"]))
    try:
        extra = json.loads(r["extra"] or "{}")
    except ValueError:
        extra = {}
    if isinstance(extra, dict):
        for k, v in extra.items():
            d.setdefault(k, v)  # unknown keys come back, never overriding known ones
    _T.apply_kind_yoga(d)
    d.update(description=r["description"] or "", color=r["color"], icon=r["icon"])
    d.update(exercises=_exercises(r), deleted=bool(r["deleted"]))
    return d


def _str_or_none(x) -> Optional[str]:
    return x if isinstance(x, str) and x else (None if x is None or isinstance(x, (dict, list)) else (str(x) or None))


def _est_min(x) -> Optional[int]:
    v = _fin(x)
    return None if v is None or v < 0 or v > 100000 else int(v)


def _coord(x, lim) -> Optional[float]:
    v = _fin(x)
    return v if v is not None and abs(v) <= lim else None


def row_to_feedback(r: _DB.Row) -> dict:
    try:
        voice = json.loads(r["voice"] or "[]")
    except ValueError:
        voice = []
    return {"id": r["id"], "kind": r["kind"], "message": r["message"], "voice": voice if isinstance(voice, list) else [],
            "app_version": r["app_version"], "screen": r["screen"], "created_at": r["created_at"],
            "updated_at": r["updated_at"], "deleted": bool(r["deleted"]), "status": r["status"]}


def row_to_food(r: _DB.Row) -> dict:
    """Extra keys first, then the column values on top: a stored extra key can never override a known one."""
    d = dict(_extra_of(r)) if "extra" in r.keys() else {}
    d.update({"id": r["id"], "date": r["date"], "time": r["time"], "meal": r["meal"], "name": r["name"],
              "quantity": r["quantity"], "calories": r["calories"], "protein_g": r["protein_g"],
              "carbs_g": r["carbs_g"], "fat_g": r["fat_g"], "barcode": r["barcode"], "source": r["source"],
              "updated_at": r["updated_at"], "deleted": bool(r["deleted"])})
    return d


# ---- food extra (ADDENDUM G1-B). Behaviour, documented in FOOD_EXTRA_PROGRESS.txt and tests/test_food_extra.py:
#  * typed numbers sugars_g/fiber_g/salt_g/sat_fat_g/grams: finite, >= 0, <= FOOD_NUM_MAX; null stays null;
#    anything else (negative, NaN/Infinity, text, bool, too big) -> the key is DROPPED (lenient, never a 422).
#  * portion: must be an object, else dropped. kind/basis/unit: short strings; value/pack_g: the number rule
#    (pack_g may be null); approx: bool; other sub-keys are kept like any unknown key.
#  * unknown keys: kept as sent; non-finite floats inside them become null, nesting deeper than
#    FOOD_EXTRA_DEPTH becomes null (so a stored row can always be sent back as valid JSON).
#  * size cap: when the cleaned extra JSON is over FOOD_EXTRA_MAX bytes (UTF-8), ALL unknown keys (top-level and
#    unknown portion sub-keys) are dropped and only the typed G1-B keys are stored. The entry itself (old columns)
#    is always stored, so an old or misbehaving phone never loses the food row.
FOOD_EXTRA_MAX = 8 * 1024
FOOD_EXTRA_DEPTH = 8
FOOD_NUM_MAX = 100000.0
FOOD_NUM_KEYS = ("sugars_g", "fiber_g", "salt_g", "sat_fat_g", "grams")
_FOOD_KNOWN = {"id", "date", "time", "meal", "name", "quantity", "calories", "protein_g", "carbs_g", "fat_g",
               "barcode", "source", "updated_at", "deleted", "user_id", "device_id", "server_modified", "extra"}
_PORTION_STR = {"kind": 20, "basis": 20, "unit": 20}


def _food_num(x):
    """(ok, value): None is kept as null; a finite number 0..FOOD_NUM_MAX is kept; anything else is not ok."""
    if x is None:
        return True, None
    v = _T._w(x)
    return (v is not None and v <= FOOD_NUM_MAX), v


def _json_safe(x, depth: int = 0):
    if isinstance(x, float):
        return x if x == x and x not in (float("inf"), float("-inf")) else None
    if depth >= FOOD_EXTRA_DEPTH and isinstance(x, (dict, list)):
        return None
    if isinstance(x, dict):
        return {str(k): _json_safe(v, depth + 1) for k, v in x.items()}
    if isinstance(x, list):
        return [_json_safe(v, depth + 1) for v in x]
    if x is None or isinstance(x, (str, int, bool)):
        return x
    return str(x)


def _clean_portion(p, keep_unknown: bool):
    if not isinstance(p, dict):
        return None
    out = {}
    for k, v in p.items():
        if k in _PORTION_STR:
            if isinstance(v, str):
                out[k] = v[:_PORTION_STR[k]]
            elif v is None:
                out[k] = None
        elif k in ("value", "pack_g"):
            ok, n = _food_num(v)
            if ok:
                out[k] = n
        elif k == "approx":
            if isinstance(v, bool):
                out[k] = v
        elif keep_unknown:
            out[k] = _json_safe(v, 1)
    return out


def clean_food_extra(extra: Optional[dict]) -> str:
    """JSON text for the food `extra` column (see the rules above). Never raises."""
    src = {k: v for k, v in (extra or {}).items() if k not in _FOOD_KNOWN}

    def build(keep_unknown: bool) -> dict:
        out = {}
        for k, v in src.items():
            if k in FOOD_NUM_KEYS:
                ok, n = _food_num(v)
                if ok:
                    out[k] = n
            elif k == "portion":
                p = _clean_portion(v, keep_unknown)
                if p is not None:
                    out[k] = p
            elif keep_unknown:
                out[k] = _json_safe(v)
        return out

    text = json.dumps(build(True), allow_nan=False, ensure_ascii=False)
    if len(text.encode("utf-8")) > FOOD_EXTRA_MAX:
        text = json.dumps(build(False), allow_nan=False, ensure_ascii=False)
    return text


def _clean_kind_extra(extra: dict) -> dict:
    """kind gym|yoga (default gym; gym is not stored) and the top-level YogaBlock of yoga sessions."""
    kind = _T.clean_kind(extra.get("kind"))
    extra.pop("kind", None)
    extra.pop("yoga", None) if kind != "yoga" else None
    if kind == "yoga":
        extra.update(kind="yoga", yoga=_T.clean_yoga(extra.get("yoga")))
    return extra


def clean_extra(extra: dict) -> dict:
    """Unknown workout keys are preserved; a known one, the check-in, is cleaned leniently."""
    extra = _clean_kind_extra(dict(extra or {}))
    if "checkin" in extra:
        ci = _T.clean_checkin(extra["checkin"])
        if ci is None:
            del extra["checkin"]
        else:
            extra["checkin"] = ci
    return extra


def row_to_gym(r: _DB.Row) -> dict:
    return {"id": r["id"], "name": r["name"], "lat": r["lat"], "lon": r["lon"],
            "radius_m": r["radius_m"], "kind": _T.clean_loc_kind(r["kind"]),
            "updated_at": r["updated_at"], "deleted": bool(r["deleted"])}


def _extra_of(r) -> dict:
    try:
        x = json.loads(r["extra"] or "{}")
    except ValueError:
        return {}
    return x if isinstance(x, dict) else {}


def _jl(raw, default):
    try:
        v = json.loads(raw) if raw else default
    except ValueError:
        return default
    return v


def row_to_machine(r: _DB.Row) -> dict:
    d = dict(_extra_of(r))
    d.update(id=r["id"], name=r["name"], kind=r["kind"], location_id=r["location_id"],
             description=r["description"], muscles=_jl(r["muscles"], []), icon=r["icon"],
             weight=_jl(r["weight"], {}), cardio=_jl(r["cardio"], None), settings_note=r["settings_note"],
             updated_at=r["updated_at"], deleted=bool(r["deleted"]))
    return d


def row_to_exercise_def(r: _DB.Row) -> dict:
    d = dict(_extra_of(r))
    d.update(id=r["id"], name=r["name"], type=r["type"], machine_id=r["machine_id"],
             muscles=_jl(r["muscles"], []), description=r["description"], aliases=_jl(r["aliases"], []),
             updated_at=r["updated_at"], deleted=bool(r["deleted"]))
    return d


def row_to_routine(r: _DB.Row) -> dict:
    d = {"id": r["id"], "name": r["name"], "description": r["description"] or "", "color": r["color"],
         "icon": r["icon"]}
    try:
        extra = json.loads(r["extra"] or "{}")
    except ValueError:
        extra = {}
    if isinstance(extra, dict):
        for k, v in extra.items():
            d.setdefault(k, v)
    _T.apply_kind_yoga(d)
    d.update(exercises=_exercises(r), updated_at=r["updated_at"], deleted=bool(r["deleted"]))
    return d


def clean_routine_extra(extra: dict) -> dict:
    extra = _clean_kind_extra(dict(extra or {}))
    if "estimated_min" in extra:
        v = _est_min(extra["estimated_min"])
        if v is None:
            del extra["estimated_min"]
        else:
            extra["estimated_min"] = v
    return extra


def row_to_day_mark(r: _DB.Row) -> dict:
    return {"date": r["date"], "kind": r["kind"], "reason": r["reason"], "note": r["note"],
            "updated_at": r["updated_at"], "deleted": bool(r["deleted"])}


def upsert(c, table: str, uid: str, item, device: str, srv_now: str, fields: dict, key: str = "id") -> int:
    """Last-write-wins on updated_at (ties go to the newest push, so re-sends are harmless)."""
    ts = norm_ts(item.updated_at)
    if ts is None:
        return 0
    kv = getattr(item, key)
    row = c.execute(f"SELECT updated_at FROM {table} WHERE user_id=? AND {key}=?", (uid, kv)).fetchone()
    if row is not None and ts < row["updated_at"]:
        return 0
    vals = dict(user_id=uid, **{key: kv}, **fields, updated_at=ts, deleted=int(item.deleted),
                device_id=device, server_modified=srv_now)
    sets = ",".join(f"{k}=excluded.{k}" for k in vals if k not in ("user_id", key))
    c.execute(f"INSERT INTO {table}({','.join(vals)}) VALUES({','.join('?' * len(vals))}) "
              f"ON CONFLICT(user_id,{key}) DO UPDATE SET {sets}", list(vals.values()))
    return 1


def changed(c, table: str, uid: str, since: Optional[str]) -> list:
    if since:  # updated_at per contract, plus server receipt time so late-pushed old edits still reach other devices
        return c.execute(f"SELECT * FROM {table} WHERE user_id=? AND (updated_at > ? OR server_modified > ?) "
                         "ORDER BY updated_at", (uid, since, since)).fetchall()
    return c.execute(f"SELECT * FROM {table} WHERE user_id=? ORDER BY updated_at", (uid,)).fetchall()


def clean_exercises(items) -> str:
    return json.dumps([e for e in (clean_exercise(x) for x in items) if e is not None])


@app.post("/api/sync")
def sync(req: SyncRequest, user: dict = Depends(sync_user)):
    uid, dev, accepted = user["id"], req.device_id, 0
    with _lock, db() as c:
        srv_now = now_iso()
        for n in req.notes:
            accepted += upsert(c, "notes", uid, n, dev, srv_now, dict(title=n.title, body=n.body))
        for w in req.workouts:
            start = norm_ts(w.start_at) or w.start_at or None  # planned: null start_at is fine
            end = norm_ts(w.end_at) or None
            accepted += upsert(c, "workouts", uid, w, dev, srv_now, dict(
                name=w.name, routine_id=w.routine_id, date=w.date, day=w.day,
                start_at=start, end_at=end, status=derive_status(w.status, start, end),
                start_lat=w.start_lat, start_lon=w.start_lon, end_lat=w.end_lat, end_lon=w.end_lon,
                estimated_min=_est_min(w.estimated_min), gym_id=_str_or_none(w.gym_id),
                gym_name=_str_or_none(w.gym_name), gym_lat=_coord(w.gym_lat, 90), gym_lon=_coord(w.gym_lon, 180),
                at_gym=int(_bool(w.at_gym)), manual=int(_bool(w.manual)),
                extra=json.dumps(clean_extra(w.model_extra), default=str),
                description=_T.clean_description(w.description), color=_T.clean_color(w.color),
                icon=_T.clean_icon(w.icon), exercises=clean_exercises(w.exercises)))
        for r in req.routines:
            accepted += upsert(c, "routines", uid, r, dev, srv_now, dict(
                name=r.name, exercises=clean_exercises(r.exercises),
                description=_T.clean_description(r.description), color=_T.clean_color(r.color),
                icon=_T.clean_icon(r.icon),
                extra=json.dumps(clean_routine_extra(r.model_extra), default=str)))
        for g in req.gyms:
            rad = _fin(g.radius_m)
            accepted += upsert(c, "gyms", uid, g, dev, srv_now, dict(
                name=g.name, lat=_coord(g.lat, 90), lon=_coord(g.lon, 180),
                radius_m=int(rad) if rad is not None and 0 < rad <= 1000000 else 150,
                kind=_T.clean_loc_kind(g.kind)))
        for fb in req.feedback:
            accepted += upsert(c, "feedback", uid, fb, dev, srv_now, dict(
                kind=fb.kind if fb.kind in _T.FEEDBACK_KINDS else "other", message=_T._s(fb.message, 20000),
                voice=json.dumps(_T.clean_media_refs(fb.voice, "voice")),
                app_version=_T._s(fb.app_version, 40), screen=_T._s(fb.screen, 100) or None,
                created_at=norm_ts(fb.created_at) or norm_ts(fb.updated_at)))  # status: server-owned, never written here
        for fd in req.food:
            accepted += upsert(c, "food", uid, fd, dev, srv_now, dict(
                _T.clean_food(fd.model_dump(), fd.updated_at), extra=clean_food_extra(fd.model_extra)))
        for dm in req.day_marks:
            if not _T.valid_date(dm.date):
                continue  # a mark needs a real calendar date
            accepted += upsert(c, "day_marks", uid, dm, dev, srv_now, dict(
                kind=_T.clean_mark_kind(dm.kind), reason=_T._s(dm.reason, _T.MARK_REASON_MAX).strip(),
                note=_T._s(dm.note, _T.MARK_NOTE_MAX).strip()), key="date")
        for m in req.machines:
            accepted += upsert(c, "machines", uid, m, dev, srv_now, _T.clean_machine(m))
        for xd in req.exercise_defs:
            accepted += upsert(c, "exercise_defs", uid, xd, dev, srv_now, _T.clean_exercise_def(xd))
        since = norm_ts(req.since)
        _v = read_version()  # G1-A: an update notice rides every sync answer (the phone then checks at once)
        return {"accepted": accepted, "server_time": srv_now,
                "app": {"version": _v.get("version"), "build": _v.get("build"), "min_build": _v["min_build"]},
                "notes": [row_to_note(r) for r in changed(c, "notes", uid, since)],
                "workouts": [row_to_workout(r) for r in changed(c, "workouts", uid, since)],
                "routines": [row_to_routine(r) for r in changed(c, "routines", uid, since)],
                "gyms": [row_to_gym(r) for r in changed(c, "gyms", uid, since)],
                "feedback": [row_to_feedback(r) for r in changed(c, "feedback", uid, since)],
                "food": [row_to_food(r) for r in changed(c, "food", uid, since)],
                "day_marks": [row_to_day_mark(r) for r in changed(c, "day_marks", uid, since)],
                "machines": [row_to_machine(r) for r in changed(c, "machines", uid, since)],
                "exercise_defs": [row_to_exercise_def(r) for r in changed(c, "exercise_defs", uid, since)]}


@app.get("/api/workouts")
def list_workouts(user: dict = Depends(sync_user)):
    with db() as c:
        rows = c.execute("SELECT * FROM workouts WHERE user_id=? AND deleted=0 ORDER BY COALESCE(NULLIF(start_at,''), date, updated_at) DESC",
                         (user["id"],)).fetchall()
    return [row_to_workout(r) for r in rows]


@app.get("/api/feedback")
def list_feedback(user: dict = Depends(sync_user)):
    with db() as c:
        rows = c.execute("SELECT * FROM feedback WHERE user_id=? AND deleted=0 ORDER BY created_at DESC",
                         (user["id"],)).fetchall()
    return [row_to_feedback(r) for r in rows]


@app.get("/api/food")
def list_food(date: Optional[str] = None, user: dict = Depends(sync_user)):
    q, a = "SELECT * FROM food WHERE user_id=? AND deleted=0", [user["id"]]
    if date:
        q += " AND date=?"
        a.append(date)
    with db() as c:
        rows = c.execute(q + " ORDER BY date DESC, time DESC", a).fetchall()
    return [row_to_food(r) for r in rows]


@app.get("/api/day_marks")
def list_day_marks(user: dict = Depends(sync_user)):
    with db() as c:
        rows = c.execute("SELECT * FROM day_marks WHERE user_id=? AND deleted=0 ORDER BY date DESC",
                         (user["id"],)).fetchall()
    return [row_to_day_mark(r) for r in rows]


@app.get("/api/machines")
def list_machines(user: dict = Depends(sync_user)):
    with db() as c:
        rows = c.execute("SELECT * FROM machines WHERE user_id=? AND deleted=0 ORDER BY name",
                         (user["id"],)).fetchall()
    return [row_to_machine(r) for r in rows]


@app.get("/api/exercise_defs")
def list_exercise_defs(user: dict = Depends(sync_user)):
    with db() as c:
        rows = c.execute("SELECT * FROM exercise_defs WHERE user_id=? AND deleted=0 ORDER BY name",
                         (user["id"],)).fetchall()
    return [row_to_exercise_def(r) for r in rows]


@app.get("/api/gyms")
def list_gyms(user: dict = Depends(sync_user)):
    with db() as c:
        rows = c.execute("SELECT * FROM gyms WHERE user_id=? AND deleted=0 ORDER BY name",
                         (user["id"],)).fetchall()
    return [row_to_gym(r) for r in rows]


@app.get("/api/routines")
def list_routines(user: dict = Depends(sync_user)):
    with db() as c:
        rows = c.execute("SELECT * FROM routines WHERE user_id=? AND deleted=0 ORDER BY updated_at DESC",
                         (user["id"],)).fetchall()
    return [row_to_routine(r) for r in rows]


@app.get("/api/notes")
def list_notes(user: dict = Depends(sync_user)):
    with db() as c:
        rows = c.execute("SELECT * FROM notes WHERE user_id=? AND deleted=0 ORDER BY updated_at DESC",
                         (user["id"],)).fetchall()
    return [row_to_note(r) for r in rows]


# -------------------------------------------------------------- landing page
PAGE = """<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="color-scheme" content="light dark">
<title>Gym Buddy</title>
<style>
:root{--bg:#f4f6fb;--card:#fff;--fg:#14171f;--mute:#5d6578;--acc:#ff5a2c;--acc2:#ff8a3d;--bd:#e3e7f0}
@media (prefers-color-scheme:dark){:root{--bg:#0e1117;--card:#171b24;--fg:#eef1f7;--mute:#9aa3b5;--bd:#262c3a}}
*{box-sizing:border-box}
body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;padding:20px;
background:var(--bg);color:var(--fg);font:16px/1.5 system-ui,-apple-system,"Segoe UI",Roboto,sans-serif}
.card{width:100%;max-width:420px;background:var(--card);border:1px solid var(--bd);border-radius:24px;
padding:32px 24px;text-align:center;box-shadow:0 10px 40px rgba(0,0,0,.12)}
.logo{width:72px;height:72px;margin:0 auto 12px;border-radius:20px;display:grid;place-items:center;font-size:36px;
background:linear-gradient(135deg,var(--acc),var(--acc2))}
h1{margin:0;font-size:28px;letter-spacing:-.5px}
.ver{display:inline-block;margin:8px 0 20px;padding:3px 12px;border-radius:99px;border:1px solid var(--bd);color:var(--mute);font-size:13px}
.btn{display:block;padding:18px;border-radius:16px;font-size:20px;font-weight:700;color:#fff;text-decoration:none;
background:linear-gradient(135deg,var(--acc),var(--acc2));box-shadow:0 6px 20px rgba(255,90,44,.35)}
.btn:active{transform:scale(.98)}
.notes{color:var(--mute);font-size:14px;margin:14px 0 0}
.qr{margin:24px auto 8px;width:200px;height:200px;border-radius:14px;background:#fff;padding:8px}
.qr img{width:100%;height:100%;display:block;image-rendering:pixelated}
.hint{color:var(--mute);font-size:13px;margin:0}
.url{margin-top:20px;padding:12px;border-radius:12px;background:var(--bg);border:1px dashed var(--bd);
font:600 16px ui-monospace,Consolas,monospace;word-break:break-all;user-select:all}
.lbl{color:var(--mute);font-size:12px;margin-top:20px;text-transform:uppercase;letter-spacing:.08em}
.warn{color:#e5484d;font-size:13px;margin-top:10px}
</style></head><body><main class="card">
<div class="logo">&#127947;</div>
<h1>Gym Buddy</h1>
<div class="ver">v__VERSION__ (build __BUILD__)</div>
<a class="btn" href="__APK__">Download for Android</a>
__WARN__
<p class="notes">__NOTES__</p>
__LAN__
__TS__
__PUB__
__TUN__
<p class="hint" style="margin-top:14px">Or just scan the QR inside the app</p>
</main></body></html>"""


LANDING_CSP = ("default-src 'none'; img-src 'self'; style-src 'unsafe-inline'; base-uri 'none'; "
               "form-action 'none'; frame-ancestors 'none'")


@app.get("/", response_class=HTMLResponse)
def landing(request: Request):
    rate_limit(request, "public")
    v = read_version()
    e = lambda x: html.escape(str(x))
    proxied = request_proxied(request)  # came through Funnel/a proxy: show nothing about the LAN or tailnet
    t = tailscale_info()
    f = t.get("funnel") or {}
    pub = f.get("url") if f.get("active") else None
    if pub:
        note_public_seen()
    lan = ts = pb = ""
    ip = "" if proxied else detect_lan_ip()
    if not proxied:
        lan = ('<div class="lbl">At home (Wi-Fi)</div>'
               '<div class="qr"><img src="/qr.png?via=lan" alt="QR code for %s"></div>'
               '<p class="hint">Scan to open this page on your phone</p>'
               '<div class="url">%s</div>' % (e(f"http://{ip}:{PORT}/"), e(f"http://{ip}:{PORT}")))
        if t["url"]:
            ts = ('<div class="lbl">Anywhere (Tailscale app needed)</div>'
                  '<div class="qr"><img src="/qr.png?via=tailscale" alt="QR code for %s"></div>'
                  '<div class="url">%s</div>' % (e(t["url"]), e(t["url"])))
        else:
            ts = '<p class="hint" style="margin-top:14px">Anywhere access needs Tailscale running on this laptop.</p>'
    if pub:
        pb = ('<div class="lbl">Anywhere (no app needed)</div>'
              '<div class="qr"><img src="/qr.png?via=public" alt="QR code for %s"></div>'
              '<div class="url">%s</div>' % (e(pub), e(pub)))
    tun = _TUN.running_url() if not proxied else None
    tn = ""
    if tun:
        tn = ('<div class="lbl">Anywhere (tunnel)</div>'
              '<div class="qr"><img src="/qr.png?via=tunnel" alt="QR code for %s"></div>'
              '<div class="url">%s</div>' % (e(tun), e(tun)))
    warn = "" if APK_PATH.is_file() or proxied else \
        '<div class="warn">APK not published yet (run scripts/publish-apk.ps1)</div>'
    page = (PAGE.replace("__LAN__", lan).replace("__TS__", ts).replace("__PUB__", pb).replace("__TUN__", tn)
            .replace("__VERSION__", e(v["version"])).replace("__BUILD__", e(v["build"]))
            .replace("__APK__", e(v["apk_url"])).replace("__NOTES__", e(v["notes"]))
            .replace("__WARN__", warn))
    return HTMLResponse(page, headers={"Content-Security-Policy": LANDING_CSP, "Cache-Control": "no-store",
                                       "Permissions-Policy": "camera=(), microphone=(), geolocation=()"})


import media  # noqa: E402


@app.post("/api/me/purge")
def purge_me(user: dict = Depends(current_user)):
    """v0.7.3 'Delete my synced data': hard-deletes this user's synced rows and non-feedback media."""
    with _lock, db() as c:
        res = media.purge(c, [user["id"]])
    return {"ok": True, **res}


import account as _ACC  # noqa: E402


class DeleteAccountBody(BaseModel):
    password: str
    confirm: str


@app.post("/api/me/delete-account")
def delete_account(body: DeleteAccountBody, request: Request, user: dict = Depends(current_user)):
    """'Delete my account' (Google Play account deletion): the account and everything tied to it, at once and for
    good (account.py says what is user data and what is shared). Re-authenticates with the password; the typed
    word DELETE guards against a stray tap. Not behind the 426 gate: an old app must always be able to delete."""
    if body.confirm != _ACC.CONFIRM_WORD:
        raise ApiError(400, "confirm_required", "type DELETE to confirm")
    rate_limit(request, "account_delete")
    wait = limiter.hit(("account_delete", user["id"]), *_ACC.USER_RATE)  # per account, also for local callers
    if wait:
        raise ApiError(429, "rate_limited", "too many attempts, try again later", {"Retry-After": str(wait)})
    with db() as c:
        r = c.execute("SELECT pw_hash FROM users WHERE id=?", (user["id"],)).fetchone()
    if r is None or not check_pw(body.password[:256], r["pw_hash"]):
        raise ApiError(403, "wrong_password", "that password is not correct")
    res = _ACC.delete_account(user["id"])
    if res is None:  # deleted by a parallel call a moment ago
        raise HTTPException(401, "missing or invalid token", headers={"WWW-Authenticate": "Bearer"})
    return res

app.include_router(media.make_router(sync_user, db, _lock, now_iso))
app.include_router(_V.make_router(vault_user, db, _lock, now_iso))
app.include_router(_P.make_router(sync_user, db, _lock, now_iso))
app.include_router(food_ref.make_router(sync_user, db))
app.include_router(food_review.make_router(sync_user, db, _lock, now_iso))
app.include_router(_RPT.make_router(sync_user, db, _lock))  # D2: POST /api/diagnostics, /api/label-corrections


# ------------------------------------------------- control API / client tracking
import admin  # noqa: E402  (needs the names above; keep at the end)

admin.install(app)


# ------------------------------------------------ security layer (v0.10.1, Funnel-ready)
JSON_CAP = 2 * 1024 * 1024
MAX_HEADERS = 100
MAX_HEADER_VALUE = 8192


def body_cap(path: str) -> int:
    """Largest request body accepted per route family (bytes). Media/photos keep their own finer limits."""
    if path.startswith("/api/media/"):
        return 81 * 1024 * 1024  # video limit 80 MB, enforced precisely by the handler
    if "/photo/" in path and (path.startswith("/api/products/") or path.startswith("/admin/products/")):
        return 9 * 1024 * 1024
    if path == "/api/vault/items":
        return _V.ITEMS_BODY_CAP
    if path.startswith("/api/vault/media/"):
        return _V.MEDIA_REQ_CAP
    if path == "/api/sync":
        return 8 * 1024 * 1024
    if path == "/api/diagnostics":
        return _RPT.DIAG_BODY_CAP  # 20 reports x 32 KB (D2)
    if path == "/api/label-corrections":
        return _RPT.CORR_BODY_CAP  # 10 records x 64 KB (D2)
    if path.startswith("/admin/"):
        return 9 * 1024 * 1024  # loopback only
    if path.startswith("/control"):
        return 64 * 1024  # control calls are tiny JSON (C1)
    return JSON_CAP


def token_state(authorization: Optional[str]) -> str:
    """'ok' | 'revoked' (the phone was signed out) | 'invalid'."""
    try:
        th = tok_hash(_bearer(authorization))
        with db() as c:
            r = c.execute("SELECT u.disabled, t.expires_at, d.revoked_at FROM auth_tokens t "
                          "JOIN users u ON u.id=t.user_id LEFT JOIN devices d ON d.id=t.device_id "
                          "WHERE t.token_hash=?", (th,)).fetchone()
    except Exception:
        return "invalid"
    if r is None or r["disabled"] or r["expires_at"] < now_iso():
        return "invalid"
    return "revoked" if r["revoked_at"] else "ok"


def token_valid(authorization: Optional[str]) -> bool:
    return token_state(authorization) == "ok"


class _Over(Exception):
    pass


class SecurityMiddleware:
    """Pure ASGI. In order: /admin lockout (any path under /admin), header sanity, body size caps, early
    401 for unauthenticated writes (their bodies are never read), security headers, generic 500 hygiene."""

    def __init__(self, app):
        self.app = app

    @staticmethod
    async def _reply(send, status: int, body: dict, extra=None):
        data = json.dumps(body).encode()
        hdrs = [(b"content-type", b"application/json"), (b"content-length", str(len(data)).encode()),
                (b"x-content-type-options", b"nosniff"), (b"referrer-policy", b"no-referrer")]
        for k, v in (extra or {}).items():
            hdrs.append((k.encode(), v.encode()))
        await send({"type": "http.response.start", "status": status, "headers": hdrs})
        await send({"type": "http.response.body", "body": data})

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http":
            return await self.app(scope, receive, send)
        raw = scope.get("headers") or []
        path = scope.get("path") or "/"
        method = scope.get("method", "GET").upper()
        names = [k.decode("latin-1").lower() for k, _ in raw]
        # 1. /admin: loopback + no proxy header + token, for every path (also 404s and wrong methods)
        if path.lower().lstrip("/").startswith("admin"):
            client = scope.get("client")
            tok = next((v.decode("latin-1") for k, v in raw if k.lower() == b"x-admin-token"), None)
            if admin.denied(client[0] if client else "", names, tok):
                return await self._reply(send, 403, {"detail": "forbidden"})
        # 2. header sanity
        if len(raw) > MAX_HEADERS or any(len(v) > MAX_HEADER_VALUE or len(k) > 256 for k, v in raw):
            return await self._reply(send, 431, {"error": "headers_too_large", "message": "request headers too large"})
        cl = None
        for k, v in raw:
            if k.lower() == b"content-length":
                try:
                    cl = int(v.decode("latin-1").strip())
                    assert cl >= 0
                except (ValueError, AssertionError):
                    return await self._reply(send, 400, {"error": "bad_request", "message": "bad Content-Length"})
        cap = body_cap(path)
        if cl is not None and cl > cap:
            return await self._reply(send, 413, {"error": "too_large", "message": "request body too large",
                                                 "limit": cap})
        # 3. unauthenticated writes never reach body parsing
        if method in ("POST", "PUT", "PATCH", "DELETE") and path.startswith("/api/") \
                and not path.startswith("/api/auth/"):
            auth = next((v.decode("latin-1") for k, v in raw if k.lower() == b"authorization"), None)
            state = token_state(auth)
            if state == "revoked":
                return await self._reply(send, 401, {"error": "device_revoked", "detail": "this phone was signed out",
                                                     "message": "this phone was signed out; log in again"},
                                         {"www-authenticate": "Bearer"})
            if state != "ok":
                return await self._reply(send, 401, {"detail": "missing or invalid token"},
                                         {"www-authenticate": "Bearer"})
        seen = 0
        over = False
        started = False

        async def recv():
            nonlocal seen, over
            msg = await receive()
            if msg["type"] == "http.request":
                seen += len(msg.get("body") or b"")
                if seen > cap:
                    over = True
                    return {"type": "http.disconnect"}
            return msg

        async def snd(msg):
            nonlocal started
            if over:
                if not started:
                    started = True
                    await self._reply(send, 413, {"error": "too_large", "message": "request body too large",
                                                  "limit": cap})
                return
            if msg["type"] == "http.response.start":
                started = True
                h = list(msg.get("headers") or [])
                have = {k.lower() for k, _ in h}
                extra = [(b"x-content-type-options", b"nosniff"), (b"referrer-policy", b"no-referrer"),
                         (b"x-frame-options", b"DENY")]
                if path.startswith("/control"):
                    extra.append((b"cache-control", b"no-store"))  # tokens and operator data are never cached
                for k, v in extra:
                    if k not in have:
                        h.append((k, v))
                msg = {**msg, "headers": h}
            await send(msg)

        try:
            await self.app(scope, recv, snd)
        except Exception:
            _log.exception("unhandled error on %s %s", method, admin.redact(path))
            if not started:
                started = True
                await self._reply(send, 500, {"error": "server_error", "message": "internal server error"})


@app.exception_handler(Exception)
async def _server_error(request: Request, exc: Exception):
    return JSONResponse({"error": "server_error", "message": "internal server error"}, status_code=500)


from fastapi.exceptions import RequestValidationError  # noqa: E402


@app.exception_handler(RequestValidationError)
async def _validation_error(request: Request, exc: RequestValidationError):
    """422 without echoing the submitted values (passwords, tokens) or internals: loc + msg only."""
    return JSONResponse({"detail": [{"loc": list(e.get("loc", ())), "msg": str(e.get("msg", "")),
                                     "type": str(e.get("type", ""))} for e in exc.errors()]},
                        status_code=422)


import service as _service  # noqa: E402  (ADDENDUM S1: daily database backup runs inside the server)

_BACKUP_JOB = _service.DailyBackupJob(DATA, DB_PATH, first_delay_s=float(os.environ.get("GYMBUDDY_BACKUP_DELAY", "20")))


@app.on_event("startup")
def _start_backup_job() -> None:
    _BACKUP_JOB.start()


@app.on_event("shutdown")
def _stop_backup_job() -> None:
    _BACKUP_JOB.stop()


app.add_middleware(SecurityMiddleware)
app.add_middleware(admin.logbook.LogbookMiddleware)  # added last = outermost: sees every request, 403/413 included
